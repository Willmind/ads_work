import SwiftUI

@MainActor
struct WorkspaceSettingsView: View {
    @ObservedObject var server: AppModel
    @ObservedObject var local: LocalBuildModel
    @ObservedObject var shell: ShellPackModel
    @Environment(\.dismiss) private var dismiss
    @FocusState private var doneFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            WorkspaceSheetHeader("工作区设置") {
                Button("完成") { dismiss() }
                    .buttonStyle(WorkspaceButtonStyle(.primary))
                    .keyboardShortcut(.defaultAction)
                    .focusable()
                    .focused($doneFocused)
            }
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    group("JS 本地管理") {
                        pathRow("项目目录", path: local.settings.projectPath) { local.chooseDirectory(isProject: true) }
                        pathRow("安装目录", path: local.settings.libraryPath) { local.chooseDirectory(isProject: false) }
                    }
                    Divider().padding(.vertical, WorkspaceLayout.fieldGap)
                    group("服务器分支管理") {
                        row("SSH 主机") {
                            WorkspaceTextField("SSH 主机", text: $server.settings.host)
                            Text("端口").font(.callout).foregroundStyle(.secondary)
                            WorkspaceTextField("端口", text: $server.settings.port).frame(width: 80)
                        }
                        row("SSH 用户") { WorkspaceTextField("SSH 用户", text: $server.settings.username) }
                        pathRow("PEM 私钥", path: server.settings.privateKeyPath) { server.choosePrivateKey() }
                        row("项目目录") { WorkspaceTextField("服务器项目目录", text: $server.settings.projectPath) }
                        row("菜单选项") {
                            WorkspaceTextField("第一次菜单选择", text: $server.settings.firstMenuChoice).frame(width: 64)
                            WorkspaceIcon("arrow-right", fallback: "arrow.right").foregroundStyle(.secondary)
                            WorkspaceTextField("第二次菜单选择", text: $server.settings.secondMenuChoice).frame(width: 64)
                            Text("对应 Jumpserver 的两次选择").font(.callout).foregroundStyle(.secondary)
                        }
                    }
                    Divider().padding(.vertical, WorkspaceLayout.fieldGap)
                    group("壳打包") {
                        pathRow("项目目录", path: shell.form.project) { shell.selectProject() }
                        row("资源同步") {
                            Toggle("完成时通知", isOn: Binding(get: { shell.notifyOnSync }, set: { shell.setSyncNotifications($0) }))
                                .toggleStyle(.switch)
                                .controlSize(.small)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                    }
                }
                .padding(.horizontal, WorkspaceLayout.sheetInset)
                .padding(.vertical, WorkspaceLayout.sectionGap)
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .tint(.primary)
        .frame(minWidth: 600, idealWidth: 640, maxWidth: 660, minHeight: 420, idealHeight: 600, maxHeight: 600)
        .defaultFocus($doneFocused, true)
        .onExitCommand { dismiss() }
    }

    private func group<Rows: View>(_ title: String, @ViewBuilder rows: () -> Rows) -> some View {
        VStack(alignment: .leading, spacing: WorkspaceLayout.fieldGap) {
            Text(title).font(.system(size: 15, weight: .semibold))
            rows()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func row<Fields: View>(_ title: String, @ViewBuilder fields: () -> Fields) -> some View {
        HStack(spacing: WorkspaceLayout.fieldGap) {
            Text(title).font(.callout).foregroundStyle(.secondary).frame(width: WorkspaceLayout.labelWidth, alignment: .leading)
            HStack(spacing: WorkspaceLayout.groupGap, content: fields)
        }
        .frame(minHeight: WorkspaceLayout.controlHeight)
    }

    private func pathRow(_ title: String, path: String, choose: @escaping () -> Void) -> some View {
        row(title) {
            Text(path.isEmpty ? "尚未选择" : path)
                .lineLimit(1).truncationMode(.middle)
                .foregroundStyle(path.isEmpty ? .secondary : .primary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .modifier(WorkspaceFieldSurface())
                .accessibilityLabel(title)
                .accessibilityValue(path.isEmpty ? "尚未选择" : path)
                .help(path)
            Button(action: choose) {
                HStack(spacing: 6) { WorkspaceIcon("folder-open", fallback: "folder"); Text("选择…") }
            }
            .buttonStyle(WorkspaceButtonStyle())
            .accessibilityLabel("选择" + title)
        }
    }
}
