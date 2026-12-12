import AppKit
import Foundation

enum AdminAccess: Equatable {
    case unknown, checking, login, expired, denied, offline, unavailable
    case read(Date)

    var label: String {
        switch self {
        case .unknown: return "未检查"
        case .checking: return "检查中"
        case .login: return "需要登录"
        case .expired: return "登录已失效"
        case .denied: return "权限不足"
        case .offline: return "连接失败"
        case .unavailable: return "未读到版本"
        case .read(let date): return "已读取 " + date.formatted(date:.omitted,time:.shortened)
        }
    }

    var recentlyRead: Bool {
        if case let .read(date) = self { return (0...180).contains(-date.timeIntervalSinceNow) }
        return false
    }
}

struct ShellSource: Decodable {
    let current, branch, sha, kernel, key, client, version, electron: String
    let branches: [String]
    var tracking: String? = nil
    let dirty: Bool
}

struct ClientAsset: Codable {
    let version, url, md5: String
}

struct KernelAsset: Codable {
    let platform, version, url, md5, date: String
}

struct ShellCatalog: Codable {
    var js: ClientAsset?
    var kernels: [KernelAsset] = []
    var jsDate: Date?
    var kernelDate: Date?

    var versions: [String] {
        Set(kernels.map(\.version)).sorted { $0.compare($1, options: .numeric) == .orderedDescending }
    }
}

struct ShellTask: Encodable {
    var project = ""
    var ref = ""
    var sha = ""
    var action = "inspect"
    var fetch = false
    var targets = [String]()
    var version = ""
    var official = false
    var allPlatforms = false
    var jsMode = "latest"
    var jsFile = ""
    var kernelMode = "latest"
    var kernel = ""
    var key = ""
    var catalog = ShellCatalog()
    var work = ""
    var output = ""
    var cache = ""
    var result = ""
}

struct ShellHistory: Codable, Identifiable {
    let id: UUID
    let title, detail, output: String
    let date: Date
}

enum ShellArchitecture: String {
    case arm64, intel, both

    var targets: [String] {
        switch self {
        case .arm64: return ["arm64"]
        case .intel: return ["mac"]
        case .both: return ["arm64", "mac"]
        }
    }
}

@MainActor
final class ShellPackModel: ObservableObject {
    @Published var form = ShellTask()
    @Published var source: ShellSource?
    @Published private(set) var localJSVersion = ""
    @Published var architecture = ShellArchitecture.both
    @Published var busy = false
    enum Outcome: String { case idle, success, cancelled }
    @Published var outcome = Outcome.idle
    @Published var phase = "等待操作"
    @Published var log = ""
    @Published var failed = false
    @Published var output = ""
    @Published var history: [ShellHistory] = []
    @Published var showAdmin = false
    @Published var showConfirmation = false
    @Published var retryAction: String?
    @Published var syncMessage = ""
    @Published var syncDone = 0
    @Published var syncTotal = 0
    // Versions read by the active sync. The catalog and its freshness change only on commit.
    @Published var syncVersions = (js: "", kernel: "")
    @Published var waitingForLogin = false
    @Published var syncFailure = false
    @Published var isSyncing = false
    @Published var notifyOnSync = false
    var admin: AdminSyncSession?
    var syncTask: Task<Void, Never>?
    var syncGoal = SyncGoal.both
    var requestedChrome = ""
    var failedPage: AdminSyncSession.Page?
    var otherTaskActive: () -> Bool = { false }
    var shouldSyncOnInspect = false
    var shellVisible = true
    var resumeOnReturn: String?
    let makeAdmin: @MainActor () -> AdminSyncSession
    var locked: Bool { busy || isSyncing }
    @Published var jsAccess = AdminAccess.unknown
    @Published var kernelAccess = AdminAccess.unknown
    var previouslyReadAdmin = false
    var pendingAction: String?
    private var token: LocalBuildCancellation?
    let defaults: UserDefaults
    private let files = FileManager.default

    init(defaults: UserDefaults = .standard,
         makeAdmin: @escaping @MainActor () -> AdminSyncSession = { AdminSyncSession() }) {
        self.defaults = defaults
        self.makeAdmin = makeAdmin
        notifyOnSync = defaults.bool(forKey: "shell.notifyOnSync")
        form.project = defaults.string(forKey: "shell.project")
            ?? files.homeDirectoryForCurrentUser.appendingPathComponent("Desktop/code/mix_application").path
        if let data = defaults.data(forKey: "shell.history"),
           let items = try? JSONDecoder().decode([ShellHistory].self, from: data) { history = items }
        if let data = defaults.data(forKey: "shell.catalog"),
           let catalog = try? JSONDecoder().decode(ShellCatalog.self, from: data) { form.catalog = catalog }
    }

