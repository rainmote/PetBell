import CSQLite
import CryptoKit
import Foundation

/// A task can be marked queued in messages long after the worker started. Only decode
/// state and settlement fields for those nonterminal runs. Never follow a database path.
private struct DesignRunStamp: Decodable {
    struct Strategy: Decodable {
        let terminal: Bool?
        let settlementReason: String?
        let outcome: String?
        let activeRunId: String?
    }
    let id: String
    let status: String
    let terminalAt: Int64?
    let strategyTask: Strategy?

    static func url(_ id: String, near db: URL) -> URL? {
        guard UUID(uuidString: id) != nil, id.utf8.count == 36 else { return nil }
        let runs = db.deletingLastPathComponent().appendingPathComponent("runs", isDirectory: true)
        let dir = runs.appendingPathComponent(id, isDirectory: true)
        for folder in [runs, dir] {
            var st = stat()
            guard lstat(folder.path, &st) == 0, st.st_mode & S_IFMT == S_IFDIR else { return nil }
        }
        return dir.appendingPathComponent("state.json")
    }
    static func read(_ url: URL, id: String) -> Self? {
        guard let data = LocalFile.read(url, max: 2 * 1024 * 1024),
            let value = try? JSONDecoder().decode(Self.self, from: data), value.id == id
        else { return nil }
        return value
    }
}

public extension Signal {
    /// The two local clocks for one Open Design finish can differ by milliseconds. Use an opaque
    /// per-task identifier to restore a click precisely, even for two tasks with the same end time.
    var designCompletionID: UUID? {
        guard source == .openDesign, phase == .completed, !run.isEmpty else { return nil }
        let digest = SHA256.hash(data: Data(("PetBell/OpenDesign/completion/v1/" + run).utf8))
        var bytes = Array(digest.prefix(16))
        bytes[6] = (bytes[6] & 0x0f) | 0x80
        bytes[8] = (bytes[8] & 0x3f) | 0x80
        return bytes.withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }
    }
}

