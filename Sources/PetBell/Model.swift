import AppKit
import PetBellCore
import ServiceManagement
import SwiftUI
import UserNotifications

struct Balloon: Identifiable {
    var id = UUID()
    var shownAt = ContinuousClock.now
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

struct BalloonDurations: Equatable {
    static let range = 0...86_400
    var approval = 0
    var completion = 180

    init() {}
    init(defaults: UserDefaults) {
        if let value = defaults.object(forKey: "approvalBalloonSeconds") as? Int, Self.range.contains(value) {
            approval = value
        }
        if let value = defaults.object(forKey: "completionBalloonSeconds") as? Int, Self.range.contains(value) {
            completion = value
        }
    }
    func save(to defaults: UserDefaults) {
        defaults.set(approval, forKey: "approvalBalloonSeconds")
        defaults.set(completion, forKey: "completionBalloonSeconds")
    }
    func seconds(for phase: Phase) -> Int { phase == .waiting ? approval : completion }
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
    var refreshEpoch = 0 { didSet { orcaDelay?.cancel() } }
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
    // One slot for the current question and one for the latest result or burst.
    // Showing a result never covers an approval or restarts its deadline.
    @Published private(set) var balloons = [Balloon]()
    var balloon: Balloon? { balloons.last }
    @Published var durations: BalloonDurations {
        didSet {
            if !preview { durations.save(to: defaults) }
            for b in balloons where oldValue.seconds(for: b.phase) != durations.seconds(for: b.phase) {
                scheduleDismissal(b)
            }
        }
    }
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
                removeBalloons { _ in true }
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
            if !confirmAlerts { removeBalloons { $0.phase == .waiting } } else { restoreWait() }
            layout?()
        }
    }
    @Published var finishAlerts: Bool {
        didSet {
            save("finishAlerts", finishAlerts)
            if !finishAlerts { removeBalloons { $0.phase.terminal } }
            layout?()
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
    private var dismissals = [UUID: Task<Void, Never>]()
    private var transient = 0
    private var listeningSince = [Source: Date]()
    private var lastSound = Date.distantPast
    private var burst = [Notice]()
    private var pendingSound: NSSound?
    var notificationTargets = [String: Key]()
    private var maintenanceTask: Task<Void, Never>?
    private var feedTasks = [Source: Task<Void, Never>]()
    private var inboxTask: Task<Void, Never>?
    private var orcaFeed: OrcaFeed?
    private var orcaDelay: Task<Void, Never>?
    private var journals = [Source: JournalFeed]()
    private var monitors = [Source: JournalChanges]()
    private var inbox: Inbox?
    private var overridePose: PetPose?
    private var lastPoseChange = Date()
    private var t3Generation = 0
    private var almaGeneration = 0
    private var almaOwned = Set<Key>()
    private var almaCodexTurns = [Key: (run: String, seen: Date)]()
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
        durations = BalloonDurations(defaults: p)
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
        guard enabled.contains(src) != new else { return }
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
            removeBalloons { $0.source == src }
            restoreWait()
            if burst.contains(where: { $0.row.source == src }) {
                burst.removeAll { $0.row.source == src }
                redrawBurst()
            }
            for k in Array(delayed.keys) where k.source == src { delayed.removeValue(forKey: k)?.cancel() }
        }
        if maintenanceTask != nil {
            configureFeed(src)
            configureInbox()
            if !preview && (src == .codex || src == .claude) { syncHooks() }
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
            if almaOwned.contains(s.key) && (s.phase != .idle || s.namesOnly) {
                if !s.namesOnly { rememberAlmaTurn(s) }
                continue
            }
            // The pane can disappear or switch sessions before the writer flushes.
            if s.phase != .idle && almaCodexTurns[s.key]?.run == s.run { continue }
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
                if balloons.contains(where: { $0.target == current.id && $0.phase == current.phase }) {
                    refreshBalloonNames()
                }
            }
            let detailChanged = old?.signal.detail != current?.signal.detail
            if old?.serial != current?.serial || renamed || detailChanged { changed = true }
            if detailChanged, let current, current.phase == .waiting,
                let index = balloons.firstIndex(where: { $0.pinned && $0.target == current.id })
            {
                balloons[index].title = current.source.name + " · " + caption(current)
            }
            if old?.serial != current?.serial {
                // Keep the original deadline only when refining the result of this same turn.
                if let old, let current, old.phase.terminal && current.phase.terminal,
                    old.signal.run == current.signal.run
                {
                    if !old.signal.run.isEmpty { reconcileEnding(from: old, to: current) }
                    if current.phase == .cancelled { delayed.removeValue(forKey: s.key)?.cancel() }
                } else {
                    delayed.removeValue(forKey: s.key)?.cancel()
                    if let old, old.phase == .completed, let current, current.phase.active,
                        !current.signal.replacesSession
                    {
                        reconcileEnding(from: old, to: current)
                    }
                }
                if old?.phase == .waiting, current?.phase == .waiting {
                    removeBalloons { $0.target == s.key && $0.pinned }
                }
                if current?.phase != .waiting || old?.phase == .waiting {
                    acknowledged.removeValue(forKey: s.key)
                    removeWaitNotification(s.key)
                }
            }
            guard let note else { continue }
            queue(note)
        }
        if changed {
            running = ledger.active
            lastPoseChange = Date()
            removeBalloons { b in
                guard let key = b.target else { return false }
                let phase = ledger.row(key)?.phase
                return (b.pinned && phase != .waiting) || (!b.pinned && phase?.active == true)
            }
            if !waiting.isEmpty { restoreWait() }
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
            // Orca can commit the native turn mapping after the journal event.
            // Recheck off the main actor within the existing notification delay.
            if key.source == .codex, !note.row.signal.run.isEmpty, self.enabled.contains(.orca),
                let feed = self.journals[.codex], await feed.hosted(note.row.signal, hosts: [.orca]),
                self.enabled.contains(.orca), !Task.isCancelled
            {
                self.accept([Signal(.codex, key.session, .idle, baseline: true)])
                return
            }
            guard !Task.isCancelled else { return }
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
        for index in balloons.indices {
            var current = balloons[index]
            if current.demo {
                updateDemo(&current)
            } else if let target = current.target {
                // A reused pane may already be showing another session in the ledger.
                let row =
                    recent.first { $0.id == current.noticeID }?.row
                    ?? burst.first { $0.id == current.noticeID }?.row ?? ledger.row(target)
                let text = row.map { names($0) }
                current.sub = text?.primary ?? "点这里返回应用"
                current.project = text?.project
            }
            balloons[index] = current
        }
    }
    private func refreshNoticeNames(_ current: Row) {
        // A pane key can be reused for a different Orca session. Only update
        // that run. A thread rename in other sources applies across turns.
        func updated(_ note: Notice) -> Notice? {
            guard note.row.id == current.id,
                (current.source != .orca && !(current.source == .alma && current.id.session.hasPrefix("pane/")))
                    || note.row.signal.run == current.signal.run,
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
        for i in burst.indices {
            if let replacement = updated(burst[i]) { burst[i] = replacement }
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
            show(b)
        } else {
            let now = Date()
            if !balloons.contains(where: { $0.phase.terminal && !$0.demo }) { burst.removeAll() }
            burst.removeAll { now.timeIntervalSince($0.at) > 4 || $0.row.id == row.id }
            burst.append(Notice(row, at: now, id: noticeID ?? UUID()))
            show(burst.count > 1 ? burstSummary() : b)
        }
        playSound(row.phase)
        if messages && !preview { sendNotification(b, row: row) }
    }
    private func burstSummary() -> Balloon {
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
        return Balloon(
            title: summary, sub: subtitle, phase: errors > 0 ? .failed : .ended, representedSources: sources)
    }

    // Keep the original dismissal deadline and never replay the sound or notification.
    private func redrawBurst() {
        guard let index = balloons.firstIndex(where: { $0.phase.terminal && !$0.demo }) else { return }
        let shown = balloons[index]
        guard let item = burst.first else {
            hide(shown)
            return
        }
        var replacement: Balloon
        if burst.count > 1 {
            replacement = burstSummary()
        } else {
            let row = recent.first { $0.id == item.id }?.row ?? item.row
            replacement = announcement(row)
            replacement.noticeID = item.id
        }
        replacement.id = shown.id
        replacement.shownAt = shown.shownAt
        balloons[index] = replacement
    }

    // A late outcome corrects the original result. Continuing in the source app
    // acknowledges just that completion, keeping its history and timestamp.
    private func reconcileEnding(from old: Row, to current: Row?) {
        let resumed = current?.phase.active == true
        let replacement = resumed || current?.phase == .cancelled ? nil : current
        func matches(_ item: Notice) -> Bool {
            item.row.id == old.id && item.row.serial == old.serial
        }
        func corrected(_ item: Notice, with result: Row) -> Notice {
            var row = result
            row.signal.at = item.row.at
            return Notice(row, at: item.at, id: item.id, opened: item.opened)
        }
        if let index = recent.firstIndex(where: matches) {
            let saved = recent[index]
            retractNotification(saved.id.uuidString)
            if let replacement {
                recent[index] = corrected(saved, with: replacement)
            } else {
                if resumed { recent[index].opened = true } else { recent.remove(at: index) }
                unread.remove(saved.id)
            }
            persistHistory()
        }
        if replacement?.phase != .completed {
            for item in glanceOverflow where matches(item) { retractNotification(item.id.uuidString) }
            glanceOverflow.removeAll(where: matches)
        }
        if let index = burst.firstIndex(where: matches) {
            if let replacement {
                burst[index] = corrected(burst[index], with: replacement)
            } else {
                burst.remove(at: index)
            }
            redrawBurst()
        }
    }
    func playSound(_ phase: Phase) {
        guard sounds, !preview, Date().timeIntervalSince(lastSound) > 1.15 else { return }
        let tone = phase == .waiting ? "Ping" : phase == .failed ? "Basso" : "Pop"
        pendingSound = NSSound(named: NSSound.Name(tone))
        pendingSound?.volume = 0.38
        pendingSound?.play()
        lastSound = Date()
    }
    private func removeBalloons(where matches: (Balloon) -> Bool) {
        for index in balloons.indices.reversed() where matches(balloons[index]) {
            let removed = balloons.remove(at: index)
            dismissals.removeValue(forKey: removed.id)?.cancel()
        }
    }
    private func show(_ b: Balloon) {
        removeBalloons { $0.demo || ($0.phase == .waiting) == (b.phase == .waiting) }
        lastPoseChange = Date()
        balloons.append(b)
        scheduleDismissal(b)
        layout?()
    }
    private func scheduleDismissal(_ b: Balloon) {
        dismissals.removeValue(forKey: b.id)?.cancel()
        let seconds = durations.seconds(for: b.phase)
        guard seconds > 0 else { return }
        let deadline = b.shownAt.advanced(by: .seconds(seconds))
        let id = b.id
        dismissals[id] = Task { [weak self] in
            try? await Task.sleep(until: deadline, tolerance: .milliseconds(50), clock: .continuous)
            guard !Task.isCancelled, let self, let current = self.balloons.first(where: { $0.id == id }) else {
                return
            }
            // Suppress automatic restoration of just this wait. A timeout must
            // not mark a notice read, answer a request or dismiss a system banner.
            if current.pinned, let key = current.target {
                self.acknowledged[key] = self.ledger.row(key)?.serial
            }
            self.hide(current)
        }
    }
    func restoreWait(includePending: Bool = false) {
        guard !balloons.contains(where: { $0.phase == .waiting }), !quiet, confirmAlerts,
            let row = waiting.first(where: {
                acknowledged[$0.id] != $0.serial && (includePending || delayed[$0.id] == nil)
            })
        else { return }
        var restored = announcement(row)
        restored.noticeID = recent.first { $0.row.id == row.id && $0.row.serial == row.serial }?.id
        show(restored)
    }
    func hideCurrent(ack: Bool = false) {
        if let balloon { hide(balloon, ack: ack) }
    }
    func hide(_ b: Balloon, ack: Bool = false) {
        guard balloons.contains(where: { $0.id == b.id }) else { return }
        if ack, let key = b.target {
            if b.pinned {
                acknowledged[key] = ledger.row(key)?.serial
                removeWaitNotification(key)
            }
            markRead(key)
        }
        removeBalloons { $0.id == b.id }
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
        show(demo)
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
        if let target,
            let b = balloons.first(where: {
                $0.source == source && $0.target == target && (noticeID == nil || $0.noticeID == noticeID)
            })
        {
            hide(b, ack: true)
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
        maintenanceTask?.cancel()
        maintenanceTask = nil
        feedTasks.values.forEach { $0.cancel() }
        feedTasks.removeAll()
        listeningSince.removeAll()
        journals.removeAll()
        monitors.removeAll()
        orcaDelay?.cancel()
        orcaDelay = nil
        orcaFeed = nil
        stopInbox()
        t3Feed = nil
        almaGeneration &+= 1
        almaOwned.removeAll()
        almaCodexTurns.removeAll()
        historyIO.sync {}
        delayed.values.forEach { $0.cancel() }
        delayed.removeAll()
        dismissals.values.forEach { $0.cancel() }
        dismissals.removeAll()
    }
}

extension PetModel {
    private static func watch(_ delay: UInt64) async {
        try? await Task.sleep(nanoseconds: delay * 1_000_000)
    }
    func start() {
        guard !preview, !setupPending, maintenanceTask == nil else { return }
        updateSystemStatus()
        startFeeds()
    }
    #if DEBUG
        var activeFeedSources: Set<Source> { Set(feedTasks.keys) }
        var checkingInbox: Bool { inboxTask != nil }
        func startTestJournals() {
            let tmp = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().path
            guard preview, home.root.resolvingSymlinksInPath().path.hasPrefix(tmp + "/"),
                home.root.lastPathComponent.hasPrefix("petbell-flow-"), maintenanceTask == nil
            else { return }
            enabled = [.codex, .claude]
            startFeeds()
        }
    #endif
    func rescanJournals() {
        for monitor in monitors.values { monitor.requestScan() }
    }
    private func startFeeds() {
        // Allow hooks emitted during startup. Subsequent re-enables must not replay
        // events left in the shared inbox while this specific source was disabled.
        let startup = Date().addingTimeInterval(-1)
        for source in Source.allCases { configureFeed(source, since: startup) }
        configureInbox()
        // Snooze expiry and history retention still work in pet-only mode.
        maintenanceTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30), tolerance: .seconds(1))
                guard !Task.isCancelled, let self else { return }
                self.maintain()
            }
        }
    }
    private func maintain() {
        resumeIfDue()
        trimHistory()
        ledger.trim()
        almaCodexTurns = almaCodexTurns.filter { Date().timeIntervalSince($0.value.seen) < 86400 }
        if !running.isEmpty { running = ledger.active }
        acknowledged = acknowledged.filter { ledger.row($0.key)?.phase == .waiting }
        if let b = balloons.first(where: { $0.pinned }), let k = b.target, ledger.row(k)?.phase != .waiting {
            hide(b)
        }
        if orcaPush && Date().timeIntervalSince(pluginHeard) > 120 { orcaPush = false }
        layout?()
    }
    // A disabled source owns no poll loop, watchers or outstanding CLI command.
    // Starting again creates a new adapter and takes a fresh silent baseline.
    private func configureFeed(_ source: Source, since: Date = Date()) {
        feedTasks.removeValue(forKey: source)?.cancel()
        guard enabled.contains(source) else {
            infoOff(source)
            listeningSince.removeValue(forKey: source)
            switch source {
            case .codex, .claude:
                journals.removeValue(forKey: source)
                monitors.removeValue(forKey: source)
            case .orca:
                orcaDelay?.cancel()
                orcaDelay = nil
                orcaFeed = nil
            case .t3: t3Feed = nil
            case .alma:
                almaGeneration &+= 1
                almaOwned.removeAll()
                almaCodexTurns.removeAll()
            case .openDesign, .gemini, .antigravity: break
            }
            return
        }
        listeningSince[source] = since
        switch source {
        case .codex, .claude: startJournal(source)
        case .openDesign: startOpenDesign()
        case .gemini:
            let feed = GeminiFeed(home)
            startDesktopFeed(source) { running, _ in await feed.tick(appRunning: running) }
        case .antigravity:
            let feed = AntigravityFeed(home)
            startDesktopFeed(source) { running, force in await feed.tick(appRunning: running, force: force) }
        case .t3: startT3()
        case .orca: startOrca()
        case .alma: startAlma()
        }
    }
    private func startDesktopFeed(
        _ source: Source, sample: @escaping @Sendable (Bool, Bool) async -> ([Signal], FeedInfo)
    ) {
        let ids = source.launchBundleIDs
        feedTasks[source] = Task { [weak self] in
            var refresh = -1
            while !Task.isCancelled, let self {
                let online = ids.contains {
                    !NSRunningApplication.runningApplications(withBundleIdentifier: $0).isEmpty
                }
                let force = refresh != self.refreshEpoch
                refresh = self.refreshEpoch
                let (events, link) = await sample(online, force)
                guard !Task.isCancelled else { return }
                self.info(source, link)
                self.accept(events)
                await Self.watch(online ? 650 : 1800)
            }
        }
    }
    private func startJournal(_ source: Source) {
        let monitor = JournalChanges(home, source: source)
        let observer = JournalFeed(home, source: source, notify: monitor.notifier)
        journals[source] = observer
        monitors[source] = monitor
        feedTasks[source] = Task { [weak self] in
            for await change in monitor.changes {
                guard !Task.isCancelled else { return }
                let (events, link) = await observer.tick(
                    discoverNew: change == .directory, hosts: self?.enabled ?? [])
                guard let self, !Task.isCancelled else { return }
                self.info(source, link)
                self.accept(events)
                await Self.watch(100)
            }
        }
    }
    private func startOpenDesign() {
        let design = OpenDesignFeed(home)
        feedTasks[.openDesign] = Task { [weak self] in
            var refresh = -1
            while !Task.isCancelled, let self {
                let online = !NSRunningApplication.runningApplications(
                    withBundleIdentifier: "io.open-design.desktop"
                ).isEmpty
                let force = refresh != self.refreshEpoch
                refresh = self.refreshEpoch
                let (signals, link) = await design.tick(appRunning: online, force: force)
                guard !Task.isCancelled else { return }
                self.info(.openDesign, link)
                self.accept(signals)
                self.restoreDesignCompletions(signals)
                await Self.watch(online ? 370 : 1600)
            }
        }
    }
    private func startT3() {
        t3Generation &+= 1
        let generation = t3Generation
        let live = T3Live(home) { [weak self] events, link in
            await self?.takeT3(events, link, generation: generation)
        }
        t3Feed = live
        feedTasks[.t3] = Task { [weak self] in
            while !Task.isCancelled, let self {
                await live.tick(allowWebsocket: self.useWS)
                await Self.watch(880)
            }
            await live.stop()
        }
    }
    private func startAlma() {
        almaGeneration &+= 1
        let generation = almaGeneration
        let feed = AlmaFeed(home) { [weak self] events, owned in
            await self?.takeAlma(events, owned: owned, generation: generation)
        }
        feedTasks[.alma] = Task { [weak self] in
            var refresh = self?.refreshEpoch
            while !Task.isCancelled, let self {
                let force = refresh != self.refreshEpoch
                refresh = self.refreshEpoch
                let link = await feed.tick(force: force)
                guard !Task.isCancelled else { break }
                self.info(.alma, link)
                await Self.watch(1600)
            }
            await feed.stop()
        }
    }
    private func rememberAlmaTurn(_ signal: Signal) {
        guard signal.source == .codex, !signal.run.isEmpty else { return }
        almaCodexTurns[signal.key] = (signal.run, Date())
    }
    func takeAlma(_ events: [Signal], owned: Set<Key>, generation: Int) {
        guard enabled.contains(.alma), generation == almaGeneration else { return }
        // A journal or an older installed relay can race the first pane snapshot.
        // Retire its wait and cancel any queued CLI notification before publishing Alma.
        let retire = owned.subtracting(almaOwned).compactMap { key -> Signal? in
            guard let row = ledger.row(key) else { return nil }
            if !row.phase.active && delayed[key] == nil {
                // A late first snapshot can even trail the notification delay.
                // Do not retract older, independently completed turns on reconnect.
                guard key.source == .codex, !row.signal.baseline, abs(row.at.timeIntervalSinceNow) < 5 else {
                    return nil
                }
                reconcileEnding(from: row, to: nil)
            }
            rememberAlmaTurn(row.signal)
            return Signal(key.source, key.session, .idle, baseline: true)
        }
        almaOwned = owned
        accept(retire + events)
    }
    private func startOrca() {
        let orca = OrcaFeed()
        orcaFeed = orca
        feedTasks[.orca] = Task { [weak self] in
            var failures = 0, busy = false
            while !Task.isCancelled, let self {
                let lastRefresh = self.refreshEpoch
                let appRunning = !NSRunningApplication.runningApplications(
                    withBundleIdentifier: "com.stablyai.orca"
                ).isEmpty
                guard let path = self.home.cli(.orca) else {
                    self.info(.orca, FeedInfo(.offline, "未找到 Orca CLI"))
                    await self.waitForOrca(6000, refresh: lastRefresh)
                    continue
                }
                guard appRunning else {
                    if self.links[.orca]?.state == .active || self.links[.orca]?.state == .warning
                        || self.running.contains(where: { $0.source == .orca })
                    {
                        self.ledger.remove(.orca)
                        self.running = self.ledger.active
                        self.removeBalloons { $0.source == .orca }
                        self.restoreWait()
                        self.layout?()
                        await orca.reset()
                        guard !Task.isCancelled else { return }
                        busy = false
                    }
                    self.info(.orca, FeedInfo(.ready, "已识别 · 等待启动"))
                    await self.waitForOrca(2400, refresh: lastRefresh)
                    continue
                }
                let data = await Command.read(path, OrcaFeed.arguments, timeout: 3)
                guard !Task.isCancelled else { return }
                if let data, let sample = await orca.sample(data) {
                    guard !Task.isCancelled else { return }
                    busy = sample.busy
                    self.info(.orca, FeedInfo(.active, self.orcaPush ? "实时插件与 CLI 校验" : "聊天与终端 · CLI 监听"))
                    self.accept(sample.events)
                    failures = 0
                } else {
                    guard !Task.isCancelled else { return }
                    failures += 1
                    if failures >= 2 { self.info(.orca, FeedInfo(.warning, "连接重试中")) }
                }
                await self.waitForOrca(
                    failures > 0 ? 3200 : self.orcaPush ? 5000 : busy ? 1050 : 1900,
                    refresh: lastRefresh)
            }
        }
    }
    private func stopInbox() {
        inboxTask?.cancel()
        inboxTask = nil
        inbox?.retire()
        inbox = nil
    }
    private func configureInbox() {
        guard !enabled.isDisjoint(with: [.orca, .codex, .claude]) else {
            stopInbox()
            return
        }
        guard inboxTask == nil else { return }
        let incoming = Inbox(home)
        inbox = incoming
        inboxTask = Task { [weak self] in
            while !Task.isCancelled, let self {
                let updates = await incoming.read()
                if Task.isCancelled { break }
                for event in updates {
                    guard !Task.isCancelled else { break }
                    guard let since = self.listeningSince[event.source], event.at >= since else { continue }
                    if event.source == .orca, let orca = self.orcaFeed {
                        if !self.orcaPush { self.orcaPush = true }
                        self.pluginHeard = Date()
                        self.lastHook[.orca] = Date()
                        if let merged = await orca.push(event), self.orcaFeed === orca, !Task.isCancelled {
                            self.accept([merged])
                            if merged.conversation?.isEmpty != false && self.expanded
                                && self.showConversationNames
                            {
                                self.lookupOrcaNames(orca)
                            }
                        }
                        continue
                    }
                    guard !self.almaOwned.contains(event.key), let feed = self.journals[event.source] else {
                        continue
                    }
                    let (updates, signal) = await feed.preparePermission(event, hosts: self.enabled)
                    guard self.journals[event.source] === feed, !Task.isCancelled else { continue }
                    self.accept(updates)
                    guard let signal, !self.almaOwned.contains(event.key) else { continue }
                    self.lastHook[event.source] = Date()
                    self.accept([signal])
                }
                await Self.watch(300)
            }
            await incoming.stop()
        }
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
    private func waitForOrca(_ ms: UInt64, refresh: Int) async {
        guard !Task.isCancelled, refreshEpoch == refresh else { return }
        // Refresh and disable cancel this sleep directly, including during the long offline interval.
        let pause = Task { await Self.watch(ms) }
        orcaDelay = pause
        await pause.value
        if !Task.isCancelled { orcaDelay = nil }
    }
    private func infoOff(_ s: Source) {
        let off = FeedInfo(.disabled, "已关闭")
        if links[s] != off { links[s] = off }
    }
    private func takeT3(_ events: [Signal], _ link: FeedInfo, generation: Int) {
        if !Task.isCancelled && t3Feed != nil && generation == t3Generation {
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
                    .alma: "对话与 herdr · 本机实时监听",
                    .gemini: "桌面对话 · 只读", .antigravity: "任务摘要 · 只读",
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
