import AppKit
import Foundation
import WebKit

private final class WebMemoryDefaults: UserDefaults {
    private var values: [String: Any] = [:]
    override func data(forKey key: String) -> Data? { values[key] as? Data }
    override func set(_ value: Any?, forKey key: String) { values[key] = value }
}

private final class DebugMessages: NSObject, WKScriptMessageHandler {
    var errors: [String] = []
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        errors.append(String(describing: message.body))
    }
}

@MainActor
private final class RefreshRequestCounter: NSObject, WKScriptMessageHandler {
    let bridge: MacWebBridge
    private(set) var count = 0

    init(_ bridge: MacWebBridge) { self.bridge = bridge }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        if (message.body as? [String: Any])?["action"] as? String == "refreshWorkspaceStatus" { count += 1 }
        bridge.userContentController(controller, didReceive: message)
    }
}

@main
struct MacWebCheck {
    @MainActor static func main() throws {
        guard CommandLine.arguments.count == 3 else { throw LocalBuildError.message("用法：mac-web-check <Shared/WebUI> <报告目录>") }
        let app = NSApplication.shared; app.setActivationPolicy(.accessory)
        let output = URL(fileURLWithPath: CommandLine.arguments[2]); try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ads-mac-web-check-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let lib = root.appendingPathComponent("target lib"); try FileManager.default.createDirectory(at: lib, withIntermediateDirectories: true)
        let target = lib.appendingPathComponent("main.min.js")
        let originalJS = "/* AdsPower v2.8.9.1 */\nmodule.exports='original';"
        try originalJS.write(to: target, atomically: true, encoding: .utf8)
        let source = root.appendingPathComponent("v2.8.9.4_main.min.js")
        try "module.exports='web bridge';".write(to: source, atomically: true, encoding: .utf8)
        let store = JSArchiveStore(root: root.appendingPathComponent("archive"))
        _ = try store.archive(source, sourceKind: .build, note: "Mac HTML 界面验证", branch: "test/web-ui")
        let model = LocalBuildModel(defaults: WebMemoryDefaults(), archiveRoot: store.root)
        model.settings = LocalBuildSettings(projectPath: root.appendingPathComponent("mix_client").path, libraryPath: lib.path)
        let project = URL(fileURLWithPath: model.settings.projectPath)
        let build = project.appendingPathComponent("build")
        try FileManager.default.createDirectory(at: build, withIntermediateDirectories: true)
        try #"{"scripts":{"buildLb":"node fixture.js"}}"#.write(to: project.appendingPathComponent("package.json"), atomically: true, encoding: .utf8)
        try "module.exports=1;".write(to: build.appendingPathComponent("fixture.js"), atomically: true, encoding: .utf8)
        let gitProcess = LocalBuildProcess(cancellation: LocalBuildCancellation())
        func git(_ args: [String]) throws -> String {
            try gitProcess.run("/usr/bin/git", ["-c", "user.name=WebKit", "-c", "user.email=ui@example.invalid",
                                               "-c", "commit.gpgsign=false"] + args, in: project)
        }
        _ = try git(["init", "-q", "-b", "feature/source-hint"])
        try "build/\n".write(to: project.appendingPathComponent(".gitignore"), atomically: true, encoding: .utf8)
        _ = try git(["add", ".gitignore", "package.json"])
        _ = try git(["commit", "-qm", "fixture"])
        let commit = try git(["rev-parse", "--short=8", "HEAD"])
        var approveClear = false
        var clearConfirmations = 0
        let pasteboard = NSPasteboard(name: .init("AdsWork-WebCheck-\(UUID())"))
        defer { pasteboard.releaseGlobally() }
        var transferred: URL?
        let bridge = MacWebBridge(model: model, confirmBuildClear: { path in
            clearConfirmations += 1
            return approveClear && path == (try? BuildDirectory.read(project.path).path)
        }, copyCacheRoot: root.appendingPathComponent("copied-js"), pasteboard: pasteboard, useForShell: { transferred = $0 })
        let view = bridge.makeWebView(assets: URL(fileURLWithPath: CommandLine.arguments[1]))
        let counter = RefreshRequestCounter(bridge)
        view.configuration.userContentController.removeScriptMessageHandler(forName: "adswork")
        view.configuration.userContentController.add(counter, name: "adswork")
        let debug = DebugMessages(); view.configuration.userContentController.add(debug, name: "testDebug")
        view.configuration.userContentController.addUserScript(WKUserScript(source: "window.addEventListener('error',e=>window.webkit.messageHandlers.testDebug.postMessage(e.message||e.target.src),true);window.addEventListener('unhandledrejection',e=>window.webkit.messageHandlers.testDebug.postMessage(String(e.reason)))", injectionTime: .atDocumentStart, forMainFrameOnly: true))
        let window = NSWindow(contentRect: NSRect(x: 80, y: 80, width: 1100, height: 880), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.title = "JS 本地管理 · 独立临时数据验证"; window.contentView = view; window.orderFront(nil)
        var finished = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 60) {
            if !finished {
                let text = "Mac WebKit 检查超时：\(debug.errors)"
                try? text.write(to: output.appendingPathComponent("timeout.txt"), atomically: true, encoding: .utf8)
                fputs(text, stderr); Darwin.exit(1)
            }
        }
        Task { @MainActor in
            var checks = 0; var failures: [String] = []
            func check(_ condition: Bool, _ message: String) throws {
                guard condition else { throw LocalBuildError.message(message) }; checks += 1
            }
            @MainActor func js(_ script: String) async throws -> Any? { try await view.evaluateJavaScript(script) }
            @MainActor func wait(line: UInt = #line, _ condition: @MainActor () async throws -> Bool) async throws {
                for _ in 0..<150 { if try await condition() { return }; try await Task.sleep(nanoseconds: 100_000_000) }
                throw LocalBuildError.message("第 \(line) 行等待页面或本地操作超时：\(debug.errors)")
            }
            @MainActor func checkProjectFold(width: Int) async throws {
                let coordinates = """
                    (() => {
                        const summary = document.querySelector('#projectFold > summary');
                        const row = summary.getBoundingClientRect();
                        const range = document.createRange();
                        const textNode = document.createTreeWalker(summary, NodeFilter.SHOW_TEXT);
                        while (textNode.nextNode()) {
                            if (textNode.currentNode.textContent.includes('项目目录')) break;
                        }
                        range.selectNodeContents(textNode.currentNode);
                        const text = range.getBoundingClientRect();
                        return [row.x, row.y, text.x, text.y];
                    })()
                    """
                _ = try await js("scrollTo(0, 0)")
                guard let before = try await js(coordinates) as? [Double] else {
                    throw LocalBuildError.message("无法读取项目目录标题位置")
                }
                for index in 0..<4 {
                    if index < 2 {
                        _ = try await js("document.querySelector('#projectFold > summary').click()")
                    } else {
                        window.makeFirstResponder(view)
                        _ = try await js("document.querySelector('#projectFold > summary').focus({preventScroll:true})")
                        for type in [NSEvent.EventType.keyDown, .keyUp] {
                            guard let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [],
                                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false,
                                keyCode: 36) else { throw LocalBuildError.message("无法生成 Return 键事件") }
                            window.sendEvent(event)
                        }
                    }
                    let open = index.isMultiple(of: 2)
                    try await wait { (try await js("document.querySelector('#projectFold').open")) as? Bool == open }
                    let pathHit = """
                        (() => {
                            const input = document.querySelector('#projectPath');
                            const rect = input.getBoundingClientRect();
                            return document.elementFromPoint(rect.x + rect.width / 2, rect.y + rect.height / 2) === input;
                        })()
                        """
                    do {
                        try await wait { (try await js(pathHit)) as? Bool == open }
                    } catch {
                        let geometry = try await js("""
                            (() => {
                                const input = document.querySelector('#projectPath'), rect = input.getBoundingClientRect();
                                const hit = document.elementFromPoint(rect.x + rect.width / 2, rect.y + rect.height / 2);
                                return JSON.stringify({width:innerWidth, height:innerHeight, scrollY, rect, hit:hit?.outerHTML?.slice(0,150),
                                    active:document.activeElement?.id, animations:input.closest('details').getAnimations().map(a=>a.playState)});
                            })()
                            """)
                        throw LocalBuildError.message("项目目录路径点击区域 \(width)px，第 \(index + 1) 次，展开=\(open)：\(geometry ?? "")")
                    }
                    try check((try await js("document.querySelector('#projectPath').value")) as? String == project.path,
                              "切换后保留项目路径 \(width)")
                    let after = try await js(coordinates) as? [Double] ?? []
                    try check(after.count == before.count && zip(after, before).allSatisfy { abs($0 - $1) < 1 },
                              "目录标题及箭头在切换时保持原位 \(width)，\(before) → \(after)")
                }
            }
            @MainActor func checkPageAlignment(width: Int) async throws {
                let details = ["#projectFold", "#buildFold", "#installFold", "#backupDisclosure", "#logDisclosure"]
                func selectorList(_ selectors: [String]) throws -> String {
                    String(decoding: try JSONEncoder().encode(selectors), as: UTF8.self)
                }
                @MainActor func toggle(_ open: Bool) async throws {
                    let list = try selectorList(details)
                    _ = try await js("""
                        \(list).map(s => document.querySelector(s)).forEach(d => {
                            if (d.open !== \(open)) d.querySelector('summary').click();
                        })
                        """)
                    try await wait {
                        (try await js("\(list).map(s => document.querySelector(s)).every(d => d.open === \(open) && !d.getAnimations().some(a => a.playState === 'running'))")) as? Bool == true
                    }
                }
                @MainActor func edges(_ selectors: [String], _ edge: String) async throws -> [Double] {
                    let values = try await js("""
                        \(try selectorList(selectors)).map(s => {
                            const r = document.querySelector(s)?.getBoundingClientRect();
                            return r && r.width > 0 ? r.\(edge) : -10000;
                        })
                        """) as? [Double] ?? []
                    return values
                }
                @MainActor func aligned(_ selectors: [String], _ edge: String, _ context: String) async throws {
                    let values = try await edges(selectors, edge)
                    try check(values.count == selectors.count && values.allSatisfy { $0 >= 0 } &&
                              (values.max() ?? 0) - (values.min() ?? 0) <= 1,
                              "\(context)（\(width)px）\(selectors)：\(values)")
                }
                let summaries = details.dropFirst().map { $0 + " > summary" }
                let cards = [".add-card", ".history-card", "#buildFold", "#backupDisclosure", "#installFold", "#logDisclosure"]
                for edge in ["left", "right"] {
                    try await aligned(cards, edge, "收起时卡片对齐")
                }
                try await aligned(summaries.map { $0 + " > span" }, "left", "折叠标题图标共用起点")
                try await aligned(summaries.map { $0 + " > .chevron" }, "right", "折叠箭头共用右边距")
                let closed = try await edges(summaries, "height")
                try await toggle(true)
                try await aligned(summaries, "height", "同级折叠栏标题等高")
                try check(try await edges(summaries, "height") == closed, "展开后折叠栏标题保持原高度（\(width)px）")
                try await aligned([".segmented", "#buildSourcePicker", "#projectFold .disclosure-inline", "#projectPath", "#newNote", "#libraryPath", "#buildSourceHint"], "left",
                                  "来源、展开的路径、安装位置与备注使用同一输入列")
                try await aligned([".search-field", ".selection-version", "#backupPicker", "#buildDirectoryPath", "#log"], "left",
                                  "搜索、历史、备份、文件列表及日志使用同一内边距")
                try await aligned(["#newNote", "#addPrimary", "button[aria-label='刷新历史']", "[data-action='install']",
                                   "#clearBuild", "[data-action='restore']", "#logDisclosure [data-action='copyLog']",
                                   "#installFold [data-action='saveSettings']"], "right",
                                  "安装表单、搜索栏与操作按钮共享右边线")
                for edge in ["left", "right"] {
                    try await aligned(cards, edge, "展开时卡片对齐")
                }
                for selector in ["#libraryPath", "#refreshBuild", "#backupPicker", "#logDisclosure [data-action=copyLog]"] {
                    let control = "document.querySelector('\(selector)')"
                    _ = try await js("\(control).scrollIntoView({block:'center'})")
                    let hit = try await js("""
                        (() => {
                            const el = \(control), r = el.getBoundingClientRect();
                            return !el.disabled && el.contains(document.elementFromPoint(r.x + r.width/2, r.y + r.height/2));
                        })()
                        """) as? Bool
                    try check(hit == true, "展开后实际可操作 \(selector)（\(width)px）")
                }
                _ = try await js("document.querySelector('#tab-download').click()")
                try await aligned([".segmented", "#downloadUrl", "#downloadMd5", "#newNote", "#libraryPath"], "left",
                                  "链接下载的两个输入框延续同一输入列")
                _ = try await js("document.querySelector('#tab-file').click()")
                try await aligned([".segmented", "#panel-file .helper", "#newNote"], "left", "导入说明与备注对齐")
                _ = try await js("document.querySelector('#tab-build').click()")
                try await toggle(false)
                try check(try await edges(summaries, "height") == closed, "再次收起恢复所有折叠栏高度（\(width)px）")
                _ = try await js("scrollTo(0, 0)")
            }
            @MainActor func clickStatus(_ selector: String, expect outcome: String) async throws -> String {
                let prior = counter.count
                let during = try await js("""
                    (() => {
                        const refresh = document.querySelector('#refreshWorkspaceStatus');
                        const feedback = document.querySelector('#workspaceStatusFeedback');
                        document.querySelector('\(selector)').click();
                        refresh.click();
                        return refresh.disabled && refresh.getAttribute('aria-busy') === 'true' &&
                            feedback.dataset.state === 'loading' && feedback.getClientRects().length > 0 &&
                            feedback.textContent.trim().length > 0 && feedback.getAttribute('role') === 'status';
                    })()
                    """) as? Bool
                try check(during == true, "点击 \(selector) 时立即反馈检测中")
                let status = "document.querySelector('#workspaceStatusFeedback')"
                try await wait { (try await js("\(status).dataset.state !== 'loading' && !document.querySelector('#refreshWorkspaceStatus').disabled")) as? Bool == true }
                let observed = try await js("\(status).dataset.state") as? String
                let text = try await js("\(status).textContent") as? String ?? ""
                try check(observed == outcome && !text.isEmpty, "\(selector) 预期 \(outcome)，收到 \(observed ?? "空")，\(text)")
                try check((try await js("!document.querySelector('#refreshWorkspaceStatus').disabled")) as? Bool == true &&
                          counter.count == prior + 1, "重复点击只发送一次检测，完成后可重试")
                return text
            }
            do {
                try await wait { (try? await js("document.documentElement.dataset.ready === 'true'")) as? Bool == true }
                try check((try await js("document.querySelector('#previewBanner').hidden")) as? Bool == true, "必须连接真实 Mac 消息通道")
                try check((try await js("document.querySelectorAll('#records tr').length")) as? Int == 1, "读取原生归档记录")
                try check((try await js("document.querySelector('#libraryPath').value")) as? String == lib.path, "读取 Mac 路径")
                let hint = "document.querySelector('#buildSourceHint').textContent"
                let cleanHint = "将从 feature/source-hint · \(commit) 打包。"
                try await wait { (try await js(hint)) as? String == cleanHint }
                try check((try await js("document.querySelector('#localBranch').textContent.includes('工作区干净')")) as? Bool == true, "干净仓库显示同一分支和提交")
                try check((try await js("document.querySelector('#adsPowerStatus').getAttribute('role') === 'status' && document.querySelector('#adsPowerStatus').getClientRects().length > 0")) as? Bool == true,
                          "AdsPower 状态可读，刷新由独立按钮执行")
                let unchanged = try await clickStatus("#refreshWorkspaceStatus", expect: "unchanged")
                try check(unchanged.contains("无变化"), "状态相同也显示明确结果")
                _ = try git(["checkout", "-qb", "feature/manual-refresh"])
                try "/* AdsPower v2.8.9.2 */\nmodule.exports=2;".write(to: target, atomically: true, encoding: .utf8)
                _ = try await clickStatus("#refreshWorkspaceStatus", expect: "updated")
                try check((try await js("document.querySelector('#localBranch').textContent.includes('feature/manual-refresh') && document.querySelector('#installedVersion').textContent === 'v2.8.9.2'")) as? Bool == true,
                          "完成时已经读到磁盘上的新 JS 和新 Git 分支")
                try FileManager.default.moveItem(at: project.appendingPathComponent(".git"), to: root.appendingPathComponent("parked-git"))
                let partial = try await clickStatus("#refreshWorkspaceStatus", expect: "warning")
                try check(partial.contains("Git") || partial.contains("项目目录"), "部分检测失败时说明原因")
                try FileManager.default.moveItem(at: root.appendingPathComponent("parked-git"), to: project.appendingPathComponent(".git"))
                _ = try git(["checkout", "-q", "feature/source-hint"])
                try originalJS.write(to: target, atomically: true, encoding: .utf8)
                _ = try await clickStatus("#refreshWorkspaceStatus", expect: "updated")
                try check((try await js(hint)) as? String == cleanHint && model.installedVersion == "v2.8.9.1",
                          "修复本地文件后可直接重新检测，无需重新打开页面")
                let changedFile = project.appendingPathComponent("new.js")
                try "const changed = 1;".write(to: changedFile, atomically: true, encoding: .utf8)
                NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: app)
                try await wait { ((try await js(hint)) as? String)?.contains("包含本地未提交修改") == true }
                _ = try await js("document.querySelector('#projectPath').value += '/missing';document.querySelector('#projectPath').dispatchEvent(new Event('input'))")
                try check((try await js(hint)) as? String == "确定项目目录后将重新读取打包来源。", "正在编辑的项目路径不会复用旧版本提示")
                _ = try await js("document.querySelector('#projectPath').dispatchEvent(new Event('change'))")
                try await wait { ((try await js(hint)) as? String)?.contains("检查本地项目目录") == true }
                try FileManager.default.removeItem(at: changedFile)
                _ = try git(["checkout", "-q", "--detach", "HEAD"])
                model.settings.projectPath = project.path
                try await wait { ((try await js(hint)) as? String)?.contains("先切换到本地分支") == true }
                _ = try git(["checkout", "-q", "feature/source-hint"])
                _ = try await js("document.querySelector('[data-action=state]').click()")
                try await wait { (try await js(hint)) as? String == cleanHint }
                try await wait { (try await js("document.querySelectorAll('#buildFiles tr').length")) as? Int == 1 }
                try check(true, "真实 build 文件列表读取")
                try "module.exports=2;".write(to: build.appendingPathComponent("external.js"), atomically: true, encoding: .utf8)
                try await wait { (try await js("document.querySelectorAll('#buildFiles tr').length")) as? Int == 2 }
                try check(true, "外部新增 JS 自动刷新")
                pasteboard.clearContents(); pasteboard.setString("existing clipboard", forType: .string)
                var invalidCopyRejected = false
                do { _ = try await bridge.handleAsync("copyBuildFile", args: ["projectPath": project.path, "fileName": "../outside.js"]) }
                catch { invalidCopyRejected = true }
                try check(invalidCopyRejected && pasteboard.string(forType: .string) == "existing clipboard", "复制失败保留原剪贴板")
                _ = try await js("document.querySelector('[data-copy-file=\"fixture.js\"]').click()")
                try await wait { (try await js("document.querySelector('[data-copy-file=\"fixture.js\"] span').textContent")) as? String == "已复制" }
                let copiedURLs = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
                guard let copiedFile = copiedURLs.first else { throw LocalBuildError.message("剪贴板没有文件 URL") }
                try check(copiedURLs.count == 1 && copiedFile.lastPathComponent == "fixture.js", "真实剪贴板写入单个文件及原名称")
                try check(try String(contentsOf: copiedFile, encoding: .utf8) == "module.exports=1;", "剪贴板引用完整 JS 副本")
                _ = try await js("document.querySelector('#clearBuild').click()")
                try await wait { clearConfirmations == 1 }
                try check(FileManager.default.fileExists(atPath: build.appendingPathComponent("fixture.js").path), "取消原生确认不删除")
                approveClear = true
                _ = try await js("document.querySelector('#clearBuild').click()")
                try await wait { try clearConfirmations == 2 && !model.isRunning && FileManager.default.contentsOfDirectory(atPath: build.path).isEmpty }
                try await wait { (try await js("document.querySelectorAll('#buildFiles tr').length")) as? Int == 0 }
                try check(try FileManager.default.fileExists(atPath: build.path) && store.load().artifacts.count == 1, "网页清空保留 build 及归档")
                try check((try await js("document.querySelector('#clearBuild').disabled")) as? Bool == true, "空目录清空按钮禁用")
                _ = try await js("document.querySelector('[data-action=useForShell]').click()")
                try await wait { transferred == model.records.first.map { store.file(for: $0) } && transferred != nil }
                try check(!model.isRunning, "从历史记录交给壳打包，不触发安装和构建")
                try check((try await js("document.querySelector('#buildCurrent').getAttribute('aria-checked') === 'true' && document.querySelector('#buildLatest').tabIndex === -1")) as? Bool == true,
                          "代码来源默认选中当前工作区")
                _ = try await js("document.querySelector('#buildCurrent').dispatchEvent(new KeyboardEvent('keydown',{key:'End',bubbles:true}))")
                try check((try await js("document.querySelector('#buildLatest').getAttribute('aria-checked') === 'true' && document.activeElement === document.querySelector('#buildLatest')")) as? Bool == true,
                          "键盘切换远端来源并移动焦点")
                try check((try await js("document.querySelector('#addPrimary').dataset.action==='buildLatest' && document.querySelector('#buildInstall').hidden")) as? Bool == true, "远端主分支仅保存")
                try check((try await js(hint)) as? String == "开始时将拉取 origin 默认分支的最新提交，在独立副本中打包。", "远端模式不沿用本地提交号")
                _ = try await js("document.querySelector('#buildCurrent').click()")
                try check((try await js("document.querySelector('#buildCurrent').getAttribute('aria-checked') === 'true' && document.querySelector('#addPrimary').dataset.action === 'buildSave'")) as? Bool == true,
                          "选择当前工作区恢复本地打包操作")
                let pasted = root.appendingPathComponent("pasted-fixture.js")
                try FileManager.default.copyItem(at: copiedFile, to: pasted)
                try check(try String(contentsOf: pasted, encoding: .utf8) == "module.exports=1;", "通过剪贴板引用在清空后仍能粘贴完整文件")
                try check((try await js("!document.querySelector('#buildLatest').hidden && document.querySelector('#buildLatest').textContent.includes('默认分支')")) as? Bool == true, "Mac 本地打包提供主分支入口")
                for mode in ["build", "download", "file"] {
                    _ = try await js("document.querySelector('#tab-\(mode)').click()")
                    try check((try await js("!document.querySelector('#panel-\(mode)').hidden")) as? Bool == true, "来源切换 \(mode)")
                    try check((try await js("document.querySelector('#buildLatest').hidden")) as? Bool == (mode != "build"), "仅在本地打包显示主分支按钮")
                    try check((try await js("document.querySelector('#buildSourceHint').hidden")) as? Bool == (mode != "build"), "仅在本地打包显示打包来源")
                }
                _ = try await js("document.querySelector('#tab-build').click();document.querySelector('#editMetadata').click();document.querySelector('#editNote').value='Mac 网页消息桥接验证';document.querySelector('[data-action=updateMetadata]').click()")
                try await wait { model.records.first?.note == "Mac 网页消息桥接验证" && !model.isRunning }
                try check(try store.load().artifacts.first?.note == "Mac 网页消息桥接验证", "网页编辑通过原生代码持久化")
                _ = try await js("document.querySelector('[data-action=install]').click()")
                try await wait { (try? String(contentsOf: target, encoding: .utf8)) == "module.exports='web bridge';" && !model.isRunning }
                try await wait { (try await js("document.querySelector('#backupCount').textContent")) as? String == "1" }
                try check(try store.load().backups.count == 1, "真实网页安装会备份临时目标")
                _ = try await js("document.querySelector('#backupDisclosure').open=true;document.querySelector('[data-action=restore]').click()")
                try await wait { (try? String(contentsOf: target, encoding: .utf8)) == originalJS && !model.isRunning }
                try check(try store.load().backups.count == 2, "网页恢复前再次备份")
                _ = try await js("document.querySelector('#backupDisclosure').open=false;document.querySelector('#logDisclosure').open=false")
                for width in [1100, 680] {
                    window.setContentSize(NSSize(width: width, height: width == 1100 ? 1400 : 880)); try await Task.sleep(nanoseconds: 150_000_000)
                    try await checkProjectFold(width: width)
                    try await checkPageAlignment(width: width)
                    try check((try await js("document.documentElement.scrollWidth <= innerWidth + 1")) as? Bool == true, "页面不横向溢出 \(width)")
                    try check((try await js("(()=>{const icons=[...document.querySelectorAll('svg.icon')].filter(s=>s.getClientRects().length);return icons.length>0&&icons.every(s=>s.querySelector('use').getBBox().width>0&&s.querySelector('use').getBBox().height>0)})()")) as? Bool == true, "Lucide 图标通过 Mac 本地资源通道实际渲染 \(width)")
                    let alignment = try await js("""
                        (() => {
                            const control = document.querySelector('.file-details .disclosure-inline');
                            const arrow = control.querySelector('.chevron').getBoundingClientRect();
                            const trigger = control.getBoundingClientRect();
                            const selection = document.querySelector('.selection-version').getBoundingClientRect();
                            const style = getComputedStyle(control);
                            const inset = parseFloat(style.paddingInlineEnd) + parseFloat(style.borderInlineEndWidth);
                            return Math.abs(arrow.y + arrow.height / 2 - trigger.y - trigger.height / 2) < 1 &&
                                Math.abs(trigger.x - selection.x) < 1 &&
                                Math.abs(arrow.right - (trigger.right - inset)) < 1 && trigger.width < 240;
                        })()
                        """) as? Bool
                    try check(alignment == true, "文件详情标题对齐选中记录，箭头紧跟标题且垂直居中 \(width)")
                    let config = WKSnapshotConfiguration(); config.afterScreenUpdates = false
                    let image = try await view.takeSnapshot(configuration: config)
                    guard let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff), let png = bitmap.representation(using: .png, properties: [:]) else { throw LocalBuildError.message("无法保存 WebKit 截图") }
                    try png.write(to: output.appendingPathComponent("mac-web-\(width).png"))
                }
                window.setContentSize(NSSize(width: 1100, height: 880))
                _ = try await js("scrollTo(0,document.body.scrollHeight)")
                try await Task.sleep(nanoseconds: 150_000_000)
                let detailImage = try await view.takeSnapshot(configuration: WKSnapshotConfiguration())
                if let tiff = detailImage.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff), let png = bitmap.representation(using: .png, properties: [:]) {
                    try png.write(to: output.appendingPathComponent("mac-web-details.png"))
                }
                _ = try await js("document.querySelector('#backupDisclosure').open=true;document.querySelector('#backupPicker').click()")
                try check((try await js("document.querySelector('#backupPicker').getAttribute('aria-expanded')")) as? String == "true", "原生 Mac 备份下拉菜单展开")
                _ = try await js("document.querySelector('#backupMenu [role=option]:last-child').click()")
                try await wait { (try await js("document.querySelector('#backupMenu').hidden")) as? Bool == true }
                try check((try await js("document.querySelector('#backups').value")) as? String == model.availableBackups.last?.id.uuidString.lowercased(), "Mac 下拉选择匹配真实备份")
                _ = try await js("document.querySelector('#backupDisclosure>summary').click()")
                try await wait { (try await js("!document.querySelector('#backupDisclosure').open")) as? Bool == true }
                _ = try await js("document.querySelector('.file-details>summary').click()")
                try check((try await js("document.querySelector('.file-details').open")) as? Bool == true, "文件详情展开正常")
                try check((try await js("(document.hidden || matchMedia('(prefers-reduced-motion: reduce)').matches) ? !document.querySelector('.file-details').getAnimations().length : document.querySelector('.file-details').getAnimations().some(a=>a.playState==='running')")) as? Bool == true, "Mac WebKit 原生展开动画")
                try await Task.sleep(nanoseconds: 250_000_000)
                _ = try await js("document.querySelector('.file-details>summary').click()")
                try await wait { (try await js("!document.querySelector('.file-details').open")) as? Bool == true }
                try check(true, "Mac WebKit 关闭动画完成后收起")
                var rejected = false
                do { _ = try bridge.handle("exec", args: ["command": "unsafe"]) } catch { rejected = true }
                try check(rejected, "拒绝任意命令接口")
                _ = try await js("location.href='https://example.com/'")
                try await Task.sleep(nanoseconds: 200_000_000)
                try check(view.url == MacWebAssets.page, "阻止外部页面导航")
                try check(debug.errors.isEmpty, "无页面脚本或资源错误：\(debug.errors)")
            } catch { failures.append(error.localizedDescription) }
            finished = true
            let report: [String: Any] = ["checks": checks, "failures": failures, "scope": "真实 Mac WKWebView、页面消息桥接、临时目录安装与恢复；不接触用户 AdsPower 文件"]
            if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted]) { try? data.write(to: output.appendingPathComponent("report.json")) }
            bridge.detach(); window.orderOut(nil)
            try? FileManager.default.removeItem(at: root)
            print("Mac WebKit 检查：\(checks) 项断言，失败 \(failures)")
            Darwin.exit(failures.isEmpty ? 0 : 1)
        }
        app.run()
    }
}
