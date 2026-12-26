import AppKit
import PetBellCore
import ServiceManagement
import SwiftUI
import UserNotifications

enum PetPose: String, CaseIterable, Sendable {
    case resting, busy, waiting, cheering, upset, wave, dragging, sleepy
    var names: [String] {
        switch self {
        case .resting: return ["待机呼吸休闲", "东张西望", "待机呼吸休闲", "超大伸懒腰"]
        case .busy: return ["写代码", "工作状态-忙碌点按", "轻快记录", "工作状态-思考冒泡", "工作状态-清点归档"]
        case .waiting: return ["工作状态-原地踱步张望", "工作状态-思考冒泡"]
        case .cheering: return ["工作状态-雀跃庆祝"]
        case .upset: return ["工作状态-垂头叹气冒汗"]
        case .wave: return ["点击回应-元气挥手", "点击回应-开心跃动"]
        case .dragging: return ["被鼠标拖拽悬空反馈"]
        case .sleepy: return ["睡觉-循环"]
        }
    }
    var atlasFrames: (row: Int, count: Int, duration: Double) {
        switch self {
        case .resting: return (0, 6, 0.26)
        case .busy: return (7, 6, 0.17)
        case .waiting: return (6, 6, 0.23)
        case .cheering: return (4, 5, 0.15)
        case .upset: return (5, 8, 0.21)
        case .wave: return (3, 4, 0.19)
        case .dragging: return (1, 8, 0.12)
        case .sleepy: return (0, 1, 1)
        }
    }
}
struct Balloon: Identifiable {
    let id = UUID()
    var title: String
    var sub: String
    var phase: Phase
    var source: Source?
    var target: Key?
    var pinned: Bool = false
    var demo: Bool = false
    var noticeID: UUID? = nil
    // Never use these to navigate. A summary opens Activity and a demo can only dismiss itself.
    var representedSources: [Source] = []
    var project: String? = nil
    var iconSources: [Source] { source.map { [$0] } ?? representedSources }
    var size: NSSize { project == nil ? NSSize(width: 273, height: 94) : NSSize(width: 324, height: 108) }
}

/// One privacy decision for every view, tooltip, VoiceOver label and notification.
struct TaskNames {
    let app: String
    let primary: String?
    let project: String?
    var title: String { primary ?? app }
    var hint: String { [app, primary, project].compactMap { $0 }.joined(separator: " · ") }

    init(_ row: Row, expanded: Bool, conversations: Bool) {
        app = row.source.name
        let workspace = expanded && !row.label.isEmpty ? row.label : nil
        let thread = expanded && conversations && !row.conversation.isEmpty ? row.conversation : nil
        primary = thread ?? workspace
        project = thread != nil && thread != workspace ? workspace : nil
    }
}
enum Page: String, CaseIterable { case activity = "动态", links = "接入", settings = "偏好", health = "诊断" }

