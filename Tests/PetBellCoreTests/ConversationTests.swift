import CSQLite
import Foundation
import XCTest

@testable import PetBellCore

final class ConversationTests: XCTestCase {
    private var home: Home!
    private var now = Date()
    private var directory: URL {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.dateFormat = "yyyy/MM/dd"
        return home.codex.appendingPathComponent("sessions/" + fmt.string(from: now))
    }
    private var index: URL { home.codex.appendingPathComponent("session_index.jsonl") }
    override func setUpWithError() throws {
        let tmp = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        home = Home(root: tmp.appendingPathComponent(UUID().uuidString), env: [:])
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: home.root)
    }
    private func lines(_ records: [Object]) throws -> Data {
        try records.reduce(into: Data()) { out, record in
            out.append(try JSONSerialization.data(withJSONObject: record))
            out.append(10)
        }
    }
    @discardableResult private func codex(_ id: String) throws -> URL {
        let file = directory.appendingPathComponent(id + ".jsonl")
        try lines([
            ["type": "session_meta", "payload": ["id": id, "cwd": "/tmp/Book", "title": "Do not display"]],
            ["type": "event_msg", "payload": ["type": "task_started", "turn_id": "run"]],
        ]).write(to: file)
        return file
    }
    func testTwoConversationsInOneProjectAndRenameDuringPermission() async throws {
        try codex("alpha")
        try codex("beta")
        let initial = try lines([
            ["id": "alpha", "thread_name": "Old"],
            ["id": "beta", "thread_name": "Second"],
            ["id": "alpha", "thread_name": "\u{202e}  First\n  one"],
        ])
        try initial.write(to: index)
        let feed = JournalFeed(home, source: .codex)
        let (events, _) = await feed.tick(now: now)
        var ledger = Ledger()
        for s in events { XCTAssertNil(ledger.push(s)) }
        XCTAssertEqual(Set(ledger.active.map(\.label)), ["Book"])
        XCTAssertEqual(Set(ledger.active.map(\.conversation)), ["First one", "Second"])
        let hook = Signal(.codex, "alpha", .waiting, run: "run", label: "Book", detail: "需要授权")
        let joined = await feed.permission(hook)
        let note = try XCTUnwrap(ledger.push(try XCTUnwrap(joined)))
        XCTAssertEqual(note.row.conversation, "First one")
        try (initial + lines([["id": "alpha", "thread_name": "New name"]])).write(to: index, options: .atomic)
        let (renames, _) = await feed.tick()
        XCTAssertEqual(renames.count, 1)
        let rename = try XCTUnwrap(renames.first)
        XCTAssertTrue(rename.namesOnly)
        XCTAssertNil(ledger.push(rename))
        let row = try XCTUnwrap(ledger.row(hook.key))
        XCTAssertEqual(row.serial, note.row.serial)
        XCTAssertEqual(row.at, note.row.at)
        XCTAssertEqual(row.phase, .waiting)
        XCTAssertEqual(row.conversation, "New name")
        XCTAssertEqual(ledger.push(Signal(.codex, "alpha", .completed, run: "run"))?.row.conversation, "New name")
        XCTAssertEqual(ledger.active.first?.conversation, "Second")
        try lines([["id": "alpha", "thread_name": ""]]).write(to: index, options: .atomic)
        let reset = await feed.tick()
        for signal in reset.0 { XCTAssertNil(ledger.push(signal)) }
        XCTAssertEqual(ledger.row(hook.key)?.conversation, "")
        XCTAssertEqual(ledger.row(hook.key)?.phase, .completed)
    }
    func testCodexDatabaseNeverUsesFirstPromptAsNameOrReadsSymlinkIndex() async throws {
        let first = try codex("a")
        let second = try codex("b")
        let untrusted = home.root.appendingPathComponent("other")
        try lines([["id": "a", "thread_name": "outside"]]).write(to: untrusted)
        try FileManager.default.createSymbolicLink(at: index, withDestinationURL: untrusted)
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(home.codex.appendingPathComponent("state_5.sqlite").path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        let sql = """
            CREATE TABLE threads(id, rollout_path, name, title, archived, updated_at);
            INSERT INTO threads VALUES('a','\(first.path)','Read index','secret prompt',0,1);
            INSERT INTO threads VALUES('b','\(second.path)',NULL,'another prompt',0,2);
            """
        XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK)
        let feed = JournalFeed(home, source: .codex)
        let (events, _) = await feed.tick(now: now)
        XCTAssertEqual(events.count, 2)
        XCTAssertEqual(events.first { $0.key.session == "a" }?.conversation, "Read index")
        XCTAssertNil(events.first { $0.key.session == "b" }?.conversation)
    }
    func testClaudeManualNameWinsOverGeneratedTitleAndStatus() async throws {
        let folder = home.claude.appendingPathComponent("projects/app")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("a.jsonl")
        try lines([
            ["type": "user", "sessionId": "a", "cwd": "/tmp/Book", "message": ["content": "private"]],
            ["type": "custom-title", "sessionId": "a", "customTitle": "手动名称"],
            ["type": "ai-title", "sessionId": "a", "aiTitle": "Generated"],
        ]).write(to: file)
        let sessions = home.claude.appendingPathComponent("sessions")
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        for id in ["a", "b"] {
            try lines([
                ["status": "working", "sessionId": id, "name": "自动命名", "nameSource": "auto", "cwd": "/tmp/Book"]
            ])
            .write(to: sessions.appendingPathComponent(id + ".json"))
        }
        let feed = JournalFeed(home, source: .claude)
        let (events, _) = await feed.tick(now: now)
        XCTAssertEqual(events.first { $0.key.session == "a" }?.conversation, "手动名称")
        XCTAssertEqual(events.first { $0.key.session == "b" }?.conversation, "自动命名")
        let permission = await feed.permission(Signal(.claude, "a", .waiting))
        XCTAssertEqual(permission?.conversation, "手动名称")
        var transcript = Transcript(.claude, fileID: "session")
        transcript.parse(["type": "ai-title", "aiTitle": "First"])
        transcript.parse(["type": "custom-title", "customTitle": "secret", "isSidechain": true])
        XCTAssertEqual(transcript.conversation, "First")
        transcript.parse(["type": "custom-title", "customTitle": "Second"])
        XCTAssertEqual(
            transcript.parse(["type": "assistant", "message": ["stop_reason": "end_turn"]])?.conversation, "Second"
        )
    }
    func testOrcaPluginAndCLIShareTitleWithoutReplayingEventOrMixingPanes() throws {
        var tracker = OrcaTracker(), ledger = Ledger()
        func snapshot(_ name: String?, _ status: String, _ time: Double, _ id: String = "one") throws -> Signal {
            var row: Object = [
                "paneKey": "pane", "orcaSessionId": id, "workspace": "Book", "agent": "codex", "state": status,
                "updatedAt": now.timeIntervalSince1970 + time, "lastAssistantMessage": "Secret",
            ]
            row["title"] = name
            let data = try JSONSerialization.data(
                withJSONObject: ["ok": true, "result": ["agents": [row]]] as Object)
            return try XCTUnwrap(tracker.list(data, now: now.addingTimeInterval(time))?.first)
        }
        let wait = try XCTUnwrap(tracker.pushed(Signal(.orca, "pane", .waiting, at: now)))
        XCTAssertNotNil(ledger.push(wait))
        let late = try snapshot("校验封面", "working", -0.3)
        XCTAssertTrue(late.namesOnly)
        XCTAssertNil(ledger.push(late))
        XCTAssertEqual(ledger.active.first?.phase, .waiting)
        XCTAssertEqual(ledger.active.first?.conversation, "校验封面")
        let done = try XCTUnwrap(tracker.pushed(Signal(.orca, "pane", .completed, at: now.addingTimeInterval(1))))
        XCTAssertEqual(ledger.push(done)?.row.conversation, "校验封面")
        XCTAssertNil(ledger.push(try snapshot(nil, "working", 2, "two")))
        XCTAssertEqual(ledger.active.first?.conversation, "")
    }

    func testOrcaFastLookupIgnoresUnrelatedPanesAndDoesNotCloseAWait() throws {
        var tracker = OrcaTracker(), ledger = Ledger()
        let wait = try XCTUnwrap(tracker.pushed(Signal(.orca, "p", .waiting, at: now)))
        let notice = try XCTUnwrap(ledger.push(wait))
        let sample = try JSONSerialization.data(
            withJSONObject: [
                "ok": true,
                "result": [
                    "agents": [
                        ["paneKey": "p", "state": "done", "title": "校验配色", "workspace": "Book"],
                        ["paneKey": "unrelated", "state": "working", "title": "Other"],
                    ]
                ],
            ] as Object)
        let updates = try XCTUnwrap(tracker.list(sample, now: now.addingTimeInterval(1), namesOnly: true))
        XCTAssertEqual(updates.count, 1)
        XCTAssertTrue(try XCTUnwrap(updates.first).namesOnly)
        for update in updates { XCTAssertNil(ledger.push(update)) }
        XCTAssertEqual(ledger.active.first?.phase, .waiting)
        XCTAssertEqual(ledger.active.first?.serial, notice.row.serial)
        XCTAssertEqual(ledger.active.first?.conversation, "校验配色")
        XCTAssertEqual(ledger.active.count, 1)
        XCTAssertTrue(tracker.busy)
    }
}
