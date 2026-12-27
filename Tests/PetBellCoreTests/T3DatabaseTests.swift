import CSQLite
import Foundation
import XCTest

@testable import PetBellCore

final class T3DatabaseTests: XCTestCase {
    func testReadOnlyFallbackHandlesMessageRepliesAndCompletion() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = folder.appendingPathComponent("statev2.sqlite")
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(path.path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        func execute(_ sql: String) throws {
            let code = sqlite3_exec(db, sql, nil, nil, nil)
            guard code == SQLITE_OK else {
                throw NSError(domain: "SQLite", code: Int(code))
            }
        }
        try execute(
            """
            CREATE TABLE orchestration_v2_projection_threads
                (thread_id, title, deleted_at, archived_at, payload_json, updated_at);
            CREATE TABLE orchestration_v2_projection_runs
                (thread_id, run_id, ordinal, status, completed_at, payload_json);
            CREATE TABLE orchestration_v2_projection_runtime_requests
                (thread_id, kind, status, resolved_at, payload_json);
            CREATE TABLE orchestration_v2_projection_subagents
                (thread_id, status, completed_at);
            INSERT INTO orchestration_v2_projection_threads VALUES ('t', 'Test', NULL, NULL, '{}', 1);
            INSERT INTO orchestration_v2_projection_runs VALUES ('t', 'r', 1, 'running', NULL, '{}');
            INSERT INTO orchestration_v2_projection_runtime_requests
                VALUES ('t', 'other', 'pending', NULL, '{"blocking":false}');
            """)
        func current() throws -> Signal {
            let list = try XCTUnwrap(T3Database.read(path, baseline: false))
            XCTAssertEqual(list.count, 1)
            return try XCTUnwrap(list.first)
        }
        XCTAssertEqual(try current().phase, .working)
        XCTAssertEqual(try current().conversation, "Test")
        XCTAssertEqual(try current().label, "")
        try execute(
            """
            ALTER TABLE orchestration_v2_projection_threads ADD COLUMN project_id;
            UPDATE orchestration_v2_projection_threads SET project_id='project';
            CREATE TABLE projection_projects(project_id, title);
            INSERT INTO projection_projects VALUES('project', 'Workspace');
            """)
        XCTAssertEqual(try current().label, "Workspace")
        XCTAssertEqual(try current().conversation, "Test")
        try execute(
            """
            INSERT INTO orchestration_v2_projection_runtime_requests
                VALUES ('t', 'user_input', 'pending', NULL, '{"blocking":false,"id":"same-request"}');
            """)
        let asked = try current()
        XCTAssertEqual(asked.phase, .waiting)
        XCTAssertEqual(asked.requestID, "same-request")
        XCTAssertEqual(asked.detail, "等你回答")
        try execute(
            """
            UPDATE orchestration_v2_projection_runtime_requests
                SET payload_json='{"responseCapability":{"type":"message"}}' WHERE kind='user_input';
            """)
        XCTAssertEqual(try current().phase, .waiting)
        try execute(
            """
            UPDATE orchestration_v2_projection_runtime_requests
                SET status='resolved', resolved_at=2 WHERE kind='user_input';
            """)
        XCTAssertEqual(try current().phase, .working)
        try execute("UPDATE orchestration_v2_projection_runs SET status='completed';")
        XCTAssertEqual(try current().phase, .completed)
    }
}
