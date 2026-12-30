import CSQLite
import Foundation

enum AlmaChannel: String, CaseIterable, Sendable {
    case threads, herdr
    case approval = "handoff/tool-approvals"
    case question = "handoff/user-questions"
}

/// One owner for the native conversation and its parallel handoff requests.
/// The two CLI providers are never used to synthesize an Alma event.
struct AlmaThreads {
    private var turns = [String: Signal]()
    private var pending = [AlmaChannel: [String: String]]()
    private let db: URL

    init(_ home: Home) { db = home.alma.appendingPathComponent("chat_threads.db") }

    // A connection can start in the middle of a turn. Fetch only explicit display
    // names for that thread. Do not fetch a transcript, a prompt or a tool argument.
    private func names(_ id: String) -> (String, String)? {
        guard let handle = LocalFile.readOnlyDatabase(db) else { return nil }
        defer { sqlite3_close(handle) }
        let sql = """
            SELECT substr(t.title,1,200), substr(w.name,1,200)
            FROM chat_threads t LEFT JOIN workspaces w ON w.id=t.workspace_id
            WHERE t.id=? AND coalesce(t.is_incognito,0)=0
            """
        var cursor: OpaquePointer?
        defer { sqlite3_finalize(cursor) }
        guard sqlite3_prepare_v2(handle, sql, -1, &cursor, nil) == SQLITE_OK,
            sqlite3_bind_text(cursor, 1, id, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)) == SQLITE_OK,
            sqlite3_step(cursor) == SQLITE_ROW
        else { return nil }
        func value(_ column: Int32) -> String {
            shortLabel(sqlite3_column_text(cursor, column).map { String(cString: $0) })
        }
        return (value(0), value(1))
    }

    private func detail(_ id: String) -> String {
        if pending[.question]?.values.contains(id) == true { return "等你回答" }
        if pending[.approval]?.values.contains(id) == true { return "需要授权" }
        return ""
    }

    private mutating func update(
        _ id: String, _ phase: Phase, now: Date, silent: Bool = false
    ) -> [Signal] {
        guard !id.isEmpty, id.utf8.count < 1024 else { return [] }
        let old = turns[id]
        if phase == .idle || phase.terminal {
            for key in pending.keys { pending[key] = pending[key]?.filter { $0.value != id } }
        }
        if phase == .idle {
            guard turns.removeValue(forKey: id)?.phase.active == true else { return [] }
            return [Signal(.alma, "thread/" + id, .idle, at: now, baseline: true)]
        }
        if phase.terminal {
            guard let old, old.phase.active || (old.phase != phase && phase != .ended) else { return [] }
        }
        let reason = phase.active ? detail(id) : ""
        let state = reason.isEmpty ? phase : .waiting
        if old?.phase == state && old?.detail == reason { return [] }
        let fresh = old == nil || (old?.phase.terminal == true && state.active)
        let title = fresh ? names(id) : nil
        let signal = Signal(
            .alma, "thread/" + id, state, run: fresh ? UUID().uuidString : old?.run ?? "",
            label: title?.1 ?? old?.label ?? "", conversation: title?.0 ?? old?.conversation,
            at: now, baseline: silent, detail: reason)
        turns[id] = signal
        return [signal]
    }

    mutating func consume(_ message: Object, now: Date) -> [Signal] {
        guard let data = message["data"] as? Object, let kind = message["type"] as? String,
            data["isSubagent"] as? Bool != true, (data["subagentId"] as? String ?? "").isEmpty
        else { return [] }
        let id = data["id"] as? String ?? data["threadId"] as? String ?? ""
        switch kind {
        case "generating_snapshot":
            guard let ids = data["ids"] as? [String] else { return [] }
            let live = Set(ids)
            var events = [Signal]()
            for key in Array(turns.keys) where !live.contains(key) && detail(key).isEmpty {
                events += update(key, .idle, now: now)
            }
            for key in live { events += update(key, .working, now: now, silent: true) }
            return events
        case "thread_generating":
            guard let busy = data["isGenerating"] as? Bool else { return [] }
            let reset = data["reason"] as? String == "reset"
            return update(id, busy ? .working : reset ? .idle : .ended, now: now, silent: reset)
        case "generation_completed", "generation_error", "generation_stopped":
            guard let key = data["threadId"] as? String else { return [] }
            let phase: Phase =
                kind == "generation_completed" ? .completed : kind == "generation_error" ? .failed : .cancelled
            return update(key, phase, now: now)
        case "thread_updated", "thread_created":
            guard var row = turns[id], let title = names(id),
                title.0 != row.conversation || title.1 != row.label
            else { return [] }
            row.conversation = title.0
            row.label = title.1
            turns[id] = row
            row.namesOnly = true
            return [row]
        case "thread_deleted": return update(id, .idle, now: now)
        default: return []
        }
    }

    mutating func handoff(_ message: Object, channel: AlmaChannel, since: Date, now: Date) -> [Signal] {
        switch message["type"] as? String {
        case "show":
            guard let request = message["request"] as? Object, let key = request["requestId"] as? String,
                let id = request["threadId"] as? String, !id.isEmpty, id.utf8.count < 1024,
                !key.isEmpty, key.utf8.count < 1024
            else { return [] }
            pending[channel, default: [:]][key] = id
            // On connection Alma replays outstanding cards. Both ID formats
            // contain their creation time, e.g. tool-approval-<ms>-<suffix>.
            let ms = key.split(separator: "-").dropLast().last.flatMap { Double($0) }
            let replay = ms.map { $0 / 1000 < since.timeIntervalSince1970 } ?? false
            return update(id, .working, now: now, silent: replay)
        case "resolved":
            guard let decision = message["decision"] as? Object, let key = decision["requestId"] as? String,
                let id = pending[channel]?.removeValue(forKey: key)
            else { return [] }
            return update(id, .working, now: now)
        default: return []
        }
    }

    mutating func disconnected(_ channel: AlmaChannel, now: Date) -> [Signal] {
        if channel == .threads {
            pending.removeAll()
            return Array(turns.keys).flatMap { update($0, .idle, now: now) }
        }
        guard let requests = pending.removeValue(forKey: channel) else { return [] }
        return Set(requests.values).flatMap { update($0, .working, now: now, silent: true) }
    }
}

