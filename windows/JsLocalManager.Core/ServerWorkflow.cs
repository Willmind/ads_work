using System.Diagnostics;
using System.Text;
using System.Text.RegularExpressions;

namespace AdsWorkJs.Core;

/// <summary>Small terminal boundary; production uses SSH.NET, checks use an offline transcript.</summary>
public interface IServerTerminal : IDisposable
{
    bool IsConnected { get; }
    string ReadAvailable();
    void Write(string text);
}

public sealed class ServerWorkflowOptions
{
    public TimeSpan MenuTimeout { get; init; } = TimeSpan.FromSeconds(35);
    public TimeSpan CommandTimeout { get; init; } = TimeSpan.FromSeconds(120);
    public TimeSpan PollInterval { get; init; } = TimeSpan.FromMilliseconds(30);
    public TimeSpan MenuSettleTime { get; init; } = TimeSpan.FromMilliseconds(300);
}

public sealed class ServerWorkflow(IServerTerminal terminal, ServerWorkflowOptions? options = null)
{
    private readonly ServerWorkflowOptions timing = options ?? new();
    private const int MaxOutput = 1048576;

    public async Task<ServerResult> RunAsync(ServerSettings settings, string action,
        IProgress<ServerEvent> progress, CancellationToken token)
    {
        settings = settings.Copy();
        settings.Validate(action, checkPrivateKey: false);
        token.ThrowIfCancellationRequested();
        progress.Report(new("connect", "正在连接并选择 Jumpserver 目标…"));
        await WaitForPromptAsync("等待 Jumpserver 第一级菜单超时，请核对连接和菜单流程。", false, token).ConfigureAwait(false);
        Send(settings.FirstMenuChoice, token);
        await WaitForPromptAsync("等待 Jumpserver 第二级菜单超时，请核对菜单选项。", false, token).ConfigureAwait(false);
        Send(settings.SecondMenuChoice, token);
        await WaitForPromptAsync("等待目标服务器 Shell 超时，请核对两次菜单选项。", true, token).ConfigureAwait(false);

        var ready = "__MWD_" + Guid.NewGuid().ToString("N") + "_READY__";
        // A complete-line nonce cannot match the echo of the command containing it.
        Send("stty -echo; printf '\\n" + ready + "\\n'", token);
        await ReadUntilAsync(buffer => Regex.IsMatch(buffer, @"(?:^|\n)" + Regex.Escape(ready) + @"\r?\n"),
            timing.MenuTimeout, "目标服务器 Shell 未就绪。", token, checkAuthentication: true).ConfigureAwait(false);
        if (action == "test")
        {
            progress.Report(new("complete", "连接测试成功。"));
            return new();
        }

        var project = "cd -- '" + settings.ProjectPath + "'";
        progress.Report(new("project", "正在进入服务器项目目录…"));
        var entered = await ExecuteAsync(project, token).ConfigureAwait(false);
        if (entered.Code != 0) throw new UserVisibleException("无法进入服务器项目目录，请核对目录和访问权限。");

        if (action is "syncBranches" or "deploy")
        {
            progress.Report(new("fetch", "正在同步远程分支…"));
            var fetched = await ExecuteAsync(project + " && sudo -n git fetch --prune origin", token).ConfigureAwait(false);
            EnsureSuccess(fetched, "git fetch 失败，请检查 Git 远端访问和 sudo 权限。");
        }
        if (action is "branches" or "syncBranches")
        {
            progress.Report(new("branches", "正在读取分支…"));
            var refs = await ExecuteAsync(project + " && sudo -n git for-each-ref --format='%(refname)' refs/remotes/origin", token).ConfigureAwait(false);
            EnsureSuccess(refs, "git for-each-ref 读取失败");
            const string prefix = "refs/remotes/origin/";
            var branches = refs.Output.Split('\n').Select(line => line.TrimEnd('\r'))
                .Where(line => line.StartsWith(prefix, StringComparison.Ordinal))
                .Select(line => line[prefix.Length..]).Where(ServerSettings.IsValidBranch)
                .Distinct(StringComparer.Ordinal).OrderBy(value => value, StringComparer.Ordinal).ToArray();
            progress.Report(new("complete", $"读取到 {branches.Length} 个分支。"));
            return new(Branches: branches);
        }

        progress.Report(new("check", "正在检查服务器工作区…"));
        var status = await ExecuteAsync(project + " && sudo -n git status --porcelain", token).ConfigureAwait(false);
        EnsureSuccess(status, "无法检查服务器 Git 状态。");
        if (!string.IsNullOrWhiteSpace(status.Output))
            throw new UserVisibleException("服务器工作区存在未提交修改，已停止操作，不会自动覆盖或暂存修改。");

        progress.Report(new("checkout", "正在切换目标分支…"));
        var branch = settings.Branch; // Strict whitelist above; shell metacharacters and control bytes are rejected.
        var checkout = "if sudo -n git show-ref --verify --quiet 'refs/heads/" + branch + "'; then sudo -n git checkout '" + branch +
            "'; elif sudo -n git show-ref --verify --quiet 'refs/remotes/origin/" + branch + "'; then sudo -n git checkout --track 'origin/" +
            branch + "'; else printf 'requested branch does not exist\\n' >&2; exit 43; fi";
        var checkedOut = await ExecuteAsync(project + " && { " + checkout + "; }", token).ConfigureAwait(false);
        EnsureSuccess(checkedOut, "切换分支失败，请确认目标分支存在。");

        progress.Report(new("pull", "正在拉取代码…"));
        var pulled = await ExecuteAsync(project + " && sudo -n git pull --ff-only origin '" + branch + "'", token).ConfigureAwait(false);
        EnsureSuccess(pulled, "git pull --ff-only 失败；分支可能已产生分叉，也可能是远端访问问题。请核对服务器状态。");
        var commit = await ExecuteAsync(project + " && sudo -n git rev-parse --short HEAD", token).ConfigureAwait(false);
        EnsureSuccess(commit, "代码已拉取，但读取提交号失败，请核对服务器状态。");
        var sha = commit.Output.Trim();
        if (!ServerSettings.Matches(sha, @"^[0-9a-fA-F]{7,64}$", 64))
            throw new UserVisibleException("代码已拉取，但返回的提交号无效，请核对服务器状态。");
        progress.Report(new("complete", "分支切换和拉取完成。"));
        return new(Commit: sha);
    }

