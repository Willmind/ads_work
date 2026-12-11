using System.Net.Sockets;
using System.Security.Cryptography;
using System.Text;
using Renci.SshNet;
using Renci.SshNet.Common;

namespace AdsWorkJs.Core;

/// <summary>Windows-native SSH implementation. No expect, WSL, external ssh or shell command line is used locally.</summary>
public sealed class ServerService(string root)
{
    public async Task<ServerResult> RunAsync(ServerSettings settings, string action,
        IProgress<ServerEvent> progress, Func<ServerHostKey, CancellationToken, Task<bool>> confirmHostKey,
        CancellationToken token)
    {
        settings = settings.Copy();
        settings.Validate(action);
        token.ThrowIfCancellationRequested();
        progress.Report(new("connect", "正在建立 SSH 连接…"));
        try
        {
            using var terminal = await SshServerTerminal.ConnectAsync(settings, new ServerHostKeyStore(root), confirmHostKey, token).ConfigureAwait(false);
            using var cancellation = token.Register(() => { try { terminal.Dispose(); } catch (Exception) { /* teardown only */ } });
            try
            {
                var result = await new ServerWorkflow(terminal).RunAsync(settings, action, progress, token).ConfigureAwait(false);
                token.ThrowIfCancellationRequested();
                // The result has been verified; a peer closing immediately afterwards must not turn success into failure.
                try { terminal.Write("exit\r"); }
                catch (Exception error) when (error is SshException or IOException or UserVisibleException or ObjectDisposedException) { }
                return result;
            }
            catch (Exception) when (token.IsCancellationRequested) { throw new OperationCanceledException(token); }
        }
        catch (OperationCanceledException) { throw; }
        catch (UserVisibleException) { throw; }
        catch (SshAuthenticationException error)
        {
            throw new UserVisibleException("SSH 私钥认证失败，请检查个人账号、私钥和服务器授权；工具不提供密码或验证码输入。", error);
        }
        catch (SshOperationTimeoutException error)
        {
            throw new UserVisibleException("SSH 连接或通信超时，请检查网络、VPN 和服务器状态。", error);
        }
        catch (SocketException error)
        {
            throw new UserVisibleException("无法连接 SSH 服务，请检查主机、端口、网络或 VPN。", error);
        }
        catch (Exception error) when (error is SshException or IOException or ObjectDisposedException or InvalidOperationException)
        {
            if (token.IsCancellationRequested) throw new OperationCanceledException(token);
            throw new UserVisibleException("SSH 连接异常关闭，请核对连接配置和服务器状态。已执行的远程步骤不会自动撤销。", error);
        }
    }
}

internal sealed class SshServerTerminal : IServerTerminal
{
    private readonly SshClient client;
    private readonly ShellStream shell;
    private readonly PrivateKeyFile key;
    private readonly Decoder decoder = Encoding.UTF8.GetDecoder();
    private readonly byte[] bytes = new byte[16384];
    private readonly char[] chars = new char[Encoding.UTF8.GetMaxCharCount(16384)];
    private int disposed;
    public bool IsConnected => Volatile.Read(ref disposed) == 0 && client.IsConnected && shell.CanWrite;

    private SshServerTerminal(SshClient client, ShellStream shell, PrivateKeyFile key)
    { this.client = client; this.shell = shell; this.key = key; }

    internal static async Task<SshServerTerminal> ConnectAsync(ServerSettings settings, ServerHostKeyStore pins,
        Func<ServerHostKey, CancellationToken, Task<bool>> confirm, CancellationToken token)
    {
        PrivateKeyFile key;
        try { key = new PrivateKeyFile(settings.PrivateKeyPath); }
        catch (Exception error) when (error is SshException or IOException or UnauthorizedAccessException or ArgumentException or InvalidOperationException or CryptographicException or FormatException)
        {
            throw new UserVisibleException("无法加载私钥：请检查文件权限、私钥格式，或确认私钥是否需要口令。当前工具不保存或输入私钥口令。", error);
        }
        var authentication = new PrivateKeyAuthenticationMethod(settings.Username, key);
        var connection = new ConnectionInfo(settings.Host, int.Parse(settings.Port, System.Globalization.CultureInfo.InvariantCulture), settings.Username, authentication)
        {
            Timeout = TimeSpan.FromSeconds(60), Encoding = Encoding.UTF8
        };
        var client = new SshClient(connection) { KeepAliveInterval = TimeSpan.FromSeconds(10) };
        Exception? trustFailure = null;
        client.HostKeyReceived += (_, args) =>
        {
            args.CanTrust = false;
            try
            {
                // The synchronous SSH event runs off the UI thread. The callback must marshal its native confirmation dialog.
                using var verification = CancellationTokenSource.CreateLinkedTokenSource(token);
                verification.CancelAfter(TimeSpan.FromSeconds(45));
                var fingerprint = new ServerHostKey(settings.Host, connection.Port, args.HostKeyName, "SHA256:" + args.FingerPrintSHA256);
                pins.VerifyAsync(fingerprint, confirm, verification.Token).GetAwaiter().GetResult();
                token.ThrowIfCancellationRequested();
                args.CanTrust = true;
            }
            catch (Exception error)
            {
                trustFailure = error is OperationCanceledException && !token.IsCancellationRequested
                    ? new UserVisibleException("等待 SSH 主机指纹确认超时，未建立连接。请重试并核对指纹。") : error;
            }
        };
        try
        {
            using var cancellation = token.Register(() => { try { client.Dispose(); } catch (Exception) { /* teardown only */ } });
            await client.ConnectAsync(token).ConfigureAwait(false);
            if (trustFailure is not null) throw trustFailure;
            token.ThrowIfCancellationRequested();
            // A PTY is essential: Jumpserver's menu and sudo policies may require an interactive terminal.
            var shell = client.CreateShellStream("xterm", 160, 48, 1280, 800, 32768);
            return new(client, shell, key);
        }
        catch (Exception)
        {
            client.Dispose(); key.Dispose();
            if (token.IsCancellationRequested) throw new OperationCanceledException(token);
            if (trustFailure is not null) throw trustFailure;
            throw;
        }
    }

    public string ReadAvailable()
    {
        if (Volatile.Read(ref disposed) != 0) return "";
        var builder = new StringBuilder();
        while (shell.DataAvailable)
        {
            var count = shell.Read(bytes, 0, (int)Math.Min(bytes.Length, shell.Length));
            if (count == 0) break;
            var decoded = decoder.GetChars(bytes, 0, count, chars, 0, flush: false);
            builder.Append(chars, 0, decoded);
            if (builder.Length > 1048576) throw new UserVisibleException("服务器输出过大，已停止操作。");
        }
        return builder.ToString();
    }

    public void Write(string text)
    {
        if (!IsConnected) throw new UserVisibleException("SSH 连接已关闭，请核对服务器实际状态后重试。");
        shell.Write(text);
        shell.Flush();
    }

    public void Dispose()
    {
        if (Interlocked.Exchange(ref disposed, 1) != 0) return;
        try { shell.Dispose(); }
        finally
        {
            try { client.Dispose(); }
            finally { key.Dispose(); }
        }
    }
}
