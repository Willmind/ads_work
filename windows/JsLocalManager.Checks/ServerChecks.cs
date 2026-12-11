using AdsWorkJs.Core;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace AdsWorkJs.Checks;

// The default suite uses isolated settings, synthetic key files and a fake terminal.
// The explicit loopback mode exercises ServerService only against 127.0.0.1 fixtures.
// Neither mode reads the user's configuration or connects to their real server.
internal static class ServerChecks
{
    private static int checks;
    private static string root = "";
    private const string PrivateBody = "private-user@private-host /data/private-repo dummy-private-key-material";

    internal static async Task<int> RunAsync(string parent)
    {
        checks = 0;
        root = Path.Combine(parent, "server-checks");
        Directory.CreateDirectory(root);
        await File.WriteAllTextAsync(Path.Combine(root, "dummy.pem"), "dummy-private-key-material, not a real private key");
        await ValidationChecks();
        await SettingsChecks();
        await ProtocolChecks();
        await HostKeyChecks();
        await WorkflowChecks();
        return checks;
    }

    internal static async Task<int> RunLoopbackAsync(int port, string keyPath, string dataRoot, string? expectedCommit = null)
    {
        checks = 0;
        Check(port is > 0 and <= 65535 && Path.IsPathFullyQualified(keyPath) && Path.IsPathFullyQualified(dataRoot), "本机集成测试参数明确");
        var settings = new ServerSettings
        {
            Host = "127.0.0.1", Port = port.ToString(), Username = "fixture", PrivateKeyPath = keyPath,
            ProjectPath = "/path/to/project", FirstMenuChoice = "1", SecondMenuChoice = "1", Branch = "main"
        };
        var prompts = 0;
        Task<bool> Confirm(ServerHostKey key, CancellationToken token)
        {
            token.ThrowIfCancellationRequested();
            Check(key.Host == "127.0.0.1" && key.Port == port && key.Fingerprint.StartsWith("SHA256:", StringComparison.Ordinal), "真实 SSH 握手提供完整指纹");
            prompts++;
            return Task.FromResult(true);
        }
        foreach (var action in new[] { "test", "branches", "syncBranches", "deploy" })
        {
            using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(30));
            var progress = new CaptureProgress();
            var result = await new ServerService(dataRoot).RunAsync(settings, action, progress, Confirm, timeout.Token);
            Check(prompts == 1, "真实 SSH 主机指纹首次确认后复用信任");
            Check(progress.Values.Any(), "真实 SSH 连接产生进度 " + action);
            Check(!progress.Values.Any(value => value.Message.Contains("private-user") || value.Message.Contains("private-host")), "真实 SSH 横幅不进入进度 " + action);
            if (action is "branches" or "syncBranches")
                Check(result.Branches is not null && result.Branches.SequenceEqual(new[] { "feature/login", "main", "origin/nested" }), "真实 SSH 分支帧解析 " + action);
            if (action == "deploy")
                Check(result.Commit is not null && Regex.IsMatch(result.Commit, @"\A[0-9a-f]{7,64}\z") && (expectedCommit is null || result.Commit == expectedCommit), "真实 SSH 部署提交号解析");
            Console.WriteLine("PASS SSH.NET loopback / " + action);
        }
        Check(prompts == 1, "真实 SSH 四次连接仅首次询问指纹");
        return checks;
    }

    private static ServerSettings Settings() => new()
    {
        Host = "jump.example.invalid", Port = "2222", Username = "tester@example.invalid",
        PrivateKeyPath = Path.Combine(root, "dummy.pem"), ProjectPath = "/data/private-repo",
        FirstMenuChoice = "1", SecondMenuChoice = "2", Branch = "feature/test"
    };

    private static void Check(bool condition, string message)
    {
        if (!condition) throw new Exception("服务器断言失败：" + message);
        checks++;
    }

    private static async Task<Exception> Reject(Func<Task> action, string message)
    {
        try { await action(); }
        catch (Exception error) when (error is UserVisibleException or IOException or JsonException or OperationCanceledException or TimeoutException)
        {
            checks++;
            return error;
        }
        throw new Exception("服务器测试应拒绝但接受了：" + message);
    }

    private static Task Validate(ServerSettings settings, string action = "deploy", bool checkKey = false)
    {
        settings.Validate(action, checkKey);
        return Task.CompletedTask;
    }

    private static async Task ValidationChecks()
    {
        foreach (var action in new[] { "test", "branches", "syncBranches", "deploy" })
        {
            Settings().Validate(action, checkPrivateKey: true);
            Check(true, "接受合法配置与操作 " + action);
        }
        foreach (var host in new[] { "", "https://jump.example.invalid", "host;reboot", "host\r1", "host\n1", "host\n", "host\r", "--option" })
        {
            var settings = Settings(); settings.Host = host;
            await Reject(() => Validate(settings), "拒绝主机参数注入");
        }
        foreach (var port in new[] { "", "0", "65536", "22;id", "-1", "2.2" })
        {
            var settings = Settings(); settings.Port = port;
            await Reject(() => Validate(settings), "拒绝端口参数注入");
        }
        foreach (var username in new[] { "", "x;id", "x\n1", "x\n", "x\r", "x'", "x y" })
        {
            var settings = Settings(); settings.Username = username;
            await Reject(() => Validate(settings), "拒绝用户参数注入");
        }
        foreach (var directory in new[] { "relative", "/data/../root", "/data/x';id", "/data/$(id)", "/data/x\nreboot", "/data/x\n" })
        {
            var settings = Settings(); settings.ProjectPath = directory;
            await Reject(() => Validate(settings), "拒绝远程目录注入");
        }
        foreach (var menu in new[] { "", "1\rreboot", "1\nreboot", "1\n", "1\r", "1;id", "$(id)", "a b" })
        {
            var settings = Settings(); settings.FirstMenuChoice = menu;
            await Reject(() => Validate(settings), "拒绝第一级菜单注入");
            settings = Settings(); settings.SecondMenuChoice = menu;
            await Reject(() => Validate(settings), "拒绝第二级菜单注入");
        }
        foreach (var branch in new[] { "", "--force", "/main", "main/", "a..b", "feature//login", "main.lock", "main;id", "main\nreboot", "main\n", "$(id)", "main'" })
        {
            var settings = Settings(); settings.Branch = branch;
            await Reject(() => Validate(settings), "拒绝分支参数注入");
        }
        var noBranch = Settings(); noBranch.Branch = "";
        noBranch.Validate("branches", checkPrivateKey: false);
        Check(true, "读取分支不要求已选择目标分支");
        await Reject(() => Validate(Settings(), "exec"), "拒绝任意动作");
        var noKey = Settings(); noKey.PrivateKeyPath = Path.Combine(root, "missing.pem");
        await Reject(() => Validate(noKey, checkKey: true), "拒绝丢失私钥");
        noKey.PrivateKeyPath = root;
        await Reject(() => Validate(noKey, checkKey: true), "拒绝以目录作为私钥");
    }

    private static async Task SettingsChecks()
    {
        var directory = Path.Combine(root, "settings");
        var store = new ServerSettingsStore(directory);
        var empty = store.Load();
        Check(empty.Host.Length == 0 && empty.Username.Length == 0 && empty.PrivateKeyPath.Length == 0, "发行版默认不包含个人配置");
        var settings = Settings();
        store.Save(settings);
        var loaded = new ServerSettingsStore(directory).Load();
        Check(loaded.Host == settings.Host && loaded.Port == settings.Port && loaded.Branch == settings.Branch && loaded.PrivateKeyPath == settings.PrivateKeyPath, "连接设置重新加载完整");
        var files = Directory.GetFiles(directory, "*", SearchOption.AllDirectories);
        Check(files.Length == 1 && !files.Any(path => path.EndsWith(".pem", StringComparison.OrdinalIgnoreCase)), "设置仅写索引，不复制私钥");
        Check(!string.Join("\n", files.Select(File.ReadAllText)).Contains("dummy-private-key-material"), "配置不保存私钥正文");
        Check(store.LoadBranchHistory().Count == 0, "旧版配置正常加载为空分支历史");
        store.SaveBranchHistory(new() { ["project"] = ["release/manual", "feature/login"] });
        var reopened = new ServerSettingsStore(directory);
        Check(reopened.LoadBranchHistory()["project"].SequenceEqual(new[] { "release/manual", "feature/login" }), "最近分支跨会话保留原有顺序");
        Check(reopened.Load().Branch == settings.Branch, "保存最近分支不会改写原有分支配置");
        loaded.Branch = "other";
        Check(settings.HasSameConnection(loaded), "只改分支仍属同一连接");
        loaded.Username = "other@example.invalid";
        Check(!settings.HasSameConnection(loaded), "更换用户会改变连接身份");
        var redacted = ServerRedactor.Redact($"{settings.Host} {settings.Username} {settings.PrivateKeyPath} {settings.ProjectPath}", settings);
        Check(!redacted.Contains(settings.Host) && !redacted.Contains(settings.Username) && !redacted.Contains(settings.PrivateKeyPath) && !redacted.Contains(settings.ProjectPath), "日志隐藏所有已配置敏感字段");
        await File.WriteAllTextAsync(files[0], "{ broken settings");
        await Reject(() => Task.FromResult(store.Load()), "损坏设置不可静默覆盖");
        Check(await File.ReadAllTextAsync(files[0]) == "{ broken settings", "加载失败保留原配置文件");
        await File.WriteAllTextAsync(files[0], "{\"Host\":null}");
        await Reject(() => Task.FromResult(store.Load()), "拒绝显式空值配置，避免界面状态读取异常");
    }

    private static async Task ProtocolChecks()
    {
        static string Message(string action) => JsonSerializer.Serialize(new { id = Guid.NewGuid().ToString("D"), action, args = new { } });
        foreach (var action in new[] { "state", "saveSettings", "choosePrivateKey", "test", "branches", "syncBranches", "selectBranch", "deploy", "cancel", "copyLog", "clearLog" })
            Check(UiProtocol.Parse(UiProtocol.ServerPage, Message(action)).Action == action, "服务器页面允许明确动作 " + action);
        foreach (var action in new[] { "deploy", "choosePrivateKey", "test", "branches", "syncBranches", "selectBranch", "clearLog" })
            await Reject(() => Task.FromResult(UiProtocol.Parse(UiProtocol.Page, Message(action))), "本地页面不得调用服务器专属动作");
        foreach (var action in new[] { "buildSave", "buildInstall", "install", "restore", "clearBuild", "openArchive", "exec", "eval", "openUrl", "fetch" })
            await Reject(() => Task.FromResult(UiProtocol.Parse(UiProtocol.ServerPage, Message(action))), "服务器页面不得调用本地或任意动作");
        foreach (var origin in new[] { "https://evil.test/server.html", "http://adswork.local/server.html", UiProtocol.ServerPage + "?x=1", UiProtocol.ServerPage + "#x", "https://adswork.local/server.html/", "file:///server.html" })
            await Reject(() => Task.FromResult(UiProtocol.Parse(origin, Message("deploy"))), "来源必须精确匹配服务器页面");
    }

    private static async Task HostKeyChecks()
    {
        var directory = Path.Combine(root, "hostkeys");
        var store = new ServerHostKeyStore(directory);
        var key = new ServerHostKey("jump.example.invalid", 2222, "ssh-ed25519", "SHA256:" + new string('A', 43));
        var calls = 0;
        Task<bool> Accept(ServerHostKey presented, CancellationToken token)
        {
            token.ThrowIfCancellationRequested();
            Check(presented == key, "确认回调得到准确的主机与完整指纹");
            calls++;
            return Task.FromResult(true);
        }
        await Reject(() => store.VerifyAsync(key, (_, _) => Task.FromResult(false), CancellationToken.None), "首次主机指纹拒绝时停止");
        await store.VerifyAsync(key, Accept, CancellationToken.None);
        Check(calls == 1, "拒绝后的再次连接仍需确认");
        await new ServerHostKeyStore(directory).VerifyAsync(key, (_, _) => throw new Exception("已信任指纹不应重复询问"), CancellationToken.None);
        Check(true, "已确认主机指纹可持久化复用");
        var changed = key with { Fingerprint = "SHA256:" + new string('B', 43) };
        await Reject(() => store.VerifyAsync(changed, (_, _) => throw new Exception("变化指纹不得让用户直接覆盖"), CancellationToken.None), "变化的主机指纹强制拒绝");
        await Reject(() => store.VerifyAsync(key with { Algorithm = "ssh-rsa" }, (_, _) => throw new Exception("变化算法不得直接覆盖"), CancellationToken.None), "变化的主机算法强制拒绝");
        await store.VerifyAsync(key, (_, _) => throw new Exception("原信任记录应保持不变"), CancellationToken.None);
        Check(true, "拒绝变化后未覆盖原主机信任");
        var alternatePort = key with { Port = 2223 };
        var separatePrompt = false;
        await store.VerifyAsync(alternatePort, (_, _) => { separatePrompt = true; return Task.FromResult(true); }, CancellationToken.None);
        Check(separatePrompt, "不同端口独立确认主机指纹");
        using var cancellation = new CancellationTokenSource(); cancellation.Cancel();
        await Reject(() => store.VerifyAsync(key, (_, _) => Task.FromResult(true), cancellation.Token), "取消的主机验证停止");
        var files = Directory.GetFiles(directory, "*.json", SearchOption.AllDirectories);
        Check(files.Length == 1, "主机信任仅保存一个本地索引");
        await File.WriteAllTextAsync(files[0], "broken known hosts");
        await Reject(() => new ServerHostKeyStore(directory).VerifyAsync(key, (_, _) => Task.FromResult(true), CancellationToken.None), "损坏主机指纹记录不得降级为首次信任");
        Check(await File.ReadAllTextAsync(files[0]) == "broken known hosts", "损坏主机信任文件保留待核查");
    }

    private static async Task WorkflowChecks()
    {
        foreach (var action in new[] { "test", "branches", "syncBranches", "deploy" })
        {
            using var terminal = new FakeTerminal("normal");
            var progress = new CaptureProgress();
            var result = await Workflow(terminal).RunAsync(Settings(), action, progress, CancellationToken.None);
            Check(progress.Values.Count > 0 && progress.Values[0].Stage == "connect", "所有操作从连接阶段开始");
            Check(!progress.Values.Any(value => value.Message.Contains("private-user") || value.Message.Contains("private-host") || value.Message.Contains("dummy-private-key-material")), "横幅与提示符不进入日志");
            Check(terminal.Commands[0].TrimEnd('\r', '\n') == "1" && terminal.Commands[1].TrimEnd('\r', '\n') == "2", "按两级菜单顺序发送选择");
            if (action == "test")
                Check(!terminal.Commands.Any(command => command.Contains("git ") || command.Contains("cd --")), "检查连接不执行项目或 Git 命令");
            if (action is "branches" or "syncBranches")
            {
                Check(result.Branches is not null && result.Branches.SequenceEqual(new[] { "feature/login", "main", "origin/nested" }), "分支完整去重排序，排除 HEAD 与其他远端");
                Check(!terminal.Commands.Any(command => command.Contains("git checkout") || command.Contains("git pull")), "读取和同步均不切换工作区");
                Check(terminal.Commands.Any(command => command.Contains("git fetch")) == (action == "syncBranches"), "快速刷新跳过 fetch，同步执行 fetch");
            }
            if (action == "deploy")
            {
                Check(result.Commit == "a1b2c3d", "部署结果返回实际解析的提交号");
                var commands = terminal.Commands;
                int Index(string value) => commands.FindIndex(command => command.Contains(value));
                Check(Index("git fetch") < Index("git status") && Index("git status") < Index("git checkout") && Index("git checkout") < Index("git pull --ff-only") && Index("git pull --ff-only") < Index("rev-parse"), "部署严格按同步、检查、切换、拉取、提交号执行");
                Check(!commands.Any(command => command.Contains("reset --hard") || command.Contains("git clean") || command.Contains("git stash")), "不删除、强制重置或自动暂存已有修改");
            }
        }
        foreach (var (action, scenario, forbidden) in new[]
        {
            ("branches", "read-fail", "git checkout"),
            ("syncBranches", "fetch-fail", "for-each-ref"),
            ("deploy", "fetch-fail", "git status"),
            ("deploy", "dirty", "git checkout"),
            ("deploy", "status-fail", "git checkout"),
            ("deploy", "checkout-fail", "git pull"),
            ("deploy", "pull-fail", "rev-parse"),
            ("deploy", "commit-fail", "__never__"),
            ("deploy", "invalid-commit", "__never__")
        })
        {
            using var terminal = new FakeTerminal(scenario);
            var progress = new CaptureProgress();
            var error = await Reject(() => Workflow(terminal).RunAsync(Settings(), action, progress, CancellationToken.None), "失败阶段停止 " + scenario);
            Check(!terminal.Commands.Any(command => command.Contains(forbidden)), "失败后不执行后续命令 " + scenario);
            Check(!error.Message.Contains("private-user") && !error.Message.Contains("private-host") && !error.Message.Contains("dummy-private-key-material"), "原始命令错误不泄露内部内容 " + scenario);
        }
        using (var terminal = new FakeTerminal("empty"))
        {
            var result = await Workflow(terminal).RunAsync(Settings(), "branches", new CaptureProgress(), CancellationToken.None);
            Check(result.Branches is { Length: 0 }, "空分支列表仍是正常结果");
        }
        using (var terminal = new FakeTerminal("normal") { Fragmented = true, EchoCommands = true })
        {
            var result = await Workflow(terminal).RunAsync(Settings(), "branches", new CaptureProgress(), CancellationToken.None);
            Check(result.Branches?.Length == 3, "命令回显和碎片化输出不会伪造成功标记");
        }
        using (var terminal = new FakeTerminal("hang"))
        {
            await Reject(() => Workflow(terminal).RunAsync(Settings(), "branches", new CaptureProgress(), CancellationToken.None), "等待命令超时可退出");
            Check(!terminal.Commands.Any(command => command.Contains("git checkout")), "超时不执行部署");
        }
        using (var terminal = new FakeTerminal("disconnect"))
            await Reject(() => Workflow(terminal).RunAsync(Settings(), "branches", new CaptureProgress(), CancellationToken.None), "连接关闭不能报告成功");
        foreach (var scenario in new[] { "auth-fail", "password" })
        {
            using var terminal = new FakeTerminal(scenario);
            await Reject(() => Workflow(terminal).RunAsync(Settings(), "test", new CaptureProgress(), CancellationToken.None), "认证或交互密码不能继续菜单流程 " + scenario);
            Check(terminal.Commands.Count == 0, "认证失败后不发送菜单或命令 " + scenario);
        }
        using (var terminal = new FakeTerminal("stale-only"))
            await Reject(() => Workflow(terminal).RunAsync(Settings(), "branches", new CaptureProgress(), CancellationToken.None), "其他运行的成功标记不能冒充当前结果");
        using (var terminal = new FakeTerminal("overflow"))
            await Reject(() => Workflow(terminal).RunAsync(Settings(), "branches", new CaptureProgress(), CancellationToken.None), "输出超过安全上限时中止");
        using (var terminal = new FakeTerminal("hang"))
        using (var cancellation = new CancellationTokenSource())
        {
            var operation = Workflow(terminal).RunAsync(Settings(), "branches", new CaptureProgress(), cancellation.Token);
            cancellation.CancelAfter(40);
            var error = await Reject(() => operation, "取消中止等待");
            Check(error is OperationCanceledException, "取消保留取消状态，非笼统失败");
        }
    }

    private static ServerWorkflow Workflow(FakeTerminal terminal) => new(terminal, new ServerWorkflowOptions
    {
        MenuTimeout = TimeSpan.FromSeconds(2), CommandTimeout = terminal.Fragmented ? TimeSpan.FromSeconds(4) : TimeSpan.FromMilliseconds(400),
        PollInterval = TimeSpan.FromMilliseconds(1), MenuSettleTime = TimeSpan.FromMilliseconds(1)
    });

    private sealed class CaptureProgress : IProgress<ServerEvent>
    {
        internal readonly List<ServerEvent> Values = [];
        public void Report(ServerEvent value) => Values.Add(value);
    }

    private sealed class FakeTerminal(string scenario) : IServerTerminal
    {
        private readonly Queue<string> pending = new([scenario switch
        {
            "auth-fail" => "Permission denied (publickey).\r\n",
            "password" => "Password: ",
            _ => "Welcome " + PrivateBody + "\r\n请选择第一级菜单\r\nOpt> "
        }]);
        private int choices;
        public bool IsConnected { get; private set; } = true;
        internal bool Fragmented { get; init; }
        internal bool EchoCommands { get; init; }
        internal List<string> Commands { get; } = [];

        public string ReadAvailable() => pending.Count > 0 ? pending.Dequeue() : "";

        public void Write(string text)
        {
            Commands.Add(text);
            if (choices < 2)
            {
                choices++;
                Queue(choices == 1 ? "请选择第二级菜单\r\nOpt> " : "private-user@private-host:~$ ");
                return;
            }
            if (text.Trim() == "exit") { IsConnected = false; return; }
            if (EchoCommands) Queue(text.TrimEnd('\r', '\n') + "\r\n");
            var ready = Regex.Match(text, @"__MWD_[a-f0-9]+_READY__");
            if (ready.Success) { Queue("\r\n" + ready.Value + "\r\n"); return; }
            var begin = Regex.Match(text, @"__MWD_([a-f0-9]+)_BEGIN__");
            if (!begin.Success)
            {
                if (text.Contains("stty -echo")) { Queue("private-user@private-host:~$ "); return; }
                throw new Exception("模拟终端无法识别生产命令");
            }
            if (scenario == "hang") return;
            if (scenario == "disconnect") { IsConnected = false; return; }
            if (scenario == "stale-only")
            {
                Queue("\r\n__MWD_00000000000000000000000000000000_BEGIN__\r\n\r\n__MWD_00000000000000000000000000000000_END__:0\r\n");
                return;
            }
            if (scenario == "overflow") { Queue(new string('x', 1048577)); return; }
            var code = 0;
            var body = "";
            if (text.Contains("git fetch"))
                code = scenario == "fetch-fail" ? 128 : 0;
            else if (text.Contains("for-each-ref"))
            {
                Check(!text.Contains("refname:"), "真实生产命令不依赖新版 refname 格式修饰符");
                code = scenario == "read-fail" ? 128 : 0;
                body = scenario == "empty" ? "" : "refs/remotes/origin/HEAD\nrefs/remotes/origin/main\nrefs/remotes/origin/feature/login\nrefs/remotes/origin/origin/nested\nrefs/remotes/origin/main\nrefs/remotes/upstream/ignore";
            }
            else if (text.Contains("git status"))
            {
                code = scenario == "status-fail" ? 128 : 0;
                body = scenario == "dirty" ? " M main.js" : "";
            }
            else if (text.Contains("git checkout"))
                code = scenario == "checkout-fail" ? 128 : 0;
            else if (text.Contains("git pull"))
                code = scenario == "pull-fail" ? 128 : 0;
            else if (text.Contains("rev-parse"))
            {
                code = scenario == "commit-fail" ? 128 : 0;
                body = scenario == "invalid-commit" ? "not-a-commit" : "a1b2c3d";
            }
            if (code != 0) body = "fatal: " + PrivateBody;
            var nonce = begin.Groups[1].Value;
            Queue($"\r\n__MWD_{nonce}_BEGIN__\r\n{body}\r\n__MWD_{nonce}_END__:{code}\r\nprivate-user@private-host:~$ ");
        }

        private void Queue(string text)
        {
            if (Fragmented) foreach (var character in text) pending.Enqueue(character.ToString());
            else pending.Enqueue(text);
        }

        public void Dispose() { IsConnected = false; pending.Clear(); }
    }
}
