import Foundation
import PetBellCore
import XCTest

@testable import PetBell

final class ReminderReconciliationTests: XCTestCase {
    @MainActor private func makeModel(history: HistoryStore? = nil) -> PetModel {
        let m = PetModel(preview: true, history: history)
        m.enabled = Set(Source.allCases)
        m.sounds = false
        m.quiet = false
        m.confirmAlerts = true
        m.finishAlerts = true
        m.expanded = true
        m.showConversationNames = true
        return m
    }
    private func snapshot(
        _ tracker: inout OrcaTracker, _ state: String,
        session: String = "A", outcome: String? = nil, timestamp: Date = Date()
    ) throws -> [Signal] {
        var item: Object = [
            "state": state, "paneKey": "pane", "orcaSessionId": session, "title": session,
            "updatedAt": timestamp.timeIntervalSince1970 * 1000,
        ]
        if let outcome { item["mainAgent"] = ["outcome": outcome] }
        let blob = try JSONSerialization.data(
            withJSONObject: ["ok": true, "result": ["agents": [item]]] as Object)
        return try XCTUnwrap(tracker.list(blob))
    }
    @MainActor private func waitForRecords(_ count: Int, in model: PetModel) async throws {
        let end = Date().addingTimeInterval(3)
        while model.recent.count < count && Date() < end { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(model.recent.count, count)
    }
    @MainActor func testContinuingInSourceRetiresCompletionAndKeepsHistory() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = HistoryStore(Home(root: root, env: [:]))
        let m = makeModel(history: store)
        defer { m.stop() }
        m.accept([Signal(.codex, "thread", .completed, run: "first")])
        try await waitForRecords(1, in: m)
        let first = try XCTUnwrap(m.balloon?.noticeID)
        m.notificationTargets[first.uuidString] = Key(.codex, "thread")

        // Replaying a closed turn is not a continuation.
        m.accept([Signal(.codex, "thread", .working, run: "first")])
        XCTAssertEqual(m.glance().done.map(\.id), [first])
        XCTAssertEqual(m.unread, [first])

        m.accept([Signal(.codex, "thread", .working, run: "next")])
        XCTAssertEqual(m.glance().live.map(\.signal.run), ["next"])
        XCTAssertTrue(m.glance().done.isEmpty)
        XCTAssertTrue(m.unread.isEmpty)
        XCTAssertNil(m.balloon)
        XCTAssertNil(m.notificationTargets[first.uuidString])
        m.historyIO.sync {}
        let saved = try store.load()
        XCTAssertEqual(saved.notices.map(\.id), [first])
        XCTAssertEqual(saved.notices.first?.opened, true)
        XCTAssertTrue(saved.unread.isEmpty)

        m.accept([Signal(.codex, "thread", .completed, run: "next")])
        try await waitForRecords(2, in: m)
        let next = try XCTUnwrap(m.balloon?.noticeID)
        XCTAssertNotEqual(next, first)
        XCTAssertEqual(m.glance().done.map(\.id), [next])
        XCTAssertEqual(m.unread, [next])
    }
    @MainActor func testContinuationIntoWaitKeepsOtherCompletionInBurst() async throws {
        let m = makeModel()
        defer { m.stop() }
        m.accept([Signal(.t3, "same", .completed, run: "one"), Signal(.claude, "same", .completed)])
        try await waitForRecords(2, in: m)
        let shown = try XCTUnwrap(m.balloon)
        let other = try XCTUnwrap(m.recent.first { $0.row.source == .claude })
        m.accept([Signal(.t3, "same", .waiting, run: "two")])
        XCTAssertEqual(m.glance().done.map(\.id), [other.id])
        XCTAssertEqual(m.unread, [other.id])
        XCTAssertEqual(m.balloon?.noticeID, other.id)
        XCTAssertEqual(m.balloon?.shownAt, shown.shownAt)
        try await waitForRecords(3, in: m)
        XCTAssertEqual(m.balloon?.phase, .waiting)
        XCTAssertEqual(m.unread.count, 2)
    }
    @MainActor func testContinuationRetiresDismissedCompletionFromGlanceOverflow() async throws {
        let m = makeModel()
        defer { m.stop() }
        m.accept([Signal(.alma, "thread/a", .completed)])
        try await waitForRecords(1, in: m)
        let first = try XCTUnwrap(m.balloon?.noticeID)
        m.hideCurrent(ack: true)
        for i in 0..<HistoryStore.capacity {
            let other = Signal(.alma, "thread/other-\(i)", .failed)
            m.record(Notice(Row(signal: other, serial: i + 2)))
        }
        XCTAssertEqual(m.glanceOverflow.map(\.id), [first])
        let unrelated = m.unread
        m.accept([Signal(.alma, "thread/a", .working)])
        XCTAssertTrue(m.glance().done.isEmpty)
        XCTAssertTrue(m.glanceOverflow.isEmpty)
        XCTAssertEqual(m.unread, unrelated)
    }
    @MainActor func testSwitchingOrcaConversationIsNotAContinuation() async throws {
        let m = makeModel()
        defer { m.stop() }
        var tracker = OrcaTracker()
        m.accept(try snapshot(&tracker, "working"))
        m.accept(try snapshot(&tracker, "done", outcome: "success"))
        try await waitForRecords(1, in: m)
        let first = try XCTUnwrap(m.balloon?.noticeID)
        m.accept(try snapshot(&tracker, "working", session: "B"))
        XCTAssertEqual(m.running.first?.conversation, "B")
        XCTAssertEqual(m.glance().done.map(\.id), [first])
        XCTAssertEqual(m.unread, [first])
    }
    @MainActor func testLateOrcaSuccess() async throws {
        let m = makeModel()
        defer { m.stop() }
        var tracker = OrcaTracker()
        m.accept(try snapshot(&tracker, "working"))
        let provisional = try XCTUnwrap(try snapshot(&tracker, "done").first)
        m.accept([provisional])
        try await waitForRecords(1, in: m)
        let original = try XCTUnwrap(m.recent.first)
        XCTAssertEqual(original.row.phase, .ended)
        let shownID = m.balloon?.id
        let specific = try XCTUnwrap(tracker.pushed(Signal(.orca, "pane", .completed)))
        XCTAssertEqual(specific.run, provisional.run)
        m.accept([specific])
        try await Task.sleep(nanoseconds: 550_000_000)
        XCTAssertEqual(m.recent.count, 1)
        XCTAssertEqual(m.recent.first?.id, original.id)
        XCTAssertEqual(m.recent.first?.row.phase, .completed)
        XCTAssertEqual(m.glance().done.count, 1)
        XCTAssertEqual(m.balloon?.phase, .completed)
        XCTAssertEqual(m.balloon?.id, shownID)
        XCTAssertEqual(m.unread, [original.id])
        XCTAssertEqual(m.recent.first?.at, original.at)
        m.markOpened(original.id)
        m.accept([specific])
        XCTAssertEqual(m.recent.count, 1)
        XCTAssertTrue(m.glance().done.isEmpty)
        XCTAssertTrue(m.unread.isEmpty)
    }
    @MainActor func testLateOrcaFailure() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("petbell-history-\(UUID())")
        defer { try? fm.removeItem(at: root) }
        let store = HistoryStore(Home(root: root, env: [:]))
        let m = makeModel(history: store)
        defer { m.stop() }
        var tracker = OrcaTracker()
        m.accept(try snapshot(&tracker, "working"))
        m.accept(try snapshot(&tracker, "done"))
        try await waitForRecords(1, in: m)
        let original = try XCTUnwrap(m.recent.first)
        m.markOpened(original.id)
        let specific = try snapshot(&tracker, "done", outcome: "failure")
        XCTAssertEqual(specific.first?.run, original.row.signal.run)
        m.accept(specific)
        XCTAssertEqual(m.recent.first?.row.phase, .failed)
        XCTAssertEqual(m.balloon?.phase, .failed)
        XCTAssertTrue(m.unread.isEmpty)
        XCTAssertTrue(m.glance().done.isEmpty)
        m.stop()
        let saved = try store.load()
        XCTAssertEqual(saved.notices.count, 1)
        XCTAssertEqual(saved.notices.first?.id, original.id)
        XCTAssertEqual(saved.notices.first?.row.phase, .failed)
        XCTAssertEqual(saved.notices.first?.opened, true)
        XCTAssertTrue(saved.unread.isEmpty)
    }
    @MainActor func testOrcaSwitchToOlderConversationInSamePane() throws {
        let m = makeModel()
        defer { m.stop() }
        var tracker = OrcaTracker()
        let now = Date()
        m.accept(try snapshot(&tracker, "waiting", timestamp: now))
        XCTAssertEqual(m.balloon?.sub, "A")
        let oldTime = now.addingTimeInterval(-180)
        let b = try snapshot(&tracker, "done", session: "B", outcome: "success", timestamp: oldTime)
        XCTAssertEqual(b.first?.baseline, true)
        m.accept(b)
        m.accept(try snapshot(&tracker, "done", session: "B", outcome: "success", timestamp: oldTime))
        XCTAssertTrue(m.waiting.isEmpty)
        XCTAssertNil(m.balloon)
        XCTAssertTrue(m.recent.isEmpty)
    }
    @MainActor func testOlderConversationDoesNotRenameDisplayedResult() async throws {
        let m = makeModel()
        defer { m.stop() }
        var tracker = OrcaTracker()
        m.accept(try snapshot(&tracker, "working"))
        m.accept(try snapshot(&tracker, "done", outcome: "success"))
        try await waitForRecords(1, in: m)
        let id = try XCTUnwrap(m.balloon?.noticeID)
        m.accept(
            try snapshot(
                &tracker, "done", session: "B", outcome: "success", timestamp: Date().addingTimeInterval(-120)))
        XCTAssertEqual(m.recent.first?.row.conversation, "A")
        XCTAssertEqual(m.balloon?.noticeID, id)
        XCTAssertEqual(m.balloon?.sub, "A")
        m.expanded = false
        m.expanded = true
        XCTAssertEqual(m.balloon?.sub, "A")
    }
    @MainActor func testBaselineWaitReplacingPendingWaitIsShownSilently() async throws {
        let m = makeModel()
        defer { m.stop() }
        m.accept([Signal(.t3, "t", .waiting, run: "one", conversation: "One")])
        m.accept([Signal(.t3, "t", .waiting, run: "two", conversation: "Two", baseline: true)])
        try await Task.sleep(for: .milliseconds(260))
        XCTAssertEqual(m.balloon?.sub, "Two")
        XCTAssertNil(m.balloon?.noticeID)
        XCTAssertTrue(m.recent.isEmpty)
    }
    @MainActor func testLateOutcomesCorrectBurstAndCancelWithoutNewAlert() async throws {
        let m = makeModel()
        defer { m.stop() }
        m.accept([Signal(.orca, "x", .ended, run: "one"), Signal(.orca, "y", .ended, run: "two")])
        try await waitForRecords(2, in: m)
        let shown = try XCTUnwrap(m.balloon?.id)
        let first = try XCTUnwrap(m.recent.first(where: { $0.row.id.session == "x" }))
        let second = try XCTUnwrap(m.recent.first(where: { $0.row.id.session == "y" }))
        m.notificationTargets[first.id.uuidString] = first.row.id
        m.notificationTargets[second.id.uuidString] = second.row.id
        m.accept([Signal(.orca, "x", .failed, run: "one")])
        XCTAssertEqual(m.balloon?.title, "2 项结束，1 项出错")
        XCTAssertEqual(m.balloon?.id, shown)
        XCTAssertNil(m.notificationTargets[first.id.uuidString])
        XCTAssertNotNil(m.notificationTargets[second.id.uuidString])
        m.accept([Signal(.orca, "y", .cancelled, run: "two")])
        XCTAssertEqual(m.balloon?.id, shown)
        XCTAssertEqual(m.balloon?.noticeID, first.id)
        XCTAssertEqual(m.balloon?.phase, .failed)
        XCTAssertEqual(m.recent.map(\.id), [first.id])
        XCTAssertEqual(m.unread, [first.id])
        XCTAssertTrue(m.notificationTargets.isEmpty)
    }
    @MainActor func testOutcomeWithinDebounceIsRecordedOnlyOnce() async throws {
        let m = makeModel()
        defer { m.stop() }
        m.accept([Signal(.orca, "x", .ended, run: "r"), Signal(.orca, "x", .completed, run: "r")])
        m.accept([Signal(.orca, "y", .ended, run: "s"), Signal(.orca, "y", .cancelled, run: "s")])
        try await waitForRecords(1, in: m)
        XCTAssertEqual(m.recent.map(\.row.phase), [.completed])
        XCTAssertEqual(m.balloon?.noticeID, m.recent.first?.id)
        XCTAssertEqual(m.glance().done.count, 1)
    }
    @MainActor func testChangingWaitDetail() throws {
        let m = makeModel()
        defer { m.stop() }
        func input(_ kind: String) throws -> Signal {
            let object: Object = [
                "id": "t", "activeRunId": "r", "status": "running",
                "pendingRuntimeRequest": ["kind": kind, "blocking": true] as Object,
            ]
            return try XCTUnwrap(T3Tracker.decode(object, baseline: true))
        }
        m.accept([try input("approval")])
        XCTAssertEqual(m.balloon?.title, "T3 Code · 需要你确认")
        m.accept([try input("user_input")])
        XCTAssertEqual(m.waiting.first?.signal.detail, "等你回答")
        XCTAssertEqual(m.balloon?.title, "T3 Code · 等你回答")
        m.accept([try input("approval")])
        XCTAssertEqual(m.balloon?.title, "T3 Code · 需要你确认")
        XCTAssertEqual(m.waiting.first?.signal.detail, "")
        XCTAssertTrue(m.recent.isEmpty)
    }
    @MainActor func testHideSourceFromBurst() async throws {
        let m = makeModel()
        defer { m.stop() }
        m.accept([Signal(.codex, "c", .completed), Signal(.t3, "t", .failed)])
        try await waitForRecords(2, in: m)
        XCTAssertEqual(m.balloon?.iconSources.count, 2)
        let remainingID = try XCTUnwrap(m.recent.first { $0.row.source == .codex }?.id)
        m.toggle(.t3, false)
        XCTAssertEqual(m.balloon?.noticeID, remainingID)
        XCTAssertEqual(m.balloon?.source, .codex)
        XCTAssertFalse(m.balloon?.iconSources.contains(.t3) == true)
        m.accept([Signal(.claude, "x", .completed)])
        try await waitForRecords(3, in: m)
        XCTAssertFalse(m.balloon?.iconSources.contains(.t3) == true)
        XCTAssertEqual(m.balloon?.title, "2 项任务已结束")
        XCTAssertNil(m.balloon?.target)
        XCTAssertNil(m.balloon?.noticeID)
    }
    @MainActor func testOpenNotificationAfterRestoringWaitingBalloon() async throws {
        let m = makeModel()
        defer { m.stop() }
        m.accept([Signal(.codex, "a", .waiting, run: "r")])
        try await waitForRecords(1, in: m)
        let id = try XCTUnwrap(m.balloon?.noticeID)
        m.notificationTargets[id.uuidString] = Key(.codex, "a")
        m.accept([Signal(.t3, "b", .completed, run: "t")])
        try await waitForRecords(2, in: m)
        XCTAssertEqual(m.balloon?.phase, .completed)
        m.hideCurrent()
        XCTAssertEqual(m.balloon?.target, Key(.codex, "a"))
        m.openedNotification(id.uuidString, source: .codex)
        XCTAssertNil(m.balloon)
        XCTAssertEqual(m.waiting.count, 1)
    }
}