/// Local Open Design desktop feed. Each strategy execution can produce several assistant messages.
/// Keep that execution together, and never expose a message, generated artifact, API token or prompt.
public enum OpenDesignDatabase {
    private static func table(_ name: String, in db: OpaquePointer) -> Set<String> {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, "PRAGMA table_info(\(name))", -1, &statement, nil) == SQLITE_OK else {
            return []
        }
        defer { sqlite3_finalize(statement) }
        var fields = Set<String>()
        while sqlite3_step(statement) == SQLITE_ROW {
            if let field = sqlite3_column_text(statement, 1) { fields.insert(String(cString: field)) }
        }
        return fields
    }

    private static func query(_ db: OpaquePointer) -> String? {
        let messages = table("messages", in: db)
        let conversations = table("conversations", in: db)
        guard
            messages.isSuperset(of: [
                "id", "conversation_id", "role", "run_status", "created_at", "ended_at", "position",
            ]),
            conversations.isSuperset(of: ["id", "project_id"]),
            table("projects", in: db).isSuperset(of: ["id", "name"])
        else { return nil }
        let run = messages.contains("run_id") ? "m.run_id" : "NULL"
        let title = conversations.contains("title") ? "substr(c.title,1,200)" : "NULL"
        let start = messages.contains("started_at") ? "COALESCE(m.started_at,m.created_at)" : "m.created_at"
        let hasStrategy =
            messages.contains("run_id")
            && table("strategy_task_runs", in: db).isSuperset(of: [
                "run_id", "task_execution_id", "settlement_reason",
            ])
            && table("strategy_task_executions", in: db).isSuperset(of: [
                "task_execution_id", "latest_run_id", "outcome",
            ])
        let joins =
            hasStrategy
            ? """
            LEFT JOIN strategy_task_runs r ON r.run_id=m.run_id
            LEFT JOIN strategy_task_executions e ON e.task_execution_id=r.task_execution_id
            """ : ""
        let task = hasStrategy ? "COALESCE(NULLIF(r.task_execution_id,''),m.id)" : "m.id"
        let reason = hasStrategy ? "r.settlement_reason" : "NULL"
        let outcome = hasStrategy ? "e.outcome" : "NULL"
        let finalStage = hasStrategy ? "AND (NULLIF(e.latest_run_id,'') IS NULL OR m.run_id=e.latest_run_id)" : ""
        // Current versions expose settlement_reason. For old records SQLite only returns a boolean
        // for a closed question form, never the assistant content itself.
        let form =
            messages.contains("content")
            ? """
            CASE WHEN \(reason) IS NULL AND m.run_status='succeeded' AND (
                (m.content LIKE '%<question-form%>_%</question-form>%' OR m.content LIKE '%<ask-question%>_%</ask-question>%')
                AND (m.content LIKE '%"questions"%' OR m.content LIKE '%<question-%' AND
                    (m.content LIKE '%<question-text%' OR m.content LIKE '%<question-select%')
                    OR m.content LIKE '%>[%{%}%]%</%')
                AND m.content NOT LIKE '%\u{60}\u{60}\u{60}%<question-form%'
            ) THEN 1 ELSE 0 END
            """ : "0"
        var sql = """
            SELECT 'chat/'||\(task), substr(p.name,1,200), m.run_status, \(start), m.ended_at,
                \(reason), \(outcome),
                EXISTS(SELECT 1 FROM messages reply WHERE reply.conversation_id=m.conversation_id
                  AND reply.role='user' AND (reply.position>m.position OR
                  (reply.position=m.position AND reply.created_at>m.created_at))), \(form), \(run), \(title)
            FROM messages m
            JOIN conversations c ON c.id=m.conversation_id JOIN projects p ON p.id=c.project_id
            \(joins)
            WHERE m.role='assistant' AND m.run_status IS NOT NULL
              AND COALESCE(m.ended_at,\(start)) >= ?1 \(finalStage)
            """
        // Standalone media jobs and routine jobs can also appear without a chat message.
        // Suppress the secondary representation whenever an actual assistant run owns the job.
        for (name, prefix, field, finish) in [
            ("media_tasks", "media", "run_id", "ended_at"),
            ("routine_runs", "routine", "agent_run_id", "completed_at"),
        ] {
            let columns = table(name, in: db)
            guard columns.isSuperset(of: ["id", "project_id", "status", "started_at", field, finish]) else {
                continue
            }
            let stamp = columns.contains("created_at") ? "COALESCE(j.started_at,j.created_at)" : "j.started_at"
            let linked = columns.contains("conversation_id") && conversations.contains("title")
            let jobTitle = linked ? title : "NULL"
            let join =
                linked ? "LEFT JOIN conversations c ON c.id=j.conversation_id AND c.project_id=j.project_id" : ""
            sql += """

                UNION ALL
                SELECT '\(prefix)/'||j.id, substr(p.name,1,200), j.status, \(stamp), j.\(finish), NULL,NULL,0,0,NULL,\(jobTitle)
                FROM \(name) j JOIN projects p ON p.id=j.project_id \(join)
                WHERE COALESCE(j.\(finish),\(stamp)) >= ?1
                  AND (j.\(field) IS NULL OR NOT EXISTS(
                      SELECT 1 FROM messages m WHERE m.role='assistant' AND \(run)=j.\(field)))
                """
        }
        return sql + " ORDER BY 4,1"
    }

    private static func value(_ statement: OpaquePointer, _ i: Int32) -> String {
        guard let bytes = sqlite3_column_text(statement, i), sqlite3_column_bytes(statement, i) <= 2048 else {
            return ""
        }
        return String(cString: bytes)
    }

    private static func event(_ st: OpaquePointer, now: Date, db: URL, watch: inout [URL]) -> Signal? {
        let key = value(st, 0), label = shortLabel(value(st, 1))
        var state = value(st, 2).lowercased()
        var reason = value(st, 5).lowercased(), outcome = value(st, 6).lowercased()
        guard !key.isEmpty, key.utf8.count <= 512 else { return nil }
        let start = sqlite3_column_int64(st, 3)
        var end = sqlite3_column_int64(st, 4)
        let runID = value(st, 9)
        if [
            "queued", "starting", "pending", "running", "in_progress", "working", "preparing", "retrying",
            "resuming",
        ].contains(state),
            let url = DesignRunStamp.url(runID, near: db)
        {
            watch.append(url)
            if let stamp = DesignRunStamp.read(url, id: runID) {
                let task = stamp.strategyTask
                let stage = task?.settlementReason ?? reason
                if let time = stamp.terminalAt, time > 0,
                    ["succeeded", "failed", "canceled", "cancelled"].contains(stamp.status),
                    task?.terminal != false, stage != "continued",
                    stamp.status != "succeeded" || task != nil
                        || now.timeIntervalSince1970 - Double(time) / 1000 > 1.5
                {
                    end = time
                    state = stamp.status
                    reason = stage
                    outcome = task?.outcome ?? ""
                } else if ["awaiting_input", "awaiting_approval", "waiting_for_user"].contains(stamp.status) {
                    state = stamp.status
                }
            }
        }
        let answered = sqlite3_column_int(st, 7) != 0
        let phase: Phase
        var detail = ""
        switch state {
        case "canceled", "cancelled", "aborted", "stopped", "interrupted": phase = .cancelled
        case "failed", "error", "timed_out": phase = .failed
        case "waiting", "awaiting_input", "needs_input", "waiting_for_user", "awaiting_approval",
            "requires_action":
            guard !answered else { return nil }
            phase = .waiting
            detail = state == "awaiting_approval" ? "需要你确认" : "等你回答"
        case "queued", "starting", "running", "pending", "working", "in_progress", "preparing", "retrying",
            "resuming":
            phase = .working
        case "succeeded", "completed", "success", "done":
            if reason == "question" || sqlite3_column_int(st, 8) != 0 {
                guard !answered else { return nil }
                phase = .waiting
                detail = "等你回答"
            } else if ["failed", "error", "blocked"].contains(outcome) {
                phase = .failed
            } else if ["cancelled", "canceled"].contains(outcome) {
                phase = .cancelled
            } else if reason == "continued" || outcome == "running" {
                // The continuation can be committed just after a successful first stage.
                phase = .working
            } else {
                phase = .completed
            }
        default: return nil
        }
        let raw = phase == .working || end <= 0 ? start : end
        guard raw > 0 else { return nil }
        let at = Date(timeIntervalSince1970: Double(raw) / 1000)
        guard at.timeIntervalSince(now) <= 30 else { return nil }
        if phase.terminal && now.timeIntervalSince(at) > 3660 { return nil }
        return Signal(
            .openDesign, key, phase, run: key, label: label, conversation: value(st, 10),
            at: min(at, now), detail: detail)
    }

    public static func read(_ url: URL, now: Date = Date()) -> [Signal]? {
        snapshot(url, now: now)?.signals
    }
    fileprivate static func snapshot(_ url: URL, now: Date) -> (signals: [Signal], watch: [URL])? {
        guard url.isFileURL, (url.host ?? "").isEmpty,
            let (handle, _) = LocalFile.regular(url)
        else { return nil }
        try? handle.close()
        var ref: OpaquePointer?
        defer { if let ref { sqlite3_close(ref) } }
        let fm = FileManager.default
        let journal = fm.fileExists(atPath: url.path + "-wal") || fm.fileExists(atPath: url.path + "-journal")
        // Foundation may normalize /private/var back to /var. Use the canonical parent for
        // SQLite's NOFOLLOW mode, keeping the leaf itself protected against substitution.
        guard let parent = realpath(url.deletingLastPathComponent().path, nil) else { return nil }
        defer { free(parent) }
        let resolved = URL(fileURLWithPath: String(cString: parent), isDirectory: true).appendingPathComponent(
            url.lastPathComponent)
        let uri = resolved.absoluteString + (journal ? "?mode=ro" : "?mode=ro&immutable=1")
        guard
            sqlite3_open_v2(
                uri, &ref, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_NOMUTEX | SQLITE_OPEN_NOFOLLOW, nil
            ) == SQLITE_OK,
            let db = ref, sqlite3_db_readonly(db, "main") == 1
        else { return nil }
        sqlite3_busy_timeout(db, 75)
        guard
            sqlite3_exec(db, "PRAGMA query_only=ON; PRAGMA trusted_schema=OFF; BEGIN", nil, nil, nil) == SQLITE_OK,
            let sql = query(db)
        else { return nil }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let st = statement else { return nil }
        defer { sqlite3_finalize(st) }
        sqlite3_bind_int64(st, 1, Int64((now.timeIntervalSince1970 - 36 * 3600) * 1000))
        var items: [Signal] = [], watch: [URL] = []
        while !Task.isCancelled {
            let status = sqlite3_step(st)
            if status == SQLITE_DONE { return (items, watch) }
            guard status == SQLITE_ROW else { return nil }
            if let event = event(st, now: now, db: url, watch: &watch) { items.append(event) }
        }
        return nil
    }
}

