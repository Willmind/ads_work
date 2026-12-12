import SwiftUI
import WebKit

@MainActor
struct ShellPackView: View {
    @ObservedObject var model: ShellPackModel
    @ObservedObject var library: LocalBuildModel

    @ObservedObject var remote: AppModel

    var body: some View {
        ShellWebView(model: model, library: library, remote: remote)
            .alert("将应用提交给 Apple 公证？", isPresented: $model.showConfirmation) {
                Button("取消", role: .cancel) {}
                Button("打正式包并公证") {
                    if let info = model.source { model.launch("build", source: info, preserveLog: model.syncDone > 0) }
                }
            } message: {
                Text("版本 \(model.form.version) · \(model.targets.joined(separator: " / "))\n构建将使用当前项目的 afterSign，把所选架构的完整应用发送至 Apple 公证服务。")
            }
    }
}

@MainActor
private struct ShellWebView: NSViewRepresentable {
    let model: ShellPackModel
    let library: LocalBuildModel

    let remote: AppModel

    func makeCoordinator() -> ShellWebBridge {
        let bridge = ShellWebBridge(model: model, library: library)
        bridge.observe(remote)
        return bridge
    }
    func makeNSView(context: Context) -> WKWebView {
        let assets = Bundle.main.resourceURL!.appendingPathComponent("WebUI", isDirectory: true)
        return context.coordinator.makeWebView(assets: assets)
    }
    func updateNSView(_ view: WKWebView, context: Context) {}
    static func dismantleNSView(_ view: WKWebView, coordinator: ShellWebBridge) { coordinator.detach() }
}

// Only the bundled workspace gets this channel. The remote sign-in sheet uses a separate WKWebView.
@MainActor
final class ShellWebBridge: MacWebChannel {
    private let model: ShellPackModel
    private let library: LocalBuildModel
    private static let actions: Set<String> = [
        "state", "edit", "selectProject", "inspect", "fetch", "branch", "selectJS", "localJS",
        "sync", "showAdmin", "cancelSync", "retrySync", "importCatalog", "autoKey", "check", "prepare", "build", "cancel", "retry", "open"
    ]
    private let invalid = LocalBuildError.message("选项已失效，请重新选择。")

    init(model: ShellPackModel, library: LocalBuildModel) {
        self.model = model
        self.library = library
        super.init(page: MacWebAssets.shellPage, allowed: Self.actions)
        observe(model)
        observe(library)
    }

    override func stopOperation() {
        if model.busy { model.stop() }
    }

    override func handle(_ action: String, args: [String: Any]) throws -> [String: Any] {
        guard Self.actions.contains(action) else { throw invalid }
        if action == "state" { return ["snapshot": snapshot()] }
        if action == "cancel" { stopOperation(); return [:] }
        if action == "cancelSync" { model.cancelSync(); return [:] }
        if action == "showAdmin" && !model.otherTaskActive() && !model.busy && !model.showConfirmation {
            model.viewAdmin()
            return [:]
        }
        if action == "open" {
            let id = try text(args, "id", limit: 36)
            if id.isEmpty && !model.output.isEmpty { model.open(model.output) }
            else if let entry = model.history.first(where: { $0.id.uuidString == id }) { model.open(entry.output) }
            else { throw invalid }
            return [:]
        }
        guard !model.otherTaskActive(), !model.locked, !model.showConfirmation, !model.showAdmin, !library.isRunning else {
            throw LocalBuildError.message("请等待当前操作结束。")
        }
        switch action {
        case "selectProject": model.selectProject()
        case "inspect", "fetch": model.inspect(fetch: action == "fetch")
        case "branch":
            let ref = try text(args, "ref")
            guard model.source?.branches.contains(ref) == true else { throw invalid }
            model.inspect(ref: ref)
        case "selectJS": model.selectJS()
        case "localJS":
            let id = try text(args, "id", limit: 36)
            guard let record = library.records.prefix(25).first(where: { $0.id.uuidString == id }) else { throw invalid }
            model.useLocalJS(library.store.file(for: record))
        case "sync": model.refresh()
        case "retrySync":
            guard model.syncFailure else { throw invalid }
            model.refresh(model.syncGoal, requested: model.requestedChrome)
        case "importCatalog": model.importCatalog()
        case "autoKey": model.form.key = model.recommendedKey
        case "edit": try edit(try text(args, "field", limit: 20), value: try text(args, "value", limit: 48))
        case "check", "prepare", "build": model.start(action)
        case "retry":
            guard let retry = model.retryAction else { throw invalid }
            model.start(retry)
        default: throw invalid
        }
        return [:]
    }

