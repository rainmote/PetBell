import Foundation
import XCTest

@testable import PetBellCore

final class LifecycleTests: XCTestCase {
    func testBaselineReplayAndNewRun() {
        var ledger = Ledger()
        let key = Key(.t3, "t")
        XCTAssertNil(ledger.push(Signal(.t3, "t", .completed, run: "1", baseline: true)))
        XCTAssertNil(ledger.push(Signal(.t3, "t", .working, run: "1")))
        XCTAssertNil(ledger.push(Signal(.t3, "t", .completed, run: "1")))
        XCTAssertEqual(ledger.row(key)?.phase, .completed)
        XCTAssertEqual(ledger.push(Signal(.t3, "t", .completed, run: "2"))?.row.phase, .completed)
        XCTAssertNil(ledger.push(Signal(.t3, "t", .completed, run: "2")))
        XCTAssertTrue(ledger.active.isEmpty)
    }

    func testParallelSessionsAndRepeatQuestion() {
        var l = Ledger()
        for s in [Source.codex, .orca, .t3] {
            XCTAssertNil(l.push(Signal(s, "1", .working, run: "a", label: "Project")))
        }
        let ask = Signal(.codex, "1", .waiting, run: "a")
        XCTAssertEqual(l.push(ask)?.row.label, "Project")
        XCTAssertNil(l.push(ask))
        XCTAssertEqual(l.active.count, 3)
        XCTAssertEqual(l.active.first?.source, .codex)
        XCTAssertNil(l.push(Signal(.codex, "1", .working)))
        XCTAssertEqual(l.push(Signal(.codex, "1", .waiting))?.row.phase, .waiting)
        XCTAssertNil(l.push(Signal(.codex, "1", .cancelled)))
        XCTAssertNil(l.push(Signal(.codex, "1", .completed, run: "a")))
        XCTAssertEqual(l.push(Signal(.t3, "1", .failed))?.row.phase, .failed)
        l.remove(.orca)
        XCTAssertTrue(l.active.isEmpty)
    }

    func testStaleObservationCannotUndoTerminal() {
        var l = Ledger()
        let key = Key(.claude, "c")
        XCTAssertNotNil(l.push(Signal(.claude, "c", .completed, run: "1")))
        XCTAssertNil(l.push(Signal(.claude, "c", .waiting, run: "0", at: Date().addingTimeInterval(-10))))
        XCTAssertEqual(l.row(key)?.phase, .completed)
        l.trim(now: Date().addingTimeInterval(90_000))
        XCTAssertNil(l.row(key))
    }

    func testOrcaBaselineLossAndMissingOutcome() throws {
        var o = OrcaTracker()
        var ledger = Ledger()
        let stamp = Date().timeIntervalSince1970 * 1000
        func sample(_ status: String?, t: Double = 0, truncated: Bool = false) throws -> [Signal] {
            var a = [Object]()
            if let status {
                a = [
                    [
                        "paneKey": "p", "state": status, "agent": "codex", "workspace": "Work",
                        "updatedAt": stamp + t, "lastAssistantMessage": "private",
                    ]
                ]
            }
            let obj: Object = ["ok": true, "result": ["agents": a, "truncated": truncated]]
            return try XCTUnwrap(o.list(try JSONSerialization.data(withJSONObject: obj)))
        }
        XCTAssertNil(o.list(Data("{}".utf8)))
        let baseline = try XCTUnwrap(sample("done").first)
        XCTAssertTrue(baseline.baseline)
        XCTAssertNil(ledger.push(baseline))
        XCTAssertTrue(try sample("done", t: 1).isEmpty)
        XCTAssertNil(try ledger.push(XCTUnwrap(sample("working", t: 10).first)))
        XCTAssertTrue(o.busy)
        let wait = try XCTUnwrap(sample("blocked", t: 60).first)
        XCTAssertEqual(ledger.push(wait)?.row.label, "Codex · Work")
        XCTAssertTrue(try sample("waiting", t: 100).isEmpty)
        XCTAssertTrue(try sample(nil, truncated: true).isEmpty)
        XCTAssertEqual(try ledger.push(XCTUnwrap(sample("done", t: 300).first))?.row.phase, .ended)
        XCTAssertNil(ledger.push(Signal(.orca, "p", .completed, at: Date().addingTimeInterval(0.4))))
        XCTAssertFalse(o.busy)
        XCTAssertEqual(try sample(nil).first?.phase, .idle)
    }

