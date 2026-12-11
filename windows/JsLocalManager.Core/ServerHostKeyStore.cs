using System.Text.Json;

namespace AdsWorkJs.Core;

/// <summary>TOFU with explicit consent. Changed keys and corrupt pins fail closed.</summary>
public sealed class ServerHostKeyStore(string root)
{
    private readonly string path = Path.Combine(root, "server-known-hosts.json");

    public async Task VerifyAsync(ServerHostKey key,
        Func<ServerHostKey, CancellationToken, Task<bool>> confirm, CancellationToken token)
    {
        ValidateKey(key);
        token.ThrowIfCancellationRequested();
        var id = key.Host.ToLowerInvariant() + ":" + key.Port;
        using (await LockAsync(token).ConfigureAwait(false))
        {
            var pins = Read();
            if (pins.TryGetValue(id, out var previous)) { Match(previous, key); return; }
        }
        if (!await confirm(key, token).WaitAsync(token).ConfigureAwait(false))
            throw new UserVisibleException("未确认 SSH 主机指纹，连接已取消。");
        token.ThrowIfCancellationRequested();
        using (await LockAsync(token).ConfigureAwait(false))
        {
            var pins = Read();
            if (pins.TryGetValue(id, out var previous)) { Match(previous, key); return; }
            if (pins.Count >= 1024) throw new UserVisibleException("已保存的主机数量超过限制，请联系维护者检查。");
            pins[id] = key;
            AtomicJson.Write(path, pins);
        }
    }

    private static void ValidateKey(ServerHostKey key)
    {
        if (!ServerSettings.Matches(key.Host, @"^[A-Za-z0-9][A-Za-z0-9.-]*$", 253) || key.Port is < 1 or > 65535 ||
            !ServerSettings.Matches(key.Algorithm, @"^[A-Za-z0-9@._+-]+$", 100) ||
            !ServerSettings.Matches(key.Fingerprint, @"^SHA256:[A-Za-z0-9+/]{43}$", 50))
            throw new UserVisibleException("SSH 主机指纹格式无效，已拒绝连接。");
    }

    private Dictionary<string, ServerHostKey> Read()
    {
        if (!File.Exists(path)) return new(StringComparer.OrdinalIgnoreCase);
        try
        {
            if (new FileInfo(path).Length > 1048576) throw new JsonException();
            var pins = JsonSerializer.Deserialize<Dictionary<string, ServerHostKey>>(File.ReadAllText(path)) ?? throw new JsonException();
            foreach (var (id, pin) in pins)
            {
                if (pin is null) throw new JsonException();
                ValidateKey(pin);
                if (id != pin.Host.ToLowerInvariant() + ":" + pin.Port) throw new JsonException();
            }
            return new(pins, StringComparer.OrdinalIgnoreCase);
        }
        catch (Exception error) when (error is JsonException or IOException or UnauthorizedAccessException or UserVisibleException)
        {
            throw new UserVisibleException("本机 SSH 主机指纹记录无法读取，已拒绝连接；请保留记录并联系管理员核查。", error);
        }
    }

    private static void Match(ServerHostKey previous, ServerHostKey current)
    {
        if (previous.Algorithm != current.Algorithm || previous.Fingerprint != current.Fingerprint)
            throw new UserVisibleException("SSH 主机指纹与此前保存的记录不一致，已拒绝连接。请通过独立可信渠道联系管理员核实，不要直接忽略或删除记录。");
    }

    private async Task<FileStream> LockAsync(CancellationToken token)
    {
        Directory.CreateDirectory(root);
        for (var attempt = 0; ; attempt++)
        {
            token.ThrowIfCancellationRequested();
            try { return new FileStream(path + ".lock", FileMode.OpenOrCreate, FileAccess.ReadWrite, FileShare.None); }
            catch (IOException) when (attempt < 50) { await Task.Delay(50, token).ConfigureAwait(false); }
        }
    }
}
