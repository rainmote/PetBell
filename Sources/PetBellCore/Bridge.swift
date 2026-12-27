import CryptoKit
import Foundation

// The inbox holds only a small, short-lived status record, never the original hook.
public struct BridgeEvent: Codable, Sendable {
    public var source: Source
    public var key: String
    public var state: String
    public var at: Double
    public var outcome: String?
    public var run: String?
    public var label: String?
    private var requestTag: String?
    static func tag(_ id: String?) -> String? {
        guard let id, !id.isEmpty, id.utf8.count <= 1024 else { return nil }
        return Data(SHA256.hash(data: Data(id.utf8)).prefix(16)).base64EncodedString()
    }
    public init(
        _ source: Source, key: String, state: String, at: Date = Date(), outcome: String? = nil,
        run: String? = nil, label: String? = nil
    ) {
        self.source = source
        self.key = key
        self.state = state
        self.at = at.timeIntervalSince1970
        self.outcome = outcome
        self.run = run
        self.label = label
    }
    public func signal(now: Date = Date()) -> Signal? {
        let stamp = Date(timeIntervalSince1970: at)
        guard !key.isEmpty, key.utf8.count < 1024, (run?.utf8.count ?? 0) <= 1024,
            (-3...30).contains(now.timeIntervalSince(stamp))
        else {
            return nil
        }
        if source == .orca, let phase = OrcaTracker.state(state, outcome: outcome) {
            return Signal(.orca, key, phase, at: stamp)
        }
        guard [.codex, .claude].contains(source), state == "waiting" else { return nil }
        var signal = Signal(
            source, key, .waiting, run: run ?? "", label: shortLabel(label), at: stamp, detail: "需要授权")
        signal.requestID = requestTag
        return signal
    }
    public static func permission(_ source: Source, raw: Object, environment: [String: String]) -> BridgeEvent? {
        guard [.codex, .claude].contains(source), let id = raw["session_id"] as? String,
            raw["hook_event_name"] as? String == "PermissionRequest", raw["agent_id"] as? String == nil
        else { return nil }
        for name in [
            "ORCA_TERMINAL_HANDLE", "ORCA_PANE_KEY", "ORCA_AGENT_SESSION_ID",
            "T3CODE_THREAD_ID", "T3CODE_RUN_ID", "OPEN_DESIGN_RUN_ID", "OPEN_DESIGN_SESSION_ID",
            "ALMA_THREAD_ID", "ALMA_TURN_FILE",
        ] {
            if let v = environment[name], !v.isEmpty { return nil }
        }
        if ["1", "true"].contains(environment["ORCA_STRUCTURED_SESSION"]?.lowercased() ?? "")
            || (environment["OD_PROJECT_ID"]?.isEmpty == false && environment["OD_DAEMON_URL"]?.isEmpty == false)
        {
            return nil
        }
        if ["HERDR_PANE_ID", "HC_TERMINAL_ID"].contains(where: { environment[$0]?.isEmpty == false }),
            AlmaHost.find(Home()) != nil
        {
            return nil
        }
        if Transcript.managed(environment["CLAUDE_CODE_ENTRYPOINT"])
            || Transcript.managed(environment["CODEX_INTERNAL_ORIGINATOR_OVERRIDE"])
            || Transcript.managed(raw["entrypoint"] as? String)
            || Transcript.managed(raw["originator"] as? String)
        {
            return nil
        }
        var event = BridgeEvent(
            source, key: id, state: "waiting", run: raw["turn_id"] as? String,
            label: basename(raw["cwd"] as? String))
        event.requestTag = tag(raw["call_id"] as? String ?? raw["tool_use_id"] as? String)
        return event
    }
    public func enqueue(home: Home) throws {
        let stamp = home.inbox.appendingPathComponent(".listening")
        guard (try? home.inbox.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false,
            (try? stamp.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
            let date = (try? stamp.resourceValues(forKeys: [.contentModificationDateKey]))?
                .contentModificationDate,
            abs(date.timeIntervalSinceNow) < 65
        else { return }
        let body = try JSONEncoder().encode(self)
        let path = home.inbox.appendingPathComponent("signal-" + UUID().uuidString + ".json")
        if body.count <= 4096 { try LocalFile.write(body, to: path) }
    }
}

public actor Inbox {
    private let home: Home
    private var previous = Date.distantPast
    private var heartbeat = Date.distantPast
    private let fm = FileManager.default
    private let owner = Data(UUID().uuidString.utf8)
    // A feed can restart before the previous reader has returned. Keep the
    // owner check and removal atomic with respect to the new heartbeat.
    private static let markerLock = NSLock()
    public init(_ home: Home) { self.home = home }
    public var listening: Bool { heartbeat != .distantPast }
    public nonisolated func retire() {
        let marker = home.inbox.appendingPathComponent(".listening")
        Self.markerLock.withLock {
            if LocalFile.read(marker, max: 128) == owner { unlink(marker.path) }
        }
    }
    public func stop() {
        retire()
        heartbeat = .distantPast
    }
    public func read(now: Date = Date()) -> [Signal] {
        guard !Task.isCancelled else { return [] }
        if abs(now.timeIntervalSince(heartbeat)) > 25 {
            do {
                try LocalFile.privateFolder(home.support)
                try LocalFile.privateFolder(home.inbox)
                try Self.markerLock.withLock {
                    try Task.checkCancellation()
                    try LocalFile.write(owner, to: home.inbox.appendingPathComponent(".listening"))
                }
                heartbeat = now
            } catch { return [] }
        }
        guard let attrs = try? fm.attributesOfItem(atPath: home.inbox.path),
            attrs[.type] as? FileAttributeType == .typeDirectory
        else { return [] }
        let time = attrs[.modificationDate] as? Date ?? now
        guard previous != time else { return [] }
        previous = time
        var result = [Signal]()
        let files =
            (try? fm.contentsOfDirectory(
                at: home.inbox, includingPropertiesForKeys: [.fileSizeKey, .isSymbolicLinkKey],
                options: .skipsHiddenFiles)) ?? []
        for f in files where f.lastPathComponent.hasPrefix("signal-") && f.pathExtension == "json" {
            guard !Task.isCancelled else { return [] }
            guard let a = try? f.resourceValues(forKeys: [.fileSizeKey, .isSymbolicLinkKey]),
                a.isSymbolicLink == false, (a.fileSize ?? 1_000_000) < 8192
            else { continue }
            guard let data = LocalFile.read(f, max: 8192) else { continue }
            if let signal = (try? JSONDecoder().decode(BridgeEvent.self, from: data))?.signal(now: now) {
                result.append(signal)
            }
            unlink(f.path)
        }
        return result.sorted { $0.at < $1.at }
    }
}

public struct Hooks {
    public enum Problem: LocalizedError {
        case invalid, changed, unavailable
        public var errorDescription: String? {
            switch self {
            case .invalid: return "配置不是标准 JSON 或使用了符号链接，已保留原文件。"
            case .changed: return "检测到配置已被其他程序更新，请重试。"
            case .unavailable: return "找不到权限助手或对应工具的配置目录。"
            }
        }
    }
    public let home: Home
    public init(_ home: Home) { self.home = home }
    public func path(_ s: Source) -> URL {
        s == .codex
            ? home.codex.appendingPathComponent("hooks.json") : home.claude.appendingPathComponent("settings.json")
    }
    public var helper: URL { home.support.appendingPathComponent("PetBellRelay") }
    public func command(_ source: Source) -> String {
        let escaped = helper.path.replacingOccurrences(of: "'", with: "'\\''")
        return "if [ -x '" + escaped + "' ]; then '" + escaped + "' --permission " + source.rawValue + "; fi"
    }
    public func has(_ source: Source) -> Bool {
        guard let data = LocalFile.read(path(source), max: 4_194_304), let root = json(data),
            let all = root["hooks"] as? Object,
            let group = all["PermissionRequest"] as? [Object]
        else { return false }
        return group.contains { g in
            (g["hooks"] as? [Object])?.contains { ($0["command"] as? String) == command(source) } == true
        }
    }
    public func operational(_ source: Source) -> Bool {
        guard has(source), FileManager.default.isExecutableFile(atPath: helper.path),
            (try? helper.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false,
            let data = LocalFile.read(path(source), max: 4_194_304), let root = json(data)
        else { return false }
        return root["disableAllHooks"] as? Bool != true
    }
    // Preserve foreign settings and per-rule matchers. Never write to Codex's trust store.
    public func updated(_ data: Data, source: Source, enable: Bool) throws -> Data {
        guard [.codex, .claude].contains(source), var root = json(data),
            var all = (root["hooks"] ?? Object()) as? Object,
            let group = (all["PermissionRequest"] ?? [Object]()) as? [Object]
        else { throw Problem.invalid }
        var next = [Object]()
        for var item in group {
            guard let entries = item["hooks"] as? [Object] else { throw Problem.invalid }
            let kept = entries.filter { ($0["command"] as? String) != command(source) }
            if kept.count == entries.count {
                next.append(item)
            } else if !kept.isEmpty {
                item["hooks"] = kept
                next.append(item)
            }
        }
        if enable {
            let rule: Object = ["type": "command", "command": command(source), "timeout": 2]
            next.append(["hooks": [rule]])
        }
        if next.isEmpty { all.removeValue(forKey: "PermissionRequest") } else { all["PermissionRequest"] = next }
        if all.isEmpty { root.removeValue(forKey: "hooks") } else { root["hooks"] = all }
        var result = try JSONSerialization.data(
            withJSONObject: root, options: [.prettyPrinted, .withoutEscapingSlashes])
        result.append(10)
        return result
    }
    public func apply(_ source: Source, enable: Bool, executable: URL) throws {
        let fm = FileManager.default
        let target = path(source)
        guard [.codex, .claude].contains(source), fm.fileExists(atPath: target.deletingLastPathComponent().path)
        else { throw Problem.unavailable }
        let existing = fm.fileExists(atPath: target.path)
        if (try? fm.destinationOfSymbolicLink(atPath: target.path)) != nil { throw Problem.invalid }
        if existing, try target.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile != true {
            throw Problem.invalid
        }
        guard let input = existing ? LocalFile.read(target, max: 4_194_304) : Data("{}".utf8) else {
            throw Problem.invalid
        }
        let output = try updated(input, source: source, enable: enable)
        if !enable && !has(source) { return }
        let backup = home.support.appendingPathComponent("Backups")
        try LocalFile.privateFolder(home.support)
        try LocalFile.privateFolder(backup)
        let temp = target.deletingLastPathComponent().appendingPathComponent(".petbell-" + UUID().uuidString)
        defer { unlink(temp.path) }
        try LocalFile.write(output, to: temp)
        let next = home.support.appendingPathComponent(".relay-" + UUID().uuidString)
        let old = home.support.appendingPathComponent(".previous-" + UUID().uuidString)
        defer {
            unlink(next.path)
            unlink(old.path)
        }
        var savedHelper = false
        if enable {
            guard fm.isExecutableFile(atPath: executable.path),
                (try? executable.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
            else { throw Problem.unavailable }
            try fm.copyItem(at: executable, to: next)
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: next.path)
            if fm.fileExists(atPath: helper.path) {
                guard (try? helper.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
                    (try? helper.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false,
                    link(helper.path, old.path) == 0
                else { throw Problem.invalid }
                savedHelper = true
            }
        }
        if existing && input != output {
            try LocalFile.write(
                input, to: backup.appendingPathComponent(source.rawValue + "-" + UUID().uuidString + ".json"))
        }
        func unchanged() -> Bool {
            if existing { return LocalFile.read(target, max: 4_194_304) == input }
            var st = stat()
            return lstat(target.path, &st) != 0 && errno == ENOENT
        }
        guard unchanged() else { throw Problem.changed }
        if enable && rename(next.path, helper.path) != 0 { throw Problem.unavailable }
        do {
            guard unchanged() else { throw Problem.changed }
            if input != output {
                if existing {
                    if rename(temp.path, target.path) != 0 { throw Problem.unavailable }
                } else {
                    if link(temp.path, target.path) != 0 { throw Problem.changed }
                }
            }
        } catch {
            if enable {
                if savedHelper { _ = rename(old.path, helper.path) } else { unlink(helper.path) }
            }
            throw error
        }
        if !enable && !has(.codex) && !has(.claude) { unlink(helper.path) }
    }
}
