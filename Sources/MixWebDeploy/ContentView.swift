import SwiftUI

private struct WorkspaceSelection: FocusedValueKey {
    typealias Value = Binding<Workspace>
}

extension FocusedValues {
    var workspaceSelection: Binding<Workspace>? {
        get { self[WorkspaceSelection.self] }
        set { self[WorkspaceSelection.self] = newValue }
    }
}

enum Workspace: String, CaseIterable {
    case js = "JS 本地管理"
    case server = "服务器分支管理"
    case packaging = "壳打包"
}

private struct ServerApproval {
    let action: RemoteAction
    let settings: AppSettings
    let previousBranch: String?

    var detail: String {
        let operation: String
        if action == .pullCurrent {
            operation = "核对当前分支为 \(settings.branch) 后执行 git pull --ff-only。"
        } else if let previousBranch {
            operation = "上次读取 \(previousBranch) → \(settings.branch)\n切换后执行 git pull --ff-only。"
        } else {
            operation = "目标分支 \(settings.branch)\n切换后执行 git pull --ff-only。"
        }
        return "目录 \(settings.projectPath)\n\(operation)"
    }
}

@MainActor
struct WorkspaceWindow: View {
    @ObservedObject var model: AppModel
    @StateObject private var local = LocalBuildModel()
    @StateObject private var shell = ShellPackModel()
    @State private var workspace: Workspace = .js

    var body: some View {
        ContentView(model: model, localBuild: local, shell: shell, workspace: $workspace)
            .focusedSceneValue(\.workspaceSelection, $workspace)
    }
}

