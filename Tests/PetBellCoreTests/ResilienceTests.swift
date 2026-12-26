import Darwin
import Foundation
import XCTest

@testable import PetBellCore

final class ResilienceTests: XCTestCase {
    private func home() throws -> Home {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("petbell-local-\(UUID())")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return Home(root: url, env: [:])
    }

    func testOlderTransportCannotUndoNewTurnOrDowngradeFailure() {
        var ledger = Ledger()
        let key = Key(.codex, "s")
        XCTAssertNotNil(ledger.push(Signal(.codex, "s", .failed, run: "a")))
        XCTAssertNil(ledger.push(Signal(.codex, "s", .ended, run: "a")))
        XCTAssertEqual(ledger.row(key)?.phase, .failed)
        ledger.push(Signal(.codex, "s", .working, run: "b"))
        ledger.push(Signal(.codex, "s", .completed, run: "a"))
        XCTAssertEqual(ledger.row(key)?.signal.run, "b")
        ledger.push(Signal(.codex, "s", .cancelled, run: "b"))
        ledger.push(Signal(.codex, "s", .completed, run: "b"))
        XCTAssertEqual(ledger.row(key)?.phase, .cancelled)
        ledger.push(Signal(.codex, "s", .idle))
        ledger.push(Signal(.codex, "s", .working, run: "a"))
        XCTAssertNil(ledger.row(key))
        ledger.trim(now: Date().addingTimeInterval(86401))
        ledger.push(Signal(.codex, "s", .working, run: "a"))
        XCTAssertEqual(ledger.row(key)?.phase, .working)
    }

    func testOrcaQuickTurnWithoutNewMetadataNotifications() throws {
        var tracker = OrcaTracker()
        var ledger = Ledger()
        let now = Date()
        func sample(_ ms: Int, _ reply: String, session: String = "test") throws -> [Signal] {
            let row: Object = [
                "paneKey": "s", "orcaSessionId": session, "state": "done", "lastAssistantMessage": reply,
                "updatedAt": now.timeIntervalSince1970 * 1000 + Double(ms), "mainAgent": ["outcome": "success"],
            ]
            let response: Object = ["ok": true, "result": ["agents": [row]]]
            return try XCTUnwrap(tracker.list(JSONSerialization.data(withJSONObject: response), now: now))
        }
        let first = try XCTUnwrap(sample(0, "A").first)
        XCTAssertNil(ledger.push(first))
        XCTAssertTrue(try sample(100, "A").isEmpty)
        let second = try XCTUnwrap(sample(101, "B").first)
        XCTAssertFalse(second.baseline)
        XCTAssertNotEqual(first.run, second.run)
        XCTAssertEqual(ledger.push(second)?.row.phase, .completed)
        XCTAssertTrue(try sample(102, "B").isEmpty)
        XCTAssertTrue(try sample(40, "A").isEmpty)
        let replacement = try XCTUnwrap(sample(120, "C", session: "other").first)
        XCTAssertTrue(replacement.baseline)
    }

    func testOrcaPushAndPollForOneShortTurnOnlyAlertOnce() throws {
        var tracker = OrcaTracker(), ledger = Ledger()
        let now = Date()
        func poll(_ i: Double) throws -> [Signal] {
            let row: Object = [
                "state": "done", "paneKey": "p",
                "updatedAt": now.addingTimeInterval(i).timeIntervalSince1970 * 1000,
                "lastAssistantMessage": String(i),
            ]
            return try XCTUnwrap(
                tracker.list(
                    JSONSerialization.data(withJSONObject: ["ok": true, "result": ["agents": [row]]] as Object),
                    now: now.addingTimeInterval(i)))
        }
        for signal in try poll(0) { XCTAssertNil(ledger.push(signal)) }
        let start = try XCTUnwrap(tracker.pushed(Signal(.orca, "p", .working, at: now.addingTimeInterval(0.1))))
        XCTAssertNil(ledger.push(start))
        XCTAssertTrue(try poll(0.05).isEmpty)
        let terminal = try XCTUnwrap(
            tracker.pushed(Signal(.orca, "p", .completed, at: now.addingTimeInterval(0.2))))
        XCTAssertEqual(ledger.push(terminal)?.row.phase, .completed)
        for signal in try poll(0.3) { XCTAssertNil(ledger.push(signal)) }
        XCTAssertEqual(ledger.row(Key(.orca, "p"))?.phase, .completed)
        let newTurn = try XCTUnwrap(poll(1).first)
        XCTAssertEqual(ledger.push(newTurn)?.row.phase, .ended)
    }

    func testMalformedDatesAndLabels() {
        let backup = Date()
        for n in [Double.infinity, Double.nan, -12, 1e50] {
            XCTAssertEqual(eventDate(n, fallback: backup), backup)
        }
        XCTAssertEqual(shortLabel(" \u{202e}A\nB  \0 "), "A B")
        XCTAssertEqual(shortLabel(String(repeating: "a", count: 2000)).count, 48)
        var ledger = Ledger()
        ledger.push(Signal(.t3, "id", .working, at: Date(timeIntervalSince1970: .nan)))
        XCTAssertTrue(ledger.active.isEmpty)
    }

