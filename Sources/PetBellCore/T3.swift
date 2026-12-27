import CSQLite
import Foundation

public struct T3Tracker {
    public init() {}
    public private(set) var synchronized = false
    private var live = Set<String>()
    private var projects = [String: String]()
    private mutating func rememberProject(_ project: Object) {
        guard let id = project["id"] as? String, let title = project["title"] as? String else { return }
        projects[id] = shortLabel(title)
    }
    private func decodeThread(_ thread: Object, now: Date) -> Signal? {
        guard var signal = Self.decode(thread, baseline: !synchronized, at: now) else { return nil }
        if signal.label.isEmpty, let id = thread["projectId"] as? String {
            signal.label = projects[id] ?? ""
        }
        return signal
    }
    public static func decode(_ t: Object, baseline: Bool, at now: Date = Date()) -> Signal? {
        guard let key = t["id"] as? String, let state = t["status"] as? String else { return nil }
        if (t["lineage"] as? Object)?["relationshipToParent"] as? String == "subagent"
            || (t["delegatedFrom"] as? Object) != nil || t["archivedAt"] is String || t["deletedAt"] is String
        {
            return Signal(.t3, key, .idle, at: now, baseline: true)
        }
        let run = t["activeRunId"] as? String ?? t["latestRunId"] as? String ?? ""
        let label = shortLabel(t["projectTitle"] as? String ?? (t["project"] as? Object)?["title"] as? String)
        let req = t["pendingRuntimeRequest"] as? Object
        // T3 sets blocking=false when a normal message can answer a question.
        // The run can still report "running" while the question needs a reply.
        let asksUser = req?["kind"] as? String == "user_input"
        let phase: Phase
        if let req, asksUser || req["blocking"] as? Bool != false {
            phase = .waiting
        } else if ["preparing", "queued", "starting", "running", "waiting"].contains(state) {
            phase = .working
        } else if state == "completed" {
            if t["activeRunId"] is String || t["activityRunStatus"] is String
                || (t["runningSubagentCount"] as? Int ?? 0) > 0
                || (t["pendingBackgroundTasks"] as? [Any])?.isEmpty == false
                || t["blockedOnThreadWait"] as? Bool == true
            {
                phase = .working
            } else if t["latestRunBackgroundWake"] as? Bool == true || t["latestRunQuiet"] as? Bool == true {
                phase = .idle
            } else {
                phase = .completed
            }
        } else if state == "failed" {
            phase = .failed
        } else if ["cancelled", "interrupted", "rolled_back"].contains(state) {
            phase = .cancelled
        } else {
            phase = .idle
        }
        let time = phase.terminal ? eventDate(t["latestRunCompletedAt"], fallback: now) : now
        let detail = asksUser ? "等你回答" : ""
        var signal = Signal(
            .t3, key, phase, run: run, label: label, conversation: t["title"] as? String,
            at: time, baseline: baseline, detail: detail)
        signal.requestID = req?["id"] as? String ?? req?["requestId"] as? String
        return signal
    }
    public mutating func consume(_ msg: Object, at now: Date = Date()) -> [Signal] {
        switch msg["kind"] as? String {
        case "synchronized":
            synchronized = true
            return []
        case "snapshot":
            guard let snapshot = msg["snapshot"] as? Object, let list = snapshot["threads"] as? [Object] else {
                return []
            }
            if let entries = snapshot["projects"] as? [Object] {
                projects.removeAll(keepingCapacity: true)
                for entry in entries { rememberProject(entry) }
            }
            var events = list.compactMap { decodeThread($0, now: now) }
            let next = Set(events.filter(\.phase.active).map(\.key.session))
            let all = Set(events.map(\.key.session))
            for k in live.subtracting(all) { events.append(Signal(.t3, k, .idle, at: now, baseline: true)) }
            live = next
            // Enrichment snapshots also contain history. Never alert for an old terminal record.
            for i in events.indices where events[i].phase.terminal && now.timeIntervalSince(events[i].at) > 8 {
                events[i].baseline = true
            }
            return events
        case "project.updated", "project.created":
            if let project = msg["project"] as? Object { rememberProject(project) }
            return []
        case "project.removed":
            if let id = msg["projectId"] as? String { projects.removeValue(forKey: id) }
            return []
        case "thread.updated":
            guard let t = msg["thread"] as? Object, var s = decodeThread(t, now: now) else {
                return []
            }
            if (msg["location"] as? String) == "archive" { s.phase = .idle }
            if s.phase.active { live.insert(s.key.session) } else { live.remove(s.key.session) }
            return [s]
        case "thread.removed":
            guard let id = msg["threadId"] as? String else { return [] }
            live.remove(id)
            return [Signal(.t3, id, .idle, at: now, baseline: true)]
        default: return []
        }
    }
}