/// Alma sends a complete, decorated snapshot *before* the corresponding
/// herdr status deltas. Use just the snapshot so each transition is seen once.
struct AlmaPanes {
    private struct Pane {
        var agent: String
        var session: String?
        var signal: Signal
    }
    private var panes = [String: Pane]()
    private(set) var owned = Set<Key>()
    private var initial = true

    mutating func reset(now: Date) -> [Signal] {
        let removed = panes.values.compactMap { pane -> Signal? in
            guard pane.signal.phase.active else { return nil }
            return Signal(.alma, pane.signal.key.session, .idle, at: now, baseline: true)
        }
        self = Self()
        return removed
    }

    mutating func consume(_ message: Object, now: Date) -> [Signal] {
        if message["type"] as? String == "herdr", message["online"] as? Bool == false {
            return reset(now: now)
        }
        guard message["type"] as? String == "snapshot", let snapshot = message["snapshot"] as? Object,
            let rows = snapshot["panes"] as? [Object]
        else { return [] }
        func labels(_ field: String, _ key: String) -> [String: String] {
            var result = [String: String]()
            for row in snapshot[field] as? [Object] ?? [] {
                if let id = row[key] as? String { result[id] = shortLabel(row["label"] as? String) }
            }
            return result
        }
        let spaces = labels("workspaces", "workspace_id"), tabs = labels("tabs", "tab_id")
        var next = [String: Pane](), events = [Signal](), managed = Set<Key>()
        for row in rows {
            guard let id = row["pane_id"] as? String, !id.isEmpty, id.utf8.count < 1024,
                let agent = row["agent"] as? String, !agent.isEmpty
            else { continue }
            let old = panes[id]
            let session = row["agent_session"] as? Object
            let owner = session?["agent"] as? String ?? agent
            let value = session?["kind"] as? String == "id" ? session?["value"] as? String : nil
            // Session discovery may briefly lag other pane fields on refresh.
            let sameAgent = old?.agent == owner
            let current = value ?? (sameAgent ? old?.session : nil)
            if let current, !current.isEmpty, current.utf8.count <= 2048 {
                switch owner {
                case "codex": managed.insert(Key(.codex, current))
                case "claude", "claude-code": managed.insert(Key(.claude, current))
                default: break
                }
            }
            guard row["sleeping"] as? Bool != true else { continue }
            let key = "pane/" + id
            let changed = (old != nil && !sameAgent) || (old?.session != nil && old?.session != current)
            let previous = changed ? nil : old?.signal
            let phase: Phase
            var detail = ""
            switch row["agent_status"] as? String {
            case "working": phase = .working
            case "blocked":
                switch row["blocked_kind"] as? String {
                case "ask":
                    phase = .waiting
                    detail = "等你回答"
                case "approve":
                    phase = .waiting
                    detail = "需要授权"
                case "disconnected", "usage_limit": phase = .failed
                default: phase = .waiting
                }
            case "done": phase = .completed
            default: phase = .idle
            }
            let starts = previous == nil || (previous?.phase.active != true && phase.active)
            let tab = tabs[row["tab_id"] as? String ?? ""] ?? ""
            let name = shortLabel(row["label"] as? String)
            let space = spaces[row["workspace_id"] as? String ?? ""] ?? ""
            var signal = Signal(
                .alma, key, phase, run: starts ? UUID().uuidString : previous?.run ?? "",
                label: space.isEmpty ? basename(row["cwd"] as? String) : space,
                conversation: name.isEmpty ? tab : name, at: now,
                baseline: initial || (phase.terminal && previous?.phase.active != true), detail: detail)
            signal.replacesSession = changed
            next[id] = Pane(agent: owner, session: current, signal: signal)
            if phase == .idle {
                if old?.signal.phase.active == true { events.append(signal) }
            } else if previous?.phase != phase || previous?.detail != detail {
                events.append(signal)
            } else if previous?.label != signal.label || previous?.conversation != signal.conversation {
                signal.namesOnly = true
                events.append(signal)
            }
        }
        for (id, pane) in panes where next[id] == nil && pane.signal.phase.active {
            events.append(Signal(.alma, pane.signal.key.session, .idle, at: now, baseline: true))
        }
        panes = next
        owned = managed
        initial = false
        return events
    }
}
