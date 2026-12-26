import CSQLite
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
        return tool.contains("orca") || tool.hasPrefix("opendesign") || tool.hasPrefix("t3code") || tool == "t3"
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
                    return make(.waiting, row, now, detail: "等你回答")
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
    private mutating func make(_ phase: Phase, _ row: Object, _ now: Date, detail: String = "") -> Signal {
        if phase.terminal {
            questions.removeAll()
            pendingItems.removeAll()
            asynchronous.removeAll()
        }
        let stamp = eventDate(row["timestamp"], fallback: now)
        let s = Signal(
            source, key, phase, run: run, label: label, conversation: conversation,
            at: stamp.timeIntervalSince(now) > 30 ? now : stamp,
            detail: detail)
        current = s
        return s
    }
}

final class Tail {
    private(set) var unreadable = false
    private var anchor = Data()
    private var modified: Date?
    var parser: Transcript
    private var offset: UInt64 = 0
    private var inode: UInt64 = 0
    private var fragment = Data()
    private var discarding = false
    private var invalidHeader = false
    init(source: Source, file: URL) {
        parser = Transcript(source, fileID: file.deletingPathExtension().lastPathComponent)
    }
    func read(_ file: URL, start: Date, now: Date, baseline: Bool) -> [Signal] {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: file.path),
            attrs[.type] as? FileAttributeType == .typeRegular,
            let mtime = attrs[.modificationDate] as? Date,
            let bytes = (attrs[.size] as? NSNumber)?.uint64Value,
            let number = (attrs[.systemFileNumber] as? NSNumber)?.uint64Value
        else {
            unreadable = true
            return []
        }
        if bytes == offset && number == inode && mtime == modified && (!unreadable || invalidHeader) { return [] }
        if (invalidHeader || parser.ignored) && number == inode && bytes > offset {
            offset = bytes
            modified = mtime
            return []
        }
        guard let (reader, info) = LocalFile.regular(file) else {
            unreadable = true
            return []
        }
        defer { try? reader.close() }
        let size = UInt64(info.st_size), identity = UInt64(info.st_ino)
        var reset =
            inode != 0
            && (identity != inode || offset > size || (invalidHeader && offset == size && mtime != modified))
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
        inode = identity
        modified = mtime
        unreadable = false
        if parser.ignored || size <= offset { return removed }
        let fresh = offset == 0
        var events = [Signal]()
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
                            events.append(event)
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
            guard var last = events.last, now.timeIntervalSince(last.at) < 6 * 3600 else { return removed }
            if !baseline {
                let live = events.filter { $0.at >= start }
                if !live.isEmpty { return removed + live }
            }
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
        reportedNames = [:]
    }
    public func isManaged(_ id: String) -> Bool {
        tails.values.contains { $0.parser.key == id && $0.parser.ignored }
    }
    /// The installed permission relay intentionally writes no conversation names.
    /// Join inside the app, even if the hook beats the first journal event.
    public func permission(_ request: Signal) -> Signal? {
        let id = request.key.session
        guard request.source == source, !isManaged(id) else { return nil }
        var event = request
        if source == .codex { codexNames.refreshIndex(home) }
        let parsed = tails.values.first { $0.parser.key == id }?.parser.conversation
        event.conversation = source == .codex ? codexNames[id] ?? parsed : parsed ?? claudeNames[id]
        return event
    }
    private func children(_ dir: URL) -> [URL] {
        do {
            return try fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.contentModificationDateKey], options: .skipsHiddenFiles)
        } catch {
            if fm.fileExists(atPath: dir.path) { directoryIssue = true }
            return []
        }
    }
    private func discover(now: Date) -> [URL] {
        var candidates = Set<URL>()
        if source == .codex {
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
        } else {
            for folder in children(home.claude.appendingPathComponent("projects"))
            where folder.hasDirectoryPath
                && (try? folder.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false
            {
                for u in children(folder) where u.pathExtension == "jsonl" { candidates.insert(u) }
            }
        }
        // The same journal may be listed under /private/var and /var by the
        // filesystem and SQLite. Normalize before reserving watcher slots.
        return Set(candidates.map { $0.standardizedFileURL.path }).compactMap { path -> (URL, Date)? in
            let u = URL(fileURLWithPath: path, isDirectory: false)
            guard
                let attributes = try? u.resourceValues(forKeys: [
                    .contentModificationDateKey, .isRegularFileKey, .isSymbolicLinkKey,
                ]),
                attributes.isRegularFile == true, attributes.isSymbolicLink != true,
                let stamp = attributes.contentModificationDate,
                now.timeIntervalSince(stamp) < 36 * 3600
            else { return nil }
            return (u, stamp)
        }.sorted(by: { $0.1 > $1.1 }).prefix(96).map(\.0)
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
    public func tick(now: Date = Date(), discoverNew: Bool = false) -> ([Signal], FeedInfo) {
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
        if discoverNew || now.timeIntervalSince(lastScan) > 2.4 {
            directoryIssue = false
            let previous = paths
            paths = discover(now: now)
            maintainWatches()
            lastScan = now
            for url in previous where !paths.contains(url) {
                if let last = tails.removeValue(forKey: url)?.parser.current, last.phase.active {
                    events.append(Signal(source, last.key.session, .idle, at: now, baseline: true))
                }
            }
        }
        for file in paths {
            let tail = tails[file] ?? Tail(source: source, file: file)
            tails[file] = tail
            events += tail.read(file, start: start, now: now, baseline: initial)
        }
        if source == .claude { events += claudeStatus(now: now) }
        attachNames(to: &events, now: now)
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
                let status = d["status"] as? String, !Transcript.managed(d["entrypoint"] as? String)
            else { continue }
            let stamp = eventDate(d["statusUpdatedAt"] ?? d["updatedAt"], fallback: now)
            guard now.timeIntervalSince(stamp) < 6 * 3600 else { continue }
            if let pid = d["pid"] as? Int32, pid < 1 || kill(pid, 0) != 0 { continue }
            present.insert(id)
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
            result.append(
                Signal(
                    .claude, id, phase, label: basename(d["cwd"] as? String), at: stamp,
                    baseline: initial || (previous == nil && stamp < start)))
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
