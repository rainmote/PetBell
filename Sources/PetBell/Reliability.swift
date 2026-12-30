import AppKit
import Foundation
import PetBellCore
import ServiceManagement
import UserNotifications

extension PetModel {
    static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.3.5"
    }

    func setPanelVisible(_ visible: Bool) {
        panelVisible = visible
        if visible && !setupPending {
            if page == .activity { markRead() }
            if page == .links { checkOrcaAccess() }
            if !preview {
                syncHooks()
                updateSystemStatus()
            }
        }
    }

    func record(_ note: Notice) {
        recent.insert(note, at: recent.firstIndex(where: { $0.at < note.at }) ?? recent.endIndex)
        if !panelVisible || page != .activity { unread.insert(note.id) }
        limitHistory()
        persistHistory()
        layout?()
    }

    func markRead(_ key: Key? = nil) {
        guard !unread.isEmpty else { return }
        if let key { unread.subtract(recent.filter { $0.row.id == key }.map(\.id)) } else { unread.removeAll() }
        persistHistory()
        layout?()
    }

    func clear() {
        forgetDesignBaseline()
        glanceOverflow.removeAll()
        recent.removeAll()
        unread.removeAll()
        persistHistory()
        clearNotifications()
        layout?()
    }

    func trimHistory(now: Date = Date()) {
        glanceOverflow.removeAll { !$0.isGlanceCompletion(now: now) }
        let old = recent.count
        recent.removeAll { now.timeIntervalSince($0.at) > HistoryStore.lifetime }
        if recent.count != old {
            unread.formIntersection(recent.map(\.id))
            persistHistory()
            layout?()
        }
    }

    func persistHistory() {
        guard let history else { return }
        let snapshot = recent, unviewed = unread, enabled = remember
        historyGeneration &+= 1
        let generation = historyGeneration
        historyIO.async { [weak self] in
            do {
                if enabled { try history.save(snapshot, unread: unviewed) } else { try history.clear() }
            } catch {
                Task { @MainActor in
                    if self?.historyGeneration == generation {
                        self?.systemNote = enabled ? "提醒记录无法保存，当前会话不受影响。" : "无法清除已存记录，请检查本机文件权限。"
                    }
                }
            }
        }
    }

    func snooze(minutes: Int, now: Date = Date()) {
        guard (1...1440).contains(minutes) else { return }
        let until = now.addingTimeInterval(Double(minutes) * 60)
        quietUntil = until
        quiet = true
        if !preview { defaults.set(until, forKey: "quietUntil") }
        scheduleWake()
    }
    func scheduleWake() {
        scheduledWake?.cancel()
        guard let end = quietUntil else { return }
        scheduledWake = Task { [weak self] in
            let interval = min(86400, max(0, end.timeIntervalSinceNow))
            try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
            if !Task.isCancelled { self?.resumeIfDue() }
        }
    }
    func resumeIfDue(now: Date = Date()) {
        if quiet, let end = quietUntil, now >= end { quiet = false }
    }

    var quietText: String {
        if let time = quietUntil, quiet {
            return "免打扰至 " + time.formatted(date: .omitted, time: .shortened)
        }
        return "免打扰已开启"
    }

    func requestRefresh() {
        guard !setupPending else { return }
        SourceIcons.shared.refresh()
        checkOrcaAccess()
        rescanJournals()
        refreshEpoch &+= 1
        redetecting = true
        resumeIfDue()
        if !preview {
            syncHooks()
            updateSystemStatus()
        }
        refreshWindow?.cancel()
        refreshWindow = Task { [weak self] in
            if let live = self?.t3Feed { await live.reconnect() }
            try? await Task.sleep(nanoseconds: 2_400_000_000)
            guard !Task.isCancelled else { return }
            self?.redetecting = false
        }
    }

    func updateSystemStatus() {
        guard !preview else { return }
        loginApproval = SMAppService.mainApp.status == .requiresApproval
        launchAtLogin = SMAppService.mainApp.status == .enabled
        guard Bundle.main.bundleIdentifier != nil else { return }
        Task { [weak self] in
            let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
            guard let self else { return }
            self.notificationsBlocked = status == .denied
            switch status {
            case .denied:
                self.systemAccess = "系统已关闭"
                if self.messages { self.messages = false }
            case .notDetermined: self.systemAccess = "未请求"
            default: self.systemAccess = self.messages ? "已允许" : "应用内关闭"
            }
        }
    }
    func chooseNotifications(_ on: Bool) {
        guard !preview, !choosingNotifications, Bundle.main.bundleIdentifier != nil else { return }
        if !on {
            messages = false
            clearNotifications()
            updateSystemStatus()
            return
        }
        choosingNotifications = true
        Task { [weak self] in
            let granted = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert])
            guard let self else { return }
            self.choosingNotifications = false
            self.messages = granted == true
            self.systemNote = granted == true ? "系统通知已启用，可点「试提醒」检查效果。" : "请在系统设置 → 通知中允许伴铃。"
            self.updateSystemStatus()
        }
    }
    func setLogin(_ on: Bool) {
        guard !preview, !serviceChangePending else { return }
        serviceChangePending = true
        Task {
            defer {
                serviceChangePending = false
                updateSystemStatus()
            }
            do {
                if on { try SMAppService.mainApp.register() } else { try await SMAppService.mainApp.unregister() }
                if SMAppService.mainApp.status == .requiresApproval {
                    systemNote = "请在系统设置 → 登录项中允许伴铃。"
                } else {
                    systemNote = on ? "登录时将自动打开伴铃。" : "已移除登录项。"
                }
            } catch { systemNote = "未能更改登录项。请把应用移至「应用程序」后再试。" }
        }
    }
    func showSystemSettings(login: Bool = false) {
        guard !preview else { return }
        hidePanel?()
        if login {
            SMAppService.openSystemSettingsLoginItems()
        } else if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    func sendNotification(_ note: Balloon, row: Row?) {
        guard !preview, messages, Bundle.main.bundleIdentifier != nil else { return }
        let id = (note.noticeID ?? UUID()).uuidString
        if let row {
            if row.phase == .waiting {
                removeWaitNotification(row.id)
                notificationWaits[row.id] = id
            }
            if notificationTargets.count >= 100,
                let old = notificationTargets.keys.first(where: { !notificationWaits.values.contains($0) })
            {
                notificationTargets.removeValue(forKey: old)
                UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [old])
            }
            notificationTargets[id] = row.id
        }
        let source = row?.source ?? note.iconSources.first
        let reminder = SystemReminder(
            id: id, note: note, row: row, thumbnail: source.flatMap(SourceIcons.shared.thumbnail))
        let key = row?.id
        Task { @MainActor [weak self] in
            @MainActor func current() -> Bool {
                guard let self, self.messages else { return false }
                return key == nil || self.notificationTargets[id] == key
            }
            do {
                try await reminder.deliver(ifCurrent: current) { request in
                    try await UNUserNotificationCenter.current().add(request)
                }
                // A correction can arrive while Notification Center is adding the old result.
                if !current() { self?.retractNotification(id) }
            } catch {
                guard current(), !Task.isCancelled else { return }
                self?.notificationTargets.removeValue(forKey: id)
                if let key, self?.notificationWaits[key] == id {
                    self?.notificationWaits.removeValue(forKey: key)
                }
                self?.systemNote = "系统通知未送达，请检查通知设置。"
                self?.updateSystemStatus()
            }
        }
    }
    func removeWaitNotification(_ key: Key) {
        guard let id = notificationWaits.removeValue(forKey: key) else { return }
        retractNotification(id)
    }
    func retractNotification(_ id: String) {
        notificationTargets.removeValue(forKey: id)
        if !preview && Bundle.main.bundleIdentifier != nil {
            let center = UNUserNotificationCenter.current()
            center.removePendingNotificationRequests(withIdentifiers: [id])
            center.removeDeliveredNotifications(withIdentifiers: [id])
        }
    }
    func clearNotifications(for source: Source? = nil) {
        guard !preview, Bundle.main.bundleIdentifier != nil else { return }
        let center = UNUserNotificationCenter.current()
        if let source {
            let ids = notificationTargets.filter { $0.value.source == source }.map(\.key)
            center.removePendingNotificationRequests(withIdentifiers: ids)
            center.removeDeliveredNotifications(withIdentifiers: ids)
            notificationTargets = notificationTargets.filter { $0.value.source != source }
            notificationWaits = notificationWaits.filter { $0.key.source != source }
        } else {
            center.removeAllPendingNotificationRequests()
            center.removeAllDeliveredNotifications()
            notificationWaits.removeAll()
            notificationTargets.removeAll()
        }
    }

    // Build this report from fixed fields. Never serialize a FeedInfo.note, error,
    // notification, key, application path, title, user name, or transcript.
    func healthReport(now: Date = Date()) -> String {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        var lines = [
            "伴铃 " + Self.version
                + " · macOS \(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"
        ]
        for src in Source.allCases {
            let state = enabled.contains(src) ? links[src]?.state ?? .ready : .disabled
            let hook = serviceIssues.contains(src) ? "需修复" : hooks.contains(src) ? "已配置" : "未配置"
            var text = src.name + " " + state.caption
            if src == .codex || src == .claude { text += " · 权限钩子" + hook }
            if src == .orca { text += orcaPush ? " · 已收到插件事件" : " · CLI" }
            if src == .alma { text += " · 本机 WebSocket" }
            if src.desktopCompletionOnly { text += " · 本机桌面应用 · 仅顶层任务完成" }
            if src == .t3 { text += useWS ? " · 优先实时" : " · 仅数据库" }
            text += lastEvent[src] == nil ? " · 本次未收到事件" : " · 本次收到过事件"
            lines.append(text)
        }
        lines += [
            "系统通知 " + systemAccess + " · 提示音" + (sounds ? "开" : "关") + " · 免打扰" + (quiet ? "开" : "关"),
            "本地历史" + (remember ? "开" : "关") + " · " + (playbackUnavailable ? "已切换备用形象" : "播放器无报错"),
        ]
        return lines.joined(separator: "\n")
    }

    func copyReport() {
        guard !preview else { return }
        NSPasteboard.general.clearContents()
        systemNote =
            NSPasteboard.general.setString(healthReport(), forType: .string) ? "已复制诊断信息，未包含会话或项目名称。" : "未能写入剪贴板。"
    }
}

