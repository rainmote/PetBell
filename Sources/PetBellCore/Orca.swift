import Foundation

public struct OrcaTracker {
    private struct Known {
        let phase: Phase
        let run: String
        let timestamp: Date
        var label: String
        var conversation: String
        var session: String?
        let reply: Int?
        var fromPlugin = false
    }
    private var seen: [String: Known] = [:]
    // A full CLI sample can briefly omit a pane. Retire it from the UI immediately,
    // but keep its turn identity in case the same state is reported again.
    private var detached: [String: (last: Known, until: Date)] = [:]
    private var initialized = false
    public init() {}
    public var busy: Bool { seen.values.contains { $0.phase.active } }
    public static func state(_ text: String, outcome: String? = nil) -> Phase? {
        switch text {
        case "working": return .working
        case "waiting", "blocked": return .waiting
        case "done":
            switch outcome {
            case "success": return .completed
            case "failure": return .failed
            case "cancellation", "interruption", "superseded": return .cancelled
            default: return .ended
            }
        default: return nil
        }
    }
    // The CLI and the optional plugin share this run map. The plugin may observe
    // an entire turn in between CLI samples. Its terminal state consumes that
    // observation so the following CLI reply refresh won't count the same turn twice.
    public mutating func pushed(_ event: Signal) -> Signal? {
        guard event.source == .orca, event.phase != .idle else { return nil }
        let key = event.key.session
        let resume = seen[key] == nil && (detached[key]?.until ?? .distantPast) >= event.at
        let previous = resume ? detached[key]?.last : seen[key]
        if let previous, event.at < previous.timestamp { return nil }
        detached.removeValue(forKey: key)
        let begins = previous == nil || (previous?.phase.terminal == true && event.phase.active)
        let run = begins ? UUID().uuidString : previous?.run ?? ""
        let phase = event.phase == .ended && previous?.phase.terminal == true ? previous!.phase : event.phase
        let label = previous?.label ?? ""
        let conversation = previous?.conversation ?? ""
        seen[key] = Known(
            phase: phase, run: run, timestamp: event.at, label: label, conversation: conversation,
            session: previous?.session,
            reply: nil, fromPlugin: true)
        let repeated = !begins && previous?.phase == phase
        if repeated && !resume { return nil }
        return Signal(
            .orca, key, phase, run: run, label: label, conversation: conversation, at: event.at,
            baseline: repeated)
    }
    public mutating func list(_ data: Data, now: Date = Date(), namesOnly: Bool = false) -> [Signal]? {
        guard let top = json(data), top["ok"] as? Bool == true, let result = top["result"] as? Object,
            let agents = result["agents"] as? [Object]
        else { return nil }
        detached = detached.filter { $0.value.until >= now }
        var present = Set<String>(), events = [Signal]()
        for a in agents {
            guard let key = (a["paneKey"] as? String) ?? (a["orcaSessionId"] as? String) else { continue }
            guard !key.isEmpty, key.utf8.count <= 2048, a["isSubagent"] as? Bool != true else { continue }
            present.insert(key)
            let main = a["mainAgent"] as? Object
            let mainState = main?["state"] as? String ?? a["mainAgentState"] as? String
            // A worker can finish while the main agent still owns this pane.
            guard let state = a["state"] as? String,
                state != "done" || mainState == nil || mainState == "done",
                let phase = Self.state(
                    state, outcome: main?["outcome"] as? String ?? a["mainAgentOutcome"] as? String
                )
            else { continue }
            let readTime = eventDate(a["updatedAt"], fallback: now)
            var tick = readTime.timeIntervalSince(now) > 30 ? now : readTime
            let session = a["orcaSessionId"] as? String
            let resume = !namesOnly && detached[key] != nil
            let previous = resume ? detached[key]?.last : seen[key]
            let switched = previous?.session != nil && session != nil && previous?.session != session
            let prev = switched ? nil : previous
            let location = shortLabel(a["workspace"] as? String)
            let kind = shortLabel(a["agent"] as? String)
            let title = [kind == "codex" ? "Codex" : kind.capitalized, location].filter { !$0.isEmpty }.joined(
                separator: " · ")
            let conversation = (a["title"] as? String).map { shortLabel($0) } ?? prev?.conversation ?? ""
            let named = prev?.label != title || prev?.conversation != conversation
            if namesOnly || (!resume && prev?.fromPlugin == true && tick < (prev?.timestamp ?? .distantPast)) {
                // A fast name lookup or an older CLI sample can enrich a plugin
                // event. No reply, phase, run or timestamp is adopted here.
                if var known = prev, known.fromPlugin, named, known.session == nil || known.session == session {
                    known.label = title
                    known.conversation = conversation
                    known.session = session
                    seen[key] = known
                    var update = Signal(
                        .orca, key, known.phase, run: known.run, label: title,
                        conversation: conversation, at: known.timestamp, baseline: true)
                    update.namesOnly = true
                    events.append(update)
                }
                if namesOnly { continue }
            }
            if let prev, tick < prev.timestamp {
                // A snapshot requested before a plugin event may finish after the event.
                guard
                    prev.fromPlugin && prev.phase.active && phase.terminal
                        && now.timeIntervalSince(prev.timestamp) > 5
                else { continue }
                tick = now
            }
            if let prev, prev.phase.terminal, phase.active, tick <= prev.timestamp { continue }
            detached.removeValue(forKey: key)
            // A full short turn can land between two CLI samples. Keep only a process-randomized
            // comparison value in memory. A title, workspace or updatedAt change alone is insufficient.
            let reply = (a["lastAssistantMessage"] as? String).flatMap { $0.isEmpty ? nil : $0.hashValue }
            let missed =
                prev.map { last in
                    last.phase.terminal && phase.terminal && last.reply != nil && reply != nil
                        && last.reply != reply && tick > last.timestamp && a["updatedAt"] != nil
                        && now.timeIntervalSince(tick) < 15
                } ?? false
            let starts = prev == nil || (prev?.phase.terminal == true && phase.active) || missed
            let run = starts ? UUID().uuidString : (prev?.run ?? "")
            let cold =
                (!initialized && prev == nil)
                || (resume && !starts && prev?.phase == phase)
                || (prev == nil && phase.terminal && (switched || abs(now.timeIntervalSince(tick)) > 4))
            seen[key] = Known(
                phase: phase, run: run, timestamp: tick, label: title, conversation: conversation,
                session: session,
                reply: reply ?? (starts ? nil : prev?.reply))
            if let prev, !resume && !starts && prev.phase == phase && !named { continue }
            // Use the observation time consistently for stale live rows and their closing sample.
            let arrival =
                now.timeIntervalSince(tick) > 3600 && (phase.active || prev?.phase.active == true) ? now : tick
            var signal = Signal(
                .orca, key, phase, run: run, label: title, conversation: conversation,
                at: arrival, baseline: cold)
            signal.replacesSession = switched
            if !resume && !starts && prev?.phase == phase { signal.namesOnly = true }
            events.append(signal)
        }
        if namesOnly { return events }
        if result["truncated"] as? Bool != true {
            for key in Array(seen.keys) where !present.contains(key) {
                if let last = seen[key], last.fromPlugin && now.timeIntervalSince(last.timestamp) < 5 { continue }
                if let last = seen.removeValue(forKey: key) {
                    detached[key] = (last, now.addingTimeInterval(30))
                }
                events.append(Signal(.orca, key, .idle, at: now, baseline: true))
            }
        }
        initialized = true
        return events
    }
}

/// Parse CLI output off the main actor. One serial feed owns every Orca state change.
public actor OrcaFeed {
    private var tracker = OrcaTracker()
    public static let arguments = ["agent", "list", "--environment", "local", "--json"]
    public init() {}
    public func reset() { tracker = OrcaTracker() }
    public func sample(_ data: Data) -> (events: [Signal], busy: Bool)? {
        guard let events = tracker.list(data) else { return nil }
        return (events, tracker.busy)
    }
    public func push(_ event: Signal) -> Signal? { tracker.pushed(event) }
    public func nameUpdates(_ data: Data) -> [Signal] { tracker.list(data, namesOnly: true) ?? [] }
}
