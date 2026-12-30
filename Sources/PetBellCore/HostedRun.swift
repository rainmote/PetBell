import CSQLite
import Foundation

/// Fallback for CLI events without a host marker. Only consult enabled sources,
/// and only return a match for the particular turn, never the whole journal.
enum HostedRun {
    static func matches(_ signal: Signal, home: Home, enabled: Set<Source>) -> Bool {
        guard !signal.namesOnly, signal.phase != .idle, !signal.baseline || signal.phase.active,
            signal.source == .codex || signal.source == .claude,
            !signal.key.session.isEmpty, signal.key.session.utf8.count <= 2048
        else { return false }
        let id = signal.key.session
        // Orca's pane and session IDs are not Codex thread IDs. The native
        // submission pair survives a short-lived writer and a pane switch.
        if enabled.contains(.orca), signal.source == .codex, !signal.run.isEmpty,
            exists(
                home.orcaDB,
                sql: """
                    SELECT 1 FROM journal_submission_attempts
                    WHERE codex_thread_id=?1 AND codex_turn_id=?2 LIMIT 1
                    """, values: [id, signal.run])
        {
            return true
        }
        // T3 can import an unrelated Codex Desktop conversation without running
        // a task. A native thread reference alone is not ownership.
        if enabled.contains(.t3), signal.source == .codex, !signal.run.isEmpty,
            exists(
                home.t3DB,
                sql: """
                    SELECT 1 FROM orchestration_v2_projection_provider_threads p
                    JOIN orchestration_v2_projection_provider_turns u ON u.provider_thread_id=p.provider_thread_id
                    WHERE p.provider='codex' AND json_extract(p.payload_json,'$.nativeThreadRef.nativeId')=?1
                      AND json_extract(u.payload_json,'$.nativeTurnRef.nativeId')=?2 LIMIT 1
                    """, values: [id, signal.run])
        {
            return true
        }
        // Open Design reuses its own agent session across turns. Require an
        // assistant run in that exact session's conversation at the event time.
        guard enabled.contains(.openDesign) else { return false }
        let agent = signal.source == .codex ? "codex" : "claude"
        guard let timestamp = Int64(exactly: (signal.at.timeIntervalSince1970 * 1000).rounded(.down)) else {
            return false
        }
        return exists(
            home.openDesignData.appendingPathComponent("app.sqlite"),
            sql: """
                SELECT 1 FROM agent_sessions a JOIN messages m ON m.conversation_id=a.conversation_id
                WHERE a.session_id=?1 AND a.agent_id=?2 AND m.agent_id=a.agent_id
                  AND m.role='assistant' AND NULLIF(m.run_id,'') IS NOT NULL
                  AND coalesce(m.started_at,m.created_at) <= CAST(?3 AS INTEGER)
                  AND (m.ended_at >= CAST(?3 AS INTEGER) OR
                       (m.ended_at IS NULL AND m.run_status IN ('queued','running','working','awaiting_approval','awaiting_input')))
                LIMIT 1
                """, values: [id, agent, String(timestamp)])
    }

    private static func exists(_ url: URL, sql: String, values: [String]) -> Bool {
        guard let db = LocalFile.readOnlyDatabase(url) else { return false }
        defer { sqlite3_close(db) }
        var cursor: OpaquePointer?
        defer { sqlite3_finalize(cursor) }
        guard sqlite3_prepare_v2(db, sql, -1, &cursor, nil) == SQLITE_OK else { return false }
        for (index, value) in values.enumerated() {
            guard value.utf8.count <= 2048, !value.utf8.contains(0),
                sqlite3_bind_text(
                    cursor, Int32(index + 1), value, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
                    == SQLITE_OK
            else { return false }
        }
        return sqlite3_step(cursor) == SQLITE_ROW
    }
}
