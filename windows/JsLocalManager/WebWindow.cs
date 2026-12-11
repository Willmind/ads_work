using AdsWorkJs.Core;
using Microsoft.Web.WebView2.Core;
using Microsoft.Web.WebView2.WinForms;
using System.Reflection;
using System.Text;
using System.Text.Json;

namespace AdsWorkJs;

internal sealed class WebWindow : Form
{
    private readonly WebView2 browser = new() { Dock = DockStyle.Fill, DefaultBackgroundColor = Color.FromArgb(247, 248, 250) };
    private readonly DesktopController controller;
    private readonly ServerController server;
    private readonly ToolStrip workspaces = new() { Dock = DockStyle.Top, GripStyle = ToolStripGripStyle.Hidden, AutoSize = false, Height = 44, Padding = new Padding(10, 6, 10, 6) };
    private readonly ToolStripButton localTab = new("JS 本地管理") { AutoSize = false, Width = 145, CheckOnClick = false };
    private readonly ToolStripButton serverTab = new("服务器分支管理") { AutoSize = false, Width = 165, CheckOnClick = false };
    private readonly System.Windows.Forms.Timer closingTimer = new() { Interval = 100 };
    private bool closeWhenIdle;
    private bool ready;
    private string activePage = UiProtocol.Page;
    private long workspaceGeneration;
    private bool Busy => controller.Busy || server.Busy;
    internal WebView2 Browser => browser;

    internal WebWindow(string? dataRoot = null, ServerRun? serverRun = null)
    {
        Text = "AdsWork 本地与服务器管理 · 0.9.0";
        AutoScaleDimensions = new SizeF(96, 96); AutoScaleMode = AutoScaleMode.Dpi;
        ClientSize = new Size(1100, 880); MinimumSize = new Size(600, 480);
        StartPosition = FormStartPosition.CenterScreen;
        Icon = Icon.ExtractAssociatedIcon(Application.ExecutablePath);
        var root = dataRoot ?? DataLocation.DefaultRoot;
        controller = new DesktopController(this, root, (name, value) => Publish(UiProtocol.Page, name, value), () => server?.Busy ?? false);
        server = new ServerController(this, root, (name, value) => Publish(UiProtocol.ServerPage, name, value), () => controller.Busy, serverRun);
        workspaces.Items.AddRange([localTab, serverTab]);
        localTab.Click += (_, _) => SwitchWorkspace(false);
        serverTab.Click += (_, _) => SwitchWorkspace(true);
        RefreshWorkspaceTabs();
        Controls.Add(browser);
        Controls.Add(workspaces);
        Shown += async (_, _) =>
        {
            var area = Screen.FromControl(this).WorkingArea;
            MinimumSize = new Size(Math.Min(MinimumSize.Width, area.Width - 32), Math.Min(MinimumSize.Height, area.Height - 32));
            Size = new Size(Math.Min(Width, area.Width - 32), Math.Min(Height, area.Height - 32));
            await InitializeAsync(dataRoot ?? DataLocation.DefaultRoot);
        };
        FormClosing += (_, args) =>
        {
            if (!Busy) return;
            args.Cancel = true; closeWhenIdle = true; controller.Cancel(); server.Cancel(); closingTimer.Start();
        };
        closingTimer.Tick += (_, _) => { if (closeWhenIdle && !Busy) { closingTimer.Stop(); Close(); } };
        FormClosed += (_, _) => { closingTimer.Dispose(); controller.Dispose(); workspaces.Dispose(); browser.Dispose(); };
    }

    private async Task InitializeAsync(string root)
    {
        try
        {
            var environment = await CoreWebView2Environment.CreateAsync(null, Path.Combine(root, "WebView2"));
            await browser.EnsureCoreWebView2Async(environment);
            if (IsDisposed || browser.IsDisposed) return;
            var core = browser.CoreWebView2;
            core.Settings.AreHostObjectsAllowed = false;
            core.Settings.AreDevToolsEnabled = false;
            core.Settings.AreDefaultContextMenusEnabled = false;
            core.Settings.IsStatusBarEnabled = false;
            core.Settings.IsWebMessageEnabled = true;
            core.Settings.IsBuiltInErrorPageEnabled = false;
            core.NavigationStarting += (_, args) => { if (args.Uri != activePage) args.Cancel = true; };
            core.FrameNavigationStarting += (_, args) => args.Cancel = true;
            core.NewWindowRequested += (_, args) => args.Handled = true;
            core.DownloadStarting += (_, args) => args.Cancel = true;
            core.PermissionRequested += (_, args) => args.State = CoreWebView2PermissionState.Deny;
            core.AddWebResourceRequestedFilter("*", CoreWebView2WebResourceContext.All, CoreWebView2WebResourceRequestSourceKinds.All);
            core.WebResourceRequested += ServeAsset;
            core.WebMessageReceived += ReceiveMessage;
            core.ProcessFailed += (_, _) =>
            {
                ready = false;
                controller.Cancel();
                server.Cancel();
                ShowFallback(new UserVisibleException("网页组件异常退出，请重新打开工具。已保存的 JS 和备份会保留。"));
            };
            ready = true;
            core.Navigate(activePage);
            RefreshWorkspaceTabs();
        }
        catch (Exception error) { ShowFallback(error); }
    }

