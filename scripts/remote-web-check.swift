import AppKit
import Foundation
import WebKit

private final class RemoteMemoryDefaults: UserDefaults {
    private var values: [String: Any] = [:]
    override func data(forKey key: String) -> Data? { values[key] as? Data }
    override func set(_ value: Any?, forKey key: String) { values[key] = value }
}
private final class RemoteDebugMessages: NSObject, WKScriptMessageHandler {
    var errors: [String] = []
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        errors.append(String(describing: message.body))
    }
}
@main
struct RemoteWebCheck {
    @MainActor static func main() throws {
        guard CommandLine.arguments.count == 3 else { throw LocalBuildError.message("用法：remote-web-check <WebUI> <报告目录>") }
        let app = NSApplication.shared; app.setActivationPolicy(.accessory)
        let output = URL(fileURLWithPath: CommandLine.arguments[2]); try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let root = URL(fileURLWithPath: "/private/tmp/ads-server-check-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let key = root.appendingPathComponent("dummy.pem"); try Data("test fixture, not a private key".utf8).write(to: key)
        let defaults = RemoteMemoryDefaults()
        let settings = AppSettings(host: "jump.example.invalid", port: "22", username: "tester@example.invalid", privateKeyPath: key.path,
            projectPath: "/path/to/project", firstMenuChoice: "1", secondMenuChoice: "1", branch: "main")
        defaults.set(try JSONEncoder().encode(settings), forKey: "MixWebDeploy.settings.v1")
        let mock = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("mock-server.exp")
        let needle = "spawn -noecho {*}$sshCommand"
        guard ExpectProgram.source.contains(needle) else { throw LocalBuildError.message("无法替换测试传输，停止检查") }
        let source = ExpectProgram.source.replacingOccurrences(of: needle, with: "after 700\nspawn -noecho /usr/bin/expect {\(mock.path)} normal")
        let model = AppModel(defaults: defaults, expectSource: source)
        var confirmations: [RemoteAction] = []; var localBusy = false
        let bridge = RemoteWebBridge(model: model, localBusy: { localBusy }, requestDeploy: { confirmations.append($0) })
        let view = bridge.makeWebView(assets: URL(fileURLWithPath: CommandLine.arguments[1]))
        let debug = RemoteDebugMessages(); view.configuration.userContentController.add(debug, name: "testDebug")
        view.configuration.userContentController.addUserScript(WKUserScript(source: "window.addEventListener('error',e=>window.webkit.messageHandlers.testDebug.postMessage(e.message||e.target.src),true);window.addEventListener('unhandledrejection',e=>window.webkit.messageHandlers.testDebug.postMessage(String(e.reason)))", injectionTime: .atDocumentStart, forMainFrameOnly: true))
        let window = NSWindow(contentRect: NSRect(x: 70, y: 70, width: 1100, height: 980), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.title = "服务器 HTML · 离线模拟验证"; window.contentView = view; window.orderFront(nil)
        var finished = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 75) {
            if !finished { fputs("服务器网页验证超时", stderr); Darwin.exit(1) }
        }
        Task { @MainActor in
            var checks = 0; var failures: [String] = []
            func check(_ value: Bool, _ message: String) throws { guard value else { throw LocalBuildError.message(message) }; checks += 1 }
            @MainActor func js(_ source: String) async throws -> Any? { try await view.evaluateJavaScript(source) }
            @MainActor func wait(line: UInt = #line, _ condition: @MainActor () async throws -> Bool) async throws {
                for _ in 0..<200 { if try await condition() { return }; try await Task.sleep(nanoseconds: 75_000_000) }
                throw LocalBuildError.message("第 \(line) 行等待超时，脚本错误：\(debug.errors)")
            }
            @MainActor func checkAlignment(width: Int) async throws {
                window.setContentSize(NSSize(width: width, height: 980))
                try await wait { (try await js("innerWidth")) as? Int == width }
                let folds = "[...document.querySelectorAll('#connectionDisclosure, #deployHistory, #serverLogFold')]"
                @MainActor func fold(_ open: Bool) async throws {
                    _ = try await js("\(folds).forEach(d => { if (d.open !== \(open)) d.querySelector('summary').click() })")
                    try await wait {
                        (try await js("\(folds).every(d => d.open === \(open) && !d.getAnimations({subtree:true}).some(a => a.playState === 'running'))")) as? Bool == true
                    }
                }
                try await fold(false)
                let cards = "[...document.querySelectorAll('#serverContext, #connectionDisclosure, .deploy-card, #progressSection, #deployHistory, #serverLogFold')]"
                let bounds = "\(cards).flatMap(e => { const r = e.getBoundingClientRect(); return [r.left, r.right] })"
                let collapsed = try await js(bounds) as? [Double] ?? []
                try await fold(true)
                let groups = try await js("""
                    (() => {
                        const rect = el => el.getBoundingClientRect();
                        const text = el => {
                            const range = document.createRange();
                            range.selectNodeContents(el);
                            return range.getClientRects()[0];
                        };
                        const edge = (selectors, side, measure = rect) =>
                            selectors.map(s => { const el = document.querySelector(s); return el ? measure(el)?.[side] ?? -1 : -1; });
                        const folds = \(folds), cards = \(cards);
                        return {
                            '卡片左边': cards.map(e => rect(e).left),
                            '卡片右边': cards.map(e => rect(e).right),
                            '同级折叠标题高度': folds.map(e => rect(e.querySelector('summary')).height),
                            '折叠箭头右边': folds.map(e => e.querySelector('summary .chevron')?.getBoundingClientRect().right ?? -1),
                            '标签与内容起点': edge(["label[for=host]", "label[for=username]", "label[for=branch]", "#observedBranch", "#deployList .revision-row span:first-child", "#log"], "left", text),
                            '表单输入起点': edge(["#host", "#username", "#privateKeyPath", "#projectPath", "#firstMenuChoice", "#branch", ".remote-actions"], "left"),
                            '输入与说明起点': [rect(document.querySelector("#branch")).left, ...edge([".form-footer", "#branchChange", "#branchListMessage"], "left", text)],
                            '操作右边': edge(["#port", "[data-action=choosePrivateKey]", "#projectPath", "#openBranches", "#deploy", "[data-action=status]", "[data-action=clearLog]"], "right")
                        };
                    })()
                    """) as? [String: [Double]] ?? [:]
                try check(groups.count == 8, "服务器布局测量完整（\(width)px）")
                for name in groups.keys.sorted() {
                    let values = groups[name] ?? []
                    try check(values.allSatisfy { $0 >= 0 } && (values.max() ?? 0) - (values.min() ?? 0) <= 1,
                              "\(name)未对齐（\(width)px）：\(values)")
                }
                try check(try await js(bounds) as? [Double] == collapsed, "展开后卡片左右边线保持原位（\(width)px）")
                for selector in ["#host", "#deploy", "[data-action=copyLog]"] {
                    let control = "document.querySelector('\(selector)')"
                    _ = try await js("\(control).scrollIntoView({block:'center'})")
                    let hit = try await js("(() => { const e = \(control), r = e.getBoundingClientRect(); return !e.disabled && e.contains(document.elementFromPoint(r.x + r.width / 2, r.y + r.height / 2)) })()")
                    try check(hit as? Bool == true, "展开后可以点击 \(selector)（\(width)px）")
                }
                try await fold(false)
                try check(try await js(bounds) as? [Double] == collapsed, "收起后卡片回到初始边线（\(width)px）")
            }
            do {
                try await wait { (try? await js("document.documentElement.dataset.ready==='true'")) as? Bool == true }
                try check(view.url == MacWebAssets.serverPage, "真实 Mac 服务器页面来源")
                try check((try await js("document.querySelector('#host').value")) as? String == settings.host, "沿用已有本机配置")
                try check((try await js("!document.querySelector('#connectionDisclosure').open")) as? Bool == true, "已配置时折叠连接信息")
                _ = try await js("document.querySelector('#toggleRecentBranches').click()")
                try check((try await js("!document.querySelector('#recentBranches').hidden && !document.querySelector('#recentBranchEmpty').hidden")) as? Bool == true, "已有配置无历史时正常展示空状态")
                _ = try await js("document.querySelector('#toggleRecentBranches').click()")
                _ = try await js("document.querySelector('#connectionDisclosure>summary').click()")
                try check((try await js("document.querySelector('#connectionDisclosure').open")) as? Bool == true, "连接设置展开")
                try await Task.sleep(nanoseconds: 250_000_000)
                try check((try await js("document.querySelector('#connectionDisclosure summary').getAttribute('aria-expanded')")) as? String == "true", "连接折叠状态与动画一致")
                _ = try await js("document.querySelector('#port').value='2222';document.querySelector('#port').dispatchEvent(new Event('input'))")
                try await wait { model.settings.port == "2222" }
                try check(AppModel(defaults: defaults).settings.port == "2222", "网页输入即时沿用原偏好键持久化")
                _ = try await js("document.querySelector('#deploy').click()")
                try await wait { confirmations == [.deploy] }
                try check(!model.isRunning, "网页部署请求先交给原生确认，不直接执行")
                try await wait { (try await js("!document.querySelector('[data-action=test]').disabled")) as? Bool == true }
                _ = try await js("document.querySelector('[data-action=test]').click()")
                try await wait { model.isRunning }
                try await wait { !model.isRunning }
                try check(model.state == .success("检查连接完成"), "网页检查连接通过离线模拟传输")
                try await wait { (try await js("document.querySelector('#remoteStatus').textContent")) as? String == "执行完成" }
                try check((try await js("document.querySelectorAll('#stages .stage-step').length")) as? Int == 2, "阶段进度回传到网页")
                try check(!model.logText.contains(settings.host) && !model.logText.contains(settings.username) && !model.logText.contains("mock-private-banner"), "日志保持脱敏且隐藏横幅")
                _ = try await js("document.querySelector('#branch').value='';document.querySelector('#branch').dispatchEvent(new Event('change'));document.querySelector('[data-action=branches]').click()")
                try await wait { model.isRunning }
                try check((try await js("document.querySelector('[data-refresh]').dataset.refreshing==='true'")) as? Bool == true, "原生刷新分支期间保持按钮反馈")
                try await wait { !model.isRunning && model.branches.count == 3 }
                try await wait { (try await js("!document.querySelector('[data-refresh]').dataset.refreshing")) as? Bool == true }
                try check((try await js("!document.querySelector('[data-refresh]').disabled")) as? Bool == true, "原生刷新实际完成后恢复按钮")
                try await wait { (try await js("document.querySelector('#branchListMessage').textContent.includes('3 个分支')")) as? Bool == true }
                try check((try await js("document.querySelector('#branch').value")) as? String == model.settings.branch, "加载后自动选中的分支同步回填")
                _ = try await js("document.querySelector('#openBranches').click();document.querySelector('#branchSearch').value='login';document.querySelector('#branchSearch').dispatchEvent(new Event('input'))")
                try check((try await js("document.querySelectorAll('#branchResults button').length")) as? Int == 1, "真实分支搜索")
                _ = try await js("document.querySelector('#branchResults button').click()")
                try await wait { model.settings.branch == "feature/login" }
                try await wait { (try await js("!document.querySelector('#branchDialog').open")) as? Bool == true }
                try check((try await js("document.querySelector('#branch').value")) as? String == "feature/login", "选中分支回填并保存")
                _ = try await js("document.querySelector('#openBranches').click();document.querySelector('#branchSearch').dispatchEvent(new KeyboardEvent('keydown',{key:'Escape',bubbles:true,cancelable:true}))")
                try await wait { (try await js("!document.querySelector('#branchDialog').open")) as? Bool == true }
                try check((try await js("document.activeElement.id")) as? String == "openBranches", "Mac 弹窗 Esc 关闭并恢复焦点")
                try check(AppModel(defaults: defaults).recentBranches == ["feature/login"], "选择具体分支后写入本机历史")
                _ = try await js("document.querySelector('#branch').value='release/manual';document.querySelector('#branch').dispatchEvent(new Event('input'))")
                try await wait { model.settings.branch == "release/manual" }
                try check(model.recentBranches == ["feature/login"], "键入分支名时不写入历史")
                model.run(.deploy)
                try await wait { !model.isRunning }
                try check(model.state == .success("分支切换和拉取完成"), "手动输入分支可通过离线模拟部署")
                try check(model.recentDeployments.first?.branch == "release/manual" && model.recentDeployments.first?.commit == "a1b2c3d", "部署结果按项目保存")
                try await wait { (try await js("!document.querySelector('[data-action=status]').disabled")) as? Bool == true }
                try await wait { (try await js("document.querySelector('#deploy span').textContent === '拉取当前分支' && document.querySelector('#branchChange').hidden")) as? Bool == true }
                _ = try await js("document.querySelector('#deploy').click()")
                try await wait { confirmations == [.deploy, .pullCurrent] }
                try check(!model.isRunning, "同一分支的确认仅授权拉取")
                _ = try await js("document.querySelector('[data-action=status]').click()")
                try await wait { model.revision?.branch == "release/mock" && !model.isRunning }
                try await wait { (try await js("document.querySelector('#deploy span').textContent === '切换并拉取' && document.querySelector('#branchChange').textContent === 'release/mock → release/manual' && !document.querySelector('#branchChange').hidden")) as? Bool == true }
                try check(AppModel(defaults: defaults).revision?.commit == "b7b8c9d" && model.recentDeployments.count == 1, "实际读取状态独立于上次部署记录")
                for width in [1100, 680] { try await checkAlignment(width: width) }

                try check(AppModel(defaults: defaults).recentBranches == ["release/manual", "feature/login"], "成功部署的分支保存到历史首位")
                model.settings.projectPath = "/path/to/another-project"
                try check(model.recentBranches.isEmpty, "不同项目各自使用分支历史")
                model.settings.projectPath = settings.projectPath
                try check(model.branches.isEmpty, "切换项目后原分支列表已清空")
                _ = try await js("document.documentElement.dataset.beforeReload='true'")
                view.reload()
                try await wait { (try? await js("document.documentElement.dataset.ready==='true' && !document.documentElement.dataset.beforeReload")) as? Bool == true }
                _ = try await js("document.querySelector('#toggleRecentBranches').click()")
                try check((try await js("Array.from(document.querySelectorAll('#recentBranchOptions button'), button => button.textContent).join(',')")) as? String == "release/manual,feature/login", "重载页面后仍可查看本机历史")
                _ = try await js("document.querySelector('#recentBranchOptions button:last-child').click()")
                try await wait { (try await js("document.querySelector('#branch').value")) as? String == "feature/login" }
                try check(model.recentBranches == ["feature/login", "release/manual"], "未加载远程分支时也可回填历史并更新顺序")
                try check(confirmations == [.deploy, .pullCurrent] && !model.isRunning, "点历史项不会发起部署或弹出确认")
                _ = try await js("document.querySelector('[data-action=syncBranches]').click()")
                try await wait { model.isRunning }
                try await wait { !model.isRunning }
                try check(model.state == .success("同步远端分支完成"), "同步分支继续调用原核心，仅模拟传输")
                try await wait { (try await js("!document.querySelector('[data-action=test]').disabled")) as? Bool == true }
                _ = try await js("document.querySelector('[data-action=test]').click()")
                try await wait { model.isRunning }
                _ = try await js("document.querySelector('#cancel').click()")
                try await wait { !model.isRunning }
                try check(model.state == .cancelled, "网页停止会结束模拟子进程")
                try await wait { (try await js("!document.querySelector('[data-action=test]').disabled")) as? Bool == true }
                _ = try await js("document.querySelector('#host').value='invalid host';document.querySelector('[data-action=test]').click()")
                try await wait { if case .failure = model.state { return true }; return false }
                try check(!model.isRunning, "无效配置在本机停止，未建立连接")
                var rejected = false
                do { _ = try bridge.handle("exec", args: ["command": "unsafe"]) } catch { rejected = true }
                try check(rejected, "拒绝任意命令接口")
                localBusy = true; rejected = false
                do { _ = try bridge.handle("branches", args: [:]) } catch { rejected = true }
                try check(rejected, "本地打包期间禁止服务器并发操作")
                localBusy = false
                model.settings = settings; model.clearLog()
                _ = try await js("document.querySelector('#host').value='jump.example.invalid';document.querySelector('#branch').value='main';document.querySelector('#connectionDisclosure').open=true")
                for width in [1100, 680] {
                    window.setContentSize(NSSize(width: width, height: 980)); try await Task.sleep(nanoseconds: 250_000_000)
                    try check((try await js("document.documentElement.scrollWidth<=innerWidth+1")) as? Bool == true, "服务器页面无横向溢出 \(width)")
                    try check((try await js("(()=>{const icons=[...document.querySelectorAll('svg.icon')].filter(s=>s.getClientRects().length);return icons.length>0&&icons.every(s=>s.querySelector('use').getBBox().width>0&&s.querySelector('use').getBBox().height>0)})()")) as? Bool == true, "服务器 Lucide 图标通过 Mac 本地资源通道实际渲染 \(width)")
                    let image = try await view.takeSnapshot(configuration: WKSnapshotConfiguration())
                    if let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff), let png = bitmap.representation(using: .png, properties: [:]) { try png.write(to: output.appendingPathComponent("server-web-\(width).png")) }
                }
                _ = try await js("location.href='https://example.com/'")
                try await Task.sleep(nanoseconds: 200_000_000)
                try check(view.url == MacWebAssets.serverPage, "阻止外部页面导航")
                try check(debug.errors.isEmpty, "无页面脚本或资源错误：\(debug.errors)")
            } catch { failures.append(error.localizedDescription) }
            finished = true; bridge.detach(); window.orderOut(nil)
            let report: [String: Any] = ["checks": checks, "failures": failures, "scope": "真实 WKWebView 与原 AppModel；内存配置、虚构地址、临时假 PEM、离线 Expect 模拟器；无真实 SSH、远程 Git 或后台请求"]
            if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted]) { try? data.write(to: output.appendingPathComponent("report.json")) }
            try? FileManager.default.removeItem(at: root)
            print("服务器 WebKit 检查：\(checks) 项断言，失败 \(failures)")
            Darwin.exit(failures.isEmpty ? 0 : 1)
        }
        app.run()
    }
}