    func testHostedProvidersOnlyFinishWithTheirMainOrcaAgent() throws {
        for provider in ["gemini", "agy"] {
            var tracker = OrcaTracker()
            var ledger = Ledger()
            func sample(_ state: String, main: String, child: Bool = false) throws -> [Notice] {
                let row: Object = [
                    "paneKey": "pane", "agent": provider, "state": state,
                    "mainAgent": ["state": main, "outcome": "success"],
                ]
                var rows = [row]
                if child {
                    rows.append(["paneKey": "child", "isSubagent": true, "agent": provider, "state": "done"])
                }
                let payload: Object = ["ok": true, "result": ["agents": rows]]
                let events = try XCTUnwrap(tracker.list(try JSONSerialization.data(withJSONObject: payload)))
                return events.compactMap { ledger.push($0) }
            }
            XCTAssertTrue(try sample("working", main: "working").isEmpty)
            XCTAssertTrue(try sample("done", main: "working", child: true).isEmpty)
            XCTAssertEqual(ledger.active.map(\.id), [Key(.orca, "pane")])
            XCTAssertEqual(try sample("done", main: "done").map(\.row.source), [.orca])
            XCTAssertTrue(try sample("done", main: "done").isEmpty)
        }
    }

    func testOrcaKnownOutcomes() {
        let supported: [String: Phase] = [
            "success": .completed, "failure": .failed, "interruption": .cancelled,
            "superseded": .cancelled, "cancellation": .cancelled, "unconfirmed": .ended,
        ]
        for (text, phase) in supported {
            XCTAssertEqual(BridgeEvent(.orca, key: "p", state: "done", outcome: text).signal()?.phase, phase)
        }
        XCTAssertNil(BridgeEvent(.orca, key: "p", state: "alien").signal())
    }
}

final class T3Tests: XCTestCase {
    func testGoogleProviderCompletionBelongsToT3AndOnlyTheParentAlerts() throws {
        for provider in ["gemini", "agy"] {
            var ledger = Ledger()
            var row: Object = [
                "id": "parent", "status": "completed", "latestRunId": "r", "provider": provider,
                "runningSubagentCount": 1,
            ]
            let pending = try XCTUnwrap(T3Tracker.decode(row, baseline: false))
            XCTAssertEqual(pending.phase, .working)
            XCTAssertNil(ledger.push(pending))
            row["runningSubagentCount"] = 0
            var child = row
            child["id"] = "worker"
            child["lineage"] = ["relationshipToParent": "subagent"]
            XCTAssertNil(ledger.push(try XCTUnwrap(T3Tracker.decode(child, baseline: false))))
            let done = try XCTUnwrap(T3Tracker.decode(row, baseline: false))
            XCTAssertEqual(ledger.push(done)?.row.id, Key(.t3, "parent"))
            XCTAssertNil(ledger.push(done))
        }
    }

