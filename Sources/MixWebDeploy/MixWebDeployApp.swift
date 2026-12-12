import SwiftUI

private struct WorkspaceCommands: Commands {
    @FocusedBinding(\.workspaceSelection) var selection

    var body: some Commands {
        CommandMenu("工作区") {
            Button("JS 本地管理") { selection = .js }.keyboardShortcut("1")
            Button("服务器分支管理") { selection = .server }.keyboardShortcut("2")
            Button("壳打包") { selection = .packaging }.keyboardShortcut("3")
        }
    }
}

@main
struct MixWebDeployApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup(Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "Mix 工作台") {
            WorkspaceWindow(model: model)
                .frame(minWidth: 960, minHeight: 660)
        }
        .defaultSize(width: 1100, height: 860)
        .windowStyle(.titleBar)
        .commands {
            CommandGroup(replacing: .newItem) { }
            WorkspaceCommands()
        }
    }
}
