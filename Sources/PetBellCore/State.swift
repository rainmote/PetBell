import Foundation

public enum Source: String, CaseIterable, Codable, Sendable, Identifiable {
    case t3, orca, alma, openDesign, codex, claude, gemini, antigravity
    public var id: String { rawValue }
    public var name: String {
        switch self {
        case .t3: return "T3 Code"
        case .orca: return "Orca"
        case .alma: return "Alma"
        case .openDesign: return "Open Design"
        case .codex: return "Codex"
        case .claude: return "Claude Code"
        case .gemini: return "Gemini"
        case .antigravity: return "Antigravity"
        }
    }
}

public enum Phase: String, Codable, Sendable {
    case working, waiting, completed, ended, cancelled, failed, idle
    public var active: Bool { self == .working || self == .waiting }
    public var terminal: Bool { !active && self != .idle }
    public var attention: Bool { self == .waiting || self == .completed || self == .ended || self == .failed }
    public var title: String {
        switch self {
        case .working: return "进行中"
        case .waiting: return "需要确认"
        case .completed: return "任务完成"
        case .ended: return "本轮结束"
        case .failed: return "任务出错"
        case .cancelled: return "已停止"
        case .idle: return "待机"
        }
    }
}

public struct Key: Hashable, Sendable {
    public var source: Source
    public var session: String
    public init(_ source: Source, _ session: String) {
        self.source = source
        self.session = session
    }
}

public struct Signal: Sendable {
    public var key: Key
    public var phase: Phase
    public var run: String
    public var label: String
    /// Project and conversation are independent. nil means this transport does not
    /// know the name (e.g. a permission hook). An explicit empty string clears it.
    public var conversation: String?
    public internal(set) var namesOnly = false
    // A pane can be reused for an older Orca conversation. Its timestamps
    // and display names are independent of those from the previous session.
    public internal(set) var replacesSession = false
    // A question can survive a transport switch. A design run can appear in several tables.
    var requestID: String?
    var designRunID: String?
    public var at: Date
    public var baseline: Bool
    public var detail: String
    public var source: Source { key.source }
    public init(
        _ source: Source, _ session: String, _ phase: Phase, run: String = "", label: String = "",
        conversation: String? = nil, at: Date = Date(), baseline: Bool = false, detail: String = ""
    ) {
        self.key = Key(source, session)
        self.phase = phase
        self.run = run
        self.label = label
        self.conversation = conversation.map { shortLabel($0) }
        self.at = at
        self.baseline = baseline
        self.detail = detail
    }
}

public struct Row: Identifiable, Sendable {
    public var id: Key { signal.key }
    public var signal: Signal
    public var serial: Int
    public init(signal: Signal, serial: Int) {
        self.signal = signal
        self.serial = serial
    }
    public var phase: Phase { signal.phase }
    public var source: Source { signal.source }
    public var label: String { signal.label }
    public var conversation: String { signal.conversation ?? "" }
    public var at: Date { signal.at }
}
public struct Notice: Identifiable, Sendable {
    public let id: UUID
    public let row: Row
    public let at: Date
    public var opened: Bool
    public init(_ row: Row, at: Date = Date(), id: UUID = UUID(), opened: Bool = false) {
        self.opened = opened
        self.id = id
        self.row = row
        self.at = at
    }
}

// All adapters converge here. Never retain a prompt, command line or assistant response.
public struct Ledger {
    private var sessions: [Key: Row] = [:]
    // Closed runs and known requests survive a transient disappearance from a transport. Keep the
    // window small and expire it even if a pane was deleted before the next trim.
    private struct Recent {
        var ids: [String]
        var at: Date
        var run = ""
    }
    private var closed: [Key: Recent] = [:]
    private var asked: [Key: Recent] = [:]
    private var generation = 0
    public init() {}
    public var active: [Row] {
        sessions.values.filter { $0.phase.active }.sorted {
            $0.phase == $1.phase ? $0.at > $1.at : $0.phase == .waiting
        }
    }
    public func row(_ key: Key) -> Row? { sessions[key] }
    public mutating func remove(_ source: Source) {
        sessions = sessions.filter { $0.key.source != source }
        closed = closed.filter { $0.key.source != source }
        asked = asked.filter { $0.key.source != source }
    }

