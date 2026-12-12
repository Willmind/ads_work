using AdsWorkJs.Core;
using System.Text.Json;

namespace AdsWorkJs;

internal delegate Task<ServerResult> ServerRun(ServerSettings settings, string action,
    IProgress<ServerEvent> progress, Func<ServerHostKey, CancellationToken, Task<bool>> confirmHostKey,
    CancellationToken token);

internal sealed class ServerController
{
    private readonly Form owner;
    private readonly Action<string, object> publish;
    private readonly Func<bool> localBusy;
    private readonly ServerSettingsStore store;
    private readonly Dictionary<string, string[]> branchHistory;
    private readonly ServerRun run;
    private ServerSettings settings;
    private CancellationTokenSource? operation;
    private bool confirming;
    private bool stopping;
    private string[] branches = [];
    private string branchListMessage = "读取列表使用服务器已有记录。同步远端分支会先执行 Git fetch。";
    private readonly List<string> logs = [];
    private string state = "idle";
    private string stage = "connect";
    private string message = "等待操作";
    private string? action;
    private string? summary;
    internal bool Busy => operation is not null || confirming;
    internal string ErrorMessage(Exception error) => ServerRedactor.Redact(error.Message, settings);

    internal ServerController(Form owner, string root, Action<string, object> publish,
        Func<bool> localBusy, ServerRun? run = null)
    {
        this.owner = owner; this.publish = publish; this.localBusy = localBusy;
        store = new ServerSettingsStore(root); settings = store.Load();
        branchHistory = store.LoadBranchHistory();
        this.run = run ?? new ServerService(root).RunAsync;
    }

    internal object Snapshot()
    {
        var stages = Stages(action);
        var current = Array.IndexOf(stages, stage);
        var needsAttention = false;
        try { settings.Validate("test"); }
        catch (UserVisibleException) { needsAttention = true; }
        object? currentOperation = state == "idle" ? null : new
        {
            state, stage = Title(stage), message, summary,
            stages = stages.Select((key, index) => new
            {
                key, title = Title(key),
                state = state == "success" || (current >= 0 && index < current) ? "done" : key == stage ? state : "pending"
            }).ToArray()
        };
        return new
        {
            settings, branches, recentBranches = RecentBranches(settings), branchListMessage, connectionNeedsAttention = needsAttention,
            busy = Busy || localBusy(), localBusy = localBusy(), stopping,
            logs = string.Join('\n', logs), operation = currentOperation
        };
    }

