import AppKit
import Combine
import WebKit

@MainActor
private final class MenuCommandRecorder: NSObject, WKScriptMessageHandler {
    let bridge: ShellWebBridge
    var recording = false
    var commands: [String] = []

    init(_ bridge: ShellWebBridge) { self.bridge = bridge }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard recording, let body = message.body as? [String: Any], let id = body["id"] as? String,
              let action = body["action"] as? String, ["check", "prepare", "build"].contains(action) else {
            bridge.userContentController(controller, didReceive: message)
            return
        }
        commands.append(action)
        message.webView?.callAsyncJavaScript("window.__adsWorkReceive({id, ok:true, data:{}})",
            arguments: ["id": id], in: nil, in: .page) { _ in }
    }
}

@MainActor
final class OfflineAdmin {
    enum Mode { case ready, delayed, login, denied, expired, wrongPage, newer }
    var mode = Mode.ready
    var sessions = 0
    var opened: [URL] = []
    let script: URL
    init(script: URL) { self.script = script }

    func session(readTimeout: Duration = .seconds(30)) -> AdminSyncSession {
        sessions += 1
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        return AdminSyncSession(scriptURL: script, configuration: config, readTimeout: readTimeout) { [self] view, url in
            opened.append(url)
            let js = url.fragment?.contains("sys-client-version") == true
            let content: String
            if mode == .login { content = "<input type='password' placeholder='登录'>" }
            else if mode == .expired && !js { content = "<p>登录已失效</p>" }
            else if mode == .denied && !js { content = "<p>无操作权限</p>" }
            else if mode == .wrongPage { content = "<p>暂无记录</p>" }
            else if js {
                let row = "<tr><td>https://version.adspower.net/software/lib_production/v2.9.1.9_main.min.js1234567890abcdef1234567890abcdef</td></tr>"
                if mode == .delayed {
                    content = "<table></table><script>setTimeout(() => document.querySelector('table').innerHTML = '\(row)', 450)</script>"
                } else { content = "<table>\(row)</table>" }
            }
            else {
                let rows = ["linux_x64","x64","arm64","mac","x86"].map {
                    "<tr><td>10</td><td>chrome</td><td>158</td><td>\($0)</td><td>20261124</td><td><button onclick=\"edit('\($0)')\">编辑</button></td></tr>"
                }.joined()
                let alternate = mode == .newer ? rows.replacingOccurrences(of: ">158<", with: ">159<") : ""
                let delayed = mode == .delayed
                content = """
                    <table><tbody id="rows"></tbody></table>
                    <template id="template"><table><tbody>\(alternate)\(rows)</tbody></table></template>
                    <script>
                    const paint = callback => {
                        if (\(delayed)) setTimeout(() => requestAnimationFrame(() => requestAnimationFrame(callback)), 400);
                        else callback();
                    };
                    paint(() => document.querySelector('#rows').replaceChildren(
                        ...document.querySelector('#template').content.querySelectorAll('tr')));
                    function edit(p) {
                        let div = document.createElement('div');
                        div.setAttribute('role','dialog');
                        div.innerHTML = '<span>下载链接 https://version.adspower.net/software/browsers/chrome/158/20261124/' + p + '.zip</span><input placeholder="MD5" readonly value="1234567890abcdef1234567890abcdef"><button onclick="this.parentNode.remove()">取消</button>';
                        paint(() => document.body.append(div));
                    }
                    </script>
                    """
            }
            let head = "<meta http-equiv=\"Content-Security-Policy\" content=\"default-src 'none'; script-src 'unsafe-inline'\">"
            view.loadHTMLString(head + content, baseURL: url)
        }
    }
}

