import WebKit

@MainActor
final class AdminNavigation: NSObject, WKNavigationDelegate {
    var failure: AdminAccess?

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) { failure = nil }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        if response.isForMainFrame, let http = response.response as? HTTPURLResponse {
            switch http.statusCode {
            case 401: failure = .login
            case 403: failure = .denied
            case 500...599: failure = .offline
            default: break
            }
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if (error as NSError).code != NSURLErrorCancelled { failure = .offline }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if (error as NSError).code != NSURLErrorCancelled { failure = .offline }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { failure = .offline }

    // Check the rendered sign-in UI. Login fields, storage and session cookies are never read.
    static let pageState = #"""
    (() => {
      const visible = node => node && node.getClientRects().length > 0;
      const message = (document.body?.innerText || '').slice(0, 2000);
      if (/登录已失效|登录已过期|登录超时|请重新登录|会话已过期/.test(message)) return 'expired';
      if (/您没有访问权限|无访问权限|没有权限访问|无权访问|无操作权限|403 Forbidden|权限不足/i.test(message)) return 'denied';
      if (/\b(login|signin|sign-in|sso)\b/i.test(location.pathname + location.hash.split('?')[0]) ||
          [...document.querySelectorAll('input[type=password]')].some(visible) ||
          /扫码登录|请先登录|账号登录|验证码登录|钉钉登录/.test(message)) return 'login';
      return 'page';
    })()
    """#
}

/// One browser per sync. It has no desktop message handler and shares only WebKit's normal login store.
@MainActor
final class AdminSyncSession {
    enum Page: String {
        case js = "#/version/sys-client-version"
        case kernel = "#/sys/kernel-manage"
        var name: String { self == .js ? "JS 版本管理" : "内核管理" }
        var url: URL { URL(string: "https://wwww9.xmp.one/admin/" + rawValue)! }
    }

    let browser: WKWebView
    private let backgroundHost: NSPanel
    private let navigation = AdminNavigation()
    private let scriptURL: URL
    private let readTimeout: Duration
    private let load: @MainActor (WKWebView, URL) -> Void
    private(set) var page: Page?
    private var lastState: AdminAccess?
    private var cancelEvaluation: (() -> Void)?
    private var stopped = false

    init(scriptURL: URL = Bundle.main.resourceURL!.appendingPathComponent("Packaging/admin.js"),
         configuration: WKWebViewConfiguration? = nil,
         readTimeout: Duration = .seconds(30),
         load: @escaping @MainActor (WKWebView, URL) -> Void = { view, url in view.load(URLRequest(url: url)) }) {
        let configuration = configuration ?? WKWebViewConfiguration()
        self.scriptURL = scriptURL
        self.readTimeout = readTimeout
        self.load = load
        if #available(macOS 14.0, *) { configuration.preferences.inactiveSchedulingPolicy = .none }
        // WebKit stops animation-frame callbacks in detached and off-screen views. Keep the
        // admin table in an ordered, transparent window until the user opens the login sheet.
        let bounds = NSRect(origin: NSScreen.main?.visibleFrame.origin ?? .zero, size: NSSize(width: 1180, height: 720))
        backgroundHost = NSPanel(contentRect: bounds, styleMask: [.borderless, .nonactivatingPanel],
                                 backing: .buffered, defer: false)
        backgroundHost.isReleasedWhenClosed = false
        backgroundHost.hidesOnDeactivate = false
        backgroundHost.level = .floating
        backgroundHost.isOpaque = false
        backgroundHost.backgroundColor = .clear
        backgroundHost.hasShadow = false
        backgroundHost.isExcludedFromWindowsMenu = true
        backgroundHost.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        backgroundHost.ignoresMouseEvents = true
        backgroundHost.alphaValue = 0
        backgroundHost.setAccessibilityElement(false)
        browser = WKWebView(frame: NSRect(origin: .zero, size: bounds.size), configuration: configuration)
        browser.navigationDelegate = navigation
        browser.autoresizingMask = [.width, .height]
        resumeInBackground()
    }

    func present(in container: NSView) {
        guard !stopped, browser.superview !== container else { return }
        container.addSubview(browser)
        browser.frame = container.bounds
        backgroundHost.orderOut(nil)
    }

    func resumeInBackground() {
        guard !stopped, let container = backgroundHost.contentView else { return }
        container.addSubview(browser)
        browser.frame = container.bounds
        backgroundHost.orderBack(nil)
    }

    func open(_ page: Page) {
        self.page = page
        navigation.failure = nil
        lastState = nil
        load(browser, page.url)
    }

    func stop() {
        stopped = true
        cancelEvaluation?()
        browser.stopLoading()
        browser.navigationDelegate = nil
        browser.removeFromSuperview()
        backgroundHost.close()
        browser.loadHTMLString("", baseURL: nil)
    }

    private func evaluate(_ script: String, arguments: [String: Any] = [:], until deadline: ContinuousClock.Instant) async throws -> String? {
        try Task.checkCancellation()
        guard !stopped else { throw CancellationError() }
        return try await withCheckedThrowingContinuation { continuation in
            var pending: CheckedContinuation<String?, Error>? = continuation
            var timer: Task<Void, Never>?
            let finish: (Result<String?, Error>) -> Void = { [weak self] result in
                guard let reply = pending else { return }
                pending = nil
                timer?.cancel()
                self?.cancelEvaluation = nil
                reply.resume(with: result)
            }
            cancelEvaluation = { finish(.failure(CancellationError())) }
            // The JS promise itself may never settle, so bound it from the native process.
            timer = Task {
                do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
                finish(.failure(LocalBuildError.message("后台页面响应超时，请重试同步。")))
            }
            browser.callAsyncJavaScript(script, arguments: arguments, in: nil, in: .defaultClient) { result in
                finish(result.map { $0 as? String })
            }
        }
    }

    private func pageState(until deadline: ContinuousClock.Instant) async throws -> String? {
        do { return try await evaluate("return " + AdminNavigation.pageState, until: deadline) }
        catch let error as NSError where error.domain == WKError.errorDomain { return nil }
    }

    func read<T: Decodable>(_ type: T.Type, page: Page, target: String = "", version: String = "",
                            access: (AdminAccess) -> Void) async throws -> T {
        try Task.checkCancellation()
        let script = try String(contentsOf: scriptURL, encoding: .utf8)
        if self.page != page || navigation.failure != nil { open(page) }
        var waiting = false
        var deadline = ContinuousClock.now + readTimeout
        func report(_ state: AdminAccess) {
            guard lastState != state else { return }
            lastState = state
            access(state)
        }
        report(.checking)
        while waiting || ContinuousClock.now < deadline {
            try await Task.sleep(nanoseconds: waiting ? 700_000_000 : 250_000_000)
            if navigation.failure == .offline {
                report(.offline)
                throw LocalBuildError.message("后台连接失败，请检查网络后重试。")
            }
            guard !browser.isLoading else { continue }
            let state = try await pageState(until: waiting ? .now + readTimeout : deadline)
            try Task.checkCancellation()
            if state == "denied" || navigation.failure == .denied {
                report(.denied)
                throw LocalBuildError.message("当前账号缺少\(page.name)权限，请切换账号后重试。")
            }
            if state == "login" || state == "expired" || navigation.failure == .login {
                report(state == "expired" ? .expired : .login)
                waiting = true
                continue
            }
            guard state == "page", browser.url?.scheme == "https", browser.url?.host == page.url.host else { continue }
            if waiting {
                waiting = false
                deadline = .now + readTimeout
                report(.checking)
                if browser.url?.fragment?.split(separator: "?").first.map(String.init) != page.url.fragment {
                    open(page)
                    continue
                }
            }
            guard browser.url?.fragment?.split(separator: "?").first.map(String.init) == page.url.fragment else { continue }
            do {
                let result = try await evaluate(script, arguments: [
                    "route": page.rawValue, "requested": version, "target": target
                ], until: deadline)
                try Task.checkCancellation()
                if let text = result {
                    return try JSONDecoder().decode(type, from: Data(text.utf8))
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch let error as LocalBuildError {
                throw error
            } catch {
                try Task.checkCancellation()
                // A sign-in redirect may have interrupted the current edit dialog.
                let state = try await pageState(until: deadline)
                if browser.isLoading || state == "login" || state == "expired" || navigation.failure != nil { continue }
                throw LocalBuildError.message("\(page.name)的记录未能读取，请查看后台或重试。")
            }
        }
        throw LocalBuildError.message("未在当前页读到可用记录，请查看后台，检查版本和筛选条件。")
    }
}
