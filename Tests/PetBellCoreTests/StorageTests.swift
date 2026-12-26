import Foundation
import XCTest

@testable import PetBellCore

final class StorageTests: XCTestCase {
    private let fm = FileManager.default
    private func fresh() throws -> Home {
        let root = fm.temporaryDirectory.appendingPathComponent("PetBell-\(UUID()) ' 本机测试", isDirectory: true)
        let h = Home(root: root, env: [:])
        for dir in [h.codex, h.claude] { try fm.createDirectory(at: dir, withIntermediateDirectories: true) }
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return h
    }

    func testHookPreservesOtherToolsAndBacksUp() throws {
        let h = try fresh(), hooks = Hooks(h)
        let initial = Data(
            #"{"other":true,"hooks":{"PermissionRequest":[{"matcher":"Bash","hooks":[{"type":"command","command":"orca-agent"}]}],"Stop":[{"hooks":[{"type":"command","command":"existing"}]}]}}"#
                .utf8)
        let exe = h.root.appendingPathComponent("observer")
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: exe)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: exe.path)
        for source in [Source.codex, .claude] {
            let file = hooks.path(source)
            try initial.write(to: file)
            XCTAssertFalse(hooks.has(source))
            for _ in 0..<2 { try hooks.apply(source, enable: true, executable: exe) }
            XCTAssertTrue(hooks.has(source))
            let object = try XCTUnwrap(json(Data(contentsOf: file)))
            let all = try XCTUnwrap(object["hooks"] as? Object)
            let rules = try XCTUnwrap(all["PermissionRequest"] as? [Object])
            XCTAssertEqual(rules.count, 2)
            XCTAssertEqual(rules.first?["matcher"] as? String, "Bash")
            XCTAssertTrue(fm.isExecutableFile(atPath: hooks.helper.path))
            XCTAssertEqual(
                (try fm.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        }
        for source in [Source.codex, .claude] {
            try hooks.apply(source, enable: false, executable: exe)
            XCTAssertFalse(hooks.has(source))
            let restored = try XCTUnwrap(json(Data(contentsOf: hooks.path(source))))
            XCTAssertTrue((restored as NSDictionary).isEqual(to: try XCTUnwrap(json(initial))))
            if source == .codex { XCTAssertTrue(fm.fileExists(atPath: hooks.helper.path)) }
        }
        XCTAssertFalse(fm.fileExists(atPath: hooks.helper.path))
        let copies = try fm.contentsOfDirectory(
            at: h.support.appendingPathComponent("Backups"), includingPropertiesForKeys: nil)
        XCTAssertTrue(try copies.contains { try Data(contentsOf: $0) == initial })
    }

    func testMalformedOrLinkedConfigurationStaysUntouched() throws {
        let h = try fresh(), hooks = Hooks(h)
        let f = hooks.path(.codex)
        let raw = Data(#"{"hooks":{"PermissionRequest":"preserve"}}"#.utf8)
        try raw.write(to: f)
        XCTAssertThrowsError(try hooks.apply(.codex, enable: false, executable: f))
        XCTAssertEqual(try Data(contentsOf: f), raw)
        let target = hooks.path(.claude)
        try fm.createSymbolicLink(at: target, withDestinationURL: f)
        XCTAssertThrowsError(try hooks.apply(.claude, enable: false, executable: f))
        XCTAssertEqual(try Data(contentsOf: target), raw)
        XCTAssertThrowsError(try hooks.updated(Data("{ // comment".utf8), source: .codex, enable: true))
        XCTAssertThrowsError(try hooks.updated(Data("{}".utf8), source: .orca, enable: true))
    }

    func testMinimalPermissionRelayAndHeartbeat() async throws {
        let h = try fresh(), i = Inbox(h)
        let raw: Object = [
            "session_id": "stub", "turn_id": "turn", "hook_event_name": "PermissionRequest",
            "tool_name": "shell", "tool_input": ["command": "SENSITIVE"], "cwd": "/temporary/private/Project",
        ]
        let e = try XCTUnwrap(BridgeEvent.permission(.codex, raw: raw, environment: [:]))
        let payload = String(decoding: try JSONEncoder().encode(e), as: UTF8.self)
        for word in ["SENSITIVE", "tool_name", "private", "command", "hook_event_name"] {
            XCTAssertFalse(payload.contains(word))
        }
        XCTAssertEqual(e.label, "Project")
        XCTAssertNil(BridgeEvent.permission(.claude, raw: raw, environment: ["ORCA_PANE_KEY": "p"]))
        XCTAssertNil(BridgeEvent.permission(.codex, raw: raw, environment: ["T3CODE_THREAD_ID": "t"]))
        XCTAssertNil(
            BridgeEvent.permission(.codex, raw: ["session_id": "s", "hook_event_name": "Stop"], environment: [:]))
        XCTAssertNil(
            BridgeEvent(.codex, key: "stub", state: "waiting", at: Date().addingTimeInterval(-31)).signal())
        try e.enqueue(home: h)
        XCTAssertFalse(fm.fileExists(atPath: h.inbox.path))
        let empty = await i.read()
        XCTAssertTrue(empty.isEmpty)
        try e.enqueue(home: h)
        let events = await i.read()
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events.first?.phase, .waiting)
        XCTAssertEqual(events.first?.run, "turn")
        let again = await i.read()
        XCTAssertTrue(again.isEmpty)
        try fm.setAttributes(
            [.modificationDate: Date().addingTimeInterval(-70)],
            ofItemAtPath: h.inbox.appendingPathComponent(".listening").path)
        try e.enqueue(home: h)
        let expired = await i.read()
        XCTAssertTrue(expired.isEmpty)
    }

    private func today(_ h: Home) throws -> URL {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.dateFormat = "yyyy/MM/dd"
        let f = h.codex.appendingPathComponent("sessions/" + fmt.string(from: Date()))
        try fm.createDirectory(at: f, withIntermediateDirectories: true)
        return f
    }
    private func line(_ type: String, _ payload: Object) throws -> Data {
        var data = try JSONSerialization.data(withJSONObject: [
            "timestamp": Date().timeIntervalSince1970, "type": type, "payload": payload,
        ])
        data.append(10)
        return data
    }
    func testColdStartFragmentedWriteRotationAndDeletion() async throws {
        let h = try fresh()
        let file = try today(h).appendingPathComponent("rollout.jsonl")
        let feed = JournalFeed(h, source: .codex)
        let meta = try line("session_meta", ["id": "a", "cwd": "/test/abc", "originator": "Codex Desktop"])
        let historical = try line("event_msg", ["type": "task_complete", "turn_id": "old"])
        try (meta + historical).write(to: file)
        var events = await feed.tick().0
        XCTAssertEqual(events.count, 1)
        XCTAssertTrue(events.first?.baseline == true)
        let append = try FileHandle(forWritingTo: file)
        try append.seekToEnd()
        let start = try line("event_msg", ["type": "task_started", "turn_id": "new"])
        try append.write(contentsOf: start.dropLast(2))
        events = await feed.tick().0
        XCTAssertTrue(events.isEmpty)
        try append.write(contentsOf: start.suffix(2))
        events = await feed.tick().0
        XCTAssertEqual(events.map(\.phase), [.working])
        XCTAssertEqual(events.first?.baseline, false)
        try append.write(contentsOf: Data(repeating: 0x61, count: 2_100_000) + Data([10]))
        try append.write(contentsOf: line("event_msg", ["type": "task_complete", "turn_id": "new"]))
        try append.close()
        events = await feed.tick().0
        XCTAssertEqual(events.map(\.phase), [.completed])
        try (meta + start).write(to: file, options: .atomic)
        events = await feed.tick().0
        XCTAssertEqual(events.last?.phase, .working)
        try fm.removeItem(at: file)
        events = await feed.tick(discoverNew: true).0
        XCTAssertEqual(events.map(\.phase), [.idle])
    }
    func testDiscoveryAlongsideManagedAgent() async throws {
        let h = try fresh(), feed = JournalFeed(h, source: .codex)
        let folder = try today(h)
        _ = await feed.tick()
        let meta = try line("session_meta", ["id": "s", "originator": "T3 Code"])
        let start = try line("event_msg", ["type": "task_started", "turn_id": "r"])
        try (meta + start).write(to: folder.appendingPathComponent("rollout-old-name.jsonl"))
        let standalone = try line("session_meta", ["id": "local", "originator": "Codex Desktop"])
        let done = try line("event_msg", ["type": "task_complete", "turn_id": "r"])
        try (standalone + start + done).write(to: folder.appendingPathComponent("local.jsonl"))
        let e = await feed.tick(discoverNew: true).0
        XCTAssertEqual(e.map(\.phase), [.working, .completed])
        XCTAssertTrue(e.allSatisfy { !$0.baseline && $0.key.session == "local" })
        let managed = await feed.isManaged("s")
        XCTAssertTrue(managed)
    }
    func testNativeFileSignal() async throws {
        let h = try fresh(), d = try today(h)
        let monitor = JournalChanges(h, source: .codex)
        var iterator = monitor.changes.makeAsyncIterator()
        let first = await iterator.next()
        XCTAssertEqual(first, .poll)
        let start = Date()
        try Data("test".utf8).write(to: d.appendingPathComponent("test.jsonl"))
        let event = await iterator.next()
        XCTAssertNotNil(event)
        XCTAssertLessThan(Date().timeIntervalSince(start), 3)
        print(
            "File observation", event == .poll ? "poll" : "FSEvents", Int(1000 * Date().timeIntervalSince(start)),
            "ms")
        withExtendedLifetime(monitor) {}
    }

    func testFirstEverTaskAfterAgentIsInstalledIsNotHistory() async throws {
        let h = try fresh()
        let feed = JournalFeed(h, source: .codex)
        let empty = await feed.tick()
        XCTAssertEqual(empty.1.state, .ready)
        let file = try today(h).appendingPathComponent("new-session.jsonl")
        let meta = try line("session_meta", ["id": "first", "originator": "Codex Desktop"])
        let start = try line("event_msg", ["type": "task_started", "turn_id": "a"])
        let done = try line("event_msg", ["type": "task_complete", "turn_id": "a"])
        try (meta + start + done).write(to: file)
        let result = await feed.tick(discoverNew: true)
        XCTAssertEqual(result.0.map(\.phase), [.working, .completed])
        XCTAssertFalse(try XCTUnwrap(result.0.last).baseline)
    }
    func testTouchDoesNotReplayAWaitingTask() async throws {
        let h = try fresh(), feed = JournalFeed(h, source: .codex)
        let file = try today(h).appendingPathComponent("awaiting.jsonl")
        _ = await feed.tick()
        let meta = try line("session_meta", ["id": "a", "originator": "Codex Desktop"])
        let wait = try line("event_msg", ["type": "request_user_input"])
        try (meta + wait).write(to: file)
        let live = await feed.tick(discoverNew: true)
        XCTAssertEqual(live.0.last?.phase, .waiting)
        try fm.setAttributes([.modificationDate: Date().addingTimeInterval(1)], ofItemAtPath: file.path)
        let touch = await feed.tick(discoverNew: true)
        XCTAssertTrue(touch.0.isEmpty)
    }
    func testOversizedUnknownOriginNeverBecomesStandalone() async throws {
        let h = try fresh(), feed = JournalFeed(h, source: .codex)
        let file = try today(h).appendingPathComponent("unidentified.jsonl")
        let meta = try line(
            "session_meta",
            [
                "id": "unknown", "originator": "T3 Code",
                "padding": String(repeating: "x", count: 2_150_000),
            ])
        try meta.write(to: file)
        let unknown = await feed.tick()
        XCTAssertEqual(unknown.1.state, .warning)
        let writer = try FileHandle(forWritingTo: file)
        try writer.seekToEnd()
        try writer.write(contentsOf: line("event_msg", ["type": "task_complete", "turn_id": "x"]))
        try writer.close()
        let ignored = await feed.tick()
        XCTAssertTrue(ignored.0.isEmpty)
        try line("event_msg", ["type": "task_started", "turn_id": "valid"]).write(to: file, options: .atomic)
        let replaced = await feed.tick()
        XCTAssertEqual(replaced.0.last?.phase, .working)
        XCTAssertEqual(replaced.1.state, .active)
    }
    func testClaudeExitWithTerminalInSameTickKeepsCompletion() async throws {
        let h = try fresh(), feed = JournalFeed(h, source: .claude)
        let registry = h.claude.appendingPathComponent("sessions")
        let projects = h.claude.appendingPathComponent("projects/-test")
        for url in [registry, projects] { try fm.createDirectory(at: url, withIntermediateDirectories: true) }
        let reg = registry.appendingPathComponent("r.json")
        let file = projects.appendingPathComponent("s.jsonl")
        let state: Object = [
            "sessionId": "s", "status": "busy", "pid": getpid(), "updatedAt": Date().timeIntervalSince1970,
        ]
        try JSONSerialization.data(withJSONObject: state).write(to: reg)
        _ = await feed.tick()
        let row: Object = [
            "type": "assistant", "sessionId": "s", "timestamp": Date().timeIntervalSince1970,
            "message": ["stop_reason": "end_turn"],
        ]
        try (JSONSerialization.data(withJSONObject: row) + Data([10])).write(to: file)
        try fm.removeItem(at: reg)
        let result = await feed.tick(discoverNew: true)
        XCTAssertEqual(result.0.map(\.phase), [.completed])
    }
}