    private async Task WaitForPromptAsync(string timeoutMessage, bool shell, CancellationToken token)
    {
        var timer = Stopwatch.StartNew();
        var quiet = Stopwatch.StartNew();
        var buffer = new StringBuilder();
        while (timer.Elapsed < timing.MenuTimeout)
        {
            token.ThrowIfCancellationRequested();
            var chunk = terminal.ReadAvailable();
            if (chunk.Length != 0) { Append(buffer, chunk); quiet.Restart(); }
            var text = StripAnsi(buffer.ToString());
            CheckAuthentication(text);
            var pattern = shell ? @"(?:^|\n)[^\n]*[#>$] ?$" : @"(?:^|\n)[^\n]*[>:#?$：]\s*$";
            if (Regex.IsMatch(text, pattern, RegexOptions.CultureInvariant) && quiet.Elapsed >= timing.MenuSettleTime) return;
            EnsureConnected();
            await Task.Delay(timing.PollInterval, token).ConfigureAwait(false);
        }
        throw new UserVisibleException(timeoutMessage);
    }

    private async Task<(int Code, string Output)> ExecuteAsync(string operation, CancellationToken token)
    {
        var nonce = Guid.NewGuid().ToString("N");
        var begin = "__MWD_" + nonce + "_BEGIN__";
        var end = "__MWD_" + nonce + "_END__";
        // A subshell captures stdout+stderr. Each operation independently enters the validated repository.
        var command = "if __mwd_out=$({ " + operation + "; } 2>&1); then __mwd_code=0; else __mwd_code=$?; fi; printf '\\n" +
            begin + "\\n%s\\n" + end + ":%s\\n' \"$__mwd_out\" \"$__mwd_code\"";
        var pattern = @"(?:^|\n)" + Regex.Escape(begin) + @"\r?\n(.*?)\r?\n" + Regex.Escape(end) + @":([0-9]{1,3})\r?\n";
        Send(command, token);
        Match? matched = null;
        await ReadUntilAsync(buffer => (matched = Regex.Match(buffer, pattern, RegexOptions.Singleline | RegexOptions.CultureInvariant)).Success,
            timing.CommandTimeout, "服务器 Git 命令执行超时；部分操作可能已完成，请核对服务器状态。", token).ConfigureAwait(false);
        return (int.Parse(matched!.Groups[2].Value, System.Globalization.CultureInfo.InvariantCulture), matched.Groups[1].Value);
    }

