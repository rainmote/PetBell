import CSQLite
import Foundation

extension LocalFile {
    /// The caller closes the snapshot handle after finalizing its statements.
    static func readOnlyDatabase(_ url: URL) -> OpaquePointer? {
        guard url.isFileURL, (url.host ?? "").isEmpty,
            let (handle, _) = LocalFile.regular(url)
        else { return nil }
        try? handle.close()
        var ref: OpaquePointer?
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
        else {
            if let ref { sqlite3_close(ref) }
            return nil
        }
        sqlite3_busy_timeout(db, 75)
        guard sqlite3_exec(db, "PRAGMA query_only=ON; PRAGMA trusted_schema=OFF; BEGIN", nil, nil, nil) == SQLITE_OK
        else {
            sqlite3_close(db)
            return nil
        }
        return db
    }
}