    private func edit(_ field: String, value: String) throws {
        switch field {
        case "version": model.form.version = value
        case "key": model.form.key = value
        case "jsMode":
            guard ["current", "latest", "local"].contains(value) ||
                  (value == "catalog" && model.form.catalog.js != nil) else { throw invalid }
            model.form.jsMode = value
        case "kernelMode":
            guard ["latest", "chosen", "current"].contains(value) else { throw invalid }
            model.form.kernelMode = value
            model.form.key = model.recommendedKey
        case "kernel":
            guard model.form.catalog.versions.contains(value) else { throw invalid }
            model.form.kernel = value
            model.form.key = model.recommendedKey
        case "notifyOnSync":
            guard let enabled = Bool(value) else { throw invalid }
            model.setSyncNotifications(enabled)
        case "architecture":
            guard let architecture = ShellArchitecture(rawValue: value) else { throw invalid }
            model.architecture = architecture
        case "official", "allPlatforms":
            guard let enabled = Bool(value) else { throw invalid }
            if field == "official" { model.form.official = enabled }
            else { model.form.allPlatforms = enabled }
        default: throw invalid
        }
    }

    private func access(js: Bool) -> [String: String] {
        if model.isSyncing {
            if js && !model.syncVersions.js.isEmpty { return ["label": "已读取，待保存", "tone": "read"] }
            if !js && model.syncGoal == .both && model.syncVersions.js.isEmpty && !model.waitingForLogin {
                return ["label": "等待检查", "tone": "idle"]
            }
        }
        let state = js ? model.jsAccess : model.kernelAccess
        let tone: String
        switch state {
        case .unknown: tone = "idle"
        case .checking: tone = "checking"
        case .read: tone = state.recentlyRead ? "read" : "idle"
        case .login, .expired: tone = "warning"
        case .denied, .offline, .unavailable: tone = "failure"
        }
        return ["label": state.label, "tone": tone]
    }

    override func snapshot() -> [String: Any] {
        let form = model.form
        let source = model.source
        let date = [form.catalog.jsDate, form.catalog.kernelDate].compactMap { $0 }.min()
        let records = library.records.prefix(25).map { record in
            ["id": record.id.uuidString, "label": "\(record.version)  \(record.note)  \(record.createdAt.formatted(date: .numeric, time: .shortened))"]
        }
        let history = model.history.map { item in
            ["id": item.id.uuidString, "title": item.title, "detail": item.detail, "date": item.date.formatted()]
        }
        return [
            "project": form.project, "ref": form.ref, "branch": source?.branch ?? "",
            "branches": source?.branches ?? [], "current": source?.current ?? "", "dirty": source?.dirty ?? false,
            "tracking": source?.tracking ?? "", "sha": String((source?.sha ?? "").prefix(8)), "electron": source?.electron ?? "",
            "version": form.version, "key": form.key, "client": source?.client ?? "", "kernel": source?.kernel ?? "",
            "jsMode": form.jsMode, "catalogJS": form.catalog.js?.version ?? "", "jsRecords": records,
            "localJSVersion": model.localJSVersion,
            "jsFile": form.jsFile.isEmpty ? "" : URL(fileURLWithPath: form.jsFile).lastPathComponent,
            "kernelMode": form.kernelMode, "versions": form.catalog.versions, "selectedKernel": model.selectedKernel,
            "needsLatestJS": model.needsLatestJS, "needsLatestKernel": model.needsLatestKernel,
            "jsAccess": access(js: true), "kernelAccess": access(js: false),
            "lastSync": date?.formatted(date: .numeric, time: .shortened) ?? "",
            "architecture": model.architecture.rawValue, "allPlatforms": form.allPlatforms, "official": form.official,
            "outcome": model.outcome.rawValue, "waitingForResume": model.resumeOnReturn != nil || model.showConfirmation,
            "phase": model.phase, "failed": model.failed, "busy": model.busy, "externalBusy": model.otherTaskActive(), "canStart": !model.requiresSelection,
            "syncing": model.isSyncing, "syncFailed": model.syncFailure, "loginNeeded": model.waitingForLogin,
            "syncDone": model.syncDone, "syncTotal": model.syncTotal, "syncMessage": model.syncMessage,
            "syncJSVersion": model.isSyncing ? model.syncVersions.js : "",
            "syncKernelVersion": model.isSyncing ? model.syncVersions.kernel : "",
            "notifyOnSync": model.notifyOnSync,
            "canRetry": model.retryAction != nil, "log": model.log, "hasOutput": !model.output.isEmpty,
            "outputName": model.output.isEmpty ? "" : URL(fileURLWithPath: model.output).lastPathComponent,
            "outputComplete": !model.output.isEmpty && model.history.first?.output == model.output,
            "history": history, "appVersion": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        ]
    }
}
