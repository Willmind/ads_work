using System.Globalization;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace AdsWorkJs.Core;

/// <summary>Per-user server configuration. Only the private key path is persisted.</summary>
public sealed class ServerSettings
{
    public string Host { get; set; } = "";
    public string Port { get; set; } = "22";
    public string Username { get; set; } = "";
    public string PrivateKeyPath { get; set; } = "";
    public string ProjectPath { get; set; } = "";
    public string FirstMenuChoice { get; set; } = "1";
    public string SecondMenuChoice { get; set; } = "1";
    public string Branch { get; set; } = "";

    public ServerSettings Copy() => (ServerSettings)MemberwiseClone();

    public bool HasSameConnection(ServerSettings other) => Host == other.Host && Port == other.Port &&
        Username == other.Username && PrivateKeyPath == other.PrivateKeyPath && ProjectPath == other.ProjectPath &&
        FirstMenuChoice == other.FirstMenuChoice && SecondMenuChoice == other.SecondMenuChoice;

    public void Validate(string action, bool checkPrivateKey = true)
    {
        if (action is not ("test" or "branches" or "syncBranches" or "deploy"))
            throw new UserVisibleException("不支持的服务器操作。");
        if (!Matches(Host, @"^[A-Za-z0-9][A-Za-z0-9.-]*$", 253))
            throw new UserVisibleException("SSH 主机格式不正确，请填写主机名或 IPv4 地址，不包含协议和端口。");
        if (!Matches(Port, @"^[0-9]+$", 5) || !int.TryParse(Port, NumberStyles.None, CultureInfo.InvariantCulture, out var port) || port is < 1 or > 65535)
            throw new UserVisibleException("SSH 端口必须为 1 到 65535 的数字。");
        if (!Matches(Username, @"^[A-Za-z0-9._@+-]+$", 255))
            throw new UserVisibleException("SSH 用户名包含不支持的字符。");
        if (string.IsNullOrWhiteSpace(PrivateKeyPath) || PrivateKeyPath.Length > 4096 || PrivateKeyPath.Any(char.IsControl))
            throw new UserVisibleException("请选择自己的 PEM 私钥文件。");
        if (checkPrivateKey)
        {
            try
            {
                if (!Path.IsPathFullyQualified(PrivateKeyPath) || !File.Exists(PrivateKeyPath))
                    throw new UserVisibleException("找不到 PEM 私钥文件，请重新选择当前电脑上的私钥。");
                var info = new FileInfo(PrivateKeyPath);
                if (info.Length is <= 0 or > 1048576)
                    throw new UserVisibleException("PEM 私钥文件为空或过大，请选择有效的私钥文件。");
            }
            catch (Exception error) when (error is IOException or UnauthorizedAccessException or ArgumentException)
            {
                throw new UserVisibleException("无法读取 PEM 私钥文件，请检查文件位置和本机访问权限。", error);
            }
        }
        if (!Matches(ProjectPath, @"^/[A-Za-z0-9._/-]+$", 4096) || ProjectPath.Contains("..", StringComparison.Ordinal))
            throw new UserVisibleException("项目目录必须是服务器上的安全绝对路径，不是 Windows 本机路径。");
        if (!Matches(FirstMenuChoice, @"^[A-Za-z0-9._-]+$", 100) || !Matches(SecondMenuChoice, @"^[A-Za-z0-9._-]+$", 100))
            throw new UserVisibleException("Jumpserver 菜单选项只能包含字母、数字、点、下划线或短横线。");
        if (action == "deploy" && !IsValidBranch(Branch))
            throw new UserVisibleException("请输入有效的 Git 分支名。");
    }

    public static bool IsValidBranch(string? value) => Matches(value, @"^[A-Za-z0-9._/-]+$", 255) &&
        value != "HEAD" && !value!.StartsWith('-') && !value.StartsWith('/') && !value.EndsWith('/') &&
        !value.EndsWith('.') && !value.Contains("..", StringComparison.Ordinal) && !value.Contains("//", StringComparison.Ordinal) &&
        value.Split('/').All(part => !part.StartsWith('.') && !part.EndsWith(".lock", StringComparison.Ordinal));

    internal static bool Matches(string? value, string pattern, int max) => !string.IsNullOrEmpty(value) && value.Length <= max && !value.Any(char.IsControl) &&
        Regex.IsMatch(value, pattern, RegexOptions.CultureInvariant, TimeSpan.FromMilliseconds(100));
}

public sealed class ServerSettingsStore(string root)
{
    private readonly string path = Path.Combine(root, "server-settings.json");
    private readonly string branchHistoryPath = Path.Combine(root, "branch-history.json");
    public ServerSettings Load()
    {
        if (!File.Exists(path)) return new();
        try
        {
            if (new FileInfo(path).Length > 65536) throw new JsonException();
            var settings = JsonSerializer.Deserialize<ServerSettings>(File.ReadAllText(path)) ?? throw new JsonException();
            if (new[] { settings.Host, settings.Port, settings.Username, settings.PrivateKeyPath, settings.ProjectPath,
                settings.FirstMenuChoice, settings.SecondMenuChoice, settings.Branch }.Any(value => value is null)) throw new JsonException();
            return settings;
        }
        catch (Exception error) when (error is JsonException or IOException or UnauthorizedAccessException)
        {
            throw new UserVisibleException("服务器配置无法读取，请保留 server-settings.json 并联系维护者核查。", error);
        }
    }

    public void Save(ServerSettings settings)
    {
        // Partial forms are saved too, matching the Mac's automatic-save behavior.
        Directory.CreateDirectory(root);
        AtomicJson.Write(path, settings);
    }

    public Dictionary<string, string[]> LoadBranchHistory()
    {
        if (!File.Exists(branchHistoryPath)) return new();
        try
        {
            return JsonSerializer.Deserialize<Dictionary<string, string[]>>(File.ReadAllText(branchHistoryPath)) ?? new();
        }
        catch (Exception error) when (error is JsonException or IOException or UnauthorizedAccessException)
        {
            return new();
        }
    }

    public void SaveBranchHistory(Dictionary<string, string[]> history)
    {
        Directory.CreateDirectory(root);
        AtomicJson.Write(branchHistoryPath, history);
    }
}

public sealed record ServerEvent(string Stage, string Message);
public sealed record ServerResult(string[]? Branches = null, string? Commit = null);
public sealed record ServerHostKey(string Host, int Port, string Algorithm, string Fingerprint);

public static class ServerRedactor
{
    public static string Redact(string text, ServerSettings settings)
    {
        var fields = new[] { (settings.PrivateKeyPath, "[私钥路径]"), (settings.ProjectPath, "[项目目录]"),
            (settings.Username, "[SSH 用户]"), (settings.Host, "[SSH 主机]") };
        foreach (var (value, replacement) in fields.Where(item => !string.IsNullOrEmpty(item.Item1)).OrderByDescending(item => item.Item1.Length))
            text = text.Replace(value, replacement, StringComparison.OrdinalIgnoreCase);
        text = Regex.Replace(text, @"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+", "[远程用户/地址]", RegexOptions.CultureInvariant);
        text = Regex.Replace(text, @"\b(?:\d{1,3}\.){3}\d{1,3}\b", "[IP 地址]", RegexOptions.CultureInvariant);
        return LogRedactor.Redact(text);
    }
}