    // Baselines are silent, including a cold start and the initial WebSocket snapshot.
    // A fresh run id can represent a complete turn between two samples.
    @discardableResult
    public mutating func push(_ incoming: Signal, now: Date = Date()) -> Notice? {
        var s = incoming
        guard !s.key.session.isEmpty, s.key.session.utf8.count <= 2048, s.run.utf8.count <= 2048,
            s.at.timeIntervalSince1970.isFinite
        else { return nil }
        if s.at.timeIntervalSince(now) > 30 { s.at = now }
        let old = s.replacesSession ? nil : sessions[s.key]
        if s.namesOnly {
            // A late title can arrive while a newer hook is waiting, or after a
            // completion. It must never change status, timestamps or deduplication.
            guard var row = old, s.run.isEmpty || s.run == row.signal.run else { return nil }
            if let name = s.conversation { row.signal.conversation = name }
            if !s.label.isEmpty { row.signal.label = s.label }
            sessions[s.key] = row
            return nil
        }
        if let old {
            if s.at < old.at.addingTimeInterval(-0.05) && s.phase != .idle { return nil }
            if s.label.isEmpty { s.label = old.label }
            if s.conversation == nil { s.conversation = old.signal.conversation }
            if s.run.isEmpty && (old.phase.active || s.phase.terminal) { s.run = old.signal.run }
        }
        if s.phase == .idle {
            sessions.removeValue(forKey: s.key)
            return nil
        }
        let closedRun = !s.run.isEmpty && closed[s.key]?.ids.contains(s.run) == true
        if closedRun && (s.phase.active || old?.phase.active == true || old?.signal.run != s.run) { return nil }
        let newRun = old.map { !s.run.isEmpty && !$0.signal.run.isEmpty && $0.signal.run != s.run } ?? false
        if let old, old.phase.terminal, s.phase.terminal, !newRun {
            // A generic "done" must never erase a specific failure or turn a cancellation into success.
            if old.phase == .cancelled || old.phase == .failed || s.phase == .ended { return nil }
        }
        if s.phase == .waiting, let id = s.requestID, !id.isEmpty, id.utf8.count <= 1024 {
            var requests = asked[s.key] ?? Recent(ids: [], at: now)
            if s.replacesSession || (!s.run.isEmpty && !requests.run.isEmpty && s.run != requests.run) {
                requests.ids = []
            }
            if requests.ids.contains(id) {
                // An already answered CLI tool call cannot become pending again
                // when its matching hook arrives late.
                if let old, old.phase != .waiting, s.source == .codex || s.source == .claude { return nil }
                s.baseline = true
            } else {
                requests.ids.append(id)
                if requests.ids.count > 16 { requests.ids.removeFirst() }
            }
            if !s.run.isEmpty { requests.run = s.run }
            requests.at = now
            asked[s.key] = requests
            if asked.count > 4096, let oldest = asked.min(by: { $0.value.at < $1.value.at })?.key {
                asked.removeValue(forKey: oldest)
            }
        }
        if let old, old.phase == s.phase, !newRun {
            if s.detail.isEmpty && s.source != .t3 { s.detail = old.signal.detail }
            if s.at >= old.at { sessions[s.key] = Row(signal: s, serial: old.serial) }
            return nil
        }
        generation &+= 1
        let current = Row(signal: s, serial: generation)
        sessions[s.key] = current
        if s.phase.terminal && !s.run.isEmpty && !closedRun {
            var previous = closed[s.key]?.ids ?? []
            previous.append(s.run)
            closed[s.key] = Recent(ids: Array(previous.suffix(8)), at: now)
            if closed.count > 4096, let oldest = closed.min(by: { $0.value.at < $1.value.at })?.key {
                closed.removeValue(forKey: oldest)
            }
        }
        // Two transports can describe one ending, e.g. an Orca CLI 'done' and a plugin 'success'.
        let alreadyClosed = old?.phase.terminal == true && !newRun && s.phase.terminal
        guard s.phase.attention, !s.baseline, !closedRun, !alreadyClosed else { return nil }
        return Notice(current, at: now)
    }
    public mutating func trim(now: Date = Date()) {
        let stale = sessions.compactMap { pair -> Key? in
            let age = now.timeIntervalSince(pair.value.at)
            if pair.value.phase.terminal && age > 86400 { return pair.key }
            if pair.value.phase.active && age > 36 * 3600 { return pair.key }
            return nil
        }
        for key in stale {
            sessions.removeValue(forKey: key)
        }
        closed = closed.filter { now.timeIntervalSince($0.value.at) < 86400 }
        asked = asked.filter { now.timeIntervalSince($0.value.at) < 86400 }
    }
}

