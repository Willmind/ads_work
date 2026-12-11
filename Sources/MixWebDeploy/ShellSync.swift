import AppKit
import UserNotifications

enum SyncGoal { case js, kernel, both }

@MainActor
extension ShellPackModel {
    var syncPlatforms: [String] {
        form.allPlatforms ? ["arm64", "mac", "x86", "x64", "linux_x64"] : targets
    }

    func returnToShell() {
        shellVisible = true
        guard !otherTaskActive(), !locked, !showConfirmation, !showAdmin else { return }
        if let action = resumeOnReturn {
            resumeOnReturn = nil
            start(action, synchronized: true)
        } else if source == nil && !locked && !syncFailure {
            shouldSyncOnInspect = true
            inspect()
        } else if !locked && !syncFailure {
            refreshLatestIfNeeded()
        }
    }

    var needsLatestJS: Bool {
        form.jsMode == "latest" && (form.catalog.js == nil || !jsAccess.recentlyRead)
    }

    var needsLatestKernel: Bool {
        guard form.kernelMode == "latest" else { return false }
        let version = selectedKernel
        guard !version.isEmpty, kernelAccess.recentlyRead, form.catalog.kernelDate != nil else { return true }
        let available = Set(form.catalog.kernels.filter { $0.version == version }.map(\.platform))
        return !Set(syncPlatforms).isSubset(of: available)
    }

    var requiredCatalogRefresh: SyncGoal? {
        if needsLatestJS { return needsLatestKernel ? .both : .js }
        return needsLatestKernel ? .kernel : nil
    }

    func refreshLatestIfNeeded() {
        guard source != nil, !otherTaskActive(), !showConfirmation, !showAdmin, !targets.isEmpty else { return }
        if let goal = requiredCatalogRefresh { refresh(goal) }
    }

    func viewAdmin() {
        if admin == nil {
            admin = makeAdmin()
            admin?.open(failedPage ?? .kernel)
        }
        showAdmin = true
    }

    func adminDismissed() {
        if isSyncing { admin?.resumeInBackground() }
        else { releaseBrowser() }
        if shellVisible, !otherTaskActive(), !locked, let action = resumeOnReturn {
            resumeOnReturn = nil
            start(action, synchronized: true)
        }
    }

    func readVisiblePage(_ input: String) {
        let requested = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard requested.isEmpty || requested.range(of: #"^[0-9]{2,4}$"#, options: .regularExpression) != nil else {
            syncMessage = "请填写 2 至 4 位的 Chrome 版本号。"
            return
        }
        let goal: SyncGoal = admin?.page == .js ? .js : .kernel
        refresh(goal, requested: requested, reusePage: true)
    }

    private func releaseBrowser() {
        admin?.stop()
        admin = nil
    }

    func clearSyncStatus() {
        failedPage = nil
        requestedChrome = ""
        syncMessage = ""
        syncFailure = false
        syncDone = 0
        syncTotal = 0
        waitingForLogin = false
        releaseBrowser()
    }

    func cancelSync() {
        guard isSyncing else { return }
        syncTask?.cancel()
        syncTask = nil
        pendingAction = nil
        resumeOnReturn = nil
        showAdmin = false
        isSyncing = false
        if jsAccess == .checking { jsAccess = .unknown }
        if kernelAccess == .checking { kernelAccess = .unknown }
        clearSyncStatus()
        outcome = .cancelled
        phase = "已取消同步"
        syncLog("已取消同步，保留原资源清单。")
    }

    func refresh(_ goal: SyncGoal = .both, then action: String? = nil,
                 requested: String = "", reusePage: Bool = false) {
        guard !locked, !showConfirmation, !otherTaskActive() else { return }
        let platforms = syncPlatforms
        guard goal == .js || !platforms.isEmpty else { fail("请至少选择一个 Mac 架构再同步。"); return }
        if !reusePage { releaseBrowser() }
        let session = admin ?? makeAdmin()
        admin = session
        syncGoal = goal
        requestedChrome = requested
        failedPage = nil
        pendingAction = action
        retryAction = nil
        syncVersions = ("", "")
        syncMessage = goal == .kernel ? "正在连接内核管理…" : "正在连接 JS 版本管理…"
        isSyncing = true
        outcome = .idle
        syncFailure = false
        failed = false
        syncDone = 0
        syncTotal = (goal == .kernel ? 0 : 1) + (goal == .js ? 0 : 1 + platforms.count) + 1
        log = ""
        phase = "正在同步资源"
        syncLog("开始同步正式后台")
        let started = ContinuousClock.now
        syncTask = Task {
            guard !Task.isCancelled, session === admin else { return }
            do {
                let catalog = try await readCatalog(session, goal: goal, platforms: platforms, requested: requested)
                try Task.checkCancellation()
                guard session === admin else { return }
                // Commit only a complete snapshot. Never mix a partial read with the previous sync.
                setCatalog(catalog, chosen: requested.isEmpty ? nil : requested)
                if goal != .kernel { updateAccess(js: true, state: .read(.now)) }
                if goal != .js { updateAccess(js: false, state: .read(.now)) }
                syncDone = syncTotal
                let elapsed = started.duration(to: .now).components.seconds
                syncMessage = "同步完成 · 用时 \(elapsed) 秒"
                syncLog("已保存资源清单，用时 \(elapsed) 秒")
                let next = pendingAction
                pendingAction = nil
                isSyncing = false
                syncTask = nil
                releaseBrowser()
                if let next {
                    // Keep the approval dialog on the packaging tab and never overlap a different workspace's job.
                    if (!shellVisible && next == "build" && form.official) || showAdmin {
                        resumeOnReturn = next
                        phase = "同步完成，等待继续"
                        if !shellVisible { syncLog("返回壳打包后继续原任务。") }
                    } else { start(next, synchronized: true) }
                }
                showAdmin = false
                notifySync("资源同步完成", detail: resumeOnReturn != nil && !shellVisible ? "返回壳打包继续原任务。" : "已保存所选资源的清单。")
            } catch {
                guard !Task.isCancelled, session === admin else { return }
                if jsAccess == .checking { jsAccess = .unknown }
                if kernelAccess == .checking { kernelAccess = .unknown }
                waitingForLogin = false
                syncTask = nil
                isSyncing = false
                pendingAction = nil
                failedPage = session.page
                if !showAdmin { releaseBrowser() }
                syncFailure = true
                failed = true
                phase = "同步未完成"
                syncMessage = (error as? LocalBuildError)?.localizedDescription ?? "读取失败，请检查后台后重试。"
                syncLog(syncMessage)
                syncLog("已保留原资源清单。重试同步成功后，可重新发起导出或打包。")
                notifySync(phase, detail: syncMessage)
            }
        }
    }