    private async Task ReadUntilAsync(Func<string, bool> predicate, TimeSpan timeout, string timeoutMessage,
        CancellationToken token, bool checkAuthentication = false)
    {
        var timer = Stopwatch.StartNew();
        var buffer = new StringBuilder();
        while (timer.Elapsed < timeout)
        {
            token.ThrowIfCancellationRequested();
            Append(buffer, terminal.ReadAvailable());
            var text = buffer.ToString();
            if (checkAuthentication) CheckAuthentication(StripAnsi(text));
            if (predicate(text)) return;
            EnsureConnected();
            await Task.Delay(timing.PollInterval, token).ConfigureAwait(false);
        }
        throw new UserVisibleException(timeoutMessage);
    }

    private static void Append(StringBuilder buffer, string chunk)
    {
        if (buffer.Length + chunk.Length > MaxOutput)
            throw new UserVisibleException("服务器返回内容超过安全上限，已停止操作，请联系维护者核查。");
        buffer.Append(chunk);
    }

    private void Send(string line, CancellationToken token)
    {
        token.ThrowIfCancellationRequested();
        EnsureConnected();
        terminal.Write(line + "\r");
    }

    private void EnsureConnected()
    {
        if (!terminal.IsConnected) throw new UserVisibleException("SSH 连接提前关闭，已停止操作；请核对服务器实际状态。");
    }

    private static string StripAnsi(string text) => Regex.Replace(text, @"\x1B\[[0-?]*[ -/]*[@-~]", "").Replace("\r", "", StringComparison.Ordinal);

    private static void CheckAuthentication(string text)
    {
        if (text.Contains("permission denied", StringComparison.OrdinalIgnoreCase) || text.Contains("authentication failed", StringComparison.OrdinalIgnoreCase))
            throw new UserVisibleException("SSH 身份验证失败，请检查个人账号、私钥和服务器授权。");
        if (Regex.IsMatch(text, @"(?im)(?:password|passphrase|verification code|验证码|密码)[^\n]{0,60}[:：]\s*$"))
            throw new UserVisibleException("服务器要求交互式密码或验证码，当前工具不支持，请联系管理员确认登录方式。");
    }

    private static void EnsureSuccess((int Code, string Output) result, string fallback)
    {
        if (result.Code == 0) return;
        var output = result.Output.ToLowerInvariant();
        string reason;
        if (output.Contains("sudo:") && (output.Contains("password") || output.Contains("terminal") || output.Contains("tty")))
            reason = "远程 sudo 需要密码或交互终端，请确认该 Git 命令的免密授权。";
        else if (output.Contains("not in the sudoers") || output.Contains("not allowed to execute") || output.Contains("may not run sudo"))
            reason = "当前 SSH 用户没有执行此 sudo Git 命令的权限。";
        else if (output.Contains("not a git repository")) reason = "项目目录不是 Git 仓库，或 Git 无法识别该目录下的仓库。";
        else if (output.Contains("dubious ownership")) reason = "Git 拒绝访问属主不匹配的仓库，请管理员核对仓库属主和信任配置。";
        else if (output.Contains("permission denied")) reason = "Git 访问被拒绝，请检查仓库文件权限或 Git 远端授权。";
        else if (output.Contains("command not found") || output.Contains("git: not found")) reason = "sudo 执行环境中找不到 Git，请管理员检查命令路径。";
        else reason = fallback + "（退出码 " + result.Code + "）";
        throw new UserVisibleException(reason); // Deliberately never expose raw shell output, paths, banners or remote URLs.
    }
}
