import CSQLite
import Darwin
import Foundation

/// Only lifecycle fields and explicit display names leave the reader.
public struct Transcript {
    public let source: Source
    public private(set) var key: String
    public private(set) var label = ""
    private var customTitle: String?
    private var generatedTitle: String?
    public var conversation: String? { customTitle ?? generatedTitle }
    public private(set) var ignored = false
    public private(set) var current: Signal?
    private var run = ""
    private var questions = Set<String>()
    private var asynchronous = Set<String>()
    private var pendingItems = [String: Set<Int>]()
    private var policy = ""
    public init(_ source: Source, fileID: String) {
        self.source = source
        key = fileID
    }
    public static func managed(_ origin: String?) -> Bool {
        let tool = (origin ?? "").lowercased().filter { $0.isLetter || $0.isNumber }
        return tool.hasPrefix("orca") || tool.hasPrefix("opendesign") || tool.hasPrefix("t3code") || tool == "t3"
            || ["alma", "almadesktop", "almaserver", "almaacp", "herdr", "herdrcore"].contains(tool)
    }
    @discardableResult public mutating func parse(_ row: Object, now: Date = Date()) -> Signal? {
        guard !ignored, let kind = row["type"] as? String else { return nil }
        if source == .codex {
            guard let p = row["payload"] as? Object else { return nil }
            let item = p["type"] as? String ?? ""
            switch kind {
            case "session_meta":
                if let id = p["id"] as? String { key = id }
                if Self.managed(p["originator"] as? String) || (p["source"] as? Object)?["subagent"] != nil
                    || (p["source"] as? String) == "subagent"
                {
                    ignored = true
                    return nil
                }
                label = basename(p["cwd"] as? String)
                if let name = p["thread_name"] as? String { customTitle = shortLabel(name) }
            case "turn_context":
                policy = p["approval_policy"] as? String ?? ""
                if let turn = p["turn_id"] as? String { run = turn }
            case "event_msg":
                switch item {
                case "thread_name_updated":
                    if let name = p["thread_name"] as? String { customTitle = shortLabel(name) }
                case "task_started", "turn_started":
                    policy = ""
                    run = p["turn_id"] as? String ?? ""
                    questions.removeAll()
                    asynchronous.removeAll()
                    pendingItems.removeAll()
                    return make(.working, row, now)
                case "task_complete", "turn_complete", "turn_completed", "turn_aborted", "turn_cancelled",
                    "turn_failed":
                    if let id = p["turn_id"] as? String {
                        if current?.phase.active == true && !run.isEmpty && run != id { return nil }
                        run = id
                    }
                    questions.removeAll()
                    asynchronous.removeAll()
                    pendingItems.removeAll()
                    let status = p["status"] as? String ?? ""
                    if item == "turn_aborted" || item == "turn_cancelled"
                        || ["interrupted", "cancelled"].contains(status)
                    {
                        return make(.cancelled, row, now)
                    }
                    return make(item == "turn_failed" || status == "failed" ? .failed : .completed, row, now)
                case "exec_approval_request", "apply_patch_approval_request", "request_permissions",
                    "request_user_input", "elicitation_request":
                    // Results from another parallel tool must not resolve this request.
                    if let call = p["call_id"] as? String, !call.isEmpty { questions.insert(call) }
                    return make(.waiting, row, now)
                case "token_count", "agent_message", "user_message":
                    if current == nil { return make(.working, row, now) }
                default: break
                }
            case "response_item":
                let call = p["call_id"] as? String ?? "-"
                if item == "function_call" || item == "custom_tool_call" {
                    let name = (p["name"] as? String ?? "").split(separator: ".").last.map(String.init) ?? ""
                    if [
                        "request_user_input", "request_user_input_async", "request_permissions",
                        "ask_user_question",
                    ].contains(name) {
                        questions.insert(call)
                        if name == "request_user_input_async" {
                            asynchronous.insert(call)
                            if let args = p["arguments"] as? String,
                                let items = json(Data(args.utf8))?["questions"] as? [Object],
                                !items.isEmpty && items.count <= 256
                            {
                                pendingItems[call] = Set(items.indices)
                            }
                        }
                        return make(.waiting, row, now, detail: name == "request_permissions" ? "" : "等你回答")
                    }
                    if policy != "never", let args = p["arguments"] as? String, args.contains("require_escalated"),
                        json(Data(args.utf8))?["sandbox_permissions"] as? String == "require_escalated"
                    {
                        questions.insert(call)
                        return make(.waiting, row, now)
                    }
                } else if item == "function_call_output" || item == "custom_tool_call_output" {
                    if asynchronous.contains(call) {
                        if let raw = p["output"] as? String, json(Data(raw.utf8))?["accepted"] as? Bool == false {
                            questions.remove(call)
                            asynchronous.remove(call)
                            pendingItems.removeValue(forKey: call)
                        } else {
                            return nil
                        }
                    } else {
                        questions.remove(call)
                    }
                    if questions.isEmpty && current?.phase.terminal != true {
                        return make(.working, row, now)
                    }
                } else if item == "message", p["role"] as? String == "user", !asynchronous.isEmpty,
                    let parts = p["content"] as? [Object]
                {
                    for block in parts {
                        guard let reply = block["text"] as? String else { continue }
                        resolveReply(reply)
                    }
                    if questions.isEmpty { return make(.working, row, now) }
                }
            default: break
            }
        } else if source == .claude {
            if let id = row["sessionId"] as? String { key = id }
            if Self.managed(row["entrypoint"] as? String) {
                ignored = true
                return nil
            }
            if row["isSidechain"] as? Bool == true { return nil }
            if label.isEmpty { label = basename(row["cwd"] as? String) }
            if kind == "custom-title", let name = row["customTitle"] as? String {
                let clean = shortLabel(name)
                customTitle = clean.isEmpty ? nil : clean
                if customTitle == nil && generatedTitle == nil { generatedTitle = "" }
            }
            if kind == "ai-title", let name = row["aiTitle"] as? String { generatedTitle = shortLabel(name) }
            let m = row["message"] as? Object ?? [:]
            if kind == "user", row["isMeta"] as? Bool != true {
                let results = (m["content"] as? [Object] ?? []).filter { $0["type"] as? String == "tool_result" }
                let result = !results.isEmpty
                if result {
                    for block in results { questions.remove(block["tool_use_id"] as? String ?? "-") }
                    if !questions.isEmpty { return nil }
                } else {
                    questions.removeAll()
                }
                if !result && current?.phase.active != true {
                    run = row["promptId"] as? String ?? row["uuid"] as? String ?? UUID().uuidString
                }
                if result && current?.phase.terminal == true { return nil }
                return make(.working, row, now)
            }
            if kind == "assistant" {
                if row["isApiErrorMessage"] as? Bool == true { return make(.failed, row, now) }
                let blocks = m["content"] as? [Object] ?? []
                let asks = blocks.filter {
                    ["AskUserQuestion", "ExitPlanMode"].contains($0["name"] as? String ?? "")
                        && $0["type"] as? String == "tool_use"
                }
                if !asks.isEmpty {
                    for item in asks { questions.insert(item["id"] as? String ?? "-") }
                    return make(.waiting, row, now, detail: "等你回答", requestID: asks.first?["id"] as? String)
                }
                switch m["stop_reason"] as? String {
                case "end_turn", "stop_sequence": return make(.completed, row, now)
                case "max_tokens", "refusal": return make(.failed, row, now)
                default: if current == nil { return make(.working, row, now) }
                }
            }
            if kind == "system", row["subtype"] as? String == "stop_hook_summary",
                row["preventedContinuation"] as? Bool != true, current?.phase.active == true
            {
                return make(.ended, row, now)
            }
        }
        return nil
    }
    private mutating func resolveReply(_ value: String) {
        let tag = "<send_user_message_question_reply>"
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.hasPrefix(tag) else { return }
        let body = text.dropFirst(tag.count).components(separatedBy: "</send_user_message_question_reply>")[0]
        let replies = (try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [Object]
        // Older clients supplied a text-only answer. Only infer the target if it is unique.
        if replies == nil, asynchronous.count == 1, let only = asynchronous.first,
            (pendingItems[only]?.count ?? 1) == 1
        {
            asynchronous.remove(only)
            pendingItems.removeValue(forKey: only)
            questions.remove(only)
            return
        }
        for reply in replies ?? [] {
            guard let raw = reply["questionItemId"] as? String,
                let id = (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [Any], id.count >= 3,
                id[0] as? String == "request_user_input_async", let call = id[1] as? String,
                let index = id[2] as? Int, asynchronous.contains(call)
            else { continue }
            pendingItems[call]?.remove(index)
            if pendingItems[call]?.isEmpty == false { continue }
            pendingItems.removeValue(forKey: call)
            asynchronous.remove(call)
            questions.remove(call)
        }
    }
    private mutating func make(
        _ phase: Phase, _ row: Object, _ now: Date, detail: String = "",
        requestID: String? = nil
    ) -> Signal {
        if phase.terminal {
            questions.removeAll()
            pendingItems.removeAll()
            asynchronous.removeAll()
        }
        let stamp = eventDate(row["timestamp"], fallback: now)
        var s = Signal(
            source, key, phase, run: run, label: label, conversation: conversation,
            at: stamp.timeIntervalSince(now) > 30 ? now : stamp,
            detail: detail)
        if phase == .waiting {
            s.requestID = BridgeEvent.tag(requestID ?? (row["payload"] as? Object)?["call_id"] as? String)
        }
        current = s
        return s
    }
}

// A path can change while a writer still has the same journal open. Use
// identity for moves and the exact modification time for in-place rewrites.
private struct JournalStamp: Equatable {
    struct ID: Hashable {
        let device: dev_t
        let inode: ino_t
    }
    let id: ID
    let bytes: UInt64
    let seconds: Int
    let nanoseconds: Int
    init(_ info: stat) {
        id = ID(device: info.st_dev, inode: info.st_ino)
        bytes = UInt64(info.st_size)
        seconds = info.st_mtimespec.tv_sec
        nanoseconds = info.st_mtimespec.tv_nsec
    }
    init?(at url: URL) {
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size >= 0 else { return nil }
        self.init(info)
    }
}

final class Tail {
    private var checkedOwnerRun: String?
    private var hostedRun: String?
    private(set) var unreadable = false
    private var anchor = Data()
    fileprivate private(set) var stamp: JournalStamp?
    var parser: Transcript
    private var offset: UInt64 = 0
    private var fragment = Data()
    private var discarding = false
    private var invalidHeader = false
    init(source: Source, file: URL) {
        parser = Transcript(source, fileID: file.deletingPathExtension().lastPathComponent)
    }
    func manages(_ run: String) -> Bool {
        parser.ignored || (hostedRun != nil && hostedRun == (run.isEmpty ? parser.current?.run : run))
    }

    // A writer can exit before its last event reaches us. Remember positive
    // evidence for that turn only. Recheck a miss at an approval or ending.
    func checkOwner(_ events: inout [Signal], hosted: () -> Bool) {
        guard parser.source == .codex, let last = events.last,
            last.phase.active || (last.phase.terminal && !last.baseline)
        else { return }
        let previous = hostedRun
        if checkedOwnerRun != last.run || (hostedRun == nil && last.phase.attention) {
            checkedOwnerRun = last.run
            hostedRun = hosted() ? last.run : nil
        }
        // A batch may close the previous turn and start a new one.
        for i in events.indices where events[i].run == previous || events[i].run == hostedRun {
            events[i].phase = .idle
            events[i].baseline = true
        }
        if last.run.isEmpty && last.phase.terminal {
            checkedOwnerRun = nil
            hostedRun = nil
        }
    }
    func read(_ file: URL, start: Date, now: Date, baseline: Bool) -> [Signal] {
        guard let observed = JournalStamp(at: file) else {
            unreadable = true
            return []
        }
        if observed.bytes == offset && observed == stamp && (!unreadable || invalidHeader) { return [] }
        if (invalidHeader || parser.ignored) && observed.id == stamp?.id && observed.bytes > offset {
            offset = observed.bytes
            stamp = observed
            return []
        }
        guard let (reader, info) = LocalFile.regular(file) else {
            unreadable = true
            return []
        }
        defer { try? reader.close() }
        // Recheck the actual descriptor in case the path was replaced after lstat.
        let opened = JournalStamp(info), size = opened.bytes
        var reset =
            stamp != nil
            && (opened.id != stamp?.id || offset > size || (invalidHeader && offset == size && opened != stamp))
        if !reset && offset >= UInt64(anchor.count) && !anchor.isEmpty {
            do {
                try reader.seek(toOffset: offset - UInt64(anchor.count))
                reset = try reader.read(upToCount: anchor.count) != anchor
            } catch {
                unreadable = true
                return []
            }
        }
        var removed = [Signal]()
        if reset {
            checkedOwnerRun = nil
            hostedRun = nil
            if let current = parser.current, current.phase.active {
                removed.append(Signal(parser.source, current.key.session, .idle, at: current.at, baseline: true))
            }
            offset = 0
            fragment = Data()
            anchor = Data()
            discarding = false
            invalidHeader = false
            parser = Transcript(parser.source, fileID: file.deletingPathExtension().lastPathComponent)
        }
        stamp = opened
        unreadable = false
        if parser.ignored || size <= offset { return removed }
        let fresh = offset == 0
        var events = [Signal]()
        var lastInSnapshot: Signal?
        do {
            // Recover the source metadata and a bounded window on startup even with multi-GB logs.
            if fresh && size > 1_572_864 {
                if let head = try reader.read(upToCount: 2_097_152), let end = head.firstIndex(of: 10),
                    let first = json(Data(head[..<end]))
                {
                    _ = parser.parse(first, now: now)
                    if parser.ignored { return removed }
                } else if parser.source == .codex {
                    // Do not guess an embedded agent's owner from an incomplete header.
                    // Retry after replacement or truncation, never read the continuation as a new agent.
                    invalidHeader = true
                    unreadable = true
                    offset = size
                    return removed
                }
                offset = size - 1_572_864
                discarding = true
            }
            try reader.seek(toOffset: offset)
            // Streaming keeps the allocation bounded when an agent emits a large base64 tool result.
            var budget = 4 * 1024 * 1024
            while budget > 0 && offset < size && !parser.ignored {
                guard let chunk = try reader.read(upToCount: min(Int(size - offset), 128 * 1024)), !chunk.isEmpty
                else { break }
                anchor = Data(chunk.suffix(64))
                offset += UInt64(chunk.count)
                budget -= chunk.count
                var cursor = chunk.startIndex
                while cursor < chunk.endIndex {
                    let end = chunk[cursor...].firstIndex(of: 10) ?? chunk.endIndex
                    if fragment.count + (end - cursor) > 2_097_152 {
                        discarding = true
                        fragment = Data()
                    }
                    if !discarding { fragment.append(contentsOf: chunk[cursor..<end]) }
                    if end < chunk.endIndex {
                        if !discarding && !fragment.isEmpty, let object = json(fragment),
                            let event = parser.parse(object, now: now)
                        {
                            if fresh {
                                // A cold snapshot only exposes its final state. Keep live
                                // transitions for files created after monitoring began.
                                lastInSnapshot = event
                                if !baseline && event.at >= start { events.append(event) }
                            } else {
                                events.append(event)
                            }
                        }
                        fragment = Data()
                        discarding = false
                        if parser.ignored { return removed }
                    }
                    cursor = end + 1
                }
            }
        } catch {
            unreadable = true
            return removed + events
        }
        if fresh {
            guard var last = lastInSnapshot, now.timeIntervalSince(last.at) < 6 * 3600 else { return removed }
            if !events.isEmpty { return removed + events }
            last.baseline = true
            return removed + [last]
        }
        return removed + events
    }
}

public actor JournalFeed {
    private let home: Home
    private let source: Source
    private var tails: [URL: Tail] = [:]
    private var paths: [URL] = []
    private var lastScan = Date.distantPast
    private var watches = [URL: JournalFileWatch]()
    private let notify: (@Sendable (JournalChanges.Kind) -> Void)?
    private var initial = true
    private var start = Date()
    private var directoryIssue = false
    private var registry: [String: (status: String, time: Date)] = [:]
    private var codexNames = CodexNames()
    private var claudeNames = [String: String]()
    private var hostedSessions = Set<String>()
    private var pendingHooks = [String: Date]()
    private var reportedNames = [String: String]()
    private let fm = FileManager.default
    public init(_ home: Home, source: Source, notify: (@Sendable (JournalChanges.Kind) -> Void)? = nil) {
        self.notify = notify
        self.home = home
        self.source = source
    }
    public func stop() {
        tails.removeAll()
        watches.removeAll()
        paths = []
        lastScan = .distantPast
        initial = true
        start = Date()
        registry = [:]
        codexNames = CodexNames()
        claudeNames = [:]
        hostedSessions = []
        pendingHooks = [:]
        reportedNames = [:]
    }
    public func isManaged(_ id: String, run: String = "") -> Bool {
        hostedSessions.contains(id) || tails.values.contains { $0.parser.key == id && $0.manages(run) }
    }
    public func hosted(_ signal: Signal, hosts: Set<Source>) -> Bool {
        HostedRun.matches(signal, home: home, enabled: hosts)
    }
    /// Older relays may lack the host markers. Read new journals before accepting a
    /// permission, returning any intervening lifecycle events to the normal consumer.
    public func preparePermission(_ request: Signal, hosts: Set<Source>) -> ([Signal], Signal?) {
        let unknown = !tails.values.contains { $0.parser.key == request.key.session }
        let updates = tick(discoverNew: unknown, hosts: hosts).0
        guard !hosted(request, hosts: hosts) else { return (updates, nil) }
        return (updates, permission(request))
    }
    /// The installed permission relay intentionally writes no conversation names.
    /// Join inside the app, even if the hook beats the first journal event.
    public func permission(_ request: Signal) -> Signal? {
        let id = request.key.session
        guard request.source == source, !isManaged(id, run: request.run) else { return nil }
        pendingHooks[id] = request.at
        var event = request
        if source == .codex { codexNames.refreshIndex(home) }
        let parsed = tails.values.first { $0.parser.key == id }?.parser.conversation
        event.conversation = source == .codex ? codexNames[id] ?? parsed : parsed ?? claudeNames[id]
        return event
    }
    private func children(_ dir: URL, keys: [URLResourceKey] = [.contentModificationDateKey]) -> [URL] {
        do {
            return try fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: keys, options: .skipsHiddenFiles)
        } catch {
            if fm.fileExists(atPath: dir.path) { directoryIssue = true }
            return []
        }
    }
    private func discover(now: Date) -> [URL] {
        let cutoff = now.addingTimeInterval(-36 * 3600)
        let flags: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey]
        let keys = flags.union([.contentModificationDateKey])
        func recentJournal(_ url: URL) -> (URL, Date)? {
            guard
                let stamp = try? url.resourceValues(forKeys: [.contentModificationDateKey])
                    .contentModificationDate,
                stamp > cutoff, url.pathExtension == "jsonl",
                let attributes = try? url.resourceValues(forKeys: flags),
                attributes.isRegularFile == true, attributes.isSymbolicLink == false
            else { return nil }
            return (url, stamp)
        }
        var recent = [(URL, Date)]()
        if source == .codex {
            var candidates = Set<URL>()
            let dir = home.codex.appendingPathComponent("sessions")
            let fmt = DateFormatter()
            fmt.calendar = Calendar(identifier: .gregorian)
            fmt.locale = Locale(identifier: "en_US_POSIX")
            fmt.dateFormat = "yyyy/MM/dd"
            for offset in -1...2 {
                let folder = dir.appendingPathComponent(
                    fmt.string(from: now.addingTimeInterval(-Double(offset) * 86400)))
                for url in children(folder) where url.pathExtension == "jsonl" { candidates.insert(url) }
            }
            if let db = children(home.codex).filter({
                $0.lastPathComponent.hasPrefix("state_") && $0.pathExtension == "sqlite"
                    && (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
            }).sorted(by: {
                $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedDescending
            }).first {
                var conn: OpaquePointer?
                defer { if let conn { sqlite3_close(conn) } }
                if sqlite3_open_v2(
                    db.path, &conn, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX | SQLITE_OPEN_NOFOLLOW, nil)
                    == SQLITE_OK
                {
                    var q: OpaquePointer?
                    let named =
                        sqlite3_table_column_metadata(conn, "main", "threads", "name", nil, nil, nil, nil, nil)
                        == SQLITE_OK
                    let fields = named ? "rollout_path, id, substr(name,1,200)" : "rollout_path"
                    if sqlite3_prepare_v2(
                        conn,
                        "SELECT \(fields) FROM threads WHERE archived=0 ORDER BY updated_at DESC LIMIT 96", -1,
                        &q, nil) == SQLITE_OK
                    {
                        defer { sqlite3_finalize(q) }
                        var found = [String: String]()
                        while true {
                            let step = sqlite3_step(q)
                            if step == SQLITE_DONE {
                                codexNames.database = found
                                break
                            }
                            guard step == SQLITE_ROW else { break }
                            guard let raw = sqlite3_column_text(q, 0) else { continue }
                            let u = URL(fileURLWithPath: String(cString: raw)).standardizedFileURL
                            if u.path.hasPrefix(dir.path + "/"), u.pathExtension == "jsonl" {
                                candidates.insert(u)
                                if named, let id = sqlite3_column_text(q, 1), sqlite3_column_bytes(q, 1) <= 256,
                                    let title = sqlite3_column_text(q, 2)
                                {
                                    found[String(cString: id)] = shortLabel(String(cString: title))
                                }
                            }
                        }
                    }
                }
            }
            // SQLite and the filesystem may name the same file via /private/var and /var.
            recent = Set(candidates.map { $0.standardizedFileURL.path }).compactMap {
                recentJournal(URL(fileURLWithPath: $0, isDirectory: false))
            }
        } else {
            // Claude files have one directory source. Use the metadata returned by
            // enumeration directly, without normalizing and re-reading every path.
            let projects = home.claude.appendingPathComponent("projects")
            let prefetch = Array(keys)
            for folder in children(projects, keys: [.isDirectoryKey, .isSymbolicLinkKey])
            where folder.hasDirectoryPath
                && (try? folder.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false
            {
                for file in children(folder, keys: prefetch) {
                    if let journal = recentJournal(file) { recent.append(journal) }
                }
            }
        }
        return recent.sorted { $0.1 > $1.1 }.prefix(96).map(\.0)
    }

    private func maintainWatches() {
        guard let notify else { return }
        let active = paths.filter { tails[$0]?.parser.current?.phase.active == true }
        let wanted = Set((active.prefix(16) + paths.prefix(16)).prefix(32))
        watches = watches.filter { wanted.contains($0.key) && $0.value.matches($0.key) }
        for file in wanted where watches[file] == nil {
            watches[file] = JournalFileWatch(file, notify: notify)
        }
    }
    public func tick(now: Date = Date(), discoverNew: Bool = false, hosts: Set<Source> = []) -> (
        [Signal], FeedInfo
    ) {
        let folder = source == .codex ? home.codex : home.claude
        let names = source == .codex ? ["sessions"] : ["projects", "sessions"]
        var events = [Signal]()
        let available = names.map { folder.appendingPathComponent($0) }.filter { fm.fileExists(atPath: $0.path) }
        if available.isEmpty {
            for tail in tails.values {
                if let last = tail.parser.current, last.phase.active {
                    events.append(Signal(source, last.key.session, .idle, at: now, baseline: true))
                }
            }
            for id in registry.keys { events.append(Signal(source, id, .idle, at: now, baseline: true)) }
            tails.removeAll()
            watches.removeAll()
            paths.removeAll()
            registry.removeAll()
            hostedSessions.removeAll()
            reportedNames.removeAll()
            codexNames = CodexNames()
            claudeNames.removeAll()
            lastScan = .distantPast
            // There was no history to suppress. A file created from now on can
            // contain an entire live turn by the time we see its parent directory.
            initial = false
            let installed = fm.fileExists(atPath: folder.path) || home.cli(source) != nil
            return (events, installed ? FeedInfo(.ready, "已识别 · 等待会话目录") : FeedInfo(.offline, "未检测到"))
        }
        if available.contains(where: {
            !fm.isReadableFile(atPath: $0.path)
                || (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) != true
        }) {
            return ([], FeedInfo(.warning, "无法读取会话目录"))
        }
        var removed = Set<String>()
        if discoverNew || now.timeIntervalSince(lastScan) > 2.4 {
            directoryIssue = false
            let previous = paths
            paths = discover(now: now)
            lastScan = now
            let retained = Set(paths)
            var detached = [JournalStamp.ID: Tail]()
            for url in previous where !retained.contains(url) {
                guard let tail = tails.removeValue(forKey: url) else { continue }
                if let id = tail.stamp?.id { detached[id] = tail }
                if let last = tail.parser.current, last.phase.active { removed.insert(last.key.session) }
            }
            // Preserve offsets, partial lines and pending calls across a move. Replaying
            // the start and approval of a live run would produce a second alert.
            for url in paths where !detached.isEmpty && tails[url] == nil {
                if let id = JournalStamp(at: url)?.id, let moved = detached.removeValue(forKey: id) {
                    tails[url] = moved
                }
            }
            maintainWatches()
        }
        let previouslyHosted = hostedSessions
        for file in paths {
            let tail = tails[file] ?? Tail(source: source, file: file)
            tails[file] = tail
            var updates = tail.read(file, start: start, now: now, baseline: initial)
            tail.checkOwner(&updates) { CLIHost.managesRollout(file, home: home) }
            events += updates
        }
        // FSEvents may report a rename as a removal and a fresh journal in one scan.
        // Retire the session only when no remaining reader reports it.
        if !removed.isEmpty {
            for tail in tails.values where !tail.parser.ignored {
                if let current = tail.parser.current { removed.remove(current.key.session) }
            }
            for id in removed { events.append(Signal(source, id, .idle, at: now, baseline: true)) }
        }
        if source == .claude { events += claudeStatus(now: now) }
        attachNames(to: &events, now: now)
        if !hostedSessions.isEmpty {
            events.removeAll { hostedSessions.contains($0.key.session) }
            if !initial {
                for id in hostedSessions.subtracting(previouslyHosted) {
                    events.append(Signal(source, id, .idle, at: now, baseline: true))
                }
            }
            hostedSessions.formIntersection(tails.values.map { $0.parser.key } + registry.keys)
        }
        // A hook can arrive before the writer has even created the journal.
        // Retire that wait once the header identifies the parent application.
        for (id, stamp) in pendingHooks {
            if isManaged(id) {
                if !events.contains(where: { $0.key.session == id && $0.phase == .idle && !$0.namesOnly }) {
                    events.append(Signal(source, id, .idle, at: now, baseline: true))
                }
                pendingHooks.removeValue(forKey: id)
            } else if now.timeIntervalSince(stamp) > 60 {
                pendingHooks.removeValue(forKey: id)
            }
        }
        // A later event may supply evidence unavailable at start. Clear the
        // independent CLI row and any queued reminder for that turn.
        if hosts.contains(.t3) || hosts.contains(.openDesign) || hosts.contains(.orca) {
            for i in events.indices where hosted(events[i], hosts: hosts) {
                events[i].phase = .idle
                events[i].baseline = true
            }
        }
        initial = false
        events.sort { $0.at < $1.at }
        if directoryIssue || tails.values.contains(where: { $0.unreadable }) {
            return (events, FeedInfo(.warning, "部分会话暂时无法读取"))
        }
        if paths.isEmpty && registry.isEmpty { return (events, FeedInfo(.ready, "等待新会话 · 已监看目录")) }
        return (events, FeedInfo(.active, source == .codex ? "本机会话 · 增量监听" : "本机会话与运行状态"))
    }
    private func attachNames(to events: inout [Signal], now: Date) {
        if source == .codex { codexNames.refreshIndex(home) }
        var next = claudeNames
        for tail in tails.values where !tail.parser.ignored {
            let parser = tail.parser
            if let name = source == .codex ? codexNames[parser.key] ?? parser.conversation : parser.conversation {
                next[parser.key] = name
            }
        }
        var included = Set<String>()
        for index in events.indices where events[index].phase != .idle {
            let id = events[index].key.session
            events[index].conversation = next[id] ?? events[index].conversation
            included.insert(id)
        }
        if !initial {
            for (id, name) in next where !included.contains(id) && reportedNames[id] != name {
                var rename = Signal(source, id, .idle, conversation: name, at: now, baseline: true)
                rename.namesOnly = true
                events.append(rename)
            }
        }
        reportedNames = next
    }
    private func claudeStatus(now: Date) -> [Signal] {
        var result = [Signal]()
        var present = Set<String>()
        claudeNames.removeAll(keepingCapacity: true)
        for f in children(home.claude.appendingPathComponent("sessions")) where f.pathExtension == "json" {
            guard let raw = LocalFile.read(f, max: 262144), let d = json(raw), let id = d["sessionId"] as? String,
                let status = d["status"] as? String
            else { continue }
            let stamp = eventDate(d["statusUpdatedAt"] ?? d["updatedAt"], fallback: now)
            guard now.timeIntervalSince(stamp) < 6 * 3600 else { continue }
            let process = d["pid"] as? Int32
            if let pid = process, pid < 1 || kill(pid, 0) != 0 { continue }
            present.insert(id)
            var hosted = isManaged(id) || Transcript.managed(d["entrypoint"] as? String)
            if !hosted, let process, registry[id] == nil, AlmaHost.find(home) != nil {
                let owner = CLIHost.owner(of: process)
                hosted = owner == .alma || owner == .herdr
            }
            if hosted {
                hostedSessions.insert(id)
                registry[id] = (status, stamp)
                continue
            }
            if let name = d["name"] as? String, let origin = d["nameSource"] as? String,
                ["custom", "user", "auto", "ai", "manual"].contains(origin)
            {
                claudeNames[id] = shortLabel(name)
            }
            let previous = registry[id]
            registry[id] = (status, stamp)
            if previous?.status == status && previous?.time == stamp { continue }
            let phase: Phase
            switch status {
            case "busy", "running", "working":
                if tails.values.contains(where: { $0.parser.key == id && $0.parser.current?.phase == .waiting }) {
                    continue
                }
                phase = .working
            case "waiting", "blocked", "needs_input", "permission", "permission_prompt", "awaiting_input":
                phase = .waiting
            case "idle":
                guard let previous, previous.status != "idle" else { continue }
                phase = .ended
            default: continue
            }
            var signal = Signal(
                .claude, id, phase, label: basename(d["cwd"] as? String), at: stamp,
                baseline: initial || (previous == nil && stamp < start))
            if phase == .waiting, d["statusUpdatedAt"] != nil || d["updatedAt"] != nil {
                signal.requestID = "registry/\(stamp.timeIntervalSince1970)"
            }
            result.append(signal)
        }
        for id in Array(registry.keys) where !present.contains(id) {
            let old = registry.removeValue(forKey: id)
            let terminal = tails.values.contains {
                $0.parser.key == id && $0.parser.current?.phase.terminal == true
            }
            if old?.status != "idle" && !terminal && !result.contains(where: { $0.key.session == id }) {
                result.append(Signal(.claude, id, .idle, at: now, baseline: true))
            }
        }
        return result
    }
}