    private func readCatalog(_ session: AdminSyncSession, goal: SyncGoal, platforms: [String],
                             requested: String) async throws -> ShellCatalog {
        var catalog = form.catalog
        var stage = ""
        let names = ["arm64": "Mac Apple Silicon", "mac": "Mac Intel", "x86": "Windows x86",
                     "x64": "Windows x64", "linux_x64": "Linux x64"]
        func read<T: Decodable>(_ type: T.Type, _ page: AdminSyncSession.Page,
                                target: String = "", version: String = "") async throws -> T {
            syncMessage = stage
            do {
                return try await session.read(type, page: page, target: target, version: version) { state in
                    guard session === self.admin, !Task.isCancelled else { return }
                    let login = state == .login || state == .expired
                    let access: AdminAccess = login && self.previouslyReadAdmin ? .expired : state
                    self.updateAccess(js: page == .js, state: access)
                    if login && !self.waitingForLogin {
                        self.waitingForLogin = true
                        self.phase = "等待登录"
                        self.syncMessage = "\(access.label)，登录后自动继续。"
                        self.syncLog(self.syncMessage)
                        self.showAdmin = true
                    } else if state == .checking && self.waitingForLogin {
                        self.waitingForLogin = false
                        self.phase = "正在同步资源"
                        self.syncMessage = stage
                        self.syncLog("正在继续读取\(page.name)")
                    }
                }
            } catch {
                try Task.checkCancellation()
                if (page == .js ? jsAccess : kernelAccess) == .checking {
                    updateAccess(js: page == .js, state: .unavailable)
                }
                if !target.isEmpty, let name = names[target] { syncLog("\(name) 资源读取中断") }
                throw error
            }
        }
        if goal != .kernel {
            stage = "正在读取最新正式版 JS…"
            let js = try await read(ClientAsset.self, .js)
            try Task.checkCancellation()
            catalog.js = js
            catalog.jsDate = .now
            syncVersions.js = js.version
            syncDone += 1
            syncLog("已读取正式版 JS \(js.version) 的链接和 MD5")
        }
        if goal != .js {
            stage = "正在查找 Chrome 内核…"
            let version = try await read(String.self, .kernel, target: "version", version: requested)
            try Task.checkCancellation()
            syncVersions.kernel = version
            syncDone += 1
            syncLog("已选择 Chrome \(version)，共 \(platforms.count) 个平台")
            var rows: [KernelAsset] = []
            for platform in platforms {
                let name = names[platform] ?? platform
                stage = "正在读取 \(name) 的下载链接和 MD5…"
                let row = try await read(KernelAsset.self, .kernel, target: platform, version: version)
                try Task.checkCancellation()
                guard row.platform == platform, row.version == version else {
                    throw LocalBuildError.message("\(name) 的 Chrome 版本或平台不匹配，请重新同步。")
                }
                rows.append(row)
                syncDone += 1
                syncLog("\(name) · Chrome \(version) · 已读取链接和 MD5")
            }
            catalog.kernels.removeAll { $0.version == version ||
                (requested.isEmpty && (Int($0.version) ?? 0) > (Int(version) ?? 0)) }
            catalog.kernels += rows
            catalog.kernelDate = requested.isEmpty ? .now : nil
        }
        return catalog
    }

    private func syncLog(_ text: String) {
        append(Date.now.formatted(date: .omitted, time: .standard) + "  " + text)
    }

    func setSyncNotifications(_ enabled: Bool) {
        notifyOnSync = enabled
        defaults.set(enabled, forKey: "shell.notifyOnSync")
        guard enabled else { return }
        Task {
            let allowed = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert])
            if allowed != true {
                setSyncNotifications(false)
                syncLog("未开启通知，可在 macOS 系统设置中允许此应用发送通知。")
            }
        }
    }

    private func notifySync(_ title: String, detail: String) {
        guard notifyOnSync else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = detail
        let request = UNNotificationRequest(identifier: "shell.sync", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { _ in }
    }
}