public enum LinkState: Equatable, Sendable {
    case offline, ready, active, warning, disabled
}

public struct FeedInfo: Equatable, Sendable {
    public let state: LinkState
    public let note: String
    public init(_ state: LinkState, _ note: String) {
        self.state = state
        self.note = note
    }
}

public typealias Object = [String: Any]
public func json(_ blob: Data) -> Object? {
    (try? JSONSerialization.jsonObject(with: blob, options: [.fragmentsAllowed])) as? Object
}
public func shortLabel(_ value: String?) -> String {
    guard let value else { return "" }
    let clean = value.unicodeScalars.prefix(512).map { scalar -> String in
        if scalar.properties.isBidiControl || scalar.properties.isNoncharacterCodePoint { return "" }
        if scalar.properties.generalCategory == .control { return " " }
        return String(scalar)
    }.joined()
    let parts = clean.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }
    return String(parts.joined(separator: " ").prefix(48))
}
public func basename(_ path: String?) -> String {
    guard let p = path, !p.isEmpty else { return "" }
    return shortLabel(URL(fileURLWithPath: p).lastPathComponent)
}
public func eventDate(_ value: Any?, fallback: Date = Date()) -> Date {
    if let ms = value as? NSNumber {
        let raw = ms.doubleValue
        let seconds = raw > 1e11 ? raw / 1000 : raw
        guard seconds.isFinite, (0...32_503_680_000).contains(seconds) else { return fallback }
        return Date(timeIntervalSince1970: seconds)
    }
    guard let value = value as? String, value.utf8.count < 128 else { return fallback }
    return EventDateParser.current.parse(value) ?? fallback
}

// The regex and fallback formatters are not Sendable. Reuse them within one
// synchronous parse on the current thread, never across an actor suspension.
private final class EventDateParser {
    static var current: EventDateParser {
        let cache = Thread.current.threadDictionary
        let key = "io.petbell.eventDateParser"
        if let existing = cache[key] as? EventDateParser { return existing }
        let parser = EventDateParser()
        cache[key] = parser
        return parser
    }
    private let utc =
        #/[0-9]{4}-[0-9]{2}-[0-9]{2}T(?:[01][0-9]|2[0-3]):[0-5][0-9]:[0-5][0-9](?:\.[0-9]{3})?Z/#
    private lazy var fractional = formatter(true)
    private lazy var seconds = formatter(false)
    private func formatter(_ fractional: Bool) -> ISO8601DateFormatter {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions =
            fractional ? [.withInternetDateTime, .withFractionalSeconds] : [.withInternetDateTime]
        return formatter
    }
    func parse(_ value: String) -> Date? {
        // FormatStyle rolls invalid clock fields into the next minute or day.
        // Only use its fast path for the exact UTC shapes written by the journals.
        if value.hasSuffix("Z"), value.wholeMatch(of: utc) != nil,
            let stamp = try? Date.ISO8601FormatStyle(includingFractionalSeconds: value.utf8.count == 24).parse(
                value)
        {
            // Match the original formatter's millisecond precision for duplicate comparisons.
            return Date(timeIntervalSince1970: (stamp.timeIntervalSince1970 * 1000).rounded() / 1000)
        }
        return fractional.date(from: value) ?? seconds.date(from: value)
    }
}