    internal Task<object> HandleAsync(UiRequest request)
    {
        if (request.Action == "state") return Result(new { snapshot = Snapshot() });
        if (request.Action == "cancel") { Cancel(); return Result(new { snapshot = Snapshot() }); }
        if (request.Action == "copyLog")
        {
            if (logs.Count > 0) Clipboard.SetText(string.Join('\n', logs));
            return Result(new { message = "脱敏日志已复制" });
        }
        if (Busy || localBusy()) throw new UserVisibleException("当前操作尚未结束，请稍后重试。");
        ReadSettings(request.Args);
        switch (request.Action)
        {
            case "saveSettings": return Result(new { snapshot = Snapshot() });
            case "clearLog": logs.Clear(); return Result(new { snapshot = Snapshot() });
            case "choosePrivateKey":
                confirming = true; Publish();
                try
                {
                    using var dialog = new OpenFileDialog
                    {
                        Title = "选择个人 Jumpserver 私钥", Filter = "PEM 私钥 (*.pem)|*.pem|所有文件 (*.*)|*.*",
                        CheckFileExists = true, Multiselect = false,
                        InitialDirectory = File.Exists(settings.PrivateKeyPath) ? Path.GetDirectoryName(settings.PrivateKeyPath) : ""
                    };
                    if (dialog.ShowDialog(owner) == DialogResult.OK)
                    {
                        var next = settings.Copy(); next.PrivateKeyPath = dialog.FileName; Save(next);
                    }
                }
                finally { confirming = false; Publish(); }
                return Result(new { snapshot = Snapshot() });
            case "selectBranch":
                var branch = UiProtocol.Text(request.Args, "branch");
                if (!branches.Contains(branch, StringComparer.Ordinal) && !RecentBranches(settings).Contains(branch, StringComparer.Ordinal))
                    throw new UserVisibleException("请选择列表中的有效分支。");
                var selected = settings.Copy(); selected.Branch = branch; Save(selected);
                RememberBranch(selected);
                return Result(new { snapshot = Snapshot() });
            case "test": case "branches": case "syncBranches": case "deploy":
                try { settings.Validate(request.Action); }
                catch (UserVisibleException error)
                {
                    state = "failure"; stage = "connect"; action = request.Action;
                    message = ServerRedactor.Redact(error.Message, settings); summary = null; AddLog(message); Publish();
                    return Result(new { snapshot = Snapshot() });
                }
                if (request.Action == "deploy")
                {
                    confirming = true; Publish();
                    bool confirmed;
                    try
                    {
                        confirmed = MessageBox.Show(owner,
                            $"将在以下服务器项目中切换分支并拉取代码：\n\nSSH 主机：{settings.Host}:{settings.Port}\n项目目录：{settings.ProjectPath}\n目标分支：{settings.Branch}\n\n此操作会修改服务器工作区。确认继续？",
                            "确认切换服务器分支？", MessageBoxButtons.YesNo, MessageBoxIcon.Warning,
                            MessageBoxDefaultButton.Button2) == DialogResult.Yes;
                    }
                    finally { confirming = false; Publish(); }
                    if (!confirmed) return Result(new { snapshot = Snapshot(), message = "已取消，未连接服务器或执行 Git" });
                }
                Start(request.Action);
                // Remote actions may exceed the shared UI channel's 30-second request timeout.
                // Acknowledge immediately; subsequent state events carry progress and completion.
                return Result(new { snapshot = Snapshot() });
            default: throw new UserVisibleException("不支持的服务器操作。");
        }
    }

    private void Start(string requestedAction)
    {
        var cancellation = new CancellationTokenSource();
        operation = cancellation; stopping = false; action = requestedAction; stage = "connect";
        state = "running"; message = "正在连接服务器…"; summary = null; logs.Clear();
        var captured = settings.Copy();
        AddLog("开始：" + ActionTitle(requestedAction)); Publish();
        var progress = new Progress<ServerEvent>(value =>
        {
            if (operation != cancellation || stopping) return;
            stage = value.Stage; message = ServerRedactor.Redact(value.Message, captured);
            AddLog(message); Publish();
        });
        _ = RunAsync(captured, requestedAction, cancellation, progress);
    }

    private async Task RunAsync(ServerSettings captured, string requestedAction,
        CancellationTokenSource cancellation, IProgress<ServerEvent> progress)
    {
        var started = DateTimeOffset.Now;
        try
        {
            var result = await Task.Run(() => run(captured, requestedAction, progress, ConfirmHostKeyAsync, cancellation.Token));
            cancellation.Token.ThrowIfCancellationRequested();
            if (requestedAction is "branches" or "syncBranches")
            {
                branches = result.Branches ?? throw new UserVisibleException("未收到完整分支结果，请重试。");
                var source = requestedAction == "branches" ? "服务器已有记录" : "已同步远程";
                branchListMessage = $"{source} · {branches.Length} 个分支 · {DateTime.Now:HH:mm}";
                if (settings.Branch.Length == 0 && branches.Length > 0)
                {
                    settings.Branch = branches[0]; store.Save(settings);
                }
                AddLog($"{source}，读取到 {branches.Length} 个分支。");
            }
            if (requestedAction == "deploy" && string.IsNullOrWhiteSpace(result.Commit))
                throw new UserVisibleException("代码可能已更新，但未收到提交号。请先核对服务器状态。");
            if (requestedAction == "deploy") RememberBranch(captured);
            state = "success"; stage = "complete";
            message = requestedAction == "deploy" ? "分支切换和拉取完成" : ActionTitle(requestedAction) + "完成";
            summary = (requestedAction == "deploy" ? $"{captured.Branch} · {result.Commit} · " : "") +
                $"{DateTime.Now:HH:mm} · 耗时 {(int)(DateTimeOffset.Now - started).TotalSeconds} 秒";
            AddLog(message); AddLog(summary);
        }
        catch (OperationCanceledException)
        {
            state = "cancelled"; message = "操作已停止。已执行的远程步骤不会撤销，请核对服务器状态。"; AddLog(message);
        }
        catch (Exception error)
        {
            state = "failure"; message = Title(stage) + "失败：" + ServerRedactor.Redact(error.Message, captured); AddLog(message);
        }
        finally
        {
            operation = null; stopping = false; cancellation.Dispose(); Publish();
        }
    }

