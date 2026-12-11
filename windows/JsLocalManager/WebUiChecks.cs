using AdsWorkJs.Core;
using Microsoft.Web.WebView2.Core;
using System.Text.Json;

namespace AdsWorkJs;
internal static class WebUiChecks
{
    internal static int Run(string? reportPath)
    {
        var report = reportPath ?? Path.Combine(Path.GetTempPath(), "AdsWork-WebUI-" + Guid.NewGuid().ToString("N"));
        var data = Path.Combine(Path.GetTempPath(), "AdsWork-WebUI-data-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(report); Directory.CreateDirectory(data);
        var errors = new List<string>();
        var source = Path.Combine(data, "v2.8.9.4_main.min.js");
        File.WriteAllText(source, "module.exports='web ui check';");
        new ArchiveStore(data).ArchiveAsync(source, ArtifactSource.Build, "界面验证备注", "test/layout").GetAwaiter().GetResult();
        var privateKey = Path.Combine(data, "fake-test-key.pem");
        File.WriteAllText(privateKey, "offline UI fixture, not a private key");
        new ServerSettingsStore(data).Save(new ServerSettings
        {
            Host = "jump.example.invalid", Username = "test-user", PrivateKeyPath = privateKey,
            ProjectPath = "/path/to/project", Branch = "main"
        });
        using var form = new WebWindow(data, async (_, action, progress, _, token) =>
        {
            // Exercise the actual native page/controller boundary without opening a network connection.
            progress.Report(new ServerEvent("connect", "离线模拟：连接服务器"));
            await Task.Delay(action == "syncBranches" ? 5000 : 350, token);
            if (action == "branches")
            {
                progress.Report(new ServerEvent("branches", "离线模拟：读取分支"));
                return new ServerResult(["feature/login", "main", "origin/nested"]);
            }
            return new ServerResult();
        });
        form.Shown += async (_, _) =>
        {
            try
            {
                var loaded = false;
                for (var i = 0; i < 150; i++)
                {
                    await Task.Delay(200);
                    if (form.Browser.CoreWebView2 is null) continue;
                    if (await form.Browser.ExecuteScriptAsync("document.documentElement.dataset.ready === 'true'") == "true") { loaded = true; break; }
                }
                if (!loaded) throw new IOException("页面或 WebView2 未在 30 秒内就绪，请检查 WebView2 运行环境。");
                foreach (var width in new[] { 1100, 760 })
                foreach (var zoom in new[] { 1.0, 1.25, 1.5 })
                {
                    form.ClientSize = new Size(width, 880);
                    form.Browser.ZoomFactor = zoom;
                    foreach (var mode in new[] { "build", "download", "file" })
                    {
                        await form.Browser.ExecuteScriptAsync($"document.querySelector('#tab-{mode}').click()");
                        await Task.Delay(280);
                        var json = await form.Browser.ExecuteScriptAsync("""
                            JSON.stringify({
                              connected: !!window.chrome?.webview,
                              ready: document.documentElement.dataset.ready,
                              overflow: document.documentElement.scrollWidth > innerWidth + 1,
                              clipped: [...document.querySelectorAll('button')].filter(b=>b.getClientRects().length && (b.scrollWidth>b.clientWidth+2 || b.scrollHeight>b.clientHeight+2)).map(b=>b.textContent),
                              missingIcons: [...document.querySelectorAll('svg.icon')].filter(s=>s.getClientRects().length && (!s.querySelector('use').getBBox().width || !s.querySelector('use').getBBox().height)).map(s=>s.querySelector('use').getAttribute('href')),
                              rows: document.querySelectorAll('#records tr').length
                            })
                            """);
                        using var result = JsonDocument.Parse(JsonSerializer.Deserialize<string>(json)!);
                        var value = result.RootElement;
                        var name = $"width-{width}-zoom-{zoom:0.00}-{mode}";
                        if (!value.GetProperty("connected").GetBoolean() || value.GetProperty("ready").GetString() != "true" ||
                            value.GetProperty("overflow").GetBoolean() || value.GetProperty("clipped").GetArrayLength() != 0 ||
                            value.GetProperty("missingIcons").GetArrayLength() != 0 || value.GetProperty("rows").GetInt32() != 1)
                            errors.Add(name + ": " + value.GetRawText());
                        await using var output = File.Create(Path.Combine(report, name + ".png"));
                        await form.Browser.CoreWebView2!.CapturePreviewAsync(CoreWebView2CapturePreviewImageFormat.Png, output);
                    }
                }
                form.Browser.ZoomFactor = 1;
                form.ClientSize = new Size(1100, 880);
                form.SwitchWorkspace(true);
                await WaitForAsync(form, "location.href.endsWith('/server.html') && document.documentElement.dataset.ready === 'true'", "服务器页面加载");
                await form.Browser.ExecuteScriptAsync("document.querySelector('#connectionDisclosure').open = true; document.querySelector('#host').value = 'changed.example.invalid'; document.querySelector('#host').dispatchEvent(new Event('input', { bubbles: true }))");
                await Task.Delay(400);
                if (new ServerSettingsStore(data).Load().Host != "changed.example.invalid") errors.Add("服务器连接配置未通过原生桥接保存");
                await form.Browser.ExecuteScriptAsync("document.querySelector('[data-action=test]').click()");
                await WaitForAsync(form, "document.querySelector('#operationCard').dataset.state === 'success'", "离线连接检查");
                await form.Browser.ExecuteScriptAsync("document.querySelector('[data-action=branches]').click()");
                await WaitForAsync(form, "document.querySelector('#branchListMessage').textContent.includes('3 个分支')", "离线加载分支");
                await form.Browser.ExecuteScriptAsync("document.querySelector('#openBranches').click(); document.querySelector('#branchSearch').value = 'feature'; document.querySelector('#branchSearch').dispatchEvent(new Event('input'))");
                if (await form.Browser.ExecuteScriptAsync("document.querySelectorAll('#branchResults button').length === 1") != "true") errors.Add("服务器分支搜索结果不正确");
                await form.Browser.ExecuteScriptAsync("document.querySelector('#branchResults button').click()");
                await WaitForAsync(form, "document.querySelector('#branch').value === 'feature/login' && !document.querySelector('#branchDialog').open", "选择分支回填");
                if (new ServerSettingsStore(data).Load().Branch != "feature/login") errors.Add("所选服务器分支未保存");
                foreach (var width in new[] { 1100, 760 })
                foreach (var zoom in new[] { 1.0, 1.25, 1.5 })
                {
                    form.ClientSize = new Size(width, 880); form.Browser.ZoomFactor = zoom;
                    await Task.Delay(250);
                    if (await form.Browser.ExecuteScriptAsync("document.documentElement.scrollWidth <= innerWidth + 1") != "true") errors.Add($"服务器页面宽度溢出：{width}/{zoom}");
                    await using var output = File.Create(Path.Combine(report, $"server-width-{width}-zoom-{zoom:0.00}.png"));
                    await form.Browser.CoreWebView2!.CapturePreviewAsync(CoreWebView2CapturePreviewImageFormat.Png, output);
                }
                form.Browser.ZoomFactor = 1;
                await form.Browser.ExecuteScriptAsync("document.querySelector('[data-action=syncBranches]').click()");
                await WaitForAsync(form, "!document.querySelector('#cancel').hidden", "显示停止按钮");
                form.SwitchWorkspace(false);
                if (form.Browser.CoreWebView2!.Source != UiProtocol.ServerPage) errors.Add("运行中不应切换到本地工作区");
                await form.Browser.ExecuteScriptAsync("document.querySelector('#cancel').click()");
                await WaitForAsync(form, "document.querySelector('#operationCard').dataset.state === 'cancelled'", "停止离线服务器操作");
                form.SwitchWorkspace(false);
                await WaitForAsync(form, "location.href.endsWith('/index.html') && document.documentElement.dataset.ready === 'true'", "返回本地工作区");
                if (await form.Browser.ExecuteScriptAsync("document.querySelectorAll('#records tr').length === 1") != "true") errors.Add("切换工作区后本地 JS 记录未保留");
                form.SwitchWorkspace(true);
                await WaitForAsync(form, "location.href.endsWith('/server.html') && document.documentElement.dataset.ready === 'true'", "重新打开服务器工作区");
                if (await form.Browser.ExecuteScriptAsync("document.querySelector('#host').value === 'changed.example.invalid' && document.querySelector('#branch').value === 'feature/login'") != "true") errors.Add("服务器工作区切换后配置未保留");
            }
            catch (Exception error) { errors.Add(error.ToString()); }
            finally
            {
                File.WriteAllText(Path.Combine(report, "report.json"), JsonSerializer.Serialize(new { passed = errors.Count == 0, errors, scope = "Windows WebView2 双工作区实际加载、本地桥接、服务器配置保存、离线分支搜索回填、停止与忙碌互斥、宽窄窗口及 100%/125%/150% 浏览器缩放。服务器使用离线模拟，无 SSH 连接；主机指纹和部署原生确认需人工验证。不同系统 DPI 需另行实测。" }, new JsonSerializerOptions { WriteIndented = true }));
                form.Close();
            }
        };
        Application.Run(form);
        // WebView2 may keep its test profile briefly; only remove fixture files, never user data.
        try { File.Delete(source); File.Delete(privateKey); }
        catch (IOException error) { File.AppendAllText(Path.Combine(report, "cleanup.txt"), error.Message); }
        return errors.Count == 0 ? 0 : 1;
    }

    private static async Task WaitForAsync(WebWindow form, string condition, string step)
    {
        for (var index = 0; index < 100; index++)
        {
            await Task.Delay(100);
            if (await form.Browser.ExecuteScriptAsync(condition) == "true") return;
        }
        throw new IOException("Windows 原生界面检查超时：" + step);
    }
}