    func testMessageReplyQuestionStaysVisibleOnceUntilAnswered() throws {
        let now = Date()
        var tracker = T3Tracker()
        var ledger = Ledger()
        var row: Object = [
            "id": "t3-question", "activeRunId": "r", "latestRunId": "r",
            "status": "running", "activityRunStatus": "running",
        ]
        let snapshot = tracker.consume(["kind": "snapshot", "snapshot": ["threads": [row]]], at: now)
        XCTAssertNil(ledger.push(try XCTUnwrap(snapshot.first), now: now))
        _ = tracker.consume(["kind": "synchronized"], at: now)
        func update(_ thread: Object) throws -> Notice? {
            let events = tracker.consume(["kind": "thread.updated", "thread": thread], at: now)
            return ledger.push(try XCTUnwrap(events.first), now: now)
        }
        row["pendingRuntimeRequest"] =
            [
                "id": "ask-1", "kind": "user_input", "createdAt": now.timeIntervalSince1970, "blocking": false,
            ] as Object
        let waiting = try XCTUnwrap(update(row))
        XCTAssertEqual(waiting.row.phase, .waiting)
        XCTAssertEqual(waiting.row.signal.detail, "等你回答")
        XCTAssertNil(try update(row))
        let refresh = tracker.consume(["kind": "snapshot", "snapshot": ["threads": [row]]], at: now)
        XCTAssertNil(ledger.push(try XCTUnwrap(refresh.first), now: now))
        XCTAssertEqual(ledger.active.first?.phase, .waiting)
        row.removeValue(forKey: "pendingRuntimeRequest")
        XCTAssertNil(try update(row))
        XCTAssertEqual(ledger.active.first?.phase, .working)
        row.removeValue(forKey: "activeRunId")
        row.removeValue(forKey: "activityRunStatus")
        row["status"] = "completed"
        XCTAssertEqual(try update(row)?.row.phase, .completed)
        XCTAssertNil(try update(row))
        XCTAssertTrue(ledger.active.isEmpty)
    }

    func testMessageReplyQuestionKeepsSourceFiltersAndSilentBaseline() throws {
        var row: Object = [
            "id": "abc", "status": "running", "activeRunId": "1",
            "pendingRuntimeRequest": ["kind": "user_input", "blocking": false] as Object,
        ]
        var tracker = T3Tracker()
        let snapshot = tracker.consume(["kind": "snapshot", "snapshot": ["threads": [row]]])
        let initial = try XCTUnwrap(snapshot.first)
        XCTAssertTrue(initial.baseline)
        XCTAssertEqual(initial.phase, .waiting)
        var ledger = Ledger()
        XCTAssertNil(ledger.push(initial))
        XCTAssertEqual(ledger.active.first?.phase, .waiting)
        row["archivedAt"] = "2026-01-01T00:00:00Z"
        XCTAssertEqual(T3Tracker.decode(row, baseline: false)?.phase, .idle)
        row.removeValue(forKey: "archivedAt")
        row["lineage"] = ["relationshipToParent": "subagent"]
        XCTAssertEqual(T3Tracker.decode(row, baseline: false)?.phase, .idle)
        row.removeValue(forKey: "lineage")
        row["pendingRuntimeRequest"] = ["kind": "unknown", "blocking": false] as Object
        XCTAssertEqual(T3Tracker.decode(row, baseline: false)?.phase, .working)
    }

    func testSnapshotWaitingAndRemoval() {
        var tracker = T3Tracker()
        var row: Object = ["id": "abc", "status": "running", "title": "  Alpha   build \n", "activeRunId": "1"]
        let baseline = tracker.consume(["kind": "snapshot", "snapshot": ["threads": [row]]])
        XCTAssertEqual(baseline.first?.conversation, "Alpha build")
        XCTAssertEqual(baseline.first?.label, "")
        XCTAssertEqual(baseline.first?.baseline, true)
        _ = tracker.consume(["kind": "synchronized"])
        row["pendingRuntimeRequest"] = ["kind": "user_input", "blocking": true] as Object
        let question = tracker.consume(["kind": "thread.updated", "thread": row])
        XCTAssertEqual(question.first?.phase, .waiting)
        XCTAssertEqual(question.first?.detail, "等你回答")
        XCTAssertEqual(question.first?.baseline, false)
        row["pendingRuntimeRequest"] = ["blocking": false]
        XCTAssertEqual(T3Tracker.decode(row, baseline: false)?.phase, .working)
        XCTAssertEqual(
            tracker.consume(["kind": "snapshot", "snapshot": ["threads": [Object]()]]).first?.phase, .idle)
    }