@MainActor
struct ContentView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var localBuild: LocalBuildModel
    @ObservedObject var shell: ShellPackModel
    @Binding var workspace: Workspace
    @State private var visited: Set<Workspace> = [.js]
    @State private var serverApproval: ServerApproval?
    @State private var settingsOpen = false
    @State private var taskOwner: Workspace?
    @State private var started = Date()
    @State private var finished: Date?
    @State private var lastMessage = ""
    @State private var lastFailed = false
    @State private var lastCancelled = false

    private var running: Workspace? {
        if shell.locked { return .packaging }
        if localBuild.isRunning { return .js }
        if model.isRunning { return .server }
        return nil
    }

    private var shellNeedsConfirmation: Bool {
        shell.showConfirmation || shell.resumeOnReturn != nil
    }

    private var dismissibleFinish: Date? {
        guard running == nil, taskOwner != nil, !lastFailed,
              !shellNeedsConfirmation, serverApproval == nil else { return nil }
        return finished
    }

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                LocalWebView(model: localBuild, remote: model, shell: shell, active: workspace == .js) { file in
                    shell.useLocalJS(file)
                    workspace = .packaging
                }.workspaceVisible(workspace == .js)
                if visited.contains(.server) || workspace == .server {
                    RemoteWebView(model: model, local: localBuild, shell: shell) { action in
                        serverApproval = ServerApproval(action: action, settings: model.settings, previousBranch: model.revision?.branch)
                    }.workspaceVisible(workspace == .server)
                }
                if visited.contains(.packaging) || workspace == .packaging {
                    ShellPackView(model: shell, library: localBuild, remote: model)
                        .workspaceVisible(workspace == .packaging)
                }
            }
            if let owner = running ?? (shellNeedsConfirmation ? .packaging : taskOwner) { taskBar(owner) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .toolbar {
            ToolbarItem {
                Picker("工作区", selection: $workspace) {
                    ForEach(Workspace.allCases, id: \.self) { tab in
                        Text(tab.rawValue + (running == tab ? " •" : "")).tag(tab)
                    }
                }.labelsHidden().pickerStyle(.segmented).frame(width: 430)
            }
            ToolbarItem {
                Button { settingsOpen = true } label: { WorkspaceIcon("settings", fallback: "gearshape") }
                    .help("工作区设置").accessibilityLabel("工作区设置")
                    .disabled(running != nil || shell.showConfirmation || shell.showAdmin)
            }
        }
        .onAppear { [localBuild, model] in
            shell.otherTaskActive = { [weak localBuild, weak model] in localBuild?.isRunning == true || model?.isRunning == true }
        }
        .onChange(of: workspace) { tab in
            visited.insert(tab)
            shell.shellVisible = tab == .packaging
            if tab == .packaging { shell.returnToShell() }
            if tab == .js { localBuild.inspectWorkspace() }
        }
        .onChange(of: running) { next in
            if let next {
                taskOwner = next
                started = Date()
                finished = nil
            } else if let owner = taskOwner {
                finished = Date()
                lastMessage = message(for: owner)
                lastFailed = didFail(owner)
                switch owner {
                case .js: lastCancelled = localBuild.state == .cancelled
                case .server: lastCancelled = model.state == .cancelled
                case .packaging: lastCancelled = shell.outcome == .cancelled
                }
                if owner != .packaging && workspace == .packaging { shell.returnToShell() }
            }
        }
        .task(id: dismissibleFinish) {
            guard let result = dismissibleFinish else { return }
            do { try await Task.sleep(nanoseconds: 4_000_000_000) }
            catch { return }
            if dismissibleFinish == result { taskOwner = nil }
        }
        .sheet(isPresented: $settingsOpen) { settings }
        .sheet(isPresented: $shell.showAdmin, onDismiss: { shell.adminDismissed() }) {
            ShellAdminView(model: shell)
        }
        .onDisappear { shell.cancelSync() }
        .alert(serverApproval?.action == .pullCurrent ? "确认拉取当前分支？" : "确认切换服务器分支？",
               isPresented: Binding(get: { serverApproval != nil }, set: { if !$0 { serverApproval = nil } }),
               presenting: serverApproval) { approval in
            Button("取消", role: .cancel) {}
            Button(approval.action.displayName) {
                if running == nil && approval.settings == model.settings { model.run(approval.action) }
            }
        } message: { approval in
            Text(approval.detail)
        }
    }

    private func message(for owner: Workspace) -> String {
        switch owner {
        case .js: return localBuild.state.message
        case .server: return model.state.message
        case .packaging: return shell.isSyncing ? shell.syncMessage : shell.phase
        }
    }

    private func didFail(_ owner: Workspace) -> Bool {
        if owner == .packaging { return shell.failed }
        if case .failure = (owner == .js ? localBuild.state : model.state) { return true }
        return false
    }

    private func taskBar(_ owner: Workspace) -> some View {
        let waiting = running == nil && shellNeedsConfirmation && owner == .packaging
        let message = waiting ? (shell.showConfirmation ? "等待确认公证" : "返回壳打包继续任务") :
            (running == nil ? lastMessage : message(for: owner))
        let failed = running == nil && !waiting && lastFailed
        return HStack(spacing: 8) {
            if running != nil { ProgressView().controlSize(.small) }
            else if waiting { WorkspaceIcon("circle-alert", fallback: "exclamationmark.circle").foregroundStyle(.orange) }
            else if failed { WorkspaceIcon("circle-x", fallback: "xmark.circle").foregroundStyle(.red) }
            else if lastCancelled { WorkspaceIcon("circle-minus", fallback: "minus.circle").foregroundStyle(.orange) }
            else { WorkspaceIcon("circle-check", fallback: "checkmark.circle").foregroundStyle(.green) }
            Text(owner.rawValue).bold()
            Text(message).lineLimit(1).truncationMode(.middle).help(message)
            Spacer()
            if running != nil {
                TimelineView(.periodic(from: started, by: 1)) { elapsed(at: $0.date) }
            } else if let finished, !waiting {
                elapsed(at: finished)
            }
            if workspace != owner { Button("查看任务") { workspace = owner } }
            if running != nil {
                Button("停止") {
                    switch owner {
                    case .js: localBuild.stop()
                    case .server: model.stop()
                    case .packaging: if shell.isSyncing { shell.cancelSync() } else { shell.stop() }
                    }
                }.buttonStyle(WorkspaceButtonStyle(.danger, compact: true))
            } else if !waiting {
                if owner == .packaging && !shell.output.isEmpty { Button("打开目录") { shell.open(shell.output) } }
                Button { taskOwner = nil } label: { WorkspaceIcon("x", fallback: "xmark") }.accessibilityLabel("收起任务结果")
            }
        }.buttonStyle(WorkspaceButtonStyle(compact: true)).font(.callout).padding(.horizontal, 24).padding(.vertical, 8)
         .frame(maxWidth: 1120).frame(maxWidth: .infinity).background(.bar)
         .overlay(alignment: .top) { Divider() }
    }

    private func elapsed(at date: Date) -> some View {
        let seconds = max(0, Int(date.timeIntervalSince(started)))
        return Text(String(format: "%02d:%02d", seconds / 60, seconds % 60))
            .monospacedDigit().foregroundStyle(.secondary)
    }

    private func settingsGroup<Rows: View>(_ title: String, icon: String, fallback: String, @ViewBuilder rows: () -> Rows) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                WorkspaceIcon(icon, fallback: fallback).foregroundStyle(.secondary)
                Text(title).font(.system(size: 14, weight: .semibold))
            }.frame(minHeight: 20)
            rows()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16).padding(.vertical, 12)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 14))
        .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(Color.primary.opacity(0.1)) }
    }

    private func settingsRow<Fields: View>(_ title: String, @ViewBuilder fields: () -> Fields) -> some View {
        HStack(spacing: 12) {
            Text(title).font(.callout).foregroundStyle(.secondary).frame(width: 72, alignment: .leading)
            HStack(spacing: 8, content: fields)
        }.frame(minHeight: 32)
    }

    private func pathSetting(_ title: String, path: String, choose: @escaping () -> Void) -> some View {
        settingsRow(title) {
            Text(path.isEmpty ? "尚未选择" : path).lineLimit(1).truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading).help(path)
            Button(action: choose) {
                HStack(spacing: 6) { WorkspaceIcon("folder-open", fallback: "folder"); Text("选择…") }
            }.buttonStyle(WorkspaceButtonStyle()).accessibilityLabel("选择" + title)
        }
    }

    private var settings: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text("工作区设置").font(.title2.weight(.semibold))
                Spacer()
                Button("完成") { settingsOpen = false }.buttonStyle(WorkspaceButtonStyle(.primary)).keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 24).padding(.vertical, 16)
            .background(Color(nsColor: .controlBackgroundColor))
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    settingsGroup("JS 本地管理", icon: "file-code", fallback: "doc.text") {
                        pathSetting("项目目录", path: localBuild.settings.projectPath) { localBuild.chooseDirectory(isProject: true) }
                        pathSetting("安装目录", path: localBuild.settings.libraryPath) { localBuild.chooseDirectory(isProject: false) }
                    }
                    settingsGroup("服务器分支管理", icon: "git-branch", fallback: "point.3.connected.trianglepath.dotted") {
                        settingsRow("SSH 主机") {
                            TextField("SSH 主机", text: $model.settings.host)
                            Text("端口").font(.callout).foregroundStyle(.secondary).padding(.leading, 4)
                            TextField("端口", text: $model.settings.port).frame(width: 80)
                        }
                        settingsRow("SSH 用户") { TextField("SSH 用户", text: $model.settings.username) }
                        pathSetting("PEM 私钥", path: model.settings.privateKeyPath) { model.choosePrivateKey() }
                        settingsRow("项目目录") { TextField("项目目录", text: $model.settings.projectPath) }
                        settingsRow("菜单选项") {
                            TextField("第一次菜单选择", text: $model.settings.firstMenuChoice).frame(width: 64)
                            WorkspaceIcon("arrow-right", fallback: "arrow.right").foregroundStyle(.secondary).accessibilityHidden(true)
                            TextField("第二次菜单选择", text: $model.settings.secondMenuChoice).frame(width: 64)
                            Text("对应 Jumpserver 的两次选择").font(.callout).foregroundStyle(.secondary)
                        }
                    }
                    settingsGroup("壳打包", icon: "package", fallback: "shippingbox") {
                        pathSetting("项目目录", path: shell.form.project) { shell.selectProject() }
                        settingsRow("资源同步") {
                            Toggle("完成时通知", isOn: Binding(get: { shell.notifyOnSync }, set: { shell.setSyncNotifications($0) }))
                        }
                    }
                }
                .textFieldStyle(.roundedBorder)
                .padding(.horizontal, 24).padding(.vertical, 16)
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .tint(.primary)
        .frame(width: 680, height: 630)
    }
}

private extension View {
    func workspaceVisible(_ visible: Bool) -> some View {
        opacity(visible ? 1 : 0).allowsHitTesting(visible).accessibilityHidden(!visible).disabled(!visible).zIndex(visible ? 1 : 0)
    }
}