    private Task<bool> ConfirmHostKeyAsync(ServerHostKey key, CancellationToken token)
    {
        var completion = new TaskCompletionSource<bool>(TaskCreationOptions.RunContinuationsAsynchronously);
        Form? confirmationDialog = null;
        var registration = token.Register(() =>
        {
            completion.TrySetCanceled(token);
            if (owner.IsDisposed || !owner.IsHandleCreated) return;
            try
            {
                owner.BeginInvoke((Action)(() =>
                {
                    if (confirmationDialog is { IsDisposed: false } dialog)
                    {
                        dialog.DialogResult = DialogResult.Cancel;
                        dialog.Close();
                    }
                }));
            }
            catch (InvalidOperationException) { /* Window is already closing. */ }
        });
        _ = completion.Task.ContinueWith(_ => registration.Dispose(), TaskScheduler.Default);
        if (owner.IsDisposed || !owner.IsHandleCreated) { completion.TrySetResult(false); return completion.Task; }
        try
        {
            owner.BeginInvoke((Action)(() =>
            {
                if (token.IsCancellationRequested || owner.IsDisposed) { completion.TrySetResult(false); return; }
                using var dialog = new Form
                {
                    Text = "确认 SSH 主机身份", StartPosition = FormStartPosition.CenterParent,
                    FormBorderStyle = FormBorderStyle.FixedDialog, MinimizeBox = false, MaximizeBox = false,
                    ShowInTaskbar = false, AutoScaleMode = AutoScaleMode.Dpi, ClientSize = new Size(600, 310),
                    Padding = new Padding(20)
                };
                var explanation = new Label
                {
                    Text = "首次连接：请通过可信渠道向管理员核对以下主机指纹。\n未核对请取消。此窗口将在确认超时或操作停止时自动关闭。",
                    Dock = DockStyle.Top, Height = 58
                };
                var details = new TextBox
                {
                    Multiline = true, ReadOnly = true, Dock = DockStyle.Fill, ScrollBars = ScrollBars.Vertical,
                    Text = $"主机：{key.Host}:{key.Port}\r\n\r\n算法：{key.Algorithm}\r\n\r\n指纹：{key.Fingerprint}\r\n\r\n信任后保存到本机；以后主机密钥变化将拒绝连接。"
                };
                var buttons = new FlowLayoutPanel { Dock = DockStyle.Bottom, Height = 45, FlowDirection = FlowDirection.RightToLeft, Padding = new Padding(0, 10, 0, 0) };
                var decline = new Button { Text = "取消", AutoSize = true, DialogResult = DialogResult.Cancel };
                var accept = new Button { Text = "已核对，信任此主机", AutoSize = true, DialogResult = DialogResult.Yes };
                buttons.Controls.Add(decline); buttons.Controls.Add(accept);
                dialog.Controls.Add(details); dialog.Controls.Add(explanation); dialog.Controls.Add(buttons);
                dialog.AcceptButton = decline; dialog.CancelButton = decline;
                confirmationDialog = dialog;
                var trusted = dialog.ShowDialog(owner) == DialogResult.Yes;
                confirmationDialog = null;
                if (token.IsCancellationRequested) completion.TrySetCanceled(token);
                else completion.TrySetResult(trusted);
            }));
        }
        catch (InvalidOperationException) { completion.TrySetResult(false); }
        return completion.Task;
    }