    func testTerminalIsOnlyForMainForegroundRun() {
        let row: Object = ["id": "abc", "latestRunId": "run", "status": "completed"]
        func phase(_ overlay: Object) -> Phase? {
            T3Tracker.decode(row.merging(overlay) { _, new in new }, baseline: false)?.phase
        }
        XCTAssertEqual(phase([:]), .completed)
        XCTAssertEqual(phase(["runningSubagentCount": 1]), .working)
        XCTAssertEqual(phase(["pendingBackgroundTasks": ["id"]]), .working)
        XCTAssertEqual(phase(["activeRunId": "nested"]), .working)
        XCTAssertEqual(phase(["blockedOnThreadWait": true]), .working)
        XCTAssertEqual(phase(["latestRunBackgroundWake": true]), .idle)
        XCTAssertEqual(phase(["latestRunQuiet": true]), .idle)
        XCTAssertEqual(phase(["archivedAt": "2025-12-25"]), .idle)
        XCTAssertEqual(phase(["lineage": ["relationshipToParent": "subagent"]]), .idle)
        XCTAssertEqual(phase(["status": "failed"]), .failed)
        XCTAssertEqual(phase(["status": "interrupted"]), .cancelled)
    }

    func testLoopbackOnly() {
        for origin in ["http://127.0.0.1:3773", "http://localhost:1234", "http://[::1]:5234/"] {
            XCTAssertNotNil(T3Live.loopback(["origin": origin, "pid": getpid()]), origin)
        }
        for origin in [
            "https://example.org:8080", "http://127.0.0.1.invalid:123", "http://127.0.0.1:4/p",
            "http://127.0.0.1:3?redirect=1", "http://user@127.0.0.1:3", "http://localhost:0",
            "file:///tmp/status.sqlite",
        ] {
            XCTAssertNil(T3Live.loopback(["origin": origin]), origin)
        }
        XCTAssertNil(T3Live.loopback(["origin": "http://localhost:3141", "pid": Int32(-1)]))
    }
}

final class TranscriptTests: XCTestCase {
    func testCodexQuestionConfirmationAndContinuation() {
        var reader = Transcript(.codex, fileID: "rollout")
        func item(_ kind: String, _ payload: Object) -> Signal? {
            reader.parse(["type": kind, "payload": payload])
        }
        _ = item(
            "session_meta", ["id": "s", "source": "vscode", "originator": "Codex Desktop", "cwd": "/example/a/b"])
        XCTAssertEqual(reader.key, "s")
        XCTAssertEqual(reader.label, "b")
        XCTAssertEqual(item("event_msg", ["type": "task_started", "turn_id": "r"])?.phase, .working)
        let ask = item(
            "response_item",
            ["type": "function_call", "name": "functions.request_user_input_async", "call_id": "a"])
        XCTAssertEqual(ask?.phase, .waiting)
        XCTAssertEqual(ask?.detail, "等你回答")
        XCTAssertNil(item("response_item", ["type": "function_call_output", "output": "{}", "call_id": "a"]))
        XCTAssertNil(item("response_item", ["type": "function_call_output", "call_id": "other"]))
        XCTAssertEqual(
            item(
                "response_item",
                ["type": "message", "role": "user", "content": [["text": "<send_user_message_question_reply>ok"]]])?
                .phase, .working)
        XCTAssertEqual(
            item("response_item", ["type": "function_call", "name": "request_user_input", "call_id": "b"])?.phase,
            .waiting)
        XCTAssertEqual(item("response_item", ["type": "function_call_output", "call_id": "b"])?.phase, .working)
        XCTAssertEqual(item("event_msg", ["type": "task_complete", "turn_id": "r"])?.phase, .completed)
        XCTAssertNil(item("event_msg", ["type": "token_count"]))
    }