    private void ServeAsset(object? sender, CoreWebView2WebResourceRequestedEventArgs args)
    {
        var uri = new Uri(args.Request.Uri);
        var name = uri.AbsolutePath.TrimStart('/');
        var assets = new Dictionary<string, string>
        {
            ["index.html"] = "text/html", ["styles.css"] = "text/css", ["app.js"] = "text/javascript", ["build-directory.js"] = "text/javascript",
            ["bridge.js"] = "text/javascript", ["preview.js"] = "text/javascript", ["motion.js"] = "text/javascript", ["logo.svg"] = "image/svg+xml", ["icons.svg"] = "image/svg+xml",
            ["server.html"] = "text/html", ["server.js"] = "text/javascript", ["server.css"] = "text/css"
        };
        if (args.Request.Method != "GET" || uri.Scheme != "https" || uri.Host != "adswork.local" ||
            uri.Port != 443 || uri.Query.Length != 0 || !assets.TryGetValue(name, out var mime))
        {
            args.Response = browser.CoreWebView2.Environment.CreateWebResourceResponse(null, 403, "Forbidden", "");
            return;
        }
        Stream? stream = Assembly.GetExecutingAssembly().GetManifestResourceStream("WebUI." + name);
        if (stream is not null && name.EndsWith(".html", StringComparison.Ordinal))
        {
            // Keep shared/Mac assets unchanged while identifying this Windows release accurately.
            using var reader = new StreamReader(stream, Encoding.UTF8);
            var html = reader.ReadToEnd().Replace("<span class=\"version\">0.8.0</span>", "<span class=\"version\">0.9.0</span>", StringComparison.Ordinal);
            stream = new MemoryStream(Encoding.UTF8.GetBytes(html));
        }
        args.Response = browser.CoreWebView2.Environment.CreateWebResourceResponse(stream, stream is null ? 404 : 200,
            stream is null ? "Not Found" : "OK", $"Content-Type: {mime}; charset=utf-8\r\nCache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\nContent-Security-Policy: default-src 'none'; script-src 'self'; style-src 'self'; img-src 'self' data:; connect-src 'none'; object-src 'none'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'\r\n");
    }

    private async void ReceiveMessage(object? sender, CoreWebView2WebMessageReceivedEventArgs args)
    {
        var page = args.Source;
        var generation = workspaceGeneration;
        if (page != activePage || browser.CoreWebView2.Source != activePage) return;
        UiRequest request;
        try { request = UiProtocol.Parse(page, args.WebMessageAsJson); }
        catch (Exception error) when (error is JsonException or UserVisibleException or ArgumentException) { return; }
        // WebView2 forbids synchronous modal UI inside its event callbacks. Unwind the
        // native callback before a controller opens a file picker or confirmation dialog.
        // Task.Yield posts back to the WinForms UI context; do not use ConfigureAwait(false).
        await Task.Yield();
        if (!ready || IsDisposed || browser.IsDisposed || generation != workspaceGeneration || page != activePage || browser.CoreWebView2.Source != page) return;
        try
        {
            var result = page == UiProtocol.ServerPage ? await server.HandleAsync(request) : await controller.HandleAsync(request);
            Send(page, new { id = request.Id, ok = true, data = result }, generation);
        }
        catch (Exception error) { Send(page, new { id = request.Id, ok = false, error = page == UiProtocol.ServerPage ? server.ErrorMessage(error) : error.Message }, generation); }
        finally { RefreshWorkspaceTabs(); }
    }

    private void Publish(string page, string name, object data)
    {
        RefreshWorkspaceTabs();
        Send(page, new { type = "event", @event = name, data });
    }
    private void Send(string page, object message, long? generation = null)
    {
        if (!ready || IsDisposed || browser.IsDisposed) return;
        try
        {
            if ((!generation.HasValue || generation == workspaceGeneration) && page == activePage && browser.CoreWebView2.Source == page)
                browser.CoreWebView2.PostWebMessageAsJson(JsonSerializer.Serialize(message, UiProtocol.Json));
        }
        catch (Exception error) when (error is System.Runtime.InteropServices.COMException or InvalidOperationException)
        {
            ready = false;
            controller.Cancel();
            server.Cancel();
            ShowFallback(error);
        }
    }

    internal void SwitchWorkspace(bool remote)
    {
        var next = remote ? UiProtocol.ServerPage : UiProtocol.Page;
        if (!ready || Busy || next == activePage) return;
        workspaceGeneration++;
        activePage = next;
        RefreshWorkspaceTabs();
        browser.CoreWebView2.Navigate(activePage);
    }

    private void RefreshWorkspaceTabs()
    {
        localTab.Checked = activePage == UiProtocol.Page;
        serverTab.Checked = activePage == UiProtocol.ServerPage;
        localTab.Enabled = serverTab.Enabled = ready && !Busy;
        localTab.ToolTipText = serverTab.ToolTipText = Busy ? "当前操作结束后可切换工作区" : "切换工作区";
    }

    private void ShowFallback(Exception error)
    {
        if (IsDisposed) return;
        ready = false; browser.Visible = false;
        RefreshWorkspaceTabs();
        var panel = new FlowLayoutPanel { Dock = DockStyle.Fill, FlowDirection = FlowDirection.TopDown, Padding = new Padding(32), WrapContents = false, AutoScroll = true };
        panel.Controls.Add(new Label { Text = "无法启动网页界面", AutoSize = true, Font = new Font("Microsoft YaHei UI", 16, FontStyle.Bold) });
        panel.Controls.Add(new Label { Text = "本地配置和历史记录仍保留。若尚未安装 Microsoft Edge WebView2，请先安装，再重新打开工具。\n\n" + error.Message, AutoSize = true, MaximumSize = new Size(700, 0), Margin = new Padding(0, 20, 0, 20) });
        var install = new Button { Text = "安装 WebView2 运行环境…", AutoSize = true, Padding = new Padding(10) };
        install.Click += (_, _) => RuntimeInstaller.Start(this);
        panel.Controls.Add(install); Controls.Add(panel); panel.BringToFront();
    }
}
