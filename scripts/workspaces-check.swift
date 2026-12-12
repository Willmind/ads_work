import AppKit
import SwiftUI
import WebKit

@MainActor
private final class Navigation: ObservableObject {
    @Published var tab = Workspace.js
    @Published var testSettings = false
}

@MainActor
private struct TestWindow: View {
    @ObservedObject var tabs: Navigation
    let server: AppModel
    let local: LocalBuildModel
    let shell: ShellPackModel

    var body: some View {
        ContentView(model: server, localBuild: local, shell: shell, workspace: $tabs.tab)
            .sheet(isPresented: $tabs.testSettings) {
                WorkspaceSettingsView(server: server, local: local, shell: shell)
            }
    }
}

@main
struct WorkspacesCheck {
    @MainActor private static func webPage(_ url: URL, under view: NSView) -> WKWebView? {
        if let web = view as? WKWebView, web.url == url { return web }
        for child in view.subviews {
            if let page = webPage(url, under: child) { return page }
        }
        return nil
    }

    @MainActor private static func button(_ title: String, in view: NSView?) -> NSButton? {
        guard let view else { return nil }
        if let button = view as? NSButton, button.title == title { return button }
        for child in view.subviews {
            if let button = button(title, in: child) { return button }
        }
        return nil
    }

    @MainActor private static func clickSheetAction(in window: NSWindow, top: CGFloat) throws {
        guard let sheet = window.attachedSheet else { throw LocalBuildError.message("弹窗未打开") }
        // Both primary sheet actions are in the last column of the shared header.
        let location = NSPoint(x: sheet.frame.width - WorkspaceLayout.sheetInset - 20, y: sheet.frame.height - top)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            guard let event = NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: sheet.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0) else {
                throw LocalBuildError.message("无法生成鼠标事件")
            }
            sheet.sendEvent(event)
        }
    }

    @MainActor private static func wait(_ description: String, until ready: @MainActor () async throws -> Bool) async throws {
        for _ in 0..<180 {
            if try await ready() { return }
            try await Task.sleep(nanoseconds: 80_000_000)
        }
        throw LocalBuildError.message(description)
    }

    @MainActor private static func saveSheet(_ name: String, in window: NSWindow) throws {
        guard let view = window.attachedSheet?.contentView else { throw LocalBuildError.message("找不到\(name)窗口") }
        view.layoutSubtreeIfNeeded()
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            throw LocalBuildError.message("无法读取\(name)截图")
        }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        guard let png = bitmap.representation(using: .png, properties: [:]) else {
            throw LocalBuildError.message("无法生成\(name)截图")
        }
        if CommandLine.arguments.count > 1 {
            let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
            try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
            try png.write(to: output.appendingPathComponent(name + ".png"))
        }
    }

    @MainActor static func main() throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("workspaces-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        let localSettings = LocalBuildSettings(projectPath: temp.path, libraryPath: temp.path)
        defaults.set(try JSONEncoder().encode(localSettings), forKey: "MixWebDeploy.localBuild.v1")
        let asset = temp.appendingPathComponent("v2.0.1.1_main.min.js")
        try "/*! AdsPower v2.0.1.1 */\nconst ok = true;".write(to: asset, atomically: true, encoding: .utf8)
        let store = JSArchiveStore(root: temp.appendingPathComponent("archive"))
        let record = try store.archive(asset, sourceKind: .file, note: "")
        let local = LocalBuildModel(defaults: defaults, archiveRoot: store.root)
        let shell = ShellPackModel(defaults: defaults, makeAdmin: { fatalError("离线测试不得打开正式后台") })
        shell.form.jsMode = "current"
        shell.form.kernelMode = "current"
        shell.form.version = "1.0.0"
        shell.source = ShellSource(current: "main", branch: "main", sha: String(repeating: "a", count: 40),
                                   kernel: "158", key: "20261124", client: "2.0.1.0", version: "1.0.0",
                                   electron: "43.8.6", branches: ["main"], dirty: false)
        let key = temp.appendingPathComponent("fixture.pem")
        try Data("fixture".utf8).write(to: key)
        let connection = AppSettings(host: "offline.invalid", port: "22", username: "tester", privateKeyPath: key.path,
                                     projectPath: "/path/to/project", firstMenuChoice: "1", secondMenuChoice: "1", branch: "main")
        defaults.set(try JSONEncoder().encode(connection), forKey: "MixWebDeploy.settings.v1")
        let spawn = "spawn -noecho {*}$sshCommand"
        let transport = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("mock-server.exp")
        guard ExpectProgram.source.contains(spawn) else { throw LocalBuildError.message("模拟传输不可用") }
        let model = AppModel(defaults: defaults, expectSource: ExpectProgram.source.replacingOccurrences(of: spawn,
                             with: "after 1700\nspawn -noecho /usr/bin/expect {\(transport.path)} normal"))
        let tabs = Navigation()
        let host = NSHostingView(rootView: TestWindow(tabs: tabs, server: model, local: local, shell: shell))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 850),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.contentView = host
        window.orderBack(nil)
        Task { @MainActor in
            do {
                @MainActor func page(_ url: URL) async throws -> WKWebView {
                    try await wait("等待页面 \(url.lastPathComponent)") {
                        guard let web = webPage(url, under: host) else { return false }
                        return (try? await web.evaluateJavaScript("document.documentElement.dataset.ready === 'true'")) as? Bool == true
                    }
                    return webPage(url, under: host)!
                }
                let js = try await page(MacWebAssets.page)
                _ = try await js.evaluateJavaScript("document.querySelector('#newNote').value = '跨页草稿'; document.querySelector('[data-action=useForShell]').click()")
                let pack = try await page(MacWebAssets.shellPage)
                let availableHeight = pack.frame.height
                @MainActor func hasTaskBar() -> Bool { pack.frame.height < availableHeight - 10 }
                guard tabs.tab == .packaging, shell.form.jsFile == store.file(for: record).path,
                      shell.form.jsMode == "local", !shell.busy, !shell.showConfirmation else {
                    throw LocalBuildError.message("历史 JS 跨工作区选择失败")
                }
                tabs.tab = .server
                let remote = try await page(MacWebAssets.serverPage)
                _ = try await remote.evaluateJavaScript("document.querySelector('[data-action=status]').click()")
                try await wait("服务器任务未启动") { model.isRunning }
                try await wait("运行时未显示跨页任务栏") { hasTaskBar() }
                tabs.tab = .packaging
                try await wait("跨页任务互斥失效") {
                    (try await pack.evaluateJavaScript("document.querySelector('[data-action=build]').disabled")) as? Bool == true
                }
                try await wait("切页中断了原服务器任务") { !model.isRunning && model.revision?.commit == "b7b8c9d" }
                try await wait("服务器任务完成后未解锁") {
                    (try await pack.evaluateJavaScript("!document.querySelector('[data-action=build]').disabled")) as? Bool == true
                }
                tabs.tab = .js
                let returned = try await page(MacWebAssets.page)
                guard returned === js, (try await js.evaluateJavaScript("document.querySelector('#newNote').value")) as? String == "跨页草稿",
                      webPage(MacWebAssets.serverPage, under: host) === remote, model.recentDeployments.isEmpty else {
                    throw LocalBuildError.message("跨页状态保留或只读检查失败")
                }
                guard hasTaskBar() else { throw LocalBuildError.message("任务成功后应先短暂显示结果") }
                try await wait("成功结果未自动收起") { !hasTaskBar() }

                shell.isSyncing = true
                shell.waitingForLogin = true
                shell.syncMessage = "等待登录"
                try await wait("等待登录应显示任务栏") { hasTaskBar() }
                try await Task.sleep(nanoseconds: 4_400_000_000)
                guard hasTaskBar() else { throw LocalBuildError.message("等待登录的提示被自动收起") }
                shell.waitingForLogin = false
                shell.resumeOnReturn = "build"
                shell.isSyncing = false
                try await Task.sleep(nanoseconds: 4_400_000_000)
                guard hasTaskBar() else { throw LocalBuildError.message("等待返回确认的任务被自动收起") }

                shell.resumeOnReturn = nil
                shell.busy = true
                try await wait("新任务未启动") { shell.busy && hasTaskBar() }
                try await Task.sleep(nanoseconds: 200_000_000)
                shell.fail("测试任务失败")
                shell.busy = false
                try await Task.sleep(nanoseconds: 4_400_000_000)
                guard hasTaskBar() else { throw LocalBuildError.message("失败提示被自动收起") }
                tabs.tab = .server
                model.settings.branch = "release/mock"
                try await wait("同分支应出现拉取按钮") {
                    (try await remote.evaluateJavaScript("document.querySelector('#deploy').dataset.action === 'pullCurrent'")) as? Bool == true
                }
                _ = try await remote.evaluateJavaScript("document.querySelector('#deploy').click()")
                try await wait("原生确认框应保留仅拉取的操作") {
                    button("拉取当前分支", in: window.attachedSheet?.contentView) != nil
                }
                guard !model.isRunning, model.recentDeployments.isEmpty else {
                    throw LocalBuildError.message("用户确认前启动了服务器更新")
                }
                button("拉取当前分支", in: window.attachedSheet?.contentView)?.performClick(nil)
                try await wait("确认后应只拉取原目标分支") {
                    model.displayedAction == .pullCurrent && model.recentDeployments.first?.branch == "release/mock"
                }
                try await wait("拉取确认框没有收起") { window.attachedSheet == nil }
                window.setContentSize(NSSize(width: 960, height: 660))
                tabs.testSettings = true
                try await wait("工作区设置没有打开") { window.attachedSheet != nil }
                try saveSheet("workspace-settings", in: window)
                try clickSheetAction(in: window, top: 32)
                try await wait("关闭工作区设置失败") { !tabs.testSettings && window.attachedSheet == nil }

                tabs.tab = .packaging
                shell.showConfirmation = true
                try await wait("正式包公证确认没有打开") {
                    button("打正式包并公证", in: window.attachedSheet?.contentView) != nil
                }
                try saveSheet("notarization-confirmation", in: window)
                button("取消", in: window.attachedSheet?.contentView)?.performClick(nil)
                try await wait("取消公证没有收起确认框") {
                    !shell.showConfirmation && !shell.busy && window.attachedSheet == nil
                }
                let configuration = WKWebViewConfiguration()
                configuration.websiteDataStore = .nonPersistent()
                let admin = AdminSyncSession(configuration: configuration) { view, _ in
                    view.loadHTMLString("<html lang='zh-CN'><meta charset='utf-8'><p>内核管理测试页面</p></html>", baseURL: nil)
                }
                shell.admin = admin
                admin.open(.kernel)
                shell.showAdmin = true
                try await wait("后台预览没有打开") {
                    window.attachedSheet != nil && !admin.browser.isLoading
                }
                try saveSheet("admin-preview", in: window)
                try clickSheetAction(in: window, top: 36)
                try await wait("关闭后台预览失败") { !shell.showAdmin && window.attachedSheet == nil }
                print("原生表单和弹窗验证通过：工作区设置、公证确认取消、后台预览。")
                print("整窗验证通过：历史 JS 交接、草稿保留、任务互斥、只读状态、结果和等待提示，以及同分支的原生确认和拉取。")
                defaults.removePersistentDomain(forName: suite)
                try? FileManager.default.removeItem(at: temp)
                Darwin.exit(0)
            } catch {
                fputs(error.localizedDescription + "\n", stderr)
                Darwin.exit(1)
            }
        }
        app.run()
    }
}