    var targets: [String] { architecture.targets }
    var selectedKernel: String {
        switch form.kernelMode {
        case "current": return source?.kernel ?? ""
        case "chosen": return form.kernel
        default: return form.catalog.versions.first ?? ""
        }
    }
    var recommendedKey: String {
        let rows = form.catalog.kernels.filter { $0.version == selectedKernel && targets.contains($0.platform) }
        if form.kernelMode != "current", let date = rows.map(\.date).max() { return date }
        return source?.key ?? ""
    }
    var requiresSelection: Bool {
        source == nil || form.version.isEmpty || locked || otherTaskActive()
    }

    func selectProject() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.title = "选择 mix_application 仓库"
        panel.directoryURL = URL(fileURLWithPath: form.project)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        form.project = url.path
        defaults.set(url.path, forKey: "shell.project")
        form.ref = ""
        source = nil
        inspect()
    }

    func selectJS() {
        let panel = NSOpenPanel()
        panel.title = "选择本次随包的主 JS"
        panel.allowedContentTypes = [.javaScript]
        if panel.runModal() == .OK, let file = panel.url { useLocalJS(file) }
    }

    func useLocalJS(_ file: URL) {
        form.jsFile = file.path
        form.jsMode = "local"
        localJSVersion = ""
        // Archived files are named main.min.js. Match the banner used by pack.cjs, not editable history labels.
        Task {
            let version = await Task.detached(priority: .userInitiated) { () -> String in
                guard let info = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                      info.isRegularFile == true, info.isSymbolicLink != true,
                      let handle = try? FileHandle(forReadingFrom: file) else { return "" }
                defer { try? handle.close() }
                guard let data = try? handle.read(upToCount: 256) else { return "" }
                let header = String(decoding: data, as: UTF8.self)
                guard let match = header.range(of: #"(?i)AdsPower\s+v[\d.]+"#, options: .regularExpression),
                      let start = header[match].firstIndex(where: { $0.isNumber }) else { return "" }
                return String(header[start..<match.upperBound])
            }.value
            if form.jsFile == file.path { localJSVersion = version }
        }
    }

    func inspect(ref: String? = nil, fetch: Bool = false) {
        guard !otherTaskActive(), !locked else { return }
        var request = form
        request.action = "inspect"
        request.ref = ref ?? form.ref
        request.fetch = fetch
        execute(request)
    }

    func updateAccess(js: Bool, state: AdminAccess) {
        if case .read = state { previouslyReadAdmin = true }
        if state == .login || state == .expired {
            jsAccess = state
            kernelAccess = state
        } else if js { jsAccess = state }
        else { kernelAccess = state }
    }

    func setCatalog(_ catalog: ShellCatalog, chosen: String? = nil) {
        let useRecommended = form.key.isEmpty || form.key == recommendedKey
        form.catalog = catalog
        defaults.set(try? JSONEncoder().encode(catalog), forKey: "shell.catalog")
        if !catalog.versions.contains(form.kernel) { form.kernel = catalog.versions.first ?? "" }
        if let chosen { form.kernelMode = "chosen"; form.kernel = chosen }
        if useRecommended { form.key = recommendedKey }
        failed = false
        outcome = .success
        phase = "已同步资源"
    }

    func importCatalog() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.title = "选择从正式后台核对过的资源清单"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let catalog = try decoder.decode(ShellCatalog.self, from: Data(contentsOf: url))
            guard catalog.js != nil, !catalog.kernels.isEmpty else {
                throw LocalBuildError.message("清单中缺少 JS 或 Chrome 记录。")
            }
            clearSyncStatus()
            setCatalog(catalog)
            jsAccess = .unknown
            kernelAccess = .unknown
            form.jsMode = "catalog"
            form.kernelMode = "chosen"
            form.kernel = catalog.versions.first ?? ""
            form.key = recommendedKey
            phase = "已导入资源清单"
        } catch { fail(error.localizedDescription) }
    }

    func start(_ action: String, synchronized: Bool = false) {
        guard !requiresSelection, let source else { return }
        if action != "check" {
            if form.jsMode == "local" && form.jsFile.isEmpty { selectJS(); if form.jsFile.isEmpty { return } }
            if !synchronized, let goal = requiredCatalogRefresh {
                refresh(goal, then: action)
                return
            }
            if form.kernelMode == "chosen" && selectedKernel.isEmpty { refresh(.kernel, then: action); return }
        }
        if action == "build" && form.official {
            showConfirmation = true
            return
        }
        launch(action, source: source, preserveLog: synchronized)
    }

    func launch(_ action: String, source: ShellSource, preserveLog: Bool = false) {
        var request = form
        request.sha = source.sha
        request.action = action
        request.targets = targets
        request.kernel = selectedKernel
        if request.key.isEmpty { request.key = recommendedKey }
        execute(request, preserveLog: preserveLog)
    }

    func open(_ path: String) {
        guard !path.isEmpty, files.fileExists(atPath: path) else { fail("找不到这个输出目录。"); return }
        NSWorkspace.shared.open(URL(fileURLWithPath:path))
    }

    func stop() { token?.cancel(); phase = "正在停止…" }

    func fail(_ message: String) {
        failed = true
        outcome = .idle
        phase = "操作未完成"
        append(message)
    }

    func append(_ text: String) {
        log = String((log + text + "\n").suffix(36000))
    }

    private func execute(_ task: ShellTask, preserveLog: Bool = false) {
        guard !locked, let root = Bundle.main.resourceURL else { return }
        let worker = root.appendingPathComponent("Packaging/pack.cjs")
        let project = URL(fileURLWithPath: task.project, isDirectory: true)
        let runID = UUID()
        let work = files.temporaryDirectory.appendingPathComponent("mix-pack-" + runID.uuidString)
        let cache = files.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("MixWebDeploy/ShellAssets")
        let kind = task.action == "build" ? (task.official ? "正式包" : "本地包") : "资源"
        let stamp = Date.now.formatted(.iso8601.year().month().day().time(includingFractionalSeconds:false)).replacingOccurrences(of:":",with:"")
        let destination = project.appendingPathComponent("out/壳打包")
            .appendingPathComponent("\(kind)-\(stamp)-\(runID.uuidString.prefix(6))")
        var request = task
        request.work = work.path
        request.cache = cache.path
        request.result = work.appendingPathComponent("result.json").path
        request.output = destination.path
        let options = work.appendingPathComponent("request.json")
        let cancellation = LocalBuildCancellation()
        do {
            try files.createDirectory(at: work, withIntermediateDirectories:true)
            try JSONEncoder().encode(request).write(to:options, options:.atomic)
        } catch { fail(error.localizedDescription); return }
        let inspecting = task.action == "inspect"
        if !inspecting { output = "" }
        retryAction = nil
        token = cancellation
        busy = true
        outcome = .idle
        failed = false
        if !preserveLog { log = "" }
        clearSyncStatus()
        phase = ["inspect":"读取分支…","check":"检查环境…","prepare":"准备资源…","build":"打包中…"][task.action] ?? "处理中…"
        let resultFile = request.result
        let shell = LocalBuildService.nodeEnvironment + "\nexec node \"$1\" \"$2\""
        Task { [self] in
            defer {
                busy = false
                token = nil
                if inspecting && shouldSyncOnInspect {
                    shouldSyncOnInspect = false
                    if source != nil && !failed && shellVisible { refreshLatestIfNeeded() }
                }
            }
            do {
                let data = try await Task.detached(priority:.userInitiated) { [weak self] in
                    defer { try? FileManager.default.removeItem(at:work) }
                    let process = LocalBuildProcess(cancellation:cancellation)
                    _ = try process.run("/bin/zsh", ["-c",shell,"mix-pack",worker.path,options.path],
                                        in:project,timeout:inspecting ? 150 : 7200) { line in
                        Task { @MainActor [weak self] in
                            guard let self, self.token === cancellation else { return }
                            self.append(line)
                            if line.hasPrefix("开始构建 ") || line.hasPrefix("正在校验 ") {
                                self.phase = line.replacingOccurrences(of: " arm64 ", with: " Apple Silicon ")
                                    .replacingOccurrences(of: " mac ", with: " Intel ")
                            }
                        }
                    }
                    return try Data(contentsOf:URL(fileURLWithPath:resultFile))
                }.value
                if inspecting {
                    let info = try JSONDecoder().decode(ShellSource.self,from:data)
                    let changed = source?.sha != info.sha || source == nil
                    source = info
                    form.ref = task.ref.isEmpty ? info.current : task.ref
                    if changed { form.version = info.version; form.key = recommendedKey }
                    phase = "已读取项目"
                    append(info.branch + " · " + info.sha.prefix(10) + " · Electron " + info.electron)
                } else if task.action == "check" {
                    phase = "环境检查完成"
                } else {
                    output = destination.path
                    phase = task.action == "build" ? "打包完成" : "资源已导出"
                    let result = try JSONSerialization.jsonObject(with:data) as? [String:Any]
                    let client = result?["client"] as? String ?? ""
                    let label = "\(kind) \(task.version) · \(task.targets.joined(separator:" / "))"
                    let detail = "\(source?.branch ?? "")  \(task.sha.prefix(8)) · Client \(client) · Chrome \(task.kernel) · \(task.key)"
                    history.insert(ShellHistory(id:runID,title:label,detail:detail,output:output,date:.now),at:0)
                    history = Array(history.prefix(50))
                    defaults.set(try? JSONEncoder().encode(history),forKey:"shell.history")
                }
                outcome = .success
            } catch {
                if files.fileExists(atPath: destination.path) { output = destination.path }
                if inspecting { source = nil }
                if case LocalBuildError.cancelled = error { outcome = .cancelled; phase = "已停止"; append("任务已停止。") }
                else {
                    if !inspecting { retryAction = task.action }
                    fail(error.localizedDescription)
                }
            }
        }
    }
}