public enum T3Database {
    // No table creation, migrations, checkpoints or credential access.
    public static func read(_ url: URL, baseline: Bool, now: Date = Date()) -> [Signal]? {
        guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { return nil }
        var db: OpaquePointer?
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_NOMUTEX
        defer { if let db { sqlite3_close(db) } }
        // A closed WAL-mode database often has no -shm file on macOS. Use a short, immutable
        // snapshot only when the WAL and rollback journal are both absent.
        let noJournal =
            !FileManager.default.fileExists(atPath: url.path + "-wal")
            && !FileManager.default.fileExists(atPath: url.path + "-journal")
        let mode = noJournal ? "?mode=ro&immutable=1" : "?mode=ro"
        guard sqlite3_open_v2(url.absoluteString + mode, &db, flags, nil) == SQLITE_OK else { return nil }
        sqlite3_busy_timeout(db, 100)
        func has(_ table: String, _ field: String) -> Bool {
            sqlite3_table_column_metadata(db, "main", table, field, nil, nil, nil, nil, nil) == SQLITE_OK
        }
        let project =
            has("orchestration_v2_projection_threads", "project_id")
                && has("projection_projects", "project_id") && has("projection_projects", "title")
            ? "(SELECT substr(p.title,1,200) FROM projection_projects p WHERE p.project_id=t.project_id LIMIT 1)"
            : "NULL"
        let requestID =
            has("orchestration_v2_projection_runtime_requests", "runtime_request_id")
            ? "q.runtime_request_id" : "NULL"
        let sql = """
            SELECT t.thread_id, t.title, r.run_id, r.status, r.completed_at,
                (SELECT json_object('kind',q.kind,'id',coalesce(json_extract(q.payload_json,'$.id'),\(requestID)))
                 FROM orchestration_v2_projection_runtime_requests q
                 WHERE q.thread_id=t.thread_id AND q.resolved_at IS NULL
                 AND q.status IN ('pending','open','requested','waiting','active')
                 AND (q.kind='user_input' OR coalesce(json_extract(q.payload_json, '$.blocking'), 1) != 0)
                 ORDER BY (q.kind='user_input') DESC LIMIT 1),
                EXISTS (SELECT 1 FROM orchestration_v2_projection_subagents s
                    WHERE s.thread_id=t.thread_id AND s.completed_at IS NULL AND s.status IN ('starting','running','working','waiting')),
                coalesce(json_extract(r.payload_json,'$.backgroundWake'),0), coalesce(json_extract(r.payload_json,'$.quiet'),0), \(project)
            FROM orchestration_v2_projection_threads t
            JOIN orchestration_v2_projection_runs r ON r.run_id=(
              SELECT x.run_id FROM orchestration_v2_projection_runs x WHERE x.thread_id=t.thread_id
              ORDER BY (x.status IN ('starting','preparing','running','waiting')) DESC, x.ordinal DESC LIMIT 1)
            WHERE t.deleted_at IS NULL AND t.archived_at IS NULL
              AND coalesce(json_extract(t.payload_json, '$.lineage.relationshipToParent'),'') <> 'subagent'
              AND json_type(t.payload_json,'$.delegatedFrom') IS NOT 'object'
            ORDER BY t.updated_at DESC LIMIT 300
            """
        var cursor: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &cursor, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(cursor) }
        var result = [Signal]()
        func text(_ index: Int32) -> String? {
            guard let bytes = sqlite3_column_text(cursor, index) else { return nil }
            return String(cString: bytes)
        }
        while true {
            let code = sqlite3_step(cursor)
            if code == SQLITE_DONE { return result }
            guard code == SQLITE_ROW else { return nil }
            guard let id = text(0), let run = text(2), let state = text(3) else { continue }
            var row: Object = [
                "id": id, "title": text(1) ?? "", "latestRunId": run, "status": state,
                "runningSubagentCount": Int(sqlite3_column_int(cursor, 6)),
            ]
            row["latestRunBackgroundWake"] = sqlite3_column_int(cursor, 7) != 0
            row["latestRunQuiet"] = sqlite3_column_int(cursor, 8) != 0
            if let name = text(9) { row["projectTitle"] = name }
            if let timestamp = text(4) { row["latestRunCompletedAt"] = timestamp }
            if let pending = text(5) { row["pendingRuntimeRequest"] = json(Data(pending.utf8)) }
            if var s = T3Tracker.decode(row, baseline: baseline, at: now) {
                if s.phase.terminal && now.timeIntervalSince(s.at) > 15 { s.baseline = true }
                result.append(s)
            }
        }
    }
}
