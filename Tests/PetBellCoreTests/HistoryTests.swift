import Foundation
import XCTest

@testable import PetBellCore

final class HistoryTests: XCTestCase {
    private func store() throws -> HistoryStore {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("petbell-history-\(UUID())")
        let home = Home(root: folder, env: [:])
        try FileManager.default.createDirectory(at: home.support, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return HistoryStore(home)
    }
    func testHistoryRedactsSessionRunAndNameAndExpires() throws {
        let db = try store(), now = Date()
        var ledger = Ledger()
        let note = try XCTUnwrap(
            ledger.push(
                Signal(
                    .codex, "private-session", .waiting, run: "private-run",
                    label: "hidden label", conversation: "private conversation", at: now, detail: "ask-text"),
                now: now))
        try db.save([note], unread: [note.id], now: now)
        let string = try String(contentsOf: db.url, encoding: .utf8)
        for token in [
            "private-session", "private-run", "hidden label", "ask-text", "session", "detail", "conversation",
        ] {
            XCTAssertFalse(string.contains(token))
        }
        for (file, mode) in [(db.url, 0o600), (db.url.deletingLastPathComponent(), 0o700)] {
            XCTAssertEqual(
                (try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber)?
                    .intValue, mode)
        }
        let restored = try db.load(now: now)
        XCTAssertEqual(restored.notices.first?.row.source, .codex)
        XCTAssertEqual(restored.notices.first?.row.phase, .waiting)
        XCTAssertEqual(restored.notices.first?.id, note.id)
        XCTAssertEqual(restored.notices.first?.row.label, "")
        XCTAssertEqual(restored.notices.first?.row.conversation, "")
        XCTAssertEqual(restored.unread, [note.id])
        XCTAssertNil(LocalLink.thread(try XCTUnwrap(restored.notices.first?.row.id)))
        let expired = try db.load(now: now.addingTimeInterval(86401))
        XCTAssertTrue(expired.notices.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: db.url.path))
    }
    func testBoundedHistoryCanRecoverOrClear() throws {
        let db = try store()
        try Data("broken".utf8).write(to: db.url)
        XCTAssertThrowsError(try db.load())
        var ledger = Ledger()
        let notes = (0..<50).compactMap { ledger.push(Signal(.t3, "s\($0)", .completed)) }
        try db.save(notes.reversed(), unread: Set(notes.map(\.id)))
        let result = try db.load()
        XCTAssertEqual(result.notices.count, 40)
        XCTAssertEqual(result.unread.count, 40)
        try db.save(result.notices, unread: [])
        XCTAssertTrue(try db.load().unread.isEmpty)
        try db.clear()
        try db.clear()
        XCTAssertFalse(FileManager.default.fileExists(atPath: db.url.path))
    }
    func testSymlinkCannotReadOrOverwriteOtherFile() throws {
        let db = try store(), foreign = db.url.deletingLastPathComponent().appendingPathComponent("foreign")
        let data = Data("do not overwrite".utf8)
        try data.write(to: foreign)
        try FileManager.default.createSymbolicLink(at: db.url, withDestinationURL: foreign)
        XCTAssertThrowsError(try db.load())
        try db.clear()
        XCTAssertEqual(try Data(contentsOf: foreign), data)
    }
}