@MainActor
final class PetModel: ObservableObject {
    let defaults: UserDefaults
    let home: Home
    let preview: Bool
    @Published var page = Page.activity {
        didSet {
            if panelVisible && page == .activity { markRead() }
            if panelVisible && page == .links { checkOrcaAccess() }
        }
    }
    @Published var setupPending = false
    @Published var panelHeight: CGFloat = 604
    @Published var unread = Set<UUID>()
    @Published var remember = true {
        didSet {
            save("remember", remember)
            if oldValue != remember { forgetDesignBaseline() }
            persistHistory()
        }
    }
    @Published var quietUntil: Date?
    @Published var systemAccess = "未开启"
    @Published var notificationsBlocked = false
    @Published var loginApproval = false
    @Published var serviceIssues = Set<Source>()
    @Published var redetecting = false
    @Published var conservePower = false { didSet { save("conservePower", conservePower) } }
    var lastEvent = [Source: Date]()
    var lastHook = [Source: Date]()
    var lastCheck = [Source: Date]()
    var panelVisible = false
    let history: HistoryStore?
    let historyIO = DispatchQueue(label: "io.petbell.history", qos: .utility)
    var t3Feed: T3Live?
    var refreshEpoch = 0
    var refreshWindow: Task<Void, Never>?
    var scheduledWake: Task<Void, Never>?
    var choosingNotifications = false
    var serviceChangePending = false
    var notificationWaits = [Key: String]()
    var historyGeneration = 0
    @Published var links: [Source: FeedInfo] = [:]
    @Published var enabled: Set<Source>
    @Published var running: [Row] = []
    @Published var recent: [Notice] = []
    var glanceOverflow = [Notice]()
    var designCutoff = Date.distantPast
    @Published var hoverEnabled: Bool { didSet { save("hoverTasks", hoverEnabled) } }
    var showActivity: (() -> Void)?
    var hideGlance: (() -> Void)?
    @Published var balloon: Balloon?
    @Published var hooks: Set<Source> = []
    @Published var systemNote = ""
    @Published var orcaPush = false
    @Published var orcaAccess = OrcaAccess()
    var accessCheck: Task<Void, Never>?
    @Published var launchAtLogin = false
    @Published var petVisible: Bool { didSet { save("show", petVisible) } }
    @Published var sounds: Bool { didSet { save("sounds", sounds) } }
    @Published var expanded: Bool {
        didSet {
            refreshBalloonNames()
            if oldValue && !expanded { clearNotifications() }
            save("details", expanded)
        }
    }
    @Published var showConversationNames: Bool {
        didSet {
            refreshBalloonNames()
            if oldValue && !showConversationNames && expanded { clearNotifications() }
            save("showConversationNames", showConversationNames)
        }
    }
    @Published var messages: Bool { didSet { save("notifications", messages) } }
    @Published var size: Double { didSet { save("height", size) } }
    @Published var quiet: Bool {
        didSet {
            save("quiet", quiet)
            if quiet {
                hideCurrent()
            } else {
                scheduledWake?.cancel()
                scheduledWake = nil
                quietUntil = nil
                if !preview { defaults.removeObject(forKey: "quietUntil") }
                restoreWait(includePending: true)
            }
            layout?()
        }
    }
    @Published var confirmAlerts: Bool {
        didSet {
            save("confirmAlerts", confirmAlerts)
            if !confirmAlerts && balloon?.phase == .waiting { hideCurrent() } else { restoreWait() }
        }
    }
    @Published var finishAlerts: Bool {
        didSet {
            save("finishAlerts", finishAlerts)
            if !finishAlerts && balloon?.phase.terminal == true { hideCurrent() }
        }
    }
    @Published var useWS: Bool {
        didSet {
            save("useWS", useWS)
            requestRefresh()
        }
    }
    let wardrobe: Wardrobe
    let media: URL?
    @Published var playbackUnavailable = false
    var layout: (() -> Void)?
    var hidePanel: (() -> Void)?
    var resetPosition: (() -> Void)?
    var openPanel: (() -> Void)?
    var openRoles: (() -> Void)?
    var quit: (() -> Void)?
    var drag = false { didSet { layout?() } }
    private var ledger = Ledger()
    private var acknowledged = [Key: Int]()
    private var delayed = [Key: Task<Void, Never>]()
    private var later: Task<Void, Never>?
    private var transient = 0
    private var began = Date()
    private var lastSound = Date.distantPast
    private var burst = [Notice]()
    private var pendingSound: NSSound?
    var notificationTargets = [String: Key]()
    private var polling = [Task<Void, Never>]()
    private var journals = [Source: JournalFeed]()
    private var journalTasks = [Source: Task<Void, Never>]()
    private var monitors = [Source: JournalChanges]()
    private var inbox: Inbox?
    private var overridePose: PetPose?
    private var lastPoseChange = Date()
    private var lastCleanup = Date()
    private var sourceEpoch: [Source: Int] = [:]
    private var pluginHeard = Date.distantPast
    private var orcaLookup: Task<Void, Never>?

    var waiting: [Row] { running.filter { $0.phase == .waiting } }
    var connectedCount: Int { links.values.filter { $0.state == .active }.count }
    var workingCount: Int { running.filter { $0.phase == .working }.count }
    var mediaName: String {
        if playbackUnavailable { return Assets.fallbackName + " · 备用" }
        return wardrobe.active.name
    }
    var pose: PetPose {
        if drag { return .dragging }
        if let b = balloon {
            switch b.phase {
            case .waiting: return .waiting
            case .completed, .ended: return .cheering
            case .failed: return .upset
            case .idle: return .wave
            default: break
            }
        }
        if !waiting.isEmpty { return .waiting }
        if workingCount > 0 { return .busy }
        if let overridePose { return overridePose }
        return Date().timeIntervalSince(lastPoseChange) > 240 ? .sleepy : .resting
    }
    func save(_ key: String, _ value: Any) {
        if !preview { defaults.set(value, forKey: key) }
        layout?()
    }

