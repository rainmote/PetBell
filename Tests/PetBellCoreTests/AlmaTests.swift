import CSQLite
import Foundation
import XCTest

@testable import PetBellCore

final class AlmaTests: XCTestCase {
    private let now = Date()
    private let home = Home(
        root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString), env: [:])

    private func frame(_ type: String, _ data: Object) -> Object { ["type": type, "data": data] }
    private func ask(_ id: String) -> Object {
        ["type": "show", "request": ["threadId": "t", "requestId": id, "message": "PRIVATE"]]
    }
    private func resolve(_ id: String) -> Object { ["type": "resolved", "decision": ["requestId": id]] }

    func testIndependentHandoffsAndCompletion() throws {
        var tracker = AlmaThreads(home)
        let start = frame("thread_generating", ["id": "t", "isGenerating": true])
        let turn = try XCTUnwrap(tracker.consume(start, now: now).first)
        XCTAssertEqual(turn.phase, .working)
        XCTAssertEqual(turn.key, Key(.alma, "thread/t"))
        XCTAssertEqual(LocalLink.thread(turn.key)?.absoluteString, "alma://thread/t")
        XCTAssertNil(LocalLink.thread(Key(.alma, "pane/abc")))
        XCTAssertNil(LocalLink.thread(Key(.alma, "thread/x?prompt=bad")))
        XCTAssertNil(LocalLink.thread(Key(.alma, "thread/../new")))
        XCTAssertTrue(tracker.consume(start, now: now).isEmpty)
        let a = tracker.handoff(ask("a"), channel: .approval, since: now, now: now)
        XCTAssertEqual(a.first?.detail, "需要授权")
        XCTAssertTrue(tracker.handoff(ask("a"), channel: .approval, since: now, now: now).isEmpty)
        let b = tracker.handoff(ask("b"), channel: .question, since: now, now: now)
        XCTAssertEqual(b.first?.detail, "等你回答")
        XCTAssertNil(b.first?.conversation)
        XCTAssertTrue(tracker.handoff(resolve("a"), channel: .approval, since: now, now: now).isEmpty)
        let c = tracker.handoff(resolve("b"), channel: .question, since: now, now: now)
        XCTAssertEqual(c.first?.phase, .working)
        let done = tracker.consume(frame("generation_completed", ["threadId": "t"]), now: now)
        XCTAssertEqual(done.first?.phase, .completed)
        XCTAssertEqual(done.first?.run, turn.run)
        XCTAssertTrue(
            tracker.consume(frame("thread_generating", ["id": "t", "isGenerating": false]), now: now).isEmpty)
        XCTAssertNotEqual(tracker.consume(start, now: now).first?.run, turn.run)
        var ledger = Ledger()
        let notes = ([turn] + a + b + c + done).compactMap { ledger.push($0) }
        XCTAssertEqual(notes.map(\.row.phase), [.waiting, .completed])
    }

    func testReplayResetErrorAndCancel() throws {
        var tracker = AlmaThreads(home)
        let replay = tracker.handoff(ask("tool-approval-1000-test"), channel: .approval, since: now, now: now)
        XCTAssertEqual(replay.first?.baseline, true)
        XCTAssertTrue(tracker.consume(frame("generating_snapshot", ["ids": ["t"]]), now: now).isEmpty)
        let reset = frame("thread_generating", ["id": "t", "isGenerating": false, "reason": "reset"])
        XCTAssertEqual(tracker.consume(reset, now: now).first?.phase, .idle)
        XCTAssertTrue(
            tracker.handoff(resolve("tool-approval-1000-test"), channel: .approval, since: now, now: now).isEmpty)
        let snapshot = frame("generating_snapshot", ["ids": ["t"]])
        let live = try XCTUnwrap(tracker.consume(snapshot, now: now).first)
        XCTAssertTrue(live.baseline)
        let end = tracker.consume(frame("thread_generating", ["id": "t", "isGenerating": false]), now: now)
        let error = tracker.consume(frame("generation_error", ["threadId": "t"]), now: now)
        XCTAssertEqual(end.first?.phase, .ended)
        XCTAssertEqual(error.first?.phase, .failed)
        XCTAssertEqual(error.first?.run, live.run)
        _ = tracker.consume(snapshot, now: now)
        XCTAssertEqual(
            tracker.consume(frame("generation_stopped", ["threadId": "t"]), now: now).first?.phase, .cancelled)
        XCTAssertTrue(tracker.disconnected(.threads, now: now).isEmpty)
    }

    func testOnlyExplicitNamesAndNoDatabaseCreation() throws {
        try FileManager.default.createDirectory(at: home.alma, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home.root) }
        var tracker = AlmaThreads(home)
        let url = home.alma.appendingPathComponent("chat_threads.db")
        let snapshot = frame("generating_snapshot", ["ids": ["t"]])
        _ = tracker.consume(snapshot, now: now)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        let sql = """
            CREATE TABLE chat_threads(id,title,workspace_id,is_incognito);
            CREATE TABLE workspaces(id,name);
            INSERT INTO chat_threads VALUES ('t','Talk','p',0),('hidden','SECRET','p',1);
            INSERT INTO workspaces VALUES ('p','Project');
            """
        XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK)
        let update = tracker.consume(frame("thread_updated", ["id": "t"]), now: now)
        XCTAssertEqual(update.first?.conversation, "Talk")
        XCTAssertEqual(update.first?.label, "Project")
        XCTAssertEqual(update.first?.namesOnly, true)
        let privateTurn = tracker.consume(
            frame("thread_generating", ["id": "hidden", "isGenerating": true]), now: now)
        XCTAssertNil(privateTurn.first?.conversation)
    }

    private func snapshot(
        _ status: String, _ session: String = "one", kind: String = "ask", agent: String = "codex"
    ) -> Object {
        let pane: Object = [
            "pane_id": "p", "workspace_id": "w", "tab_id": "tab", "agent": agent, "agent_status": status,
            "blocked_kind": kind, "agent_session": ["agent": agent, "value": session, "kind": "id"],
            "terminal_title_stripped": "PRIVATE", "turn_title": "PRIVATE",
        ]
        return [
            "type": "snapshot",
            "snapshot": [
                "panes": [pane], "workspaces": [["workspace_id": "w", "label": "Space"]],
                "tabs": [["tab_id": "tab", "label": "Tab"]],
            ] as Object,
        ]
    }

    func testHostedGoogleToolsKeepOnlyTheMainAlmaCompletion() throws {
        for provider in ["gemini", "agy"] {
            var tracker = AlmaPanes()
            var ledger = Ledger()
            let events =
                tracker.consume(snapshot("working", agent: provider), now: now)
                + tracker.consume(snapshot("done", agent: provider), now: now)
                + tracker.consume(snapshot("done", agent: provider), now: now)
            XCTAssertEqual(events.compactMap { ledger.push($0)?.row.source }, [.alma])
        }
        var tracker = AlmaThreads(home)
        _ = tracker.consume(frame("thread_generating", ["id": "t", "isGenerating": true]), now: now)
        for marker: Object in [["isSubagent": true], ["subagentId": "child"]] {
            var data = marker
            data["threadId"] = "t"
            XCTAssertTrue(tracker.consume(frame("generation_completed", data), now: now).isEmpty)
        }
        let main = tracker.consume(frame("generation_completed", ["threadId": "t"]), now: now)
        XCTAssertEqual(main.first?.key, Key(.alma, "thread/t"))
        XCTAssertEqual(main.first?.phase, .completed)
    }

    func testHerdrSessionOwnershipAndDeltas() throws {
        var tracker = AlmaPanes()
        let cold = try XCTUnwrap(tracker.consume(snapshot("done"), now: now).first)
        XCTAssertTrue(cold.baseline)
        XCTAssertEqual(tracker.owned, [Key(.codex, "one")])
        let work = try XCTUnwrap(tracker.consume(snapshot("working"), now: now).first)
        XCTAssertEqual(work.key, Key(.alma, "pane/p"))
        XCTAssertEqual(work.label, "Space")
        XCTAssertEqual(work.conversation, "Tab")
        XCTAssertNotEqual(work.run, cold.run)
        let wait = tracker.consume(snapshot("blocked"), now: now)
        XCTAssertEqual(wait.first?.detail, "等你回答")
        XCTAssertEqual(wait.first?.run, work.run)
        XCTAssertFalse(try XCTUnwrap(wait.first).baseline)
        XCTAssertTrue(tracker.consume(snapshot("blocked"), now: now).isEmpty)
        XCTAssertTrue(
            tracker.consume(["type": "status", "change": ["pane_id": "p", "to": "blocked"]], now: now).isEmpty)
        let end = try XCTUnwrap(tracker.consume(snapshot("done"), now: now).first)
        XCTAssertEqual(end.phase, .completed)
        XCTAssertFalse(end.baseline)
        let other = try XCTUnwrap(
            tracker.consume(snapshot("blocked", "two", kind: "approve", agent: "claude"), now: now).first)
        XCTAssertEqual(tracker.owned, [Key(.claude, "two")])
        XCTAssertEqual(other.detail, "需要授权")
        XCTAssertTrue(other.replacesSession)
        XCTAssertNotEqual(other.run, work.run)
        let offline = tracker.consume(["type": "herdr", "online": false], now: now)
        XCTAssertEqual(offline.first?.phase, .idle)
        XCTAssertTrue(tracker.owned.isEmpty)
        XCTAssertTrue(try XCTUnwrap(tracker.consume(snapshot("blocked"), now: now).first).baseline)
        XCTAssertEqual(tracker.consume(snapshot("blocked", kind: "usage_limit"), now: now).first?.phase, .failed)
    }

    func testHooksAndOrdinaryCLIStaySeparate() throws {
        let input: Object = ["hook_event_name": "PermissionRequest", "session_id": "s"]
        for source in [Source.codex, .claude] {
            for env in [["ALMA_THREAD_ID": "t"], ["ALMA_TURN_FILE": "f"], ["CLAUDE_CODE_ENTRYPOINT": "Alma"]] {
                XCTAssertNil(BridgeEvent.permission(source, raw: input, environment: env))
            }
            XCTAssertNotNil(BridgeEvent.permission(source, raw: input, environment: [:]))
        }
        XCTAssertFalse(Transcript.managed("@agentclientprotocol/codex-acp"))
        XCTAssertFalse(Transcript.managed("codex_cli_rs"))
        XCTAssertTrue(Transcript.managed("Alma Desktop"))
        XCTAssertTrue(Transcript.managed("herdr-core"))
        // XCTest can itself be launched from Alma, Orca or an independent terminal.
        // The test runner must inherit the host of its launcher.
        XCTAssertEqual(CLIHost.owner(of: getpid()), CLIHost.owner(of: getppid()))
        XCTAssertNil(CLIHost.identify("/usr/bin/xctest"))
        try FileManager.default.createDirectory(at: home.alma, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home.root) }
        let file = home.alma.appendingPathComponent("native-server-23001.pid")
        try Data("\(getpid())\n".utf8).write(to: file)
        XCTAssertNil(AlmaHost.find(home))
    }

    func testClaudeRegistryCanClaimAnUnmarkedTranscriptAndOldRelay() async throws {
        let fm = FileManager.default
        let project = home.claude.appendingPathComponent("projects/example")
        let sessions = home.claude.appendingPathComponent("sessions")
        for dir in [project, sessions] { try fm.createDirectory(at: dir, withIntermediateDirectories: true) }
        defer { try? fm.removeItem(at: home.root) }
        let feed = JournalFeed(home, source: .claude)
        let row = #"{"sessionId":"s","type":"user","uuid":"first"}"# + "\n"
        try Data(row.utf8).write(to: project.appendingPathComponent("s.jsonl"))
        let first = await feed.tick()
        XCTAssertEqual(first.0.first?.phase, .working)
        let record = #"{"sessionId":"s","status":"waiting","entrypoint":"alma"}"#
        try Data(record.utf8).write(to: sessions.appendingPathComponent("s.json"))
        let update = await feed.tick()
        XCTAssertEqual(update.0.map(\.phase), [.idle])
        let hook = await feed.permission(Signal(.claude, "s", .waiting))
        XCTAssertNil(hook)
        let independent = await feed.permission(Signal(.claude, "direct", .waiting))
        XCTAssertNotNil(independent)
    }

    func testHerdrTemporarilyMissingSessionAndPaneRemoval() throws {
        var tracker = AlmaPanes()
        _ = tracker.consume(snapshot("working"), now: now)
        let partial: Object = ["pane_id": "p", "agent": "codex", "agent_status": "blocked"]
        let update = tracker.consume(["type": "snapshot", "snapshot": ["panes": [partial]]], now: now)
        XCTAssertEqual(update.first?.phase, .waiting)
        XCTAssertEqual(tracker.owned, [Key(.codex, "one")])
        let removed = tracker.consume(["type": "snapshot", "snapshot": ["panes": [Object]()]], now: now)
        XCTAssertEqual(removed.first?.phase, .idle)
        XCTAssertTrue(tracker.owned.isEmpty)
    }
}
