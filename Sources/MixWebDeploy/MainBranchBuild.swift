import Foundation

extension LocalBuildService {
    /// Resolve the remote default on each run. Never check out, merge, or stash the user's working tree.
    func buildLatest(settings: LocalBuildSettings, onEvent: (LocalBuildEvent) -> Void) throws -> LocalBuildResult {
        onEvent(.stage(.localCheck))
        let project = try BuildDirectory.project(settings.projectPath)
        let lock = try BuildDirectoryLock(project: project)
        defer { lock.release() }
        let process = LocalBuildProcess(cancellation: cancellation)
        let root = try process.run("/usr/bin/git", ["rev-parse", "--show-toplevel"], in: project)
        guard try BuildDirectory.physicalPath(root) == project.path else {
            throw LocalBuildError.message("请选择 mix_client 的 Git 仓库根目录。")
        }
        let files = FileManager.default
        let job = files.temporaryDirectory.appendingPathComponent("ads-main-js-\(UUID().uuidString)", isDirectory: true)
        let source = job.appendingPathComponent("source", isDirectory: true)
        try files.createDirectory(at: source, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: job) }

        onEvent(.stage(.fetch))
        onEvent(.message("正在查询 origin 的默认分支，本地分支与未提交修改保持不变。"))
        let (branch, sha) = try fetchDefault(in: project, process: process)
        onEvent(.message("本次构建使用 \(branch) · \(sha)"))
        let tar = job.appendingPathComponent("source.tar")
        _ = try process.run("/usr/bin/git", ["archive", "--format=tar", "--output=" + tar.path, sha], in: project, timeout: 90)
        _ = try process.run("/usr/bin/tar", ["-xf", tar.path], in: source, timeout: 90)
        _ = try BuildDirectory.project(source.path)
        let output = source.appendingPathComponent("build", isDirectory: true)
        try files.createDirectory(at: output, withIntermediateDirectories: true)
        try BuildDirectory.requireDirectory(output)
        guard try artifacts(in: output).isEmpty else {
            throw LocalBuildError.message("远端代码包含已打包的主 JS，无法确认新产物，已停止。")
        }
        onEvent(.stage(.mainDependencies))
        guard try source.appendingPathComponent("yarn.lock").resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw LocalBuildError.message("主分支缺少 yarn.lock，无法按锁文件准备依赖。")
        }
        onEvent(.message("在独立副本中按 yarn.lock 准备依赖。"))
        let yarn = Self.nodeEnvironment + """

        command -v yarn >/dev/null 2>&1 || { echo '请先安装 Yarn 1.x。' >&2; exit 127; }
        exec yarn
        """
        do {
            _ = try process.run("/bin/zsh", ["-c", yarn + " install --frozen-lockfile --non-interactive --ignore-scripts --prefer-offline"], in: source, timeout: 600)
        } catch LocalBuildError.cancelled { throw LocalBuildError.cancelled }
        catch {
            throw LocalBuildError.message("主分支依赖准备失败，请检查 Yarn 1.x、依赖源和网络连接。本地依赖未改动。")
        }
        onEvent(.stage(.mainBuild))
        onEvent(.message("在 \(branch) · \(sha.prefix(8)) 的独立副本中执行 yarn run buildLb。"))
        _ = try process.run("/bin/zsh", ["-c", yarn + " run buildLb"], in: source, timeout: 900) {
            onEvent(.message($0))
        }
        onEvent(.stage(.artifact))
        try cancellation.check()
        try BuildDirectory.requireDirectory(output)
        let (artifact, checksum) = try verifiedArtifact(in: output, onEvent: onEvent)
        try cancellation.check()
        let saved = try publish(artifact, checksum: checksum, project: project, revision: sha, library: settings.libraryPath)
        onEvent(.message("主分支产物已保存到 \(saved.path)"))
        return LocalBuildResult(branch: branch, artifact: saved,
                                destination: URL(fileURLWithPath: settings.libraryPath).appendingPathComponent("main.min.js"),
                                backup: nil, checksum: checksum, didInstall: false)
    }

    private func fetchDefault(in project: URL, process: LocalBuildProcess) throws -> (String, String) {
        func git(_ args: [String]) throws -> String {
            try process.run("/usr/bin/env", ["GIT_TERMINAL_PROMPT=0", "/usr/bin/git"] + args, in: project, timeout: 150)
        }
        let advertised: String
        do { advertised = try git(["ls-remote", "--symref", "origin", "HEAD"]) }
        catch LocalBuildError.cancelled { throw LocalBuildError.cancelled }
        catch { throw LocalBuildError.message("无法读取 origin，请检查 Git 权限和网络。已停止，未使用本地代码。") }
        let lines = advertised.components(separatedBy: .newlines)
        guard let refLine = lines.first(where: { $0.hasPrefix("ref: refs/heads/") && $0.hasSuffix("\tHEAD") }) else {
            throw LocalBuildError.message("origin 没有明确的默认分支，请检查远端 HEAD。")
        }
        let ref = String(refLine.dropFirst("ref: ".count).dropLast("\tHEAD".count))
        _ = try git(["check-ref-format", ref])
        let branch = "origin/" + ref.dropFirst("refs/heads/".count)
        let tracking = "refs/remotes/" + branch
        do {
            _ = try git(["fetch", "--quiet", "--no-tags", "--no-write-fetch-head", "--no-recurse-submodules",
                         "origin", ref + ":" + tracking])
        } catch LocalBuildError.cancelled { throw LocalBuildError.cancelled }
        catch { throw LocalBuildError.message("拉取 \(branch) 失败，请检查权限和网络。未使用旧代码打包。") }
        let sha = try git(["rev-parse", "--verify", tracking + "^{commit}"])
        guard lines.contains(sha + "\tHEAD") else {
            throw LocalBuildError.message("同步期间主分支提交发生变化，请重新拉取并打包。")
        }
        return (branch, sha)
    }

    private func publish(_ artifact: URL, checksum: String, project: URL, revision: String, library: String) throws -> URL {
        let files = FileManager.default
        let build = project.appendingPathComponent("build", isDirectory: true)
        if library.hasPrefix("/"), try BuildDirectory.physicalPath(library) == build.path {
            throw LocalBuildError.message("目标 lib 不能与项目 build 目录相同。")
        }
        try files.createDirectory(at: build, withIntermediateDirectories: true)
        try BuildDirectory.requireDirectory(build)
        let name = artifact.lastPathComponent
        let sidecar = name + ".LICENSE.txt"
        let hasLicense = files.fileExists(atPath: artifact.appendingPathExtension("LICENSE.txt").path)
        var folder = build
        // Retain existing files, even if the version is rebuilt from a different commit.
        if try files.contentsOfDirectory(atPath: build.path).contains(where: { $0 == name || $0 == sidecar }) {
            folder = build.appendingPathComponent("主分支-\(revision.prefix(8))-\(UUID().uuidString.prefix(6))", isDirectory: true)
            try files.createDirectory(at: folder, withIntermediateDirectories: false)
        }
        let target = folder.appendingPathComponent(name)
        var created = [URL]()
        do {
            if hasLicense {
                let license = artifact.appendingPathExtension("LICENSE.txt")
                let values = try license.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard values.isRegularFile == true && values.isSymbolicLink != true else {
                    throw LocalBuildError.message("主 JS 的授权说明文件类型异常。")
                }
                let copy = folder.appendingPathComponent(sidecar)
                try files.copyItem(at: license, to: copy)
                created.append(copy)
            }
            try files.copyItem(at: artifact, to: target)
            created.append(target)
            guard try JSFile.inspect(target, checkSyntax: false).sha256 == checksum else {
                throw LocalBuildError.message("主分支产物复制校验失败。")
            }
            try cancellation.check()
            return target
        } catch {
            for url in created { try? files.removeItem(at: url) }
            if folder != build { try? files.removeItem(at: folder) }
            throw error
        }
    }
}
