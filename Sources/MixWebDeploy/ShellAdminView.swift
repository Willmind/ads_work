import SwiftUI
import WebKit

@MainActor
private struct AdminBrowser: NSViewRepresentable {
    let session: AdminSyncSession
    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ container: NSView, context: Context) { session.present(in: container) }
}

@MainActor
struct ShellAdminView: View {
    @ObservedObject var model: ShellPackModel
    @State private var requested = ""

    var body: some View {
        VStack(spacing: 16) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(model.waitingForLogin ? "登录正式后台" : "正式后台").font(.headline)
                    Text(model.syncMessage.isEmpty ? "可在此检查后台记录，或选择 Chrome 版本重新读取。" : model.syncMessage)
                        .font(.callout).foregroundStyle(.secondary).lineLimit(3)
                }
                Spacer()
                if model.isSyncing {
                    if model.waitingForLogin {
                        Button("重新加载") {
                            if let page = model.admin?.page { model.admin?.open(page) }
                        }
                    } else { ProgressView().controlSize(.small) }
                    Button("取消同步") { model.cancelSync() }.buttonStyle(WorkspaceButtonStyle(.danger))
                } else {
                    if model.admin?.page == .kernel {
                        TextField("指定 Chrome 版本", text: $requested).frame(width: 135)
                    }
                    Button("重新读取") { model.readVisiblePage(requested) }
                }
                Button(model.isSyncing ? "收起窗口" : "关闭") { model.showAdmin = false }
                    .keyboardShortcut(.cancelAction)
            }.buttonStyle(WorkspaceButtonStyle()).padding(.horizontal, 24).padding(.top, 16)
            if let session = model.admin { AdminBrowser(session: session) }
        }
        .onAppear { requested = model.requestedChrome }
        .frame(minWidth: 820, idealWidth: 1000, minHeight: 510, idealHeight: 625)
    }
}
