import CSQLite
import Foundation

/// The desktop store also contains trajectories from other hosts. Never follow a
/// path from a summary, or infer the caller from the conversation title.
public actor AntigravityFeed {
    private let db: URL
    private var database: Stamp?
    private var wal: Stamp?
    private var sampled: Date?
    private var retrying = false
    private var latest = [String: Date]()
    private var working = [String: Signal]()
    private let connected = FeedInfo(.active, "任务摘要 · 只读")

    public init(_ home: Home) { db = home.antigravityDB }

    public func tick(appRunning: Bool, force: Bool = false, now: Date = Date()) -> ([Signal], FeedInfo) {
        guard appRunning else { return (clear(now), FeedInfo(.ready, "等待 Antigravity 启动")) }
        let folder = db.deletingLastPathComponent()
        guard Self.directory(folder.deletingLastPathComponent()), Self.directory(folder),
            let file = Stamp(db.path)
        else { return (clear(now), FeedInfo(.ready, "等待本机任务摘要")) }

        let journal = Stamp(db.path + "-wal")
        if !force, !retrying, file == database, journal == wal, let sampled,
            (0..<12).contains(now.timeIntervalSince(sampled))
        {
            return ([], connected)
        }
        var events = [Signal]()
        if let database, database.inode != file.inode || database.device != file.device {
            events = clear(now)
        }
        // last_user_input_time is indexed and stays fixed throughout a turn. Keep
        // sampling in-flight turns even after they leave the overlap for late writes.
        let oldest = now.addingTimeInterval(-36 * 3600)
        let pending = working.keys.compactMap { latest[$0] }.min() ?? now
        let since = max(oldest, min(pending, sampled?.addingTimeInterval(-60) ?? oldest))
        guard let rows = snapshot(since: since, now: now) else {
            // Retain the identity of the last successful snapshot across read errors.
            retrying = true
            return (events, FeedInfo(.warning, "暂时读不到任务摘要，正在重试"))
        }
        latest = latest.filter { $0.value >= since }
        events += reconcile(rows, now: now)
        sampled = now
        database = file
        wal = journal
        retrying = false
        return (events, connected)
    }

    private func reconcile(_ rows: [(Date, Signal)], now: Date) -> [Signal] {
        var events = [Signal]()
        var next = [String: Signal]()
        for (input, var signal) in rows {
            let id = signal.key.session
            let previous = working[id]
            let continuing = previous?.run == signal.run
            // A cancelled, closed or vanished turn cannot be reopened by a later
            // status write, even if it passes through RUNNING again.
            guard continuing || input > (latest[id] ?? .distantPast) else { continue }
            latest[id] = input
            switch signal.phase {
            case .working:
                next[id] = signal
                if continuing {
                    guard previous?.label != signal.label || previous?.conversation != signal.conversation else {
                        continue
                    }
                    signal.namesOnly = true
                }
                signal.baseline = sampled == nil
            case .completed:
                guard continuing || input > (sampled ?? now) else { continue }
            case .cancelled:
                guard continuing else { continue }
            default: continue
            }
            working.removeValue(forKey: id)
            events.append(signal)
        }
        for id in working.keys where next[id] == nil {
            events.append(Signal(.antigravity, id, .idle, at: now, baseline: true))
        }
        working = next
        return events.sorted { $0.at == $1.at ? $0.key.session < $1.key.session : $0.at < $1.at }
    }

    private func clear(_ now: Date) -> [Signal] {
        let events = working.keys.sorted().map { Signal(.antigravity, $0, .idle, at: now, baseline: true) }
        working.removeAll()
        latest.removeAll()
        sampled = nil
        database = nil
        wal = nil
        retrying = false
        return events
    }

    private static func directory(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
    }

    private struct Stamp: Equatable {
        let device: dev_t
        let inode: ino_t
        let size: off_t
        let seconds: Int
        let nanos: Int

        init?(_ path: String) {
            var info = stat()
            guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
            device = info.st_dev
            inode = info.st_ino
            size = info.st_size
            seconds = info.st_mtimespec.tv_sec
            nanos = info.st_mtimespec.tv_nsec
        }
    }

    private func snapshot(since: Date, now: Date) -> [(Date, Signal)]? {
        guard let db = LocalFile.readOnlyDatabase(db) else { return nil }
        defer { sqlite3_close(db) }
        let sql = """
            SELECT s.conversation_id, s.last_user_input_time, s.last_modified_time, s.status,
                   s.killed = 0, s.not_fully_idle = 0, substr(s.title,1,512), substr(s.workspace_uris,1,4096)
            FROM conversation_summaries s
            WHERE s.last_user_input_time >= datetime(?1, 'unixepoch')
              AND s.app_data_dir = 'antigravity'
              AND s.source IN ('', 'INTERACTIVE_CASCADE', 'CASCADE_CLIENT', 'JETBOX',
                  'CORTEX_TRAJECTORY_SOURCE_INTERACTIVE_CASCADE', 'CORTEX_TRAJECTORY_SOURCE_CASCADE_CLIENT',
                  'CORTEX_TRAJECTORY_SOURCE_JETBOX')
              AND coalesce(s.parent_conversation_id,'') = '' AND coalesce(s.nesting_depth,0) = 0
              AND lower(coalesce(s.agent_name,'')) IN ('', 'cascade', 'antigravity')
              AND NOT EXISTS (SELECT 1 FROM conversation_parents p WHERE p.conversation_id = s.conversation_id)
            """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let st = statement else { return nil }
        defer { sqlite3_finalize(st) }
        sqlite3_bind_double(st, 1, since.timeIntervalSince1970.rounded(.down))
        var rows = [(Date, Signal)]()
        while !Task.isCancelled {
            let status = sqlite3_step(st)
            if status == SQLITE_DONE { return rows }
            guard status == SQLITE_ROW else { return nil }
            let id = Self.text(st, 0)
            guard !id.isEmpty, id.utf8.count <= 2048,
                let input = Self.date(Self.text(st, 1)), input >= since, input <= now,
                let modified = Self.date(Self.text(st, 2)), modified.timeIntervalSince(now) <= 30
            else { continue }
            let phase: Phase
            if sqlite3_column_int(st, 4) != 1 {
                phase = .cancelled
            } else {
                switch Self.text(st, 3) {
                case "CASCADE_RUN_STATUS_RUNNING", "CASCADE_RUN_STATUS_BUSY": phase = .working
                case "CASCADE_RUN_STATUS_IDLE": phase = sqlite3_column_int(st, 5) == 1 ? .completed : .working
                case "CASCADE_RUN_STATUS_CANCELING": phase = .cancelled
                default: phase = .idle
                }
            }
            let run = String(Int64((input.timeIntervalSince1970 * 1_000_000).rounded()))
            let signal = Signal(
                .antigravity, id, phase, run: run, label: Self.project(Self.text(st, 7)),
                conversation: Self.text(st, 6), at: min(now, max(input, modified)))
            rows.append((input, signal))
        }
        return nil
    }

    private static func text(_ st: OpaquePointer, _ index: Int32) -> String {
        guard let bytes = sqlite3_column_text(st, index) else { return "" }
        let count = Int(sqlite3_column_bytes(st, index))
        guard count <= 4096 else { return "" }
        let buffer = UnsafeBufferPointer(start: bytes, count: count)
        guard !buffer.contains(0) else { return "" }
        return String(bytes: buffer, encoding: .utf8) ?? ""
    }

    private static func date(_ value: String) -> Date? {
        guard value.utf8.count <= 40 else { return nil }
        let iso = value.replacingOccurrences(of: " ", with: "T")
        let format = Date.ISO8601FormatStyle(includingFractionalSeconds: iso.contains("."))
        return iso.wholeMatch(of: format)?.output
    }

    private static func project(_ raw: String) -> String {
        let paths = (try? JSONDecoder().decode([String].self, from: Data(raw.utf8))) ?? [raw]
        for path in paths {
            guard let url = URL(string: path), url.isFileURL, ["", "localhost"].contains(url.host ?? ""),
                url.path.hasPrefix("/"), url.lastPathComponent != "/"
            else { continue }
            return shortLabel(url.lastPathComponent)
        }
        return ""
    }
}