    init(home: Home = Home(), preview: Bool = false, history: HistoryStore? = nil) {
        self.home = home
        self.history = history ?? (preview ? nil : HistoryStore(home))
        self.preview = preview
        let p = preview ? UserDefaults(suiteName: "app.petbell.preview")! : .standard
        defaults = p
        p.register(defaults: [
            "show": true, "hoverTasks": true, "height": 168.0, "sounds": true, "confirmAlerts": true,
            "finishAlerts": true,
            "useWS": true, "details": true, "showConversationNames": true, "remember": true,
        ])
        enabled = Set(Source.allCases.filter { !p.bool(forKey: "off." + $0.rawValue) })
        hoverEnabled = p.bool(forKey: "hoverTasks")
        if !preview { designCutoff = Date(timeIntervalSince1970: p.double(forKey: "designHistoryClearedAt")) }
        petVisible = p.bool(forKey: "show")
        size = min(268, max(98, p.double(forKey: "height")))
        sounds = p.bool(forKey: "sounds")
        expanded = p.bool(forKey: "details")
        showConversationNames = p.bool(forKey: "showConversationNames")
        messages = p.bool(forKey: "notifications")
        let until = p.object(forKey: "quietUntil") as? Date
        let muted = p.bool(forKey: "quiet") && (until ?? .distantFuture) > Date()
        quiet = muted
        quietUntil = muted ? until : nil
        remember = p.bool(forKey: "remember")
        conservePower = p.bool(forKey: "conservePower")
        finishAlerts = p.bool(forKey: "finishAlerts")
        confirmAlerts = p.bool(forKey: "confirmAlerts")
        useWS = p.bool(forKey: "useWS")
        media =
            preview
            ? nil
            : Assets.locate(
                p.string(forKey: "mediaPath"), home: home, explicit: p.bool(forKey: "customLibrary"))
        wardrobe = Wardrobe(home, media: media, defaults: preview ? nil : p, readLibrary: !preview)
        wardrobe.onChange = { [weak self] in
            self?.objectWillChange.send()
            self?.layout?()
        }
        if let store = self.history {
            if remember {
                do { (recent, unread) = try store.load() } catch { systemNote = "上次的提醒记录无法读取，监听仍可使用。" }
            } else {
                try? store.clear()
            }
        }
        if !preview {
            setupPending = !p.bool(forKey: "introduced")
            if !quiet && until != nil {
                p.removeObject(forKey: "quietUntil")
                p.set(false, forKey: "quiet")
            }
            if quietUntil != nil { scheduleWake() }
            // Keep the local library available if the app is moved to Applications.
            if let media, Bundle.main.bundleURL.pathExtension == "app",
                p.string(forKey: "mediaPath") != media.path
            {
                p.set(media.resolvingSymlinksInPath().path, forKey: "mediaPath")
            }
            launchAtLogin = SMAppService.mainApp.status == .enabled
            if !setupPending { syncHooks() }
        }
    }
    func syncHooks() {
        let config = Hooks(home)
        hooks = Set([Source.codex, .claude].filter { enabled.contains($0) && config.has($0) })
        serviceIssues = hooks.filter { !config.operational($0) }
    }
    func toggle(_ src: Source, _ new: Bool) {
        if new {
            enabled.insert(src)
            links[src] = FeedInfo(.ready, "正在检测")
        } else {
            enabled.remove(src)
            if src == .orca {
                accessCheck?.cancel()
                orcaLookup?.cancel()
                orcaLookup = nil
                orcaAccess = OrcaAccess()
                orcaPush = false
            }
            links[src] = FeedInfo(.disabled, "已关闭")
            clearNotifications(for: src)
            lastCheck.removeValue(forKey: src)
            lastEvent.removeValue(forKey: src)
            lastHook.removeValue(forKey: src)
            ledger.remove(src)
            running = ledger.active
            if balloon?.source == src { hideCurrent() }
            for k in Array(delayed.keys) where k.source == src { delayed.removeValue(forKey: k)?.cancel() }
        }
        sourceEpoch[src, default: 0] += 1
        if !polling.isEmpty {
            if src == .codex || src == .claude {
                manageJournal(src)
                if !preview { syncHooks() }
            }
            if src == .t3 && !new, let live = t3Feed { Task { await live.stop() } }
        }
        save("off." + src.rawValue, !new)
    }
    func info(_ source: Source, _ state: FeedInfo) {
        if enabled.contains(source) { lastCheck[source] = Date() }
        if enabled.contains(source), links[source] != state {
            links[source] = state
            layout?()
        }
    }
    func accept(_ events: [Signal]) {
        guard !events.isEmpty else { return }
        var changed = false
        for s in events where enabled.contains(s.source) {
            if s.source == .orca && s.phase.active && s.run.isEmpty {
                if let prev = ledger.row(s.key), prev.phase.terminal, s.at < prev.at { continue }
            }
            let old = ledger.row(s.key)
            if !s.baseline && !s.namesOnly && s.phase != .idle { lastEvent[s.source] = Date() }
            let note = ledger.push(s)
            let current = ledger.row(s.key)
            let renamed = old?.label != current?.label || old?.conversation != current?.conversation
            if renamed, old != nil, let current {
                refreshNoticeNames(current)
                if balloon?.target == current.id && balloon?.phase == current.phase { refreshBalloonNames() }
            }
            if old?.serial != current?.serial || renamed {
                changed = true
            }
            if old?.serial != current?.serial {
                if current?.phase != .waiting {
                    acknowledged.removeValue(forKey: s.key)
                    removeWaitNotification(s.key)
                }
                if current?.phase.attention != true { delayed.removeValue(forKey: s.key)?.cancel() }
            }
            guard let note else { continue }
            queue(note)
        }
        if changed {
            running = ledger.active
            lastPoseChange = Date()
            if let b = balloon, let key = b.target {
                let phase = ledger.row(key)?.phase
                if (b.pinned && phase != .waiting) || (!b.pinned && phase?.active == true) {
                    hideCurrent()
                }
            }
            if balloon == nil && waiting.count > 0 { restoreWait() }
            layout?()
        }
    }
    private func queue(_ note: Notice) {
        let key = note.row.id
        delayed[key]?.cancel()
        let wasQuiet = quiet
        delayed[key] = Task { [weak self] in
            // Give chained turns a short chance to continue, and coalesce very short permission prompts.
            try? await Task.sleep(nanoseconds: note.row.phase == .waiting ? 140_000_000 : 490_000_000)
            guard !Task.isCancelled, let self else { return }
            self.delayed.removeValue(forKey: key)
            guard self.enabled.contains(key.source), let current = self.ledger.row(key),
                current.phase.attention,
                current.serial == note.row.serial
                    || (current.phase.terminal && note.row.phase.terminal
                        && current.signal.run == note.row.signal.run)
            else { return }
            let id = current.signal.designCompletionID ?? note.id
            self.record(Notice(current, at: current.phase.terminal ? min(current.at, note.at) : note.at, id: id))
            guard !self.quiet else { return }
            if wasQuiet {
                self.restoreWait()
                return
            }
            if note.row.phase == .waiting {
                guard self.confirmAlerts, current.phase == .waiting,
                    self.acknowledged[key] != current.serial
                else { return }
            } else {
                guard self.finishAlerts, current.phase.terminal, current.phase != .cancelled else { return }
            }
            self.announce(current, noticeID: id)
        }
    }
    func names(_ row: Row) -> TaskNames {
        TaskNames(row, expanded: expanded, conversations: showConversationNames)
    }
    private func refreshBalloonNames() {
        guard var current = balloon else { return }
        if current.demo {
            updateDemo(&current)
            balloon = current
            return
        }
        guard let target = current.target else { return }
        let row = ledger.row(target) ?? recent.first { $0.id == current.noticeID }?.row
        let text = row.map { names($0) }
        current.sub = text?.primary ?? "点这里返回应用"
        current.project = text?.project
        balloon = current
    }
    private func refreshNoticeNames(_ current: Row) {
        // A pane key can be reused for a different Orca session. Only update
        // that run. A thread rename in other sources applies across turns.
        func updated(_ note: Notice) -> Notice? {
            guard note.row.id == current.id,
                current.source != .orca || note.row.signal.run == current.signal.run,
                note.row.label != current.label || note.row.conversation != current.conversation
            else { return nil }
            var row = note.row
            row.signal.label = current.label
            row.signal.conversation = current.signal.conversation
            return Notice(row, at: note.at, id: note.id, opened: note.opened)
        }
        for i in recent.indices {
            if let replacement = updated(recent[i]) { recent[i] = replacement }
        }
        for i in glanceOverflow.indices {
            if let replacement = updated(glanceOverflow[i]) { glanceOverflow[i] = replacement }
        }
    }
    func caption(_ row: Row) -> String {
        switch row.phase {
        case .waiting: return row.signal.detail.isEmpty ? "需要你确认" : row.signal.detail
        case .ended: return "本轮已结束"
        case .completed: return "任务完成了"
        case .failed: return "任务出错了"
        default: return row.phase.title
        }
    }
    private func announcement(_ row: Row) -> Balloon {
        let line = caption(row)
        let text = names(row)
        return Balloon(
            title: row.source.name + " · " + line, sub: text.primary ?? "点这里返回应用", phase: row.phase,
            source: row.source, target: row.id, pinned: row.phase == .waiting, project: text.project)
    }
    func announce(_ row: Row, noticeID: UUID? = nil) {
        var b = announcement(row)
        b.noticeID = noticeID
        if row.phase == .waiting {
            burst.removeAll()
            show(b, seconds: nil)
        } else {
            let now = Date()
            if balloon?.phase.terminal != true || balloon?.demo == true { burst.removeAll() }
            burst.removeAll { now.timeIntervalSince($0.at) > 4 || $0.row.id == row.id }
            burst.append(Notice(row, at: now))
            let duration: Double = waiting.isEmpty ? 8 : 4
            if burst.count > 1 {
                let errors = burst.filter { $0.row.phase == .failed }.count
                let summary = errors > 0 ? "\(burst.count) 项结束，\(errors) 项出错" : "\(burst.count) 项任务已结束"
                var sources = [Source]()
                for item in burst.reversed() where !sources.contains(item.row.source) {
                    sources.append(item.row.source)
                }
                let subtitle: String
                switch sources.count {
                case 1: subtitle = sources[0].name + " · 查看动态"
                case 2: subtitle = sources.map(\.name).joined(separator: "、")
                default: subtitle = "\(sources.count) 个应用 · 查看动态"
                }
                show(
                    Balloon(
                        title: summary, sub: subtitle,
                        phase: errors > 0 ? .failed : .ended, representedSources: sources), seconds: duration)
            } else {
                show(b, seconds: duration)
            }
        }
        playSound(row.phase)
        if messages && !preview { sendNotification(b, row: row) }
    }
    func playSound(_ phase: Phase) {
        guard sounds, !preview, Date().timeIntervalSince(lastSound) > 1.15 else { return }
        let tone = phase == .waiting ? "Ping" : phase == .failed ? "Basso" : "Pop"
        pendingSound = NSSound(named: NSSound.Name(tone))
        pendingSound?.volume = 0.38
        pendingSound?.play()
        lastSound = Date()
    }
    func show(_ b: Balloon, seconds: Double?) {
        later?.cancel()
        lastPoseChange = Date()
        balloon = b
        layout?()
        if let seconds {
            later = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                guard !Task.isCancelled, self?.balloon?.id == b.id else { return }
                self?.hideCurrent()
            }
        }
    }
    func restoreWait(includePending: Bool = false) {
        guard balloon == nil, !quiet, confirmAlerts,
            let row = waiting.first(where: {
                acknowledged[$0.id] != $0.serial && (includePending || delayed[$0.id] == nil)
            })
        else { return }
        show(announcement(row), seconds: nil)
    }
    func hideCurrent(ack: Bool = false) {
        if ack, let key = balloon?.target {
            if balloon?.pinned == true {
                acknowledged[key] = ledger.row(key)?.serial
                removeWaitNotification(key)
            }
            markRead(key)
        }
        later?.cancel()
        balloon = nil
        restoreWait()
        layout?()
    }
    func completeSetup(requestNotifications: Bool = false) {
        guard setupPending else { return }
        if !preview { defaults.set(true, forKey: "introduced") }
        setupPending = false
        page = .links
        if !preview {
            syncHooks()
            start()
            if requestNotifications && !enabled.isEmpty && !messages {
                chooseNotifications(true)
            }
        }
        layout?()
    }
    private func updateDemo(_ b: inout Balloon) {
        let sample = b.iconSources.first?.name ?? "提醒测试"
        b.sub = expanded ? (showConversationNames ? "检查发布说明" : "示例项目") : sample + " · 点按收起"
        b.project = expanded && showConversationNames ? "示例项目" : nil
    }
    func test(_ phase: Phase) {
        if !petVisible { petVisible = true }
        hidePanel?()
        let priority: [Source] = [phase == .waiting ? .openDesign : .codex] + Source.allCases
        let sample =
            priority.first { enabled.contains($0) && SourceIcons.shared.image($0) != nil }
            ?? priority.first(where: enabled.contains)
        var demo = Balloon(
            title: (sample?.name ?? "伴铃") + (phase == .waiting ? " · 需要确认（示例）" : " · 任务完成（示例）"),
            sub: "", phase: phase, demo: true, representedSources: sample.map { [$0] } ?? [])
        updateDemo(&demo)
        show(demo, seconds: 6)
        playSound(phase)
        if messages && !preview, let balloon { sendNotification(balloon, row: nil) }
    }
    func wave() {
        guard running.isEmpty, balloon == nil else { return }
        overridePose = .wave
        transient += 1
        let n = transient
        lastPoseChange = Date()
        layout?()
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            guard self?.transient == n else { return }
            self?.overridePose = nil
            self?.layout?()
        }
    }
    func openedNotification(_ id: String, source: Source) {
        let match = UUID(uuidString: id).flatMap { value in
            (recent + glanceOverflow).first(where: { $0.id == value && $0.row.source == source })?.id
        }
        returnTo(source, target: notificationTargets.removeValue(forKey: id), noticeID: match)
    }
    func returnTo(_ source: Source, target: Key? = nil, noticeID: UUID? = nil) {
        if let noticeID { markOpened(noticeID) }
        if balloon?.source == source, let target, balloon?.target == target,
            noticeID == nil || balloon?.noticeID == noticeID
        {
            hideCurrent(ack: true)
        }
        if let target, noticeID == nil { markRead(target) }
        hideGlance?()
        hidePanel?()
        guard !preview else { return }
        let ids = source.launchBundleIDs
        if let target, target.source == source {
            let env =
                source == .t3
                ? try? String(
                    contentsOf: home.t3.appendingPathComponent("userdata/environment-id"), encoding: .utf8) : nil
            let receivers = source == .codex ? ["com.openai.codex"] : ids
            if let link = LocalLink.thread(target, t3Environment: env),
                let app = receivers.compactMap({ id in
                    NSRunningApplication.runningApplications(withBundleIdentifier: id).first?.bundleURL
                }).first
                    ?? receivers.compactMap({ NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) })
                    .first
            {
                NSWorkspace.shared.open(
                    [link], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration()
                ) { [weak self] _, error in
                    if error != nil { Task { @MainActor in self?.returnTo(source) } }
                }
                return
            }
        }
        for id in ids {
            if let app = NSRunningApplication.runningApplications(withBundleIdentifier: id).first {
                app.activate(options: [.activateAllWindows])
                return
            }
        }
        if let url = ids.compactMap({ NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }).first {
            NSWorkspace.shared.openApplication(
                at: url, configuration: NSWorkspace.OpenConfiguration(), completionHandler: nil)
        } else {
            page = .activity
            openPanel?()
        }
    }
    func changeHook(_ src: Source, enable: Bool) {
        do {
            let executable = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/PetBellRelay")
            try Hooks(home).apply(src, enable: enable, executable: executable)
            syncHooks()
            systemNote =
                enable
                ? (src == .codex ? "已添加。请在 Codex 的 /hooks 中审核伴铃钩子。" : "已添加。请重开 Claude Code 会话。")
                : "已移除伴铃的钩子，其他配置已保留。"
        } catch { systemNote = error.localizedDescription }
    }
    func stop() {
        orcaLookup?.cancel()
        orcaLookup = nil
        scheduledWake?.cancel()
        refreshWindow?.cancel()
        accessCheck?.cancel()
        journalTasks.values.forEach { $0.cancel() }
        journals.removeAll()
        journalTasks.removeAll()
        monitors.removeAll()
        inbox?.retire()
        inbox = nil
        t3Feed = nil
        historyIO.sync {}
        polling.forEach { $0.cancel() }
        polling = []
        delayed.values.forEach { $0.cancel() }
        delayed.removeAll()
        later?.cancel()
        later = nil
    }
}