@main
struct ShellWebCheck {
    @MainActor static func main() throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let assets = URL(fileURLWithPath: CommandLine.arguments[1])
        let output = URL(fileURLWithPath: CommandLine.arguments[2])
        let archiveRoot = FileManager.default.temporaryDirectory.appendingPathComponent("ads-shell-web-\(UUID())")
        let library = LocalBuildModel(defaults: UserDefaults(suiteName: UUID().uuidString)!, archiveRoot: archiveRoot)
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        let admin = OfflineAdmin(script: URL(fileURLWithPath: CommandLine.arguments[3]))
        let model = ShellPackModel(defaults: defaults, makeAdmin: { admin.session() })
        // The fixtures only drive UI state. No authentication, packaging or notarization.
        model.form = ShellTask()
        model.form.project = "/Users/example/Desktop/code/mix_application"
        model.form.ref = "refs/heads/tzj_version_nov"
        model.form.version = "8.12.23"
        model.form.key = "20261124"
        model.source = ShellSource(current: model.form.ref, branch: "tzj_version_nov", sha: "8cca967f58",
            kernel: "158", key: model.form.key, client: "2.9.1.4", version: model.form.version,
            electron: "43.8.6", branches: [model.form.ref, "refs/remotes/origin/main"], dirty: false)
        model.log = "tzj_version_nov · 8cca967f58 · Electron 43.8.6"
        model.phase = "已读取项目"
        model.history = []
        let bridge = ShellWebBridge(model: model, library: library)
        let view = bridge.makeWebView(assets: assets)
        let recorder = MenuCommandRecorder(bridge)
        view.configuration.userContentController.removeScriptMessageHandler(forName: "adswork")
        view.configuration.userContentController.add(recorder, name: "adswork")
        let window = NSWindow(contentRect: NSRect(x: 40, y: 40, width: 1100, height: 810),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.title = "壳打包 · 离线检查"
        window.contentView = view
        window.orderBack(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 75) { print("验证超时"); Darwin.exit(1) }
        Task { @MainActor in
            var checks = 0
            func check(_ ok: Bool, _ message: String) throws {
                if !ok { throw LocalBuildError.message(message) }
                checks += 1
            }
            @MainActor func js(_ script: String) async throws -> Bool {
                try await view.evaluateJavaScript(script) as? Bool == true
            }
            @MainActor func wait(_ script: String) async throws {
                for _ in 0..<100 {
                    if (try? await js(script)) == true { checks += 1; return }
                    try await Task.sleep(nanoseconds: 60_000_000)
                }
                throw LocalBuildError.message("等待超时 \(script)")
            }
            @MainActor func screen(_ width: Int, _ height: Int, _ filename: String) async throws {
                window.setContentSize(NSSize(width: width, height: height))
                try await Task.sleep(nanoseconds: 350_000_000)
                _ = try await js("document.getAnimations().filter(a => Number.isFinite(a.effect.getComputedTiming().endTime)).forEach(a => a.finish())")
                let image = try await view.takeSnapshot(configuration: WKSnapshotConfiguration())
                if let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff),
                   let png = bitmap.representation(using: .png, properties: [:]) {
                    try png.write(to: output.appendingPathComponent(filename + ".png"))
                }
                let overflow = try await view.evaluateJavaScript("""
                  [...document.querySelectorAll('fieldset,.shell-field,.field-controls')].filter(n => n.scrollWidth > n.clientWidth + 1)
                    .map(n => [n.tagName, n.className, n.clientWidth, n.scrollWidth, n.closest('details')?.id].join(' ')).join(',')
                  """)
                if let text = overflow as? String, !text.isEmpty { print("布局检查 \(width) \(text)") }
                try check(try await js("document.documentElement.scrollWidth <= innerWidth && [...document.querySelectorAll('fieldset,.shell-field,.field-controls')].every(n=>n.scrollWidth <= n.clientWidth + 1)"), "横向溢出 \(width)")
                try check(try await js("[...document.querySelectorAll('svg.icon')].filter(s=>s.getClientRects().length).every(s=>s.querySelector('use').getBBox().width>0)"), "图标渲染 \(width)")
            }
            @MainActor func checkShellLayout(width: Int, height: Int) async throws {
                window.setContentSize(NSSize(width: width, height: height))
                try await wait("innerWidth === \(width) && innerHeight === \(height)")
                let folds = ["#shellProjectFold", "#customResources", "#shellLogFold"]
                for selector in folds {
                    let fold = "el('\(selector)')"
                    let summary = selector == "#customResources" ? fold : "\(fold).querySelector('summary')"
                    let position = "(()=>{const r=\(summary).getBoundingClientRect();return [r.left,r.top+scrollY]})()"
                    let closed = try await view.evaluateJavaScript(position) as? [Double]
                    _ = try await js("\(summary).click()")
                    try await wait("\(summary).getAttribute('aria-expanded') === 'true' && !\(fold).getAnimations().some(a=>a.playState==='running')")
                    try check(try await view.evaluateJavaScript(position) as? [Double] == closed,
                              "折叠标题原地展开 \(selector) \(width)")
                }
                let edges = try await view.evaluateJavaScript("""
                    (() => {
                        const edge = (selectors, side) => selectors.map(s => {
                          const r = el(s)?.getBoundingClientRect();
                          return r?.width ? r[side] : -1;
                        });
                        const cards = ['[aria-labelledby=projectTitle] fieldset', '.resources-card',
                                       '[aria-labelledby=buildTitle] fieldset', '#shellLogFold'];
                        return {
                            cardsLeft: edge(cards, 'left'), cardsRight: edge(cards, 'right'),
                            labels: edge(['label[for=branch]', '#architectureLabel', '#signingLabel', '#shellProjectFold .project-caption', 'label[for=key]', '#log'], 'left'),
                            fields: edge(['#branch','#shellProjectFold .disclosure-inline','#project','#jsSummary','#kernelSummary','#key','.architecture-options','[data-group=official]'], 'left'),
                            choices: edge(['.architecture-options', '[data-group=official]'], 'right'),
                            buildRow: edge(['[data-group=official]', '#moreBuild', '[data-action=build]'], 'top'),
                            controlHeights: edge(['.architecture-options', '[data-group=official]', '#moreBuild', '[data-action=build]'], 'height'),
                            actions: edge(['#bumpVersion','[data-action=sync]','[data-action=build]'], 'right')
                        };
                    })()
                    """) as? [String: [Double]] ?? [:]
                try check(edges.count == 8, "几何测量完整")
                for (name, values) in edges {
                    try check(values.allSatisfy { $0 >= 0 } && (values.max() ?? 0) - (values.min() ?? 0) <= 1,
                              "壳打包\(name)未对齐 \(width)×\(height)：\(values)")
                }
                for selector in folds.reversed() {
                    let summary = selector == "#customResources" ? selector : "\(selector) summary"
                    let region = selector == "#customResources" ? ".resources-card" : selector
                    _ = try await js("el('\(summary)').click()")
                    try await wait("el('\(summary)').getAttribute('aria-expanded') === 'false' && !el('\(region)').getAnimations({subtree:true}).some(a=>a.playState==='running')")
                }
                _ = try await js("el('#moreBuild').scrollIntoView({block:'center'})")
                let coordinates = """
                    ['#moreBuild','[data-action=build]','#shellLogFold'].flatMap(s => {
                        const r = el(s).getBoundingClientRect(); return [r.x,r.y,r.width,r.height];
                    })
                    """
                let before = try await view.evaluateJavaScript(coordinates) as? [Double] ?? []
                _ = try await js("el('#moreBuild').click()")
                try await wait("!el('#buildMenu').hidden && el('#moreBuild').getAttribute('aria-expanded')==='true'")
                try check(try await view.evaluateJavaScript(coordinates) as? [Double] == before,
                          "更多操作展开时触发按钮、一键打包与日志均保持原位 \(width)")
                try check(try await js("""
                    [...el('#buildMenu').querySelectorAll('button')].every(b=>{
                        const r=b.getBoundingClientRect();
                        return r.width>0 && r.height>0 && b.contains(document.elementFromPoint(r.x+r.width/2,r.y+r.height/2));
                    }) && el('#buildMenu').getBoundingClientRect().right <= innerWidth
                    """), "菜单项在窗口内且能实际点击 \(width)×\(height)")
                _ = try await js("document.activeElement.dispatchEvent(new KeyboardEvent('keydown',{key:'Escape',bubbles:true}))")
                try await wait("el('#buildMenu').hidden && document.activeElement===el('#moreBuild')")
                let after = try await view.evaluateJavaScript(coordinates) as? [Double]
                try check(after == before, "关闭后位置保持 \(width)：\(before) → \(after ?? [])")
            }
            @MainActor func checkMenuCommands() async throws {
                let menu = "el('#buildMenu')"
                let trigger = "el('#moreBuild')"
                @MainActor func press(_ characters: String, code: UInt16) throws {
                    window.makeFirstResponder(view)
                    for type in [NSEvent.EventType.keyDown, .keyUp] {
                        guard let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [],
                            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                            context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false,
                            keyCode: code) else { throw LocalBuildError.message("无法生成键盘事件") }
                        window.sendEvent(event)
                    }
                }
                func key(_ key: String) -> String {
                    "document.activeElement.dispatchEvent(new KeyboardEvent('keydown',{key:'\(key)',bubbles:true,cancelable:true}))"
                }
                recorder.recording = true
                defer { recorder.recording = false }
                _ = try await js("\(trigger).focus();\(key("ArrowDown"))")
                try await wait("document.activeElement===el('[data-action=check]')")
                _ = try await js(key("ArrowDown"))
                try await wait("document.activeElement===el('[data-action=prepare]')")
                try press("\r", code: 36)
                try await wait("\(menu).hidden && \(trigger).getAttribute('aria-expanded')==='false'")
                _ = try await js("\(trigger).click();el('[data-action=check]').click()")
                try await wait("\(menu).hidden")
                try check(recorder.commands == ["prepare", "check"], "两个选项各发一次对应命令，未触发构建：\(recorder.commands)")
                _ = try await js("\(trigger).click();el('#buildTitle').dispatchEvent(new Event('pointerdown',{bubbles:true}))")
                try await wait("\(menu).hidden")
                _ = try await js("\(trigger).click()")
                try press("\t", code: 48)
                try await wait("\(menu).hidden && !\(menu).contains(document.activeElement)")
                _ = try await js("\(trigger).click()")
                try await wait("!\(menu).hidden")
                model.busy = true
                try await wait("\(menu).hidden && \(trigger).matches(':disabled')")
                _ = try await js("\(trigger).click()")
                try check(try await js("\(menu).hidden") && recorder.commands.count == 2, "任务运行中无法再开菜单或执行二次操作")
                model.busy = false
                try await wait("!\(trigger).matches(':disabled')")
            }
            do {
                try await wait("document.documentElement.dataset.ready === 'true'")
                _ = try await js("window.el = s=>document.querySelector(s); true")
                try check(try await js("el('#customResources').getAttribute('aria-expanded') === 'false' && !el('#shellProjectFold').open"), "次要配置默认收起")
                _ = try await js("document.querySelector('#bumpVersion').click()")
                try await wait("document.querySelector('#version').value==='8.12.24'")
                try check(model.form.version == "8.12.24", "版本递增写回原生表单")
                model.form.version = "8.12.23"
                try await wait("document.querySelector('#version').value==='8.12.23'")
                try check(view.url == MacWebAssets.shellPage, "页面地址")
                try check(try await js("el('#version').value==='8.12.23' && el('#key').value==='20261124' && el('#jsAccess').textContent.includes('未检查')"), "初始版本与登录状态")
                try check(try await js("!el('.version-warning') && el('#jsSummary').textContent.includes('待同步')"), "未同步时不误报")
                try check(try await js("!el('#buildPreparation').hidden && el('#buildPreparation').textContent.includes('正式版 JS 和 Chrome 内核')"), "待同步时在打包入口说明下一步")
                try check(try await js("el('#buildOutput').hidden"), "尚无产物时隐藏输出入口")
                model.output = "/Work/out/fixture-release"
                try await wait("!el('#buildOutput').hidden && el('#outputName').textContent === 'fixture-release'")
                try check(try await js("el('#outputCaption').textContent === '未完成的输出' && !el('[data-action=open]').disabled && !el('#shellLogFold').open"), "部分产物在日志收起时也可打开，并标明未完成")
                model.output = ""
                try await wait("el('#buildOutput').hidden")
                model.form.catalog.js = ClientAsset(version: "2.9.1.8", url: "", md5: "")
                model.form.catalog.kernels = [KernelAsset(platform: "mac", version: "158", url: "", md5: "", date: "20261124")]
                model.form.kernel = "158"
                model.form.catalog.jsDate = .now
                model.form.catalog.kernelDate = .now
                model.jsAccess = .read(.now)
                model.kernelAccess = .read(.now)
                try await wait("el('#kernelSummary strong').textContent === '最新 Chrome 待同步' && el('#kernelSummary').textContent.includes('上次清单 158')")
                try check(model.requiredCatalogRefresh == .kernel, "双架构缺 arm64 时界面和构建都等待内核同步")
                model.form.catalog.kernels.append(KernelAsset(platform: "arm64", version: "158", url: "", md5: "", date: "20261124"))
                try await wait("el('#jsSummary .version-warning')?.textContent === '版本不一致' && el('#kernelSummary strong').textContent === '本次使用 Chrome 158'")
                try check(try await js("el('#jsSummary').firstElementChild.textContent === '本次使用正式版 JS 2.9.1.8' && el('#jsSummary').children[1].textContent === '分支内置 2.9.1.4' && !el('[data-action=build]').disabled"), "JS 差异保留两个版本号，不阻断构建")
                try check(try await js("el('#kernelSummary').textContent === '本次使用 Chrome 158'"), "相同内核只显示最终版本一次")
                model.form.allPlatforms = true
                try await wait("el('#kernelSummary strong').textContent === '最新 Chrome 待同步'")
                try check(model.requiredCatalogRefresh == .kernel && !model.needsLatestJS, "五平台缺资源时仅需重新读取内核")
                model.form.allPlatforms = false
                model.jsAccess = .unknown
                model.form.catalog.kernelDate = nil
                try await wait("el('#jsSummary strong').textContent === '正式版 JS 待同步' && el('#kernelSummary strong').textContent === '最新 Chrome 待同步'")
                try check(try await js("el('#jsSummary').textContent.includes('上次清单 2.9.1.8') && !el('.version-warning')"), "过期或指定版本缓存只作为上次记录")
                model.jsAccess = .read(.now)
                model.form.catalog.kernelDate = .now
                try await wait("!!el('#jsSummary .version-warning') && el('#kernelSummary').textContent === '本次使用 Chrome 158'")
                try await screen(1100, 810, "shell")
                for (width,height) in [(1100,810), (680,810), (960,610)] {
                    try await checkShellLayout(width: width, height: height)
                }
                try await checkMenuCommands()
                _ = try await js("window.scrollTo(0,0)")
                model.form.catalog.kernels.append(KernelAsset(platform: "mac", version: "159", url: "", md5: "", date: "20261201"))
                model.form.catalog.kernels.append(KernelAsset(platform: "arm64", version: "159", url: "", md5: "", date: "20261201"))
                try await wait("document.querySelectorAll('.version-warning').length===2 && el('#kernelSummary').textContent.includes('159')")
                try await screen(960, 610, "narrow")
                let primaryBounds = try await view.evaluateJavaScript("Math.round(el('[data-action=build]').getBoundingClientRect().bottom) + '/' + innerHeight")
                print("小窗口主要操作位置 \(primaryBounds ?? "")")
                try check(try await js("el('[data-action=build]').getBoundingClientRect().bottom <= innerHeight"), "默认紧凑窗口的一键打包可直接点击")
                model.form.catalog.js = ClientAsset(version: "v2.9.1.4", url: "", md5: "")
                try await wait("!el('#jsSummary .version-warning') && !!el('#kernelSummary .version-warning')")
                try check(try await js("el('#jsSummary').textContent === '本次使用正式版 JS 2.9.1.4'"), "版本前缀统一后隐藏重复的分支版本")
                _ = try await js("el('#customResources').click()")
                try await wait("el('#customResources').getAttribute('aria-expanded') === 'true' && !el('[data-group=jsMode]').hidden")
                _ = try await js("el('[data-value=chosen]').click()")
                try await wait("!el('#kernel').hidden && !el('.version-warning')")
                _ = try await js("el('#kernelPicker').scrollIntoView({block:'center'});el('#kernelPicker').click()")
                try await wait("!el('#kernelMenu').hidden && el('#kernelMenu [role=option][aria-selected=true]')?.textContent.includes('158')")
                _ = try await js("[...el('#kernelMenu').querySelectorAll('[role=option]')].find(item=>item.textContent.includes('159')).click()")
                try await wait("!!el('#kernelSummary .version-warning') && el('#kernelSummary strong').textContent === '本次使用指定版本 Chrome 159'")
                try check(model.selectedKernel == "159", "内核下拉选择更新原生打包配置")
                _ = try await js("el('[data-group=kernelMode] [data-value=current]').click()")
                try await wait("!el('.version-warning')")
                model.form.catalog.js = ClientAsset(version: "2.9.1.8", url: "", md5: "")
                _ = try await js("el('[data-value=catalog]').click()")
                try await wait("!!el('#jsSummary .version-warning') && el('#jsSummary strong').textContent === '本次使用清单 JS 2.9.1.8'")
                _ = try await js("el('[data-group=jsMode] [data-value=current]').click()")
                try await wait("!el('.version-warning')")
                try check(try await js("el('#jsSummary').textContent === '本次沿用分支 JS 2.9.1.4' && el('#kernelSummary').textContent === '本次沿用本机 Chrome 158'"), "沿用分支和本机时显示各自来源")
                _ = try await js("el('#branch').click();el('#search').value='origin';el('#search').dispatchEvent(new Event('input'))")
                try check(try await js("el('#branches').open && el('#results').children.length===1 && el('#results').textContent==='origin/main'"), "分支搜索")
                _ = try await js("el('#branches').close();el('#showHistory').click()")
                try check(try await js("el('#history').open && !el('#noHistory').hidden"), "历史弹窗")
                try check(try await js("document.activeElement===el('#historyTitle') && getComputedStyle(el('#history .dialog-close')).outlineStyle==='none'"), "打包历史打开时关闭按钮无焦点框")
                _ = try await js("el('#history .dialog-close').click()")
                try await wait("!el('#history').open && document.activeElement===el('#showHistory')")
                _ = try await js("el('[data-value=local]').click()")
                try await wait("!el('#localRow').hidden && !el('.version-warning') && el('#jsSummary').textContent === '请选择本地 JS 文件'")
                try check(try await js("el('#jsRecordsPicker').matches(':disabled') && el('#jsRecordsMenu').hidden"), "没有可选的本地 JS 历史时禁用下拉")
                let localJS = output.appendingPathComponent("main.min.js")
                try "/*! AdsPower v2.9.1.8 */".write(to: localJS, atomically: true, encoding: .utf8)
                let fixture = try library.store.archive(localJS, filename: "v2.9.1.8_main.min.js", sourceKind: .build, note: "历史选择验证")
                library.settings = LocalBuildSettings(projectPath: archiveRoot.path, libraryPath: archiveRoot.path)
                library.refresh()
                try await wait("!el('#jsRecordsPicker').disabled")
                _ = try await js("el('#jsRecordsPicker').scrollIntoView({block:'center'});el('#jsRecordsPicker').click()")
                try await wait("!el('#jsRecordsMenu').hidden && !!el('#jsRecordsMenu [data-value=\"\(fixture.id.uuidString)\"]')")
                _ = try await js("el('#jsRecordsMenu [data-value=\"\(fixture.id.uuidString)\"]').click()")
                try await wait("!!el('#jsSummary .version-warning') && el('#jsSummary strong').textContent === '本次使用本地 JS 2.9.1.8'")
                try check(model.form.jsFile == library.store.file(for: fixture).path, "JS 历史菜单将所选记录对应文件交给原生构建")
                try check(try await js("el('#jsRecords').value === '' && el('#jsRecordsPicker').textContent.includes('JS 历史')"), "历史回填后入口可再次选择")
                let unknown = output.appendingPathComponent("unknown.js")
                try "/* no version */".write(to: unknown, atomically: true, encoding: .utf8)
                model.useLocalJS(unknown)
                try await wait("!el('#jsSummary .version-warning') && el('#jsSummary').textContent.includes('未识别')")
                model.form.catalog.kernels = [KernelAsset(platform: "mac", version: "158", url: "", md5: "", date: "20261124")]
                model.form.kernel = "158"
                model.jsAccess = .login
                model.kernelAccess = .denied
                _ = try await js("el('[data-value=chosen]').click()")
                try await wait("!el('#kernel').hidden && el('#jsAccess').textContent.includes('需要登录') && el('#kernelAccess').textContent.includes('权限不足')")
                try check(try await js("el('#jsAccess').dataset.tone === 'warning' && el('#kernelAccess').dataset.tone === 'failure'"), "待登录与无权限使用不同反馈")
                try await screen(960, 1060, "local")
                _ = try await js("el('[data-value=catalog]').click();el('[data-group=architecture] [data-value=intel]').click()")
                try await wait("el('#localRow').hidden && el('[data-group=architecture] [data-value=intel]').getAttribute('aria-checked') === 'true'")
                try check(model.targets == ["mac"], "双架构一次点击切换到 Intel")
                _ = try await js("""
                    el('[data-group=architecture] [data-value=arm64]').click();
                    el('[data-group=allPlatforms] [data-value=true]').click();
                    el('[data-group=official] [data-value=true]').click();
                    """)
                try await wait("!el('[data-action=build]').disabled && el('#signHint').textContent.includes('公证并校验')")
                _ = try await js("for(const [id,v] of [['#version','8.12.24'],['#key','20261211']]){el(id).value=v;el(id).dispatchEvent(new Event('input'))}")
                try await Task.sleep(nanoseconds: 200_000_000)
                try check(model.form.version == "8.12.24" && model.form.key == "20261211" && model.form.allPlatforms && model.targets == ["arm64"], "表单回写")
                _ = try await js("el('[data-action=autoKey]').click()")
                try await wait("el('#key').value==='20261124'")
                try check(model.form.official && model.form.jsMode == "catalog" && model.form.kernelMode == "chosen", "签名与资源选项")
                _ = try await js("el('[data-action=build]').click()")
                try await Task.sleep(nanoseconds: 200_000_000)
                try check(model.showConfirmation && !model.busy, "正式包停在原生公证确认")
                model.showConfirmation = false
                model.architecture = .both
                model.form.allPlatforms = false
                model.form.kernelMode = "latest"
                model.form.jsMode = "latest"
                model.jsAccess = .unknown
                model.kernelAccess = .unknown
                try await wait("""
                    el('[data-group=allPlatforms] [data-value=false]').getAttribute('aria-checked') === 'true' &&
                    el('[data-group=architecture] [data-value=both]').getAttribute('aria-checked') === 'true'
                    """)
                try check(try await js("el('#prepareBuildLabel').textContent==='仅导出资源' && el('#checkBuildHint').textContent.includes('签名证书')"), "构建操作提示")
                admin.mode = .delayed
                var openedAdmin = false
                let visibility = model.$showAdmin.sink { if $0 { openedAdmin = true } }
                let originalCatalog = model.form.catalog
                let savedBeforeSync = defaults.data(forKey: "shell.catalog")
                _ = try await js("el('[data-action=sync]').click()")
                try await wait("!el('#syncStatus').hidden && !el('[data-action=cancelSync]').disabled && el('#syncProgress').max===5")
                try check(try await js("el('#moreBuild').matches(':disabled') && el('#buildMenu').hidden"), "资源同步中不显示可执行的构建菜单")
                try check(try await js("""
                    el('#kernelAccess').textContent.includes('等待检查') && el('.advanced-actions').hidden &&
                    [el('#manualAdmin'), el('[data-action=showAdmin]')].filter(b => b.getClientRects().length).length === 1 &&
                    !el('[data-action=showAdmin]').matches(':disabled') && el('[data-action=showAdmin]').getClientRects().length > 0
                    """), "读取 JS 时内核等待，展开的资源设置与同步进度只有一个可用的查看后台入口")
                let backgroundWindow = model.admin?.browser.window
                try check(model.isSyncing && !model.showAdmin && backgroundWindow?.alphaValue == 0 &&
                          backgroundWindow?.isKeyWindow == false && backgroundWindow?.ignoresMouseEvents == true,
                          "后台渲染窗口透明且不获取键盘或鼠标")
                try check((try? bridge.handle("edit", args: ["field":"key", "value":"20261112"])) == nil, "同步期间锁定配置")
                try check((try? bridge.handle("sync", args:[:])) == nil && admin.sessions == 1, "禁止重复同步")
                try await wait("el('#syncProgress').value === 1 && el('#syncMessage').textContent.includes('Chrome')")
                try await wait("""
                    !el('#syncLead').hidden && el('#syncCount').textContent.includes('1 / 5') &&
                    el('#jsAccess').textContent.includes('待保存') && el('#jsSummary').textContent.includes('本轮已读取正式版 JS 2.9.1.9') &&
                    el('#kernelAccess').textContent.includes('检查中') && !el('#kernelSummary').textContent.includes('本轮已找到')
                    """)
                try check(!model.jsAccess.recentlyRead && model.form.catalog.js?.version == originalCatalog.js?.version &&
                          model.form.catalog.jsDate == originalCatalog.jsDate &&
                          defaults.data(forKey: "shell.catalog") == savedBeforeSync,
                          "查找内核期间，已读 JS 尚未替换上次保存的清单")
                try await wait("el('#syncProgress').value >= 2 && el('#kernelSummary').textContent.includes('本轮已找到 Chrome 158')")
                try await screen(1100, 900, "sync")
                try await wait("el('#syncStatus').hidden && el('#phase').textContent==='已同步资源'")
                try check(try await js("!el('#syncTime').hidden && el('#syncTime').textContent.includes('清单已保存') && !el('#jsSummary').textContent.includes('本轮')"),
                          "完整保存后进度收起并显示最终清单")
                visibility.cancel()
                try check(!openedAdmin && admin.sessions == 1 && backgroundWindow?.isVisible == false,
                          "延迟两帧渲染列表和编辑框时，后台独立完成并关闭宿主")
                admin.mode = .ready
                try check(try await js("el('#phase').dataset.tone === 'success'"), "资源同步成功状态")
                try check(model.form.catalog.js?.version == "2.9.1.9" && model.form.catalog.kernels.map(\.platform) == ["arm64","mac"], "仅同步 Mac 双架构")
                try check(model.syncDone == 5 && model.log.contains("Mac Intel") && !model.log.contains("1234567890abcdef") && !model.log.contains("https://"), "进度与脱敏日志")
                try await screen(960, 900, "synced")
                model.form.allPlatforms = true
                model.start("build")
                try check(model.isSyncing && !model.showConfirmation && model.syncTotal == 7, "缓存只有 Mac 时补读五个平台")
                try await wait("el('#syncProgress').value>=1 && el('#syncProgress').max===7")
                model.shellVisible = false
                try await wait("el('#phase').textContent==='同步完成，等待继续'")
                try check(try await js("el('#phase').dataset.tone === 'warning'"), "暂停等待人工确认状态")
                try check(model.resumeOnReturn == "build" && !model.showConfirmation && model.form.catalog.kernels.count == 5, "切换 Tab 后完成同步，等待回到壳打包")
                model.otherTaskActive = { true }
                model.returnToShell()
                try check(model.resumeOnReturn == "build" && !model.showConfirmation, "另一个工作区运行时保留公证确认请求")
                model.otherTaskActive = { false }
                model.returnToShell()
                try check(model.showConfirmation && !model.busy, "自动续跑仍需公证确认")
                model.showConfirmation = false
                model.form.allPlatforms = false
                model.architecture = .intel
                admin.mode = .login
                model.refresh()
                try await wait("el('[data-action=showAdmin]').textContent==='继续登录'")
                try check(model.showAdmin && model.isSyncing, "需要登录才自动弹窗")
                try check(try await js("el('#syncLead').hidden && el('#syncStatus').dataset.tone==='warning' && el('#syncMessage').textContent.includes('登录')"),
                          "等待登录时停止活动提示、保留具体原因")
                guard let loginSession = model.admin else { throw LocalBuildError.message("登录时缺少后台会话") }
                let preview = NSPanel(contentRect: window.frame, styleMask: [.borderless, .nonactivatingPanel],
                                      backing: .buffered, defer: false)
                let previewContent = NSView(frame: NSRect(origin: .zero, size: preview.frame.size))
                preview.contentView = previewContent
                preview.orderBack(nil)
                loginSession.present(in: previewContent)
                try check(loginSession.browser.window === preview, "查看后台使用同一同步页面")
                model.showAdmin = false
                preview.orderOut(nil)
                model.adminDismissed()
                try check(model.isSyncing && model.admin === loginSession && loginSession.browser.window !== preview &&
                          loginSession.browser.window?.alphaValue == 0, "收起登录窗口后同一页面继续在透明宿主中运行")
                _ = try await js("el('[data-action=showAdmin]').click()")
                try await Task.sleep(nanoseconds: 150_000_000)
                try check(model.showAdmin, "可以主动重新打开登录窗口")
                preview.orderBack(nil)
                loginSession.present(in: previewContent)
                model.showAdmin = false
                preview.orderOut(nil)
                model.adminDismissed()
                admin.mode = .delayed
                loginSession.open(.js)
                try await wait("el('#syncStatus').hidden && el('#phase').textContent==='已同步资源'")
                try check(model.form.catalog.kernels.map(\.platform) == ["mac"] && !model.waitingForLogin && model.syncTask == nil, "登录自动续读选中架构")
                let saved = defaults.data(forKey: "shell.catalog")
                admin.mode = .expired
                model.refresh(.both, then: "build")
                try await wait("el('#kernelAccess').textContent.includes('登录已失效')")
                try check(model.showAdmin && model.syncDone == 1, "中途过期保留进度")
                _ = try await js("el('[data-action=cancelSync]').click()")
                try await wait("el('#phase').textContent==='已取消同步' && el('#syncStatus').hidden")
                try check(try await js("el('#phase').dataset.tone === 'cancelled'"), "取消后不沿用之前的成功状态")
                try check(!model.showAdmin && model.pendingAction == nil && !model.showConfirmation && saved == defaults.data(forKey: "shell.catalog"), "取消清理续跑且清单未被部分覆盖")
                admin.mode = .denied
                model.refresh()
                try await wait("!el('[data-action=retrySync]').hidden && el('#syncMessage').textContent.includes('权限')")
                try check(!model.isSyncing && !model.showAdmin && saved == defaults.data(forKey:"shell.catalog"), "失败保留上一次完整清单")
                try check(try await js("el('#syncLead').hidden && !el('#jsSummary').textContent.includes('本轮') && !el('#jsAccess').textContent.includes('待保存')"),
                          "失败后停止活动并撤下本轮暂存版本")
                try await screen(960, 850, "denied")
                admin.mode = .ready
                _ = try await js("el('[data-action=retrySync]').click()")
                try await wait("el('#phase').textContent==='已同步资源' && el('#syncStatus').hidden")
                try check(!model.syncFailure && !model.showConfirmation, "重试仅同步资源")
                _ = try await js("el('[data-action=showAdmin]').click()")
                try await Task.sleep(nanoseconds: 180_000_000)
                try check(model.showAdmin && !model.isSyncing, "主动查看后台")
                model.readVisiblePage("158")
                try await wait("el('#phase').textContent==='已同步资源' && el('[data-value=chosen]').getAttribute('aria-selected')==='true'")
                try check(model.selectedKernel == "158" && !model.showAdmin, "指定版本读取完成")
                model.adminDismissed()
                admin.mode = .denied
                model.refresh(.kernel, requested: "158")
                try await wait("!el('[data-action=retrySync]').hidden && el('#kernelAccess').textContent.includes('权限')")
                admin.mode = .newer
                _ = try await js("el('[data-action=retrySync]').click()")
                try await wait("el('#phase').textContent==='已同步资源' && el('#syncStatus').hidden")
                try check(model.requestedChrome == "158" && model.form.catalog.kernelDate == nil && model.form.kernel == "158", "指定内核失败重试不被最新版本替换")
                model.form.kernelMode = "latest"
                model.start("build")
                try check(model.isSyncing && !model.showConfirmation, "指定版本缓存不能用于跳过最新检查")
                model.cancelSync()
                admin.mode = .wrongPage
                model.refresh()
                try await wait("!el('#syncStatus').hidden")
                let cancelledWindow = model.admin?.browser.window
                let second = ShellWebBridge(model: model, library: library)
                second.detach()
                try check(model.isSyncing, "界面解绑不会取消同步")
                model.cancelSync()
                try await Task.sleep(nanoseconds: 350_000_000)
                try check(!model.isSyncing && model.admin == nil && model.phase == "已取消同步" && cancelledWindow?.isVisible == false, "取消后关闭后台宿主且无延迟回写")
                let stalledScript = archiveRoot.appendingPathComponent("stalled.js")
                try "return await new Promise(resolve => { globalThis.releaseFixture = resolve; });"
                    .write(to: stalledScript, atomically: true, encoding: .utf8)
                let stalled = OfflineAdmin(script: stalledScript).session(readTimeout: .seconds(2))
                let started = ContinuousClock.now
                var stalledError: Error?
                do { _ = try await stalled.read(String.self, page: .js) { _ in } }
                catch { stalledError = error }
                let elapsed = started.duration(to: .now)
                stalled.stop()
                try check(stalledError != nil && elapsed >= .seconds(1) && elapsed < .seconds(5),
                          "网页 Promise 没有返回时由原生截止时间结束读取")
                model.busy = true
                try await wait("el('fieldset').disabled && !el('[data-action=cancel]').hidden")
                try check((try? bridge.handle("edit", args: ["field": "official", "value": "false"])) == nil, "运行时拒绝修改")
                model.busy = false
                try check((try? bridge.handle("edit", args: ["field": "project", "value": "/tmp"])) == nil, "禁止网页指定本地路径")
                try check((try? bridge.handle("branch", args: ["ref": "--help"])) == nil, "拒绝未知分支")
                try check((try? bridge.handle("exec", args: [:])) == nil, "无任意命令接口")
                try check((try? bridge.handle("open", args: ["id": "/tmp"])) == nil, "只能打开已知记录")
                model.failed = false
                try await wait("el('#phase').dataset.tone !== 'failure'")
                _ = try await js("if(!el('#shellLogFold').open) el('#shellLogFold summary').click()")
                try await wait("el('#shellLogFold').open && !el('#shellLogFold').getAnimations().some(a=>a.playState==='running')")
                try check(try await js("""
                    (() => {
                        const fold = el('#shellLogFold');
                        fold.querySelector('summary').click();
                        if (document.hidden || matchMedia('(prefers-reduced-motion: reduce)').matches) return !fold.open && fold.dataset.expanded === 'false';
                        const closing = fold.getAnimations();
                        closing.forEach(a => a.pause());
                        return closing.length > 0 && fold.open && fold.dataset.expanded === 'false';
                    })()
                    """), "用户正在收起执行日志")
                model.fail("离线用例：日志收起时任务失败")
                try await wait("el('#log').textContent.includes('日志收起时任务失败')")
                _ = try await js("el('#shellLogFold').getAnimations({subtree:true}).forEach(a=>a.finish())")
                try await wait("el('#shellLogFold').open && el('#shellLogFold').dataset.expanded === 'true' && el('#log').getBoundingClientRect().height > 0")
                try FileManager.default.removeItem(at: archiveRoot)
                print("壳打包 WebKit 检查通过，共 \(checks) 项")
                bridge.detach()
                window.orderOut(nil)
                Darwin.exit(0)
            } catch {
                print("阶段", model.phase, model.syncMessage, model.log)
                if let browser = model.admin?.browser {
                    print("离线页面", (try? await browser.evaluateJavaScript("[location.origin,location.pathname,location.hash,document.querySelectorAll('tr').length,document.body.getBoundingClientRect().width]")) ?? "no document")
                }
                print("FAIL after \(checks): \(error.localizedDescription)")
                if let errorText = try? await view.evaluateJavaScript("document.querySelector('#toast')?.textContent") { print(errorText) }
                Darwin.exit(1)
            }
        }
        app.run()
    }
}
