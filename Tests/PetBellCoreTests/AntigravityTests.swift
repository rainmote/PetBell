import CSQLite
import Foundation
import XCTest

@testable import PetBellCore

final class AntigravityTests: XCTestCase {
    private var root: URL!
    private var home: Home!
    private var db: OpaquePointer?
    private var feed: AntigravityFeed!
    private var ledger = Ledger()
    private var notices = [Notice]()
    private var link: LinkState?
    private let start = Date(timeIntervalSince1970: 1_796_434_683)  // 2026-12-05 01:38:03 UTC

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        home = Home(root: root, env: [:])
        feed = AntigravityFeed(home)
        try FileManager.default.createDirectory(
            at: home.antigravityDB.deletingLastPathComponent(), withIntermediateDirectories: true)
        XCTAssertEqual(sqlite3_open(home.antigravityDB.path, &db), SQLITE_OK)
        try sql(
            """
            PRAGMA journal_mode=WAL;
            CREATE TABLE conversation_summaries(
                conversation_id TEXT PRIMARY KEY, title TEXT, preview TEXT DEFAULT 'private-preview',
                step_count INTEGER, last_modified_time DATETIME DEFAULT '2026-12-05 01:38:03.000000+00:00',
                workspace_uris TEXT, status TEXT DEFAULT 'CASCADE_RUN_STATUS_RUNNING', source TEXT DEFAULT '',
                agent_name TEXT, parent_conversation_id TEXT, nesting_depth INTEGER DEFAULT 0,
                not_fully_idle NUMERIC DEFAULT 0, killed NUMERIC DEFAULT 0,
                last_user_input_time DATETIME DEFAULT '2026-12-05 01:38:02.911047+00:00',
                last_user_input_step_index INTEGER DEFAULT -1, app_data_dir TEXT DEFAULT 'antigravity',
                raw_summary BLOB DEFAULT X'70726976617465');
            CREATE INDEX by_input ON conversation_summaries(last_user_input_time);
            CREATE INDEX by_change ON conversation_summaries(last_modified_time);
            CREATE TABLE conversation_parents(conversation_id TEXT PRIMARY KEY, parent_id TEXT NOT NULL);
            """)
    }

    override func tearDownWithError() throws {
        if let db { sqlite3_close(db) }
        try FileManager.default.removeItem(at: root)
    }

    private func sql(_ text: String, file: StaticString = #filePath, line: UInt = #line) throws {
        guard sqlite3_exec(db, text, nil, nil, nil) == SQLITE_OK else {
            XCTFail(String(cString: sqlite3_errmsg(db)), file: file, line: line)
            throw CocoaError(.fileReadCorruptFile)
        }
    }

    @discardableResult
    private func poll(_ seconds: TimeInterval, running: Bool = true, force: Bool = true) async -> [Signal] {
        let now = start.addingTimeInterval(seconds)
        let (signals, info) = await feed.tick(appRunning: running, force: force, now: now)
        link = info.state
        notices += signals.compactMap { ledger.push($0, now: now) }
        return signals
    }

    func testObservedTurnWaitsForFullIdleAndOnlyClosesOnce() async throws {
        try sql(
            """
            INSERT INTO conversation_summaries(conversation_id,title,workspace_uris)
            VALUES ('chat','检查  结果','["file:///sample/Project%20One"]');
            """)
        let first = await poll(0, force: false)
        XCTAssertEqual(link, .active)
        XCTAssertEqual(first.map(\.phase), [.working])
        XCTAssertTrue(first.allSatisfy(\.baseline))
        XCTAssertEqual(first.first?.key, Key(.antigravity, "chat"))
        XCTAssertEqual(first.first?.conversation, "检查 结果")
        XCTAssertEqual(first.first?.label, "Project One")
        XCTAssertTrue(notices.isEmpty)
        try sql("UPDATE conversation_summaries SET status='CASCADE_RUN_STATUS_BUSY', title='已改名', step_count=12")
        let rename = await poll(1, force: false)
        XCTAssertEqual(rename.map(\.namesOnly), [true])
        XCTAssertEqual(ledger.active.first?.conversation, "已改名")
        try sql("UPDATE conversation_summaries SET status='CASCADE_RUN_STATUS_IDLE', not_fully_idle=1")
        await poll(120)
        XCTAssertTrue(notices.isEmpty)
        XCTAssertEqual(ledger.active.count, 1)
        try sql(
            "UPDATE conversation_summaries SET not_fully_idle=0, last_modified_time='2026-12-05 01:40:04+00:00'")
        let done = await poll(121, force: false)
        XCTAssertEqual(done.map(\.phase), [.completed])
        XCTAssertEqual(done.first?.run, first.first?.run)
        XCTAssertEqual(notices.count, 1)
        XCTAssertTrue(ledger.active.isEmpty)
        try sql(
            """
            UPDATE conversation_summaries SET title='改标题', last_user_input_step_index=8,
                last_modified_time='2026-12-05 01:40:05+00:00', step_count=25;
            """)
        let changed = await poll(122)
        XCTAssertTrue(changed.isEmpty)
        try sql("UPDATE conversation_summaries SET status='CASCADE_RUN_STATUS_RUNNING'")
        await poll(123)
        try sql("UPDATE conversation_summaries SET status='CASCADE_RUN_STATUS_IDLE'")
        await poll(124)
        XCTAssertTrue(ledger.active.isEmpty)
        XCTAssertEqual(notices.count, 1)
    }

    func testFastTurnsUseMicrosecondInputTimeEvenWithNegativeStepIndex() async throws {
        try sql(
            "INSERT INTO conversation_summaries(conversation_id,status) VALUES ('chat','CASCADE_RUN_STATUS_IDLE')")
        await poll(0)
        XCTAssertTrue(notices.isEmpty)
        for micros in [911047, 911048] {
            try sql(
                """
                UPDATE conversation_summaries SET last_user_input_time='2026-12-05 01:38:03.\(micros)+00:00',
                    last_modified_time='2026-12-05 01:38:03.\(micros)+00:00';
                """)
            let done = await poll((Double(micros) + 0.3) / 1_000_000)
            XCTAssertEqual(done.map(\.phase), [.completed])
        }
        XCTAssertEqual(Set(notices.map { $0.row.signal.run }).count, 2)
        try sql(
            """
            UPDATE conversation_summaries SET last_user_input_time='2026-12-05T01:38:03.911048Z';
            INSERT INTO conversation_summaries(conversation_id,status,last_user_input_time,last_modified_time)
            VALUES ('new','CASCADE_RUN_STATUS_IDLE','2026-12-05 01:38:04+00:00','2026-12-05 01:38:05+00:00');
            """)
        let new = await poll(2)
        XCTAssertEqual(new.map(\.key.session), ["new"])
        await poll(3)
        XCTAssertEqual(notices.count, 3)
    }

    func testCancelKillUnknownAndDisappearanceAreSilentEvenAfterIdleWriteback() async throws {
        try sql(
            """
            INSERT INTO conversation_summaries(conversation_id) VALUES ('cancel'),('kill'),('gone'),('other');
            """)
        await poll(0)
        XCTAssertEqual(ledger.active.count, 4)
        try sql(
            """
            UPDATE conversation_summaries SET status='CASCADE_RUN_STATUS_CANCELING' WHERE conversation_id='cancel';
            UPDATE conversation_summaries SET status='CASCADE_RUN_STATUS_IDLE', killed=1 WHERE conversation_id='kill';
            UPDATE conversation_summaries SET status='unknown' WHERE conversation_id='other';
            DELETE FROM conversation_summaries WHERE conversation_id='gone';
            """)
        let closed = await poll(1)
        XCTAssertEqual(closed.first { $0.key.session == "gone" }?.phase, .idle)
        XCTAssertTrue(closed.allSatisfy { !$0.phase.attention })
        XCTAssertTrue(ledger.active.isEmpty)
        try sql(
            """
            INSERT INTO conversation_summaries(conversation_id) VALUES ('gone');
            UPDATE conversation_summaries SET killed=0, status='CASCADE_RUN_STATUS_IDLE';
            """)
        let late = await poll(2)
        XCTAssertTrue(late.isEmpty)
        XCTAssertTrue(notices.isEmpty)
        try sql(
            """
            UPDATE conversation_summaries SET last_user_input_time='2026-12-05 01:38:05.911047+00:00',
                last_modified_time='2026-12-05 01:38:06+00:00' WHERE conversation_id='cancel';
            """)
        await poll(3)
        XCTAssertEqual(notices.map(\.row.id.session), ["cancel"])
    }

    func testOnlyExplicitDesktopSourcesAndTopLevelConversations() async throws {
        try sql(
            """
            INSERT INTO conversation_summaries(conversation_id,source) VALUES
              ('root',''), ('interactive','CORTEX_TRAJECTORY_SOURCE_INTERACTIVE_CASCADE'),
              ('client','CORTEX_TRAJECTORY_SOURCE_CASCADE_CLIENT'), ('jet','CORTEX_TRAJECTORY_SOURCE_JETBOX'),
              ('cli','CORTEX_TRAJECTORY_SOURCE_CLI'), ('sdk','CORTEX_TRAJECTORY_SOURCE_SDK'),
              ('api','CORTEX_TRAJECTORY_SOURCE_AGENT_API'), ('child','CORTEX_TRAJECTORY_SOURCE_SUBAGENT'),
              ('gemini','CORTEX_TRAJECTORY_SOURCE_GEMINI_APP'), ('unknown','unknown'), ('none',NULL),
              ('suffix','CORTEX_TRAJECTORY_SOURCE_CLI_JETBOX'), ('host','ALMA');
            INSERT INTO conversation_summaries(conversation_id,app_data_dir) VALUES
              ('cli-dir','antigravity-cli'), ('external','external'), ('empty',''), ('null',NULL);
            INSERT INTO conversation_summaries(conversation_id,agent_name) VALUES
              ('worker','subagent-1'), ('managed','Open Design');
            INSERT INTO conversation_summaries(conversation_id,parent_conversation_id) VALUES ('direct','root');
            INSERT INTO conversation_summaries(conversation_id,nesting_depth) VALUES ('nested',1);
            INSERT INTO conversation_summaries(conversation_id) VALUES ('linked');
            INSERT INTO conversation_parents VALUES ('linked','root');
            """)
        let active = await poll(0)
        XCTAssertEqual(Set(active.map(\.key.session)), ["root", "interactive", "client", "jet"])
        try sql(
            """
            UPDATE conversation_summaries SET source='CORTEX_TRAJECTORY_SOURCE_CLI' WHERE conversation_id='jet';
            UPDATE conversation_summaries SET status='CASCADE_RUN_STATUS_IDLE';
            """)
        await poll(1)
        XCTAssertEqual(Set(notices.map(\.row.id.session)), ["root", "interactive", "client"])
        XCTAssertTrue(ledger.active.isEmpty)
        try sql(
            """
            UPDATE conversation_summaries SET last_user_input_time='2026-12-05 01:38:04.1+00:00',
                last_modified_time='2026-12-05 01:38:05+00:00';
            """)
        let quick = await poll(2)
        XCTAssertEqual(Set(quick.map(\.key.session)), ["root", "interactive", "client"])
    }

    func testStopRestartAndHistoricalRowsNeverReplay() async throws {
        try sql(
            """
            INSERT INTO conversation_summaries(conversation_id) VALUES ('live');
            INSERT INTO conversation_summaries(conversation_id,last_user_input_time) VALUES
                ('ancient','2025-12-05 01:38:03+00:00'), ('invalid','2026-12-05 01:38:02+00:00bad'),
                ('missing',NULL), ('future','2030-12-05 01:38:03+00:00');
            """)
        let offline = await poll(0, running: false)
        XCTAssertTrue(offline.isEmpty)
        XCTAssertNotEqual(link, .active)
        let first = await poll(1)
        XCTAssertEqual(first.map(\.key.session), ["live"])
        try sql("UPDATE conversation_summaries SET status='CASCADE_RUN_STATUS_IDLE'")
        let stopped = await poll(2, running: false)
        XCTAssertEqual(stopped.map(\.phase), [.idle])
        XCTAssertTrue(stopped.allSatisfy(\.baseline))
        XCTAssertTrue(ledger.active.isEmpty)
        await poll(3, force: false)
        try sql(
            """
            INSERT INTO conversation_summaries(conversation_id,status,last_modified_time)
            VALUES ('restored','CASCADE_RUN_STATUS_IDLE','2026-12-05 01:38:07+00:00');
            """)
        await poll(4)
        feed = AntigravityFeed(home)
        await poll(5)
        XCTAssertTrue(notices.isEmpty)
    }

    func testMissingStoreClearsWorkAndDoesNotFollowRedirectedFolder() async throws {
        try sql("INSERT INTO conversation_summaries(conversation_id) VALUES ('live')")
        await poll(0)
        XCTAssertEqual(ledger.active.count, 1)
        XCTAssertEqual(sqlite3_close(db), SQLITE_OK)
        db = nil
        let folder = home.antigravityDB.deletingLastPathComponent()
        let moved = root.appendingPathComponent("moved", isDirectory: true)
        try FileManager.default.moveItem(at: folder, to: moved)
        let missing = await poll(1, force: false)
        XCTAssertEqual(missing.map(\.phase), [.idle])
        XCTAssertFalse(FileManager.default.fileExists(atPath: home.antigravityDB.path))
        try FileManager.default.createSymbolicLink(at: folder, withDestinationURL: moved)
        let redirected = await poll(2)
        XCTAssertNotEqual(link, .active)
        XCTAssertTrue(redirected.isEmpty)
        XCTAssertTrue(ledger.active.isEmpty)
        XCTAssertTrue(notices.isEmpty)
    }

    func testReplacementAfterReadFailureStartsANewSilentBaseline() async throws {
        try sql("INSERT INTO conversation_summaries(conversation_id) VALUES ('same-id')")
        await poll(0)
        try sql("DROP TABLE conversation_parents")
        await poll(1)
        XCTAssertEqual(link, .warning)
        try sql(
            """
            CREATE TABLE conversation_parents(conversation_id TEXT PRIMARY KEY, parent_id TEXT NOT NULL);
            UPDATE conversation_summaries SET status='CASCADE_RUN_STATUS_IDLE';
            """)
        XCTAssertEqual(sqlite3_close(db), SQLITE_OK)
        db = nil
        let old = root.appendingPathComponent("old.db")
        try FileManager.default.moveItem(at: home.antigravityDB, to: old)
        try FileManager.default.copyItem(at: old, to: home.antigravityDB)
        let replaced = await poll(2, force: false)
        XCTAssertEqual(link, .active)
        XCTAssertEqual(replaced.map(\.phase), [.idle])
        XCTAssertTrue(ledger.active.isEmpty)
        XCTAssertTrue(notices.isEmpty)
    }

    func testReadsOnlyMetadataAndLeavesDatabaseAndWALUnchanged() async throws {
        try sql(
            """
            ALTER TABLE conversation_summaries DROP COLUMN preview;
            ALTER TABLE conversation_summaries DROP COLUMN raw_summary;
            INSERT INTO conversation_summaries(conversation_id,workspace_uris)
            VALUES ('x','["file://other-host/private/name","https://example.org/private"]');
            """)
        let file = home.antigravityDB
        let wal = URL(fileURLWithPath: file.path + "-wal")
        let original = try Data(contentsOf: file), journal = try Data(contentsOf: wal)
        let first = await poll(0)
        XCTAssertEqual(first.first?.conversation, "")
        XCTAssertEqual(first.first?.label, "")
        XCTAssertFalse(String(describing: first).contains("private"))
        XCTAssertEqual(try Data(contentsOf: file), original)
        XCTAssertEqual(try Data(contentsOf: wal), journal)
        try sql("DROP TABLE conversation_parents")
        let failed = await poll(1)
        XCTAssertTrue(failed.isEmpty)
        XCTAssertEqual(link, .warning)
        XCTAssertEqual(ledger.active.count, 1)
        try sql(
            """
            CREATE TABLE conversation_parents(conversation_id TEXT PRIMARY KEY, parent_id TEXT NOT NULL);
            INSERT INTO conversation_parents VALUES ('x','parent');
            UPDATE conversation_summaries SET status='CASCADE_RUN_STATUS_IDLE';
            """)
        await poll(2, force: false)
        XCTAssertEqual(link, .active)
        XCTAssertTrue(ledger.active.isEmpty)
        XCTAssertTrue(notices.isEmpty)
    }
}
