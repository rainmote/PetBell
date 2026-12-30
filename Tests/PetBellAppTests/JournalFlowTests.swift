#if DEBUG
    import Foundation
    import PetBellCore
    import SQLite3
    import XCTest
    @testable import PetBell

    final class JournalFlowTests: XCTestCase {
        @MainActor func testDesktopCompletionsAreIndependentOfHostAndRespectSourceSwitches() async throws {
            let model = PetModel(preview: true)
            defer { model.stop() }
            model.enabled = [.gemini, .antigravity, .orca]
            model.quiet = false
            model.sounds = false
            model.finishAlerts = true
            let events = model.enabled.map { Signal($0, "same", .completed, run: "one") }
            model.accept(events + events)
            try await Task.sleep(for: .milliseconds(750))
            XCTAssertEqual(Set(model.recent.map(\.row.source)), [.gemini, .antigravity, .orca])
            XCTAssertEqual(model.recent.count, 3)
            XCTAssertEqual(model.unread.count, 3)
            model.accept([Signal(.gemini, "next", .completed), Signal(.antigravity, "next", .completed)])
            model.toggle(.gemini, false)
            model.toggle(.antigravity, false)
            model.accept([Signal(.orca, "next", .completed)])
            try await Task.sleep(for: .milliseconds(750))
            XCTAssertEqual(model.recent.filter { $0.row.id.session == "next" }.map(\.row.source), [.orca])
        }

        @MainActor func testOrcaSubmissionArrivesWhileCodexCompletionIsQueued() async throws {
            let fm = FileManager.default
            let root = fm.temporaryDirectory.appendingPathComponent("petbell-flow-\(UUID())")
            let home = Home(root: root, env: [:])
            let model = PetModel(home: home, preview: true)
            model.startTestJournals()
            defer {
                model.stop()
                try? fm.removeItem(at: root)
            }
            // Enable the ownership lookup without launching a real Orca poller.
            model.enabled.insert(.orca)
            model.accept([
                Signal(.codex, "shared", .completed, run: "host"),
                Signal(.orca, "pane", .completed),
                Signal(.codex, "direct", .completed, run: "host"),
            ])
            let file = root.appendingPathComponent("Library/Application Support/orca/agent-session-domain.db")
            try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            var db: OpaquePointer?
            XCTAssertEqual(sqlite3_open(file.path, &db), SQLITE_OK)
            defer { sqlite3_close(db) }
            let sql = """
                CREATE TABLE journal_submission_attempts(codex_thread_id, codex_turn_id);
                INSERT INTO journal_submission_attempts VALUES ('shared','host');
                """
            XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK)
            try await Task.sleep(for: .milliseconds(750))
            XCTAssertEqual(Set(model.recent.map(\.row.id)), [Key(.codex, "direct"), Key(.orca, "pane")])
            XCTAssertEqual(model.unread.count, 2)
        }

        @MainActor func testWatcherToBalloonAndHookDeduplication() async throws {
            let fm = FileManager.default
            let root = fm.temporaryDirectory.appendingPathComponent("petbell-flow-\(UUID())")
            let home = Home(root: root, env: [:])
            let fmt = DateFormatter()
            fmt.locale = Locale(identifier: "en_US_POSIX")
            fmt.dateFormat = "yyyy/MM/dd"
            let codex = home.codex.appendingPathComponent("sessions/" + fmt.string(from: Date()))
            let claude = home.claude.appendingPathComponent("projects/-test")
            for path in [codex, claude] { try fm.createDirectory(at: path, withIntermediateDirectories: true) }
            let model = PetModel(home: home, preview: true, history: HistoryStore(home))
            model.quiet = false
            model.confirmAlerts = true
            model.finishAlerts = true
            model.startTestJournals()
            defer {
                model.stop()
                try? fm.removeItem(at: root)
            }
            @MainActor func wait(_ description: String, for check: () -> Bool) async throws {
                let start = Date()
                while !check() && Date().timeIntervalSince(start) < 5 {
                    try await Task.sleep(nanoseconds: 20_000_000)
                }
                let elapsed = Int(Date().timeIntervalSince(start) * 1000)
                print("PetBell flow \(description) \(elapsed) ms")
                XCTAssertTrue(check(), description)
            }
            func line(_ type: String, _ payload: Object) throws -> Data {
                var data = try JSONSerialization.data(
                    withJSONObject: [
                        "timestamp": Date().timeIntervalSince1970,
                        "type": type, "payload": payload,
                    ] as Object)
                data.append(10)
                return data
            }
            try await wait("startup") {
                model.links[.codex] != nil && model.links[.claude] != nil
                    && fm.fileExists(atPath: home.inbox.appendingPathComponent(".listening").path)
            }
            XCTAssertEqual(model.activeFeedSources, [.codex, .claude])
            XCTAssertTrue(model.checkingInbox)
            let file = codex.appendingPathComponent("rollout-test.jsonl")
            let names = home.codex.appendingPathComponent("session_index.jsonl")
            try Data("{\"id\":\"direct\",\"thread_name\":\"Check output\"}\n".utf8).write(to: names)
            let meta = try line(
                "session_meta", ["id": "direct", "originator": "Codex Desktop", "cwd": "/tmp/Fixture"])
            let start = try line("event_msg", ["type": "task_started", "turn_id": "1"])
            try (meta + start).write(to: file, options: .atomic)
            try await wait("codex-start") { model.workingCount == 1 }
            XCTAssertEqual(model.running.first?.conversation, "Check output")
            let out = try FileHandle(forWritingTo: file)
            defer { try? out.close() }
            try out.seekToEnd()
            try out.write(
                contentsOf: line(
                    "response_item", ["type": "function_call", "call_id": "ask", "name": "request_user_input"]))
            try await wait("codex-question") { model.balloon?.phase == .waiting }
            try BridgeEvent(.codex, key: "direct", state: "waiting", run: "1").enqueue(home: home)
            try await wait("permission-hook") { model.lastHook[.codex] != nil }
            XCTAssertEqual(model.balloon?.sub, "Check output")
            XCTAssertEqual(model.balloon?.project, "Fixture")
            let waitID = model.balloon?.id
            try Data("{\"id\":\"direct\",\"thread_name\":\"Revised name\"}\n".utf8).write(
                to: names, options: .atomic)
            model.rescanJournals()
            try await wait("renamed-while-waiting") { model.balloon?.sub == "Revised name" }
            XCTAssertEqual(model.balloon?.id, waitID)
            XCTAssertEqual(model.recent.count, 1)
            try out.write(contentsOf: line("response_item", ["type": "function_call_output", "call_id": "ask"]))
            try await wait("codex-resume") { model.workingCount == 1 && model.balloon == nil }
            try out.write(contentsOf: line("event_msg", ["type": "task_complete", "turn_id": "1"]))
            try await wait("codex-done") { model.balloon?.phase == .completed }
            XCTAssertEqual(model.balloon?.sub, "Revised name")
            XCTAssertEqual(model.glance().done.first?.row.conversation, "Revised name")
            model.hideCurrent(ack: true)
            XCTAssertEqual(model.recent.count, 2)
            let other = claude.appendingPathComponent("task.jsonl")
            let row: Object = [
                "type": "user", "uuid": "input", "sessionId": "test", "timestamp": Date().timeIntervalSince1970,
            ]
            try (JSONSerialization.data(withJSONObject: row) + Data([10])).write(to: other)
            try await wait("claude-start") { model.workingCount == 1 }
            let otherHandle = try FileHandle(forWritingTo: other)
            defer { try? otherHandle.close() }
            try otherHandle.seekToEnd()
            let end: Object = [
                "type": "assistant", "sessionId": "test", "timestamp": Date().timeIntervalSince1970,
                "message": ["stop_reason": "end_turn"],
            ]
            try otherHandle.write(contentsOf: JSONSerialization.data(withJSONObject: end) + Data([10]))
            try await wait("claude-done") {
                model.balloon?.phase == .completed && model.balloon?.source == .claude
            }
            let completion = try XCTUnwrap(model.balloon?.noticeID)
            var followUp = row
            followUp["uuid"] = "next-input"
            followUp["timestamp"] = Date().timeIntervalSince1970
            try otherHandle.write(contentsOf: JSONSerialization.data(withJSONObject: followUp) + Data([10]))
            try await wait("claude-continue") { model.workingCount == 1 && model.balloon == nil }
            XCTAssertFalse(model.unread.contains(completion))
            XCTAssertEqual(model.glance().done.map(\.row.source), [.codex])
            XCTAssertEqual(model.recent.count, 3)
            model.toggle(.claude, false)
            XCTAssertTrue(model.checkingInbox)
            model.toggle(.codex, false)
            XCTAssertTrue(model.running.isEmpty)
            XCTAssertTrue(model.activeFeedSources.isEmpty)
            XCTAssertFalse(model.checkingInbox)
            XCTAssertFalse(fm.fileExists(atPath: home.inbox.appendingPathComponent(".listening").path))
            try out.write(contentsOf: line("event_msg", ["type": "task_started", "turn_id": "2"]))
            try await Task.sleep(nanoseconds: 350_000_000)
            XCTAssertFalse(model.running.contains(where: { $0.source == .codex }))
            model.toggle(.codex, true)
            try await wait("cold-reconnect") {
                model.workingCount == 1
                    && fm.fileExists(atPath: home.inbox.appendingPathComponent(".listening").path)
            }
            XCTAssertEqual(model.activeFeedSources, [.codex])
            XCTAssertTrue(model.checkingInbox)
            XCTAssertEqual(model.recent.count, 3)
            model.stop()
            XCTAssertTrue(model.activeFeedSources.isEmpty)
            XCTAssertFalse(model.checkingInbox)
            XCTAssertFalse(fm.fileExists(atPath: home.inbox.appendingPathComponent(".listening").path))
        }

        @MainActor func testSharedInboxDoesNotReplayHooksFromDisabledInterval() async throws {
            let fm = FileManager.default
            let root = fm.temporaryDirectory.appendingPathComponent("petbell-flow-\(UUID())")
            let home = Home(root: root, env: [:])
            let model = PetModel(home: home, preview: true)
            defer {
                model.stop()
                try? fm.removeItem(at: root)
            }
            model.startTestJournals()
            let marker = home.inbox.appendingPathComponent(".listening")
            let end = Date().addingTimeInterval(5)
            while !fm.fileExists(atPath: marker.path) && Date() < end {
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertTrue(fm.fileExists(atPath: marker.path))
            model.toggle(.codex, false)
            try BridgeEvent(.codex, key: "disabled", state: "waiting").enqueue(home: home)
            model.toggle(.codex, true)
            try BridgeEvent(.codex, key: "active", state: "waiting").enqueue(home: home)
            while !model.waiting.contains(where: { $0.id.session == "active" }) && Date() < end {
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertEqual(model.waiting.map(\.id.session), ["active"])
        }

        @MainActor func testRapidlyTogglingSourcesRetiresOldReaders() async throws {
            let fm = FileManager.default
            let root = fm.temporaryDirectory.appendingPathComponent("petbell-flow-\(UUID())")
            let home = Home(root: root, env: [:])
            let marker = home.inbox.appendingPathComponent(".listening")
            let model = PetModel(home: home, preview: true)
            defer {
                model.stop()
                try? fm.removeItem(at: root)
            }
            model.startTestJournals()
            model.toggle(.codex, false)
            model.toggle(.claude, false)
            for _ in 0..<5 {
                // No actor suspension until Orca is off, so this cannot run a real CLI.
                for source in Source.allCases { model.toggle(source, true) }
                XCTAssertEqual(model.activeFeedSources, Set(Source.allCases))
                XCTAssertTrue(model.checkingInbox)
                model.toggle(.orca, false)
                model.toggle(.claude, false)
                model.toggle(.codex, false)
                XCTAssertEqual(model.activeFeedSources, [.openDesign, .t3, .alma, .gemini, .antigravity])
                XCTAssertFalse(model.checkingInbox)
                await Task.yield()
                model.toggle(.gemini, false)
                model.toggle(.antigravity, false)
                model.toggle(.t3, false)
                model.toggle(.openDesign, false)
                model.toggle(.alma, false)
                XCTAssertTrue(model.activeFeedSources.isEmpty)
                XCTAssertNil(model.t3Feed)
            }
            model.snooze(minutes: 1, now: Date().addingTimeInterval(-59.95))
            let end = Date().addingTimeInterval(3)
            while model.quiet && Date() < end { try await Task.sleep(for: .milliseconds(20)) }
            XCTAssertFalse(model.quiet)
            XCTAssertTrue(model.links.values.allSatisfy { $0.state == .disabled })
            XCTAssertTrue(model.lastCheck.isEmpty)
            XCTAssertFalse(fm.fileExists(atPath: marker.path))
        }
    }
#endif
