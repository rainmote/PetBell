import CSQLite
import Foundation
import XCTest

@testable import PetBellCore

final class DuplicateTests: XCTestCase {
    private let now = Date()
    private func fixture() throws -> Home {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("petbell-owner-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return Home(root: root, env: [:])
    }

    func testHostedPermissionsDoNotDependOnJournalOrder() {
        let raw: Object = ["session_id": "s", "hook_event_name": "PermissionRequest"]
        for source in [Source.codex, .claude] {
            for marker in [
                "ORCA_AGENT_SESSION_ID", "ORCA_STRUCTURED_SESSION", "OPEN_DESIGN_RUN_ID", "OPEN_DESIGN_SESSION_ID",
            ] {
                XCTAssertNil(BridgeEvent.permission(source, raw: raw, environment: [marker: "1"]), marker)
            }
            XCTAssertNil(
                BridgeEvent.permission(
                    source, raw: raw, environment: ["OD_PROJECT_ID": "p", "OD_DAEMON_URL": "local"]))
            XCTAssertNotNil(
                BridgeEvent.permission(
                    source, raw: raw,
                    environment: [
                        "OD_PROJECT_ID": "p", "ORCA_STRUCTURED_SESSION": "0", "T3CODE_TELEMETRY_ENABLED": "0",
                    ]))
        }
        XCTAssertFalse(Transcript.managed("majorcase-cli"))
    }

    func testClaudeRegistryAndEarlyRelayCannotResurrectManagedJournal() async throws {
        let home = try fixture()
        let folder = home.claude.appendingPathComponent("projects/sample")
        let registry = home.claude.appendingPathComponent("sessions")
        for dir in [folder, registry] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        let feed = JournalFeed(home, source: .claude)
        _ = await feed.tick()
        let early = await feed.permission(Signal(.claude, "s", .waiting))
        var ledger = Ledger()
        if let early { ledger.push(early) }
        let line = #"{"sessionId":"s","type":"user","entrypoint":"t3-code"}"# + "\n"
        try Data(line.utf8).write(to: folder.appendingPathComponent("s.jsonl"))
        for s in await feed.tick(discoverNew: true).0 { ledger.push(s) }
        XCTAssertTrue(ledger.active.isEmpty)
        try Data(#"{"sessionId":"s","status":"permission"}"#.utf8).write(
            to: registry.appendingPathComponent("s.json"))
        let events = await feed.tick().0
        XCTAssertFalse(events.contains(where: { $0.phase == .waiting }))
    }

    private func poll(_ state: String?, at offset: Double, now delay: Double, tracker: inout OrcaTracker) throws
        -> [Signal]
    {
        var rows = [Object]()
        if let state {
            rows.append([
                "state": state, "paneKey": "p", "orcaSessionId": "s",
                "updatedAt": now.addingTimeInterval(offset).timeIntervalSince1970,
            ])
        }
        let data = try JSONSerialization.data(withJSONObject: ["ok": true, "result": ["agents": rows]] as Object)
        return try XCTUnwrap(tracker.list(data, now: now.addingTimeInterval(delay)))
    }

    func testOlderOrcaPollCannotStartAnotherTurnAfterPluginFinished() throws {
        var tracker = OrcaTracker(), ledger = Ledger()
        _ = try poll(nil, at: 0, now: 0, tracker: &tracker)
        let start = try XCTUnwrap(tracker.pushed(Signal(.orca, "p", .working, at: now)))
        ledger.push(start)
        let end = try XCTUnwrap(tracker.pushed(Signal(.orca, "p", .completed, at: now.addingTimeInterval(1))))
        XCTAssertNotNil(ledger.push(end))
        let old = try poll("working", at: 0, now: 8, tracker: &tracker)
        XCTAssertFalse(old.contains { !$0.namesOnly && $0.phase.active })
        let next = try poll("done", at: 9, now: 9, tracker: &tracker)
        XCTAssertTrue((old + next).compactMap { ledger.push($0) }.isEmpty)
        let fresh = try poll("working", at: 10, now: 10, tracker: &tracker)
        XCTAssertNotEqual(fresh.first?.run, end.run)
    }

    func testBrieflyMissingOrcaPaneDoesNotReplayDoneOrWait() throws {
        for phase in ["done", "waiting"] {
            var tracker = OrcaTracker(), ledger = Ledger()
            let start = try poll("working", at: 0, now: 0, tracker: &tracker)
            let first = try poll(phase, at: 1, now: 1, tracker: &tracker)
            let missing = try poll(nil, at: 2, now: 2, tracker: &tracker)
            let returned = try poll(phase, at: 1, now: 3, tracker: &tracker)
            XCTAssertEqual((start + first + missing + returned).compactMap { ledger.push($0) }.count, 1, phase)
            XCTAssertEqual(ledger.active.count, phase == "waiting" ? 1 : 0)
        }
    }

    func testT3ReplayedRequestAfterTransportSwitchIsSilent() throws {
        var ledger = Ledger()
        func sample(_ request: String?) throws -> Notice? {
            var row: Object = ["id": "thread", "activeRunId": "run", "status": "running"]
            if let request { row["pendingRuntimeRequest"] = ["id": request, "kind": "user_input"] }
            return ledger.push(try XCTUnwrap(T3Tracker.decode(row, baseline: false)))
        }
        XCTAssertNotNil(try sample("ask-1"))
        XCTAssertNil(try sample(nil))
        XCTAssertNil(try sample("ask-1"))
        XCTAssertEqual(ledger.active.first?.phase, .waiting)
        ledger.push(Signal(.t3, "thread", .idle))
        XCTAssertNil(try sample("ask-1"))
        XCTAssertEqual(ledger.active.first?.phase, .waiting)
        XCTAssertNil(try sample(nil))
        XCTAssertNotNil(try sample("ask-2"))
    }

    func testReappearingClaudeRegistryRestoresWithoutRingingAgain() async throws {
        let home = try fixture()
        let dir = home.claude.appendingPathComponent("sessions")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("active.json")
        let feed = JournalFeed(home, source: .claude)
        _ = await feed.tick()
        let row: Object = [
            "sessionId": "s", "status": "permission", "statusUpdatedAt": Date().timeIntervalSince1970,
        ]
        let bytes = try JSONSerialization.data(withJSONObject: row)
        try bytes.write(to: file)
        var ledger = Ledger()
        let first = await feed.tick().0
        XCTAssertEqual(first.compactMap { ledger.push($0) }.count, 1)
        try FileManager.default.removeItem(at: file)
        for event in await feed.tick().0 { ledger.push(event) }
        XCTAssertTrue(ledger.active.isEmpty)
        try bytes.write(to: file)
        let resumed = await feed.tick().0
        XCTAssertTrue(resumed.compactMap { ledger.push($0) }.isEmpty)
        XCTAssertEqual(ledger.active.first?.phase, .waiting)
    }

    private func database(_ url: URL, _ sql: String) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK)
    }

    private func writeMixedCodexTurns(_ home: Home) throws {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.dateFormat = "yyyy/MM/dd"
        let folder = home.codex.appendingPathComponent("sessions/" + fmt.string(from: Date()))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let log = """
            {"type":"session_meta","payload":{"id":"shared","originator":"Codex Desktop"}}
            {"type":"event_msg","payload":{"type":"task_started","turn_id":"managed"}}
            {"type":"event_msg","payload":{"type":"task_complete","turn_id":"managed"}}
            {"type":"event_msg","payload":{"type":"task_started","turn_id":"independent"}}
            {"type":"event_msg","payload":{"type":"task_complete","turn_id":"independent"}}

            """
        try Data(log.utf8).write(to: folder.appendingPathComponent("rollout-test.jsonl"))
    }

    func testOrcaClaimsOnlySubmittedCodexTurnAndItsPermission() async throws {
        let home = try fixture()
        let feed = JournalFeed(home, source: .codex)
        let signal = Signal(.codex, "shared", .waiting, run: "managed")
        let early = await feed.preparePermission(signal, hosts: [.orca])
        XCTAssertNotNil(early.1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: home.orcaDB.path))
        try database(
            home.orcaDB,
            """
            CREATE TABLE journal_submission_attempts(codex_thread_id, codex_turn_id);
            INSERT INTO journal_submission_attempts VALUES ('shared','managed');
            """)
        let confirmed = await feed.preparePermission(signal, hosts: [.orca])
        XCTAssertNil(confirmed.1)
        XCTAssertFalse(HostedRun.matches(signal, home: home, enabled: []))
        for direct in [
            Signal(.codex, "shared", .completed, run: "direct"),
            Signal(.codex, "other", .completed, run: "managed"),
            Signal(.claude, "shared", .completed, run: "managed"),
            Signal(.codex, "shared", .completed),
        ] {
            XCTAssertFalse(HostedRun.matches(direct, home: home, enabled: [.orca]))
        }
        try writeMixedCodexTurns(home)
        let (events, _) = await feed.tick(discoverNew: true, hosts: [.orca])
        var ledger = Ledger()
        ledger.push(signal)
        XCTAssertEqual(events.compactMap { ledger.push($0)?.row.signal.run }, ["independent"])
        XCTAssertTrue(ledger.active.isEmpty)
    }

    func testCodexWriterOwnershipIsPerTurnEvenWithGenericOrigin() throws {
        for origin in ["Codex Desktop", "codex-tui", "codex_tui", "@agentclientprotocol/codex-acp"] {
            let tail = Tail(source: .codex, file: URL(fileURLWithPath: "/rollout.jsonl"))
            tail.parser.parse(["type": "session_meta", "payload": ["id": "s", "originator": origin]])
            func event(_ type: String, _ run: String) throws -> Signal {
                try XCTUnwrap(
                    tail.parser.parse(["type": "event_msg", "payload": ["type": type, "turn_id": run]]))
            }
            var start = [try event("task_started", "managed")]
            tail.checkOwner(&start) { true }
            XCTAssertTrue(tail.manages("managed"))
            XCTAssertFalse(tail.manages("other"))
            XCTAssertEqual(start.map(\.phase), [.idle])
            var end = [try event("task_complete", "managed")]
            tail.checkOwner(&end) {
                XCTFail("writer already exited")
                return false
            }
            XCTAssertEqual(end.map(\.phase), [.idle])
            var direct = [try event("task_started", "direct"), try event("task_complete", "direct")]
            tail.checkOwner(&direct) { false }
            XCTAssertEqual(direct.map(\.phase), [.working, .completed])
            XCTAssertFalse(tail.manages("direct"))
        }
    }

    func testLateWriterIdentificationAndOrcaLaunchers() {
        XCTAssertEqual(
            CLIHost.identify("/Applications/Orca.app/Contents/Resources/runtime/bun-aot/orca-runtime"), .orca)
        XCTAssertEqual(CLIHost.identify("/cache/Orca Agents.app/Contents/MacOS/Orca Agents"), .orca)
        XCTAssertEqual(
            CLIHost.identify("/cache/Orca Agents.app/Contents/Resources/daemon/bin/orca-terminal-host"), .orca)
        XCTAssertEqual(
            CLIHost.identify("/Applications/Alma.app/Contents/Resources/alma-server/runtime/alma-server"), .alma)
        XCTAssertNil(CLIHost.identify("/tmp/orca-terminal-host"))
        XCTAssertNil(CLIHost.identify("/Applications/ChatGPT.app/Contents/MacOS/ChatGPT"))
        let tail = Tail(source: .codex, file: URL(fileURLWithPath: "/rollout.jsonl"))
        var first = [Signal(.codex, "s", .working, run: "one")]
        tail.checkOwner(&first) { false }
        tail.checkOwner(&first) {
            XCTFail("repeated working event")
            return false
        }
        var finish = [Signal(.codex, "s", .completed, run: "one")]
        tail.checkOwner(&finish) { true }
        XCTAssertEqual(finish.map(\.phase), [.idle])
        XCTAssertTrue(finish.allSatisfy(\.baseline))
        var next = [Signal(.codex, "s", .completed, run: "one"), Signal(.codex, "s", .working, run: "two")]
        tail.checkOwner(&next) { false }
        XCTAssertEqual(next.map(\.phase), [.idle, .working])
    }

    func testT3ImportIsNotOwnershipOfEveryCodexTurn() async throws {
        let home = try fixture()
        try database(
            home.t3DB,
            """
            CREATE TABLE orchestration_v2_projection_provider_threads(provider_thread_id,provider,payload_json);
            CREATE TABLE orchestration_v2_projection_provider_turns(provider_thread_id,payload_json);
            INSERT INTO orchestration_v2_projection_provider_threads VALUES('p','codex','{"nativeThreadRef":{"nativeId":"shared"}}');
            """)
        let request = Signal(.codex, "shared", .waiting, run: "managed")
        let feed = JournalFeed(home, source: .codex)
        let imported = await feed.preparePermission(request, hosts: [.t3])
        XCTAssertNotNil(imported.1)
        try database(
            home.t3DB,
            """
            INSERT INTO orchestration_v2_projection_provider_turns VALUES('p','{"nativeTurnRef":{"nativeId":"managed"}}');
            """)
        let managed = await feed.preparePermission(request, hosts: [.t3])
        XCTAssertNil(managed.1)
        XCTAssertFalse(HostedRun.matches(request, home: home, enabled: []))
        XCTAssertFalse(
            HostedRun.matches(Signal(.codex, "other", .completed, run: "managed"), home: home, enabled: [.t3]))
        try writeMixedCodexTurns(home)
        let (events, _) = await feed.tick(discoverNew: true, hosts: [.t3])
        var ledger = Ledger()
        XCTAssertEqual(events.compactMap { ledger.push($0)?.row.signal.run }, ["independent"])
    }

    func testDesignAgentMustMatchTheSessionAndRunInterval() throws {
        let home = try fixture()
        try database(
            home.openDesignData.appendingPathComponent("app.sqlite"),
            """
            CREATE TABLE agent_sessions(conversation_id,agent_id,session_id);
            CREATE TABLE messages(conversation_id,agent_id,role,run_id,started_at,created_at,ended_at,run_status);
            INSERT INTO agent_sessions VALUES ('c','codex','s');
            INSERT INTO messages VALUES ('c','codex','assistant','r',1000,1000,2500,'succeeded');
            """)
        func matches(_ src: Source, _ id: String, _ time: Double) -> Bool {
            HostedRun.matches(
                Signal(src, id, .waiting, at: Date(timeIntervalSince1970: time)), home: home,
                enabled: [.openDesign])
        }
        XCTAssertTrue(matches(.codex, "s", 2))
        XCTAssertFalse(matches(.claude, "s", 2))
        XCTAssertFalse(matches(.codex, "unrelated", 2))
        XCTAssertFalse(matches(.codex, "s", 3))
    }

    func testLatePermissionHookDoesNotReopenAnAnsweredCall() throws {
        for source in [Source.codex, .claude] {
            var ledger = Ledger(), parser = Transcript(source, fileID: "s")
            let id = "private-generic-tool-ID"
            let call: Object =
                source == .codex
                ? ["type": "event_msg", "payload": ["type": "request_permissions", "call_id": id]]
                : [
                    "type": "assistant",
                    "message": ["content": [["type": "tool_use", "name": "ExitPlanMode", "id": id]]],
                ]
            XCTAssertNotNil(ledger.push(try XCTUnwrap(parser.parse(call))))
            let field = source == .codex ? "call_id" : "tool_use_id"
            var raw: Object = ["session_id": "s", "hook_event_name": "PermissionRequest", field: id]
            let delayed = try XCTUnwrap(BridgeEvent.permission(source, raw: raw, environment: [:]))
            let encoded = try JSONEncoder().encode(delayed)
            XCTAssertFalse(String(decoding: encoded, as: UTF8.self).contains(id))
            ledger.push(Signal(source, "s", .working))
            let hook = try XCTUnwrap(JSONDecoder().decode(BridgeEvent.self, from: encoded).signal())
            XCTAssertNil(ledger.push(hook))
            XCTAssertEqual(ledger.active.first?.phase, .working)
            raw[field] = "next"
            let next = try XCTUnwrap(BridgeEvent.permission(source, raw: raw, environment: [:])?.signal())
            XCTAssertNotNil(ledger.push(next))
        }
    }
}