    internal void Cancel()
    {
        if (operation is null) return;
        stopping = true; operation.Cancel(); message = "正在断开连接；已执行的远程步骤不会撤销…"; Publish();
    }

    private void ReadSettings(JsonElement args)
    {
        if (!args.TryGetProperty("settings", out var value)) return;
        if (value.ValueKind != JsonValueKind.Object) throw new UserVisibleException("连接配置无效。");
        Save(new ServerSettings
        {
            Host = UiProtocol.Text(value, "host"), Port = UiProtocol.Text(value, "port", 5),
            Username = UiProtocol.Text(value, "username"), PrivateKeyPath = UiProtocol.Text(value, "privateKeyPath"),
            ProjectPath = UiProtocol.Text(value, "projectPath"), FirstMenuChoice = UiProtocol.Text(value, "firstMenuChoice", 100),
            SecondMenuChoice = UiProtocol.Text(value, "secondMenuChoice", 100), Branch = UiProtocol.Text(value, "branch")
        });
    }

    private void Save(ServerSettings next)
    {
        var sameConnection = settings.HasSameConnection(next);
        var changed = !sameConnection || settings.Branch != next.Branch;
        store.Save(next); settings = next;
        if (!sameConnection) { branches = []; branchListMessage = "连接已修改，请重新读取分支列表"; }
        if (changed) { state = "idle"; action = null; summary = null; }
    }

    private static string HistoryScope(ServerSettings settings) => string.Join('\n', settings.Host.ToLowerInvariant(),
        settings.Port, settings.Username, settings.ProjectPath, settings.FirstMenuChoice, settings.SecondMenuChoice);

    private string[] RecentBranches(ServerSettings settings) => branchHistory.GetValueOrDefault(HistoryScope(settings)) ?? [];

    private void RememberBranch(ServerSettings settings)
    {
        var scope = HistoryScope(settings);
        var previous = RecentBranches(settings);
        if (previous.FirstOrDefault() == settings.Branch) return;
        branchHistory[scope] = [settings.Branch, .. previous.Where(branch => branch != settings.Branch).Take(9)];
        try { store.SaveBranchHistory(branchHistory); }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException)
        {
            branchHistory[scope] = previous;
            AddLog("最近分支暂时无法保存到本机。");
        }
    }

    private void AddLog(string value)
    {
        logs.Add($"[{DateTime.Now:HH:mm:ss}] " + ServerRedactor.Redact(value, settings));
        while (logs.Count > 160 || logs.Sum(line => line.Length) > 45000) logs.RemoveAt(0);
    }
    private void Publish() => publish("state", Snapshot());
    private static Task<object> Result(object value) => Task.FromResult(value);
    private static string ActionTitle(string action) => action switch
    {
        "test" => "检查连接", "branches" => "读取分支列表", "syncBranches" => "同步远端分支", "deploy" => "切换并拉取", _ => "服务器操作"
    };
    private static string[] Stages(string? action) => action switch
    {
        "test" => ["connect", "complete"],
        "branches" => ["connect", "project", "branches", "complete"],
        "syncBranches" => ["connect", "project", "fetch", "branches", "complete"],
        "deploy" => ["connect", "project", "fetch", "check", "checkout", "pull", "complete"],
        _ => []
    };
    private static string Title(string stage) => stage switch
    {
        "connect" => "连接服务器", "project" => "进入项目", "fetch" => "同步远程", "branches" => "读取分支",
        "check" => "检查工作区", "checkout" => "切换分支", "pull" => "拉取代码", "complete" => "完成", _ => "服务器操作"
    };
}
