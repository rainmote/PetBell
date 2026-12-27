import CSQLite
import Foundation
import XCTest

@testable import PetBellCore

final class OpenDesignTests: XCTestCase {
    private var db: OpaquePointer?
    private var root: URL!
    private var home: Home!
    private var file: URL { home.openDesignData.appendingPathComponent("app.sqlite") }
    private var now: Date { Date(timeIntervalSince1970: 1_800_000_010) }
    private let run = UUID().uuidString
    private let next = UUID().uuidString
    func sql(_ text: String, file: StaticString = #filePath, line: UInt = #line) throws {
        guard sqlite3_exec(db, text, nil, nil, nil) == SQLITE_OK else {
            XCTFail(String(cString: sqlite3_errmsg(db)), file: file, line: line)
            throw CocoaError(.fileReadCorruptFile)
        }
    }
    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(
            "petbell-design-" + UUID().uuidString, isDirectory: true)
        home = Home(root: root, env: [:])
        try FileManager.default.createDirectory(at: home.openDesignData, withIntermediateDirectories: true)
        XCTAssertEqual(sqlite3_open(file.path, &db), SQLITE_OK)
        try sql(
            """
            PRAGMA journal_mode=WAL;
            CREATE TABLE projects(id TEXT PRIMARY KEY,name TEXT);
            CREATE TABLE conversations(id TEXT PRIMARY KEY,project_id TEXT);
            CREATE TABLE messages(id TEXT PRIMARY KEY,conversation_id TEXT,role TEXT,content TEXT,run_id TEXT,
              run_status TEXT,position INTEGER,created_at INTEGER,started_at INTEGER,ended_at INTEGER);
            CREATE TABLE strategy_task_executions(task_execution_id TEXT PRIMARY KEY,latest_run_id TEXT,outcome TEXT);
            CREATE TABLE strategy_task_runs(task_execution_id TEXT,run_id TEXT PRIMARY KEY,settlement_reason TEXT);
            INSERT INTO projects VALUES ('p','花园  改版');
            INSERT INTO conversations VALUES ('c','p');
            INSERT INTO messages VALUES ('m','c','assistant','secret-content','\(run)','queued',1,1800000000000,1800000000000,NULL);
            INSERT INTO strategy_task_executions VALUES ('one','\(run)','running');
            INSERT INTO strategy_task_runs VALUES ('one','\(run)',NULL);
            """)
    }
    override func tearDownWithError() throws {
        if let db { sqlite3_close(db) }
        try? FileManager.default.removeItem(at: root)
    }
    private func read() throws -> [Signal] {
        try XCTUnwrap(OpenDesignDatabase.read(file, now: now))
    }
    func testConversationTitleAndProjectAreSeparateAndRenamingIsSilent() throws {
        XCTAssertEqual(try read().first?.conversation, "")
        try sql(
            """
            ALTER TABLE conversations ADD COLUMN title TEXT;
            UPDATE conversations SET title='配色  方案';
            CREATE TABLE routine_runs(id, project_id, conversation_id, status, started_at, agent_run_id, completed_at);
            INSERT INTO routine_runs VALUES('task','p','c','running',1800000000000,NULL,NULL);
            """)
        var tracker = OpenDesignTracker()
        let before = tracker.batch(try read(), now: now)
        XCTAssertEqual(before.count, 2)
        XCTAssertTrue(before.allSatisfy { $0.label == "花园 改版" && $0.conversation == "配色 方案" })
        var ledger = Ledger()
        for s in before { XCTAssertNil(ledger.push(s, now: now)) }
        try sql("UPDATE conversations SET title='春日主题'")
        let changed = tracker.batch(try read(), now: now)
        XCTAssertEqual(changed.count, 2)
        for s in changed { XCTAssertNil(ledger.push(s, now: now)) }
        XCTAssertTrue(ledger.active.allSatisfy { $0.conversation == "春日主题" })
    }
    func testContinuedStagesAreOneTaskAndOnlyRealCompletionAlerts() async throws {
        let feed = OpenDesignFeed(home)
        let (initial, link) = await feed.tick(appRunning: true, now: now)
        XCTAssertEqual(link.state, .active)
        XCTAssertEqual(initial.map(\.phase), [.working])
        XCTAssertEqual(initial.first?.label, "花园 改版")
        XCTAssertEqual(initial.first?.baseline, true)
        var ledger = Ledger()
        for item in initial { XCTAssertNil(ledger.push(item, now: now)) }
        try sql(
            """
            UPDATE messages SET run_status='succeeded',ended_at=1800000005000;
            UPDATE strategy_task_runs SET settlement_reason='continued';
            """)
        XCTAssertEqual(try read().map(\.phase), [.working])
        try sql(
            """
            INSERT INTO messages VALUES ('n','c','assistant','private text','\(next)','queued',2,1800000005000,1800000005000,NULL);
            UPDATE strategy_task_executions SET latest_run_id='\(next)';
            INSERT INTO strategy_task_runs VALUES ('one','\(next)',NULL);
            """)
        let middle = try read()
        XCTAssertEqual(middle.count, 1)
        XCTAssertEqual(middle.first?.key, initial.first?.key)
        let between = await feed.tick(appRunning: true, force: true, now: now)
        XCTAssertTrue(between.0.isEmpty)
        try sql(
            """
            UPDATE messages SET run_status='succeeded',ended_at=1800000010200 WHERE id='n';
            UPDATE strategy_task_runs SET settlement_reason='ended' WHERE run_id='\(next)';
            UPDATE strategy_task_executions SET outcome='completed';
            """)
        let later = now.addingTimeInterval(1)
        let final = await feed.tick(appRunning: true, force: true, now: later)
        XCTAssertEqual(final.0.map(\.phase), [.completed])
        XCTAssertEqual(final.0.first?.baseline, false)
        XCTAssertEqual(final.0.compactMap { ledger.push($0, now: later) }.count, 1)
        XCTAssertTrue(ledger.active.isEmpty)
        let quiet = await feed.tick(appRunning: true, force: true, now: later)
        XCTAssertTrue(quiet.0.isEmpty)
        await feed.reset()
        let relaunch = await feed.tick(appRunning: true, now: later)
        XCTAssertTrue(relaunch.0.allSatisfy(\.baseline))
    }
    func testSucceededQuestionWaitsUntilAnswerAndNeverReportsSuccess() throws {
        var monitor = OpenDesignTracker()
        _ = monitor.batch(try read(), now: now)
        try sql(
            """
            UPDATE messages SET run_status='succeeded',ended_at=1800000010000;
            UPDATE strategy_task_runs SET settlement_reason='question';
            UPDATE strategy_task_executions SET outcome='completed';
            """)
        let question = monitor.batch(try read(), now: now)
        XCTAssertEqual(question.map(\.phase), [.waiting])
        XCTAssertEqual(question.first?.detail, "等你回答")
        XCTAssertEqual(question.first?.baseline, false)
        XCTAssertTrue(monitor.batch(try read(), now: now).isEmpty)
        try sql(
            "INSERT INTO messages VALUES ('reply','c','user','private answer',NULL,NULL,2,1800000010100,NULL,NULL)"
        )
        XCTAssertEqual(monitor.batch(try read(), now: now.addingTimeInterval(1)).map(\.phase), [.idle])
        XCTAssertTrue(try read().isEmpty)
    }
    func testLegacyQuestionMarkerIsNotExposed() throws {
        try sql(
            """
            DROP TABLE strategy_task_runs;
            DROP TABLE strategy_task_executions;
            UPDATE messages SET run_status='succeeded',ended_at=1800000010000,
            content='<question-form id="choice">{"questions":[{"q":"hidden"}]}</question-form>';
            """)
        let item = try XCTUnwrap(read().first)
        XCTAssertEqual(item.phase, .waiting)
        XCTAssertFalse(String(describing: item).contains("hidden"))
        try sql("UPDATE messages SET content='ordinary result'")
        XCTAssertEqual(try read().first?.phase, .completed)
    }
    func testRunFileSupersedesQueuedMessageAndDoesNotLeakThePrompt() async throws {
        let dir = home.openDesignData.appendingPathComponent("runs/\(run)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let path = dir.appendingPathComponent("state.json")
        func stamp(_ id: String, _ reason: String, _ terminal: Bool) throws {
            let payload: [String: Any] = [
                "id": id, "status": "succeeded", "terminalAt": 1_800_000_010_000 as Int64, "userPrompt": "private",
                "strategyTask": ["terminal": terminal, "settlementReason": reason, "outcome": "completed"],
            ]
            try JSONSerialization.data(withJSONObject: payload).write(to: path, options: .atomic)
        }
        try stamp(UUID().uuidString, "ended", true)
        XCTAssertEqual(try read().first?.phase, .working)
        try stamp(run, "continued", false)
        let feed = OpenDesignFeed(home)
        let first = await feed.tick(appRunning: true, now: now)
        XCTAssertEqual(first.0.first?.phase, .working)
        _ = await feed.tick(appRunning: true, now: now)
        try stamp(run, "question", true)
        let changed = await feed.tick(appRunning: true, now: now)
        XCTAssertEqual(changed.0.first?.phase, .waiting)
        XCTAssertFalse(String(describing: changed.0).contains("private"))
        try stamp(run, "ended", true)
        let known = try XCTUnwrap(read().first)
        XCTAssertEqual(known.phase, .completed)
        try sql(
            "UPDATE messages SET run_status='succeeded',ended_at=1800000010011; UPDATE strategy_task_executions SET outcome='completed'"
        )
        XCTAssertEqual(try read().first?.designCompletionID, known.designCompletionID)
        XCTAssertNotNil(known.designCompletionID)
        XCTAssertNotEqual(known.designCompletionID?.uuidString, run)
    }
    func testStandaloneMediaAndRoutineDoNotDuplicateChatJobs() throws {
        try sql(
            """
            CREATE TABLE media_tasks(id TEXT,run_id TEXT,status TEXT,project_id TEXT,created_at INTEGER,started_at INTEGER,ended_at INTEGER);
            CREATE TABLE routine_runs(id TEXT,agent_run_id TEXT,status TEXT,project_id TEXT,started_at INTEGER,completed_at INTEGER);
            INSERT INTO media_tasks VALUES ('a','\(run)','succeeded','p',1800000000000,1800000000000,1800000000500);
            INSERT INTO media_tasks VALUES ('b',NULL,'running','p',1800000000000,NULL,NULL);
            INSERT INTO routine_runs VALUES('t',NULL,'failed','p',1800000000300,1800000000600);
            """)
        let signals = try read()
        XCTAssertEqual(signals.count, 3)
        XCTAssertEqual(signals.filter { $0.phase == .working }.count, 2)
        XCTAssertEqual(signals.filter { $0.phase == .failed }.count, 1)
        XCTAssertFalse(signals.contains { $0.phase == .completed })
    }
    func testSharedRunWithLateChatRowOnlyClosesOnce() throws {
        try sql(
            """
            DELETE FROM messages;
            CREATE TABLE media_tasks(id,run_id,status,project_id,started_at,ended_at);
            CREATE TABLE routine_runs(id,agent_run_id,status,project_id,started_at,completed_at);
            INSERT INTO media_tasks VALUES ('m','\(run)','running','p',1800000000000,NULL);
            INSERT INTO routine_runs VALUES ('r','\(run)','running','p',1800000000000,NULL);
            """)
        var tracker = OpenDesignTracker(), ledger = Ledger()
        func check() throws -> [Notice] {
            tracker.batch(try read(), now: now).compactMap { ledger.push($0, now: now) }
        }
        XCTAssertTrue(try check().isEmpty)
        XCTAssertEqual(ledger.active.count, 1)
        try sql(
            """
            UPDATE media_tasks SET status='succeeded',ended_at=1800000010000;
            UPDATE routine_runs SET status='succeeded',completed_at=1800000010000;
            """)
        XCTAssertEqual(try check().count, 1)
        try sql(
            """
            INSERT INTO messages VALUES ('chat','c','assistant','','\(run)','succeeded',2,1800000000000,1800000000000,1800000010000);
            UPDATE strategy_task_runs SET settlement_reason='ended';
            UPDATE strategy_task_executions SET outcome='completed';
            """)
        XCTAssertTrue(try check().isEmpty)
    }

    func testCancellationErrorsStaleRowsAndInvalidSchema() async throws {
        for (state, phase) in [
            ("failed", Phase.failed), ("canceled", .cancelled), ("awaiting_approval", .waiting),
        ] {
            try sql("UPDATE messages SET run_status='\(state)'")
            XCTAssertEqual(try read().first?.phase, phase)
        }
        try sql("UPDATE messages SET run_status='unknown'")
        XCTAssertTrue(try read().isEmpty)
        try sql("UPDATE messages SET run_status='running',created_at=1000,started_at=1000")
        XCTAssertTrue(try read().isEmpty)
        try sql("DROP TABLE messages")
        XCTAssertNil(OpenDesignDatabase.read(file, now: now))
        let feed = OpenDesignFeed(home)
        _ = await feed.tick(appRunning: true, now: now)
        let warning = await feed.tick(appRunning: true, now: now)
        XCTAssertEqual(warning.1.state, .warning)
        let missing = root.appendingPathComponent("missing.sqlite")
        XCTAssertNil(OpenDesignDatabase.read(missing))
        XCTAssertFalse(FileManager.default.fileExists(atPath: missing.path))
    }
    func testNoWritesNoLinksAndNoHistoricalReplay() throws {
        XCTAssertTrue(Transcript.managed("open-design"))
        XCTAssertTrue(Transcript.managed("Open Design desktop"))
        XCTAssertNil(LocalLink.thread(Key(.openDesign, run)))
        let copy = try Data(contentsOf: file), wal = file.path + "-wal"
        let oldWAL = try Data(contentsOf: URL(fileURLWithPath: wal))
        _ = try read()
        XCTAssertEqual(try Data(contentsOf: file), copy)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: wal)), oldWAL)
        let alias = root.appendingPathComponent("alias.sqlite")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: file)
        XCTAssertNil(OpenDesignDatabase.read(alias))
        var tracker = OpenDesignTracker()
        _ = tracker.batch([], now: now)
        let events = tracker.batch(
            [Signal(.openDesign, "1", .completed, run: "1", at: now.addingTimeInterval(-15))], now: now)
        XCTAssertTrue(events.first?.baseline ?? false)
    }
}
