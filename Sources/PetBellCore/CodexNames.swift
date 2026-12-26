import Foundation

/// Codex uses "name" for a real thread title. "title", "preview" and
/// "first_user_message" can all contain the first prompt. Never read those fields.
/// Owned by JournalFeed, so neither I/O nor parsing happens on the main actor.
struct CodexNames {
    var database = [String: String]()
    private var index = [String: String]()
    private var stamp = ""

    subscript(_ id: String) -> String? { index[id] ?? database[id] }

    mutating func refreshIndex(_ home: Home) {
        let file = home.codex.appendingPathComponent("session_index.jsonl")
        guard let (reader, info) = LocalFile.regular(file) else {
            stamp = ""
            index.removeAll()
            return
        }
        defer { try? reader.close() }
        let key = "\(info.st_ino)/\(info.st_size)/\(info.st_mtimespec.tv_sec)/\(info.st_mtimespec.tv_nsec)"
        guard key != stamp else { return }
        // This is append-only. Keep the last entry per ID, including an explicit
        // rename to empty, and bound both I/O and memory even on a huge index.
        let limit = 1_048_576
        let offset = max(0, info.st_size - Int64(limit))
        do {
            try reader.seek(toOffset: UInt64(offset))
            let data = try reader.read(upToCount: limit) ?? Data()
            var next = [String: String]()
            var lines = data.split(separator: 10, omittingEmptySubsequences: false)
            if offset > 0 && !lines.isEmpty { lines.removeFirst() }
            for line in lines.suffix(4096) where !line.isEmpty && line.count <= 8192 {
                guard let item = json(Data(line)), let id = item["id"] as? String,
                    !id.isEmpty, id.utf8.count <= 256, let name = item["thread_name"] as? String
                else { continue }
                next[id] = shortLabel(name)
            }
            index = next
            stamp = key
        } catch {
            // A concurrent rotation will be retried on the next tick.
        }
    }
}