extension Source {
    var desktopCompletionOnly: Bool { self == .gemini || self == .antigravity }
}

extension LinkState {
    var caption: String {
        switch self {
        case .active: return "监听中"
        case .disabled: return "已关闭"
        case .offline: return "未找到"
        case .ready: return "等待中"
        case .warning: return "需检查"
        }
    }
}

extension PetModel {
    var orcaExtension: URL? {
        guard let url = Bundle.main.resourceURL?.appendingPathComponent("Orca"),
            FileManager.default.fileExists(atPath: url.appendingPathComponent("orca-plugin.json").path)
        else { return nil }
        return url
    }

    func checkOrcaAccess() {
        guard !preview, !setupPending, enabled.contains(.orca),
            let cli = home.cli(.orca),
            !NSRunningApplication.runningApplications(withBundleIdentifier: "com.stablyai.orca").isEmpty
        else { return }
        accessCheck?.cancel()
        accessCheck = Task { [weak self] in
            let state = await OrcaAccess.check(cli: cli)
            guard !Task.isCancelled, self?.enabled.contains(.orca) == true else { return }
            self?.orcaAccess = state
        }
    }
    func reviewPlugin() {
        guard let url = orcaExtension, let text = OrcaAccess.reviewCommand(folder: url) else {
            systemNote = "请从完整版应用打开，或查看源码里的 Integrations/Orca。"
            return
        }
        NSPasteboard.general.clearContents()
        guard NSPasteboard.general.setString(text, forType: .string) else {
            systemNote = "未能写入剪贴板。"
            return
        }
        systemNote = "已复制命令。请在终端运行，并按 Orca 提示检查访问范围。"
    }
}