extension PetModel {
    private func watch(_ delay: UInt64) async {
        try? await Task.sleep(nanoseconds: delay * 1_000_000)
    }
    func start() {
        guard !preview, !setupPending, polling.isEmpty else { return }
        updateSystemStatus()
        startFeeds()
    }
    #if DEBUG
        func startTestJournals() {
            let tmp = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().path
            guard preview, home.root.resolvingSymlinksInPath().path.hasPrefix(tmp + "/"),
                home.root.lastPathComponent.hasPrefix("petbell-flow-"), polling.isEmpty
            else { return }
            enabled = [.codex, .claude]
            startFeeds()
        }
    #endif
    func rescanJournals() {
        for monitor in monitors.values { monitor.requestScan() }
    }
    private func manageJournal(_ source: Source) {
        journalTasks.removeValue(forKey: source)?.cancel()
        journals.removeValue(forKey: source)
        monitors.removeValue(forKey: source)
        guard enabled.contains(source) else {
            infoOff(source)
            return
        }
        let monitor = JournalChanges(home, source: source)
        let observer = JournalFeed(home, source: source, notify: monitor.notifier)
        journals[source] = observer
        monitors[source] = monitor
        let epoch = sourceEpoch[source, default: 0]
        journalTasks[source] = Task { [weak self] in
            for await change in monitor.changes {
                guard !Task.isCancelled else { return }
                let (events, link) = await observer.tick(discoverNew: change == .directory)
                guard let self, !Task.isCancelled, epoch == self.sourceEpoch[source, default: 0] else { return }
                self.info(source, link)
                self.accept(events)
                await self.watch(100)
            }
        }
    }
    private func startFeeds() {
        began = Date()
        manageJournal(.codex)
        manageJournal(.claude)
        let t3 = T3Live(home) { [weak self] events, link in
            await self?.takeT3(events, link)
        }
        t3Feed = t3
        let design = OpenDesignFeed(home)
        polling.append(
            Task { [weak self] in
                var epoch = 0, refresh = -1
                while !Task.isCancelled, let self {
                    if self.sourceEpoch[.openDesign, default: 0] != epoch {
                        epoch = self.sourceEpoch[.openDesign, default: 0]
                        await design.reset()
                    }
                    guard self.enabled.contains(.openDesign) else {
                        self.infoOff(.openDesign)
                        await self.watch(800)
                        continue
                    }
                    let online = !NSRunningApplication.runningApplications(
                        withBundleIdentifier: "io.open-design.desktop"
                    ).isEmpty
                    let force = refresh != self.refreshEpoch
                    refresh = self.refreshEpoch
                    let (signals, link) = await design.tick(appRunning: online, force: force)
                    guard !Task.isCancelled else { return }
                    guard self.sourceEpoch[.openDesign, default: 0] == epoch else { continue }
                    self.info(.openDesign, link)
                    self.accept(signals)
                    self.restoreDesignCompletions(signals)
                    await self.watch(online ? 370 : 1600)
                }
            })
        let incoming = Inbox(home), orca = OrcaFeed()
        inbox = incoming
        polling.append(
            Task { [weak self] in
                var epoch = 0
                while !Task.isCancelled, let self {
                    if epoch != self.sourceEpoch[.t3, default: 0] {
                        epoch = self.sourceEpoch[.t3, default: 0]
                        await t3.stop()
                    }
                    if self.enabled.contains(.t3) {
                        await t3.tick(allowWebsocket: self.useWS)
                    } else {
                        self.infoOff(.t3)
                    }
                    await self.watch(880)
                }
                await t3.stop()
            })
        polling.append(
            Task { [weak self] in
                var epoch = 0, lastRefresh = 0
                var failures = 0, busy = false
                while !Task.isCancelled, let self {
                    if epoch != self.sourceEpoch[.orca, default: 0] {
                        epoch = self.sourceEpoch[.orca, default: 0]
                        await orca.reset()
                        busy = false
                    }
                    lastRefresh = self.refreshEpoch
                    guard self.enabled.contains(.orca) else {
                        self.infoOff(.orca)
                        await self.watch(900)
                        continue
                    }
                    let appRunning = !NSRunningApplication.runningApplications(
                        withBundleIdentifier: "com.stablyai.orca"
                    ).isEmpty
                    guard let path = self.home.cli(.orca) else {
                        self.info(.orca, FeedInfo(.offline, "未找到 Orca CLI"))
                        await self.waitForOrca(6000, refresh: lastRefresh, epoch: epoch)
                        continue
                    }
                    guard appRunning else {
                        if self.links[.orca]?.state == .active || self.links[.orca]?.state == .warning
                            || self.running.contains(where: { $0.source == .orca })
                        {
                            self.ledger.remove(.orca)
                            self.running = self.ledger.active
                            if self.balloon?.source == .orca { self.hideCurrent() }
                            await orca.reset()
                            busy = false
                        }
                        self.info(.orca, FeedInfo(.ready, "已识别 · 等待启动"))
                        await self.waitForOrca(2400, refresh: lastRefresh, epoch: epoch)
                        continue
                    }
                    let data = await Command.read(path, OrcaFeed.arguments, timeout: 3)
                    if Task.isCancelled || epoch != self.sourceEpoch[.orca, default: 0] { continue }
                    if let data, let sample = await orca.sample(data) {
                        guard !Task.isCancelled else { return }
                        if epoch != self.sourceEpoch[.orca, default: 0] { continue }
                        busy = sample.busy
                        self.info(.orca, FeedInfo(.active, self.orcaPush ? "实时插件与 CLI 校验" : "聊天与终端 · CLI 监听"))
                        self.accept(sample.events)
                        failures = 0
                    } else {
                        failures += 1
                        if failures >= 2 { self.info(.orca, FeedInfo(.warning, "连接重试中")) }
                    }
                    await self.waitForOrca(
                        failures > 0 ? 3200 : self.orcaPush ? 5000 : busy ? 1050 : 1900,
                        refresh: lastRefresh, epoch: epoch)
                }
            })
        polling.append(
            Task { [weak self] in
                while !Task.isCancelled, let self {
                    let activeSources = self.enabled.intersection([.orca, .codex, .claude])
                    if activeSources.isEmpty, await incoming.listening { await incoming.stop() }
                    let updates = activeSources.isEmpty ? [] : await incoming.read()
                    if Task.isCancelled { break }
                    for event in updates {
                        guard self.enabled.contains(event.source), event.at >= self.began.addingTimeInterval(-1)
                        else { continue }
                        if event.source == .orca {
                            if !self.orcaPush { self.orcaPush = true }
                            self.pluginHeard = Date()
                            self.lastHook[.orca] = Date()
                            if let merged = await orca.push(event), !Task.isCancelled {
                                self.accept([merged])
                                if merged.conversation?.isEmpty != false && self.expanded
                                    && self.showConversationNames
                                {
                                    self.lookupOrcaNames(orca)
                                }
                            }
                            continue
                        }
                        guard let feed = self.journals[event.source], let signal = await feed.permission(event),
                            self.journals[event.source] === feed, !Task.isCancelled
                        else { continue }
                        self.lastHook[event.source] = Date()
                        self.accept([signal])
                    }
                    if Date().timeIntervalSince(self.lastCleanup) > 30 {
                        self.resumeIfDue()
                        self.trimHistory()
                        self.ledger.trim()
                        self.running = self.ledger.active
                        self.lastCleanup = Date()
                        self.acknowledged = self.acknowledged.filter { self.ledger.row($0.key)?.phase == .waiting }
                        if let b = self.balloon, b.pinned, let k = b.target, self.ledger.row(k)?.phase != .waiting
                        {
                            self.hideCurrent()
                        }
                        if self.orcaPush && Date().timeIntervalSince(self.pluginHeard) > 120 {
                            self.orcaPush = false
                        }
                        self.layout?()
                    }
                    await self.watch(activeSources.isEmpty ? 1800 : 300)
                }
                await incoming.stop()
            })
    }
    /// The installed plug-in sends a pane ID and state only. Do not block
    /// approval reminders or poll every second just to name a new pane.
    private func lookupOrcaNames(_ feed: OrcaFeed) {
        guard orcaLookup == nil, enabled.contains(.orca), let path = home.cli(.orca) else { return }
        orcaLookup = Task { [weak self] in
            defer { if !Task.isCancelled { self?.orcaLookup = nil } }
            guard let data = await Command.read(path, OrcaFeed.arguments, timeout: 1), !Task.isCancelled else {
                return
            }
            let updates = await feed.nameUpdates(data)
            if !Task.isCancelled { self?.accept(updates) }
        }
    }
    private func waitForOrca(_ ms: UInt64, refresh: Int, epoch: Int) async {
        var remaining = ms
        while remaining > 0 && !Task.isCancelled && refreshEpoch == refresh
            && sourceEpoch[.orca, default: 0] == epoch
        {
            let next = min(remaining, 600)
            await watch(next)
            remaining -= next
        }
    }
    private func infoOff(_ s: Source) {
        let off = FeedInfo(.disabled, "已关闭")
        if links[s] != off { links[s] = off }
    }
    private func takeT3(_ events: [Signal], _ link: FeedInfo) {
        if !Task.isCancelled && enabled.contains(.t3) {
            info(.t3, link)
            accept(events)
        }
    }
    func previewItems() {
        guard preview else { return }
        sounds = false
        for src in Source.allCases {
            links[src] = FeedInfo(
                .active,
                [
                    .t3: "WebSocket · 实时监听", .openDesign: "本机设计任务 · 只读", .orca: "聊天与终端 · CLI 监听",
                    .codex: "本机会话 · 增量监听", .claude: "本机会话与运行状态",
                ][
                    src]!)
        }
        let now = Date()
        for (source, phase, age, project, name) in [
            (Source.codex, Phase.waiting, 3.0, "PetBell", "核对通知权限"),
            (.orca, .working, 94.0, "Claude · Studio", "更新首页插画"),
            (.t3, .working, 182.0, "PetBell", "整理版本记录"),
            (.codex, .completed, 360.0, "PetBell", "检查深色模式"),
            (.orca, .ended, 420.0, "Claude · Studio", "调整预览布局"),
            (.t3, .failed, 1850.0, "PetBell", "运行构建测试"),
        ] {
            let signal = Signal(
                source, name, phase, label: project, conversation: name, at: now.addingTimeInterval(-age))
            lastEvent[source] = max(lastEvent[source] ?? .distantPast, signal.at)
            if let n = ledger.push(signal, now: signal.at) { recent.append(n) }
        }
        running = ledger.active
        restoreWait()
    }
}
