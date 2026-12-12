import Foundation

struct AppSettings: Codable, Equatable {
    var host: String
    var port: String
    var username: String
    var privateKeyPath: String
    var projectPath: String
    var firstMenuChoice: String
    var secondMenuChoice: String
    var branch: String

    func hasSameConnection(as other: AppSettings) -> Bool {
        var lhs = self
        var rhs = other
        lhs.branch = ""
        rhs.branch = ""
        return lhs == rhs
    }

    static var defaults: AppSettings {
        return AppSettings(
            host: "",
            port: "22",
            username: "",
            privateKeyPath: "",
            projectPath: "",
            firstMenuChoice: "1",
            secondMenuChoice: "1",
            branch: ""
        )
    }
}

enum RemoteAction: String {
    case test
    case branches
    case syncBranches
    case status
    case deploy
    case pullCurrent

    var updatesBranch: Bool { self == .deploy || self == .pullCurrent }

    var displayName: String {
        switch self {
        case .status: return "读取服务器状态"
        case .test:
            return "检查连接"
        case .branches:
            return "读取分支列表"
        case .syncBranches:
            return "同步远端分支"
        case .pullCurrent: return "拉取当前分支"
        case .deploy:
            return "切换并拉取"
        }
    }
}

extension RemoteAction {
    var stages: [RunStage] {
        switch self {
        case .status: return [.connect, .project, .check, .complete]
        case .test: return [.connect, .complete]
        case .branches: return [.connect, .project, .branches, .complete]
        case .syncBranches: return [.connect, .project, .fetch, .branches, .complete]
        case .pullCurrent: return [.connect, .project, .verifyBranch, .check, .pull, .complete]
        case .deploy: return [.connect, .project, .verifyBranch, .fetch, .check, .checkout, .pull, .complete]
        }
    }
}

enum RunStage: String {
    case connect, project, verifyBranch, fetch, branches, check, checkout, pull, complete
    case localCheck, mainDependencies, mainBuild, build, artifact, backup, replace, download, archive

    var title: String {
        switch self {
        case .connect: return "连接服务器"
        case .project: return "进入项目"
        case .verifyBranch: return "核对当前分支"
        case .fetch: return "同步远端分支"
        case .branches: return "读取分支"
        case .check: return "检查工作区"
        case .checkout: return "切换分支"
        case .pull: return "拉取代码"
        case .complete: return "完成"
        case .localCheck: return "检查本地项目"
        case .mainDependencies: return "准备主分支依赖"
        case .mainBuild: return "打包最新主分支"
        case .build: return "打包当前分支"
        case .artifact: return "校验产物"
        case .backup: return "备份原文件"
        case .replace: return "替换主文件"
        case .download: return "下载 JS"
        case .archive: return "保存到本地库"
        }
    }
}

enum RunState: Equatable {
    case idle
    case running(String)
    case success(String)
    case failure(String)
    case cancelled

    var message: String {
        switch self {
        case .idle:
            return "等待操作"
        case .cancelled:
            return "操作已停止"
        case let .running(message), let .success(message), let .failure(message):
            return message
        }
    }
}