/// Reconcile snapshots by logical task, including questions that vanish after a user reply.
public struct OpenDesignTracker: Sendable {
    private var previous = [Key: Signal]()
    private var began: Date?
    public init() {}
    public mutating func batch(_ rows: [Signal], now: Date = Date()) -> [Signal] {
        var current = [Key: Signal]()
        for row in rows where row.source == .openDesign { current[row.key] = row }
        var events = [Signal]()
        for (key, old) in previous where old.phase.active && current[key] == nil {
            events.append(Signal(.openDesign, key.session, .idle, at: now, baseline: true))
        }
        for var item in current.values.sorted(by: {
            $0.at == $1.at ? $0.key.session < $1.key.session : $0.at < $1.at
        }) {
            if let old = previous[item.key], old.phase == item.phase, old.label == item.label,
                old.conversation == item.conversation, old.detail == item.detail
            {
                continue
            }
            item.baseline =
                began == nil
                || (item.phase.terminal && previous[item.key] == nil
                    && item.at < (began ?? now).addingTimeInterval(-1))
            events.append(item)
        }
        if began == nil { began = now }
        previous = current
        return events
    }
}

public actor OpenDesignFeed {
    private let db: URL
    private var tracker = OpenDesignTracker()
    private var stamp = ""
    private var watch: [URL] = []
    private var checked = Date.distantPast
    private var lastState = FeedInfo(.ready, "等待 Open Design 启动")
    private var failures = 0
    private var online: Bool?
    public init(_ home: Home) { db = home.openDesignData.appendingPathComponent("app.sqlite") }
    public func reset() {
        tracker = OpenDesignTracker()
        stamp = ""
        online = nil
        failures = 0
        checked = .distantPast
    }
    private func fingerprint() -> String {
        var result = ""
        for file in [db.path, db.path + "-wal"] + watch.map(\.path) {
            var st = stat()
            if lstat(file, &st) == 0 && st.st_mode & S_IFMT == S_IFREG {
                result += "\(st.st_ino).\(st.st_size).\(st.st_mtimespec.tv_sec).\(st.st_mtimespec.tv_nsec)/"
            } else {
                result += "-/"
            }
        }
        return result
    }
    public func tick(appRunning: Bool, force: Bool = false, now: Date = Date()) -> ([Signal], FeedInfo) {
        let key = fingerprint()
        guard force || online != appRunning || key != stamp || now.timeIntervalSince(checked) >= 12 else {
            return ([], lastState)
        }
        online = appRunning
        checked = now
        if key.hasPrefix("-/") {
            stamp = key
            lastState = appRunning ? FeedInfo(.ready, "等待本机设计项目") : FeedInfo(.offline, "未发现 Open Design 数据")
            return (tracker.batch([], now: now), lastState)
        }
        guard let snapshot = OpenDesignDatabase.snapshot(db, now: now) else {
            failures += 1
            if failures >= 2 { lastState = FeedInfo(.warning, "暂时读不到设计状态，正在重试") }
            stamp = ""
            return ([], lastState)
        }
        failures = 0
        var samples = snapshot.signals
        watch = snapshot.watch
        stamp = key
        if !appRunning { samples.removeAll { $0.phase == .working } }
        lastState = appRunning ? FeedInfo(.active, "本机设计任务 · 只读") : FeedInfo(.ready, "等待 Open Design 启动")
        return (tracker.batch(samples, now: now), lastState)
    }
}