    func testSkipEmbeddedAndSidechain() {
        for origin in ["T3 Code", "t3code-nightly", "orca_desktop", "Orca"] {
            var reader = Transcript(.codex, fileID: "rollout-1")
            reader.parse(["type": "session_meta", "payload": ["id": "session", "originator": origin]])
            XCTAssertEqual(reader.key, "session")
            XCTAssertTrue(reader.ignored)
            XCTAssertNil(reader.parse(["type": "event_msg", "payload": ["type": "task_complete"]]))
        }
        var reader = Transcript(.codex, fileID: "child")
        reader.parse(["type": "session_meta", "payload": ["source": ["subagent": ["spawn": true]]]])
        XCTAssertTrue(reader.ignored)
        var claude = Transcript(.claude, fileID: "c")
        XCTAssertNil(
            claude.parse(["type": "assistant", "isSidechain": true, "message": ["stop_reason": "end_turn"]]))
        XCTAssertEqual(claude.parse(["type": "user", "uuid": "u"])?.phase, .working)
    }

    func testCodexNeverPolicyAndAborted() {
        var r = Transcript(.codex, fileID: "a")
        r.parse(["type": "event_msg", "payload": ["type": "task_started", "turn_id": "t"]])
        let call: Object = [
            "type": "response_item",
            "payload": [
                "type": "function_call", "name": "exec_command",
                "arguments": #"{"sandbox_permissions":"require_escalated"}"#,
            ],
        ]
        r.parse(["type": "turn_context", "payload": ["approval_policy": "never"]])
        XCTAssertNil(r.parse(call))
        r.parse(["type": "turn_context", "payload": ["approval_policy": "on-request"]])
        XCTAssertEqual(r.parse(call)?.phase, .waiting)
        XCTAssertNil(r.parse(["type": "event_msg", "payload": ["type": "task_complete", "turn_id": "obsolete"]]))
        XCTAssertEqual(
            r.parse(["type": "event_msg", "payload": ["type": "turn_aborted", "turn_id": "t"]])?.phase, .cancelled)
    }

    func testClaudeTurnsAndToolUse() {
        var r = Transcript(.claude, fileID: "c")
        let a = r.parse(["type": "user", "uuid": "u", "cwd": "/tmp/f", "sessionId": "c"])
        XCTAssertEqual(a?.phase, .working)
        XCTAssertEqual(
            r.parse([
                "type": "assistant", "message": ["content": [["type": "tool_use", "name": "AskUserQuestion"]]],
            ])?.phase, .waiting)
        XCTAssertEqual(
            r.parse(["type": "user", "message": ["content": [["type": "tool_result"]]]])?.phase, .working)
        XCTAssertEqual(r.parse(["type": "assistant", "message": ["stop_reason": "end_turn"]])?.phase, .completed)
        XCTAssertNil(r.parse(["type": "system", "subtype": "stop_hook_summary"]))
        XCTAssertEqual(r.parse(["type": "user", "uuid": "v"])?.run, "v")
        XCTAssertEqual(r.parse(["type": "assistant", "isApiErrorMessage": true])?.phase, .failed)
    }
}

final class LocalLinkTests: XCTestCase {
    func testTargetsAndQueryRejection() {
        let id = UUID().uuidString.lowercased(), env = UUID().uuidString.lowercased()
        XCTAssertEqual(LocalLink.thread(Key(.codex, id))?.absoluteString, "codex://threads/" + id)
        XCTAssertEqual(
            LocalLink.thread(Key(.t3, "mcp:" + id), t3Environment: env + "\n")?.absoluteString,
            "t3code://threads/" + env + "/mcp%3A" + id)
        XCTAssertNil(LocalLink.thread(Key(.t3, id), t3Environment: nil))
        XCTAssertNil(LocalLink.thread(Key(.t3, id + "?prompt=test"), t3Environment: env))
        XCTAssertNil(LocalLink.thread(Key(.t3, "../new"), t3Environment: env))
        XCTAssertNil(LocalLink.thread(Key(.codex, "new")))
        XCTAssertNil(LocalLink.thread(Key(.orca, id)))
    }
}