    func testConcurrentCodexQuestionGroupsAndLateTurnID() throws {
        var parser = Transcript(.codex, fileID: "stub")
        func item(_ value: Object) -> Signal? { parser.parse(["type": "response_item", "payload": value]) }
        func answer(_ id: String, _ i: Int) throws -> Signal? {
            let itemID = String(
                decoding: try JSONSerialization.data(
                    withJSONObject: ["request_user_input_async", id, i] as [Any]), as: UTF8.self)
            let json = String(
                decoding: try JSONSerialization.data(withJSONObject: [["questionItemId": itemID]]), as: UTF8.self)
            return item([
                "type": "message", "role": "user",
                "content": [
                    [
                        "text": "<send_user_message_question_reply>\n" + json
                            + "\n</send_user_message_question_reply>"
                    ]
                ],
            ])
        }
        parser.parse(["type": "event_msg", "payload": ["type": "task_started"]])
        for key in ["one", "two"] {
            XCTAssertEqual(
                item([
                    "type": "function_call", "name": "request_user_input_async", "call_id": key,
                    "arguments": #"{"questions":[{},{}]}"#,
                ])?.phase, .waiting)
        }
        XCTAssertNil(try answer("one", 1))
        XCTAssertNil(try answer("two", 1))
        XCTAssertNil(try answer("unknown", 0))
        XCTAssertNil(try answer("two", 0))
        XCTAssertNil(try answer("one", 1))
        XCTAssertEqual(try answer("one", 0)?.phase, .working)
        let done = parser.parse(["type": "event_msg", "payload": ["type": "task_complete", "turn_id": "later"]])
        XCTAssertEqual(done?.phase, .completed)
    }

    func testClaudeMatchingToolResults() {
        var parser = Transcript(.claude, fileID: "s")
        parser.parse(["type": "user", "uuid": "u"])
        let question = parser.parse([
            "type": "assistant",
            "message": ["content": [["type": "tool_use", "name": "AskUserQuestion", "id": "a"]]],
        ])
        XCTAssertEqual(question?.phase, .waiting)
        func resume(_ id: String) -> Phase? {
            parser.parse(["type": "user", "message": ["content": [["type": "tool_result", "tool_use_id": id]]]])?
                .phase
        }
        XCTAssertNil(resume("other"))
        XCTAssertEqual(resume("a"), .working)
    }

    func testSessionDirectoryDetectionAndDisappearingRegistry() async throws {
        let h = try home(), feed = JournalFeed(h, source: .claude)
        let dir = h.claude.appendingPathComponent("sessions")
        try FileManager.default.createDirectory(at: h.claude, withIntermediateDirectories: true)
        var result = await feed.tick()
        XCTAssertEqual(result.1.state, .ready)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("active.json")
        let record: Object = [
            "sessionId": "stub", "status": "permission", "pid": getpid(),
            "updatedAt": Date().timeIntervalSince1970,
        ]
        try JSONSerialization.data(withJSONObject: record).write(to: file)
        result = await feed.tick(discoverNew: true)
        XCTAssertEqual(result.1.state, .active)
        XCTAssertEqual(result.0.last?.phase, .waiting)
        try FileManager.default.removeItem(at: file)
        result = await feed.tick()
        XCTAssertEqual(result.0.map(\.phase), [.idle])
        XCTAssertEqual(result.1.state, .ready)
    }

    func testInPlaceTruncationAndOversizedHeader() throws {
        let h = try home(), path = h.root.appendingPathComponent("inplace.jsonl")
        let tail = Tail(source: .codex, file: path)
        let now = Date()
        let header =
            #"{"type":"session_meta","payload":{"id":"s","originator":"Codex Desktop","long":""#
            + String(repeating: "A", count: 1_680_000) + "\"}}\n"
        let start = #"{"type":"event_msg","payload":{"type":"task_started","turn_id":"old"}}"# + "\n"
        try Data((header + start).utf8).write(to: path)
        let first = tail.read(path, start: now, now: now, baseline: true)
        XCTAssertEqual(first.last?.phase, .working)
        XCTAssertEqual(first.last?.key.session, "s")
        let handle = try FileHandle(forWritingTo: path)
        try handle.truncate(atOffset: 0)
        let removed = tail.read(path, start: now, now: now, baseline: false)
        XCTAssertEqual(removed.first?.phase, .idle)
        try handle.write(contentsOf: Data(start.utf8))
        try handle.close()
        XCTAssertEqual(tail.read(path, start: now, now: now, baseline: false).last?.phase, .working)
    }

    func testBoundedInboxAndSymlinks() async throws {
        let h = try home(), inbox = Inbox(h)
        _ = await inbox.read()
        let path = h.inbox.appendingPathComponent("signal-pipe.json")
        XCTAssertEqual(mkfifo(path.path, 0o600), 0)
        XCTAssertNil(LocalFile.read(path, max: 20))
        let f = h.inbox.appendingPathComponent("signal-oversize.json")
        try Data(repeating: 1, count: 10000).write(to: f)
        let link = h.inbox.appendingPathComponent("signal-link.json")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: f)
        XCTAssertNil(LocalFile.read(link, max: 20000))
        let empty = await inbox.read()
        XCTAssertTrue(empty.isEmpty)
        await inbox.stop()
        XCTAssertFalse(FileManager.default.fileExists(atPath: h.inbox.appendingPathComponent(".listening").path))
    }

    func testCLITimeoutCancellationAndSizeLimit() async throws {
        let shell = URL(fileURLWithPath: "/bin/sh")
        let basic = await Command.read(shell, ["-c", "printf ok"])
        XCTAssertEqual(basic, Data("ok".utf8))
        let start = Date()
        let inherited = await Command.read(shell, ["-c", "sleep 2 & exit 0"], timeout: 0.12)
        XCTAssertNil(inherited)
        XCTAssertLessThan(Date().timeIntervalSince(start), 1.0)
        let job = Task { await Command.read(shell, ["-c", "exec sleep 3"], timeout: 4) }
        try await Task.sleep(nanoseconds: 70_000_000)
        job.cancel()
        let result = await job.value
        XCTAssertNil(result)
        XCTAssertLessThan(Date().timeIntervalSince(start), 1.4)
        let over = await Command.read(URL(fileURLWithPath: "/usr/bin/yes"), [])
        XCTAssertNil(over)
    }
}
