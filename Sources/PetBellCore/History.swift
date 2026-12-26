import Darwin
import Foundation

/// A deliberately separate schema. Serializing a Signal would leak its origin,
/// project label, run ID and potentially full file paths.
public struct HistoryStore: Sendable {
    public static let lifetime: TimeInterval = 24 * 60 * 60
    public static let capacity = 40
    private let folder: URL
    public var url: URL { folder.appendingPathComponent("Reminders-v1.json") }

    private struct Record: Codable {
        let id: UUID
        let source: Source
        let phase: Phase
        let at: Date
        let unread: Bool
        var opened: Bool?
    }

    public init(_ home: Home) { folder = home.support }
    public func clear() throws {
        var st = stat()
        if lstat(folder.path, &st) != 0 && errno == ENOENT { return }
        guard st.st_mode & S_IFMT == S_IFDIR, st.st_uid == geteuid() else {
            throw CocoaError(.fileWriteNoPermission)
        }
        if unlink(url.path) != 0 && errno != ENOENT { throw CocoaError(.fileWriteUnknown) }
    }

    public func save(_ notices: [Notice], unread: Set<UUID>, now: Date = Date()) throws {
        let records = notices.filter {
            $0.row.phase.attention && (-5...Self.lifetime).contains(now.timeIntervalSince($0.at))
        }.prefix(Self.capacity).map {
            Record(
                id: $0.id, source: $0.row.source, phase: $0.row.phase, at: $0.at, unread: unread.contains($0.id),
                opened: $0.opened)
        }
        guard !records.isEmpty else {
            try clear()
            return
        }
        try LocalFile.privateFolder(folder)
        let data = try JSONEncoder().encode(records)
        try LocalFile.write(data, to: url)
    }

    public func load(now: Date = Date()) throws -> (notices: [Notice], unread: Set<UUID>) {
        guard FileManager.default.fileExists(atPath: url.path) else { return ([], []) }
        guard (try? folder.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false,
            let raw = LocalFile.read(url, max: 64 * 1024),
            let records = try? JSONDecoder().decode([Record].self, from: raw)
        else {
            throw CocoaError(.fileReadCorruptFile)
        }
        var notices = [Notice](), unread = Set<UUID>(), ids = Set<UUID>()
        for item in records.sorted(by: { $0.at > $1.at }) {
            guard notices.count < Self.capacity, item.phase.attention,
                (-5...Self.lifetime).contains(now.timeIntervalSince(item.at)), ids.insert(item.id).inserted
            else { continue }
            if item.unread { unread.insert(item.id) }
            let event = Signal(
                item.source, "history/" + item.id.uuidString, item.phase, at: item.at, baseline: true)
            let row = Row(signal: event, serial: -(notices.count + 1))
            notices.append(Notice(row, at: item.at, id: item.id, opened: item.opened ?? !item.unread))
        }
        if records.count != notices.count { try save(notices, unread: unread, now: now) }
        return (notices, unread)
    }
}
