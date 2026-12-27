import PetBellCore
import XCTest

@testable import PetBell

final class ReminderTests: XCTestCase {
    func testBalloonDurationPreferencesRoundTrip() throws {
        let name = "io.petbell.tests.durations." + UUID().uuidString
        let prefs = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { prefs.removePersistentDomain(forName: name) }
        var settings = BalloonDurations(defaults: prefs)
        XCTAssertEqual(settings.approval, 0)
        XCTAssertEqual(settings.completion, 180)
        settings.approval = 27
        settings.completion = 0
        settings.save(to: prefs)
        XCTAssertEqual(BalloonDurations(defaults: prefs), settings)
        prefs.set(-1, forKey: "approvalBalloonSeconds")
        prefs.set(86_401, forKey: "completionBalloonSeconds")
        XCTAssertEqual(BalloonDurations(defaults: prefs), BalloonDurations())
    }

    @MainActor func testResultExpiresWithoutDisplacingApproval() async throws {
        let m = model()
        defer { m.stop() }
        m.durations = BalloonDurations()
        m.durations.completion = 1
        m.accept([Signal(.alma, "a", .waiting, baseline: true)])
        let wait = try XCTUnwrap(m.balloon)
        m.announce(Row(signal: Signal(.codex, "b", .completed), serial: 1))
        XCTAssertEqual(m.balloons.map(\.phase), [.waiting, .completed])
        XCTAssertEqual(BalloonView.size(for: m.balloons).height, 172)
        try await Task.sleep(for: .milliseconds(1150))
        XCTAssertEqual(m.balloons.map(\.id), [wait.id])
        m.accept([Signal(.alma, "a", .working)])
        XCTAssertTrue(m.balloons.isEmpty)
    }

    @MainActor func testTimedWaitDoesNotReopenOrMarkRead() async throws {
        let m = model()
        defer { m.stop() }
        m.durations.approval = 1
        m.durations.completion = 0
        m.accept([Signal(.codex, "a", .waiting, run: "r")])
        try await Task.sleep(for: .milliseconds(260))
        let id = try XCTUnwrap(m.balloon?.noticeID)
        m.announce(Row(signal: Signal(.orca, "b", .ended), serial: 2))
        try await Task.sleep(for: .milliseconds(1050))
        m.accept([Signal(.t3, "other", .working)])
        XCTAssertEqual(m.balloons.map(\.phase), [.ended])
        XCTAssertEqual(m.waiting.count, 1)
        XCTAssertTrue(m.unread.contains(id))
        m.hideCurrent()
        XCTAssertNil(m.balloon)
        m.accept([Signal(.codex, "a", .working), Signal(.codex, "a", .waiting, run: "second", baseline: true)])
        XCTAssertEqual(m.balloon?.phase, .waiting)
    }

    @MainActor func testChangingSettingsUsesOriginalDisplayTimeAndCancelsTimers() async throws {
        let m = model()
        defer { m.stop() }
        m.durations = BalloonDurations()
        m.durations.approval = 1
        m.accept([Signal(.claude, "a", .waiting, baseline: true)])
        m.announce(Row(signal: Signal(.orca, "b", .failed), serial: 1))
        m.durations.approval = 0
        try await Task.sleep(for: .milliseconds(1120))
        XCTAssertEqual(m.balloons.count, 2)
        m.durations.completion = 1
        try await Task.sleep(for: .milliseconds(90))
        XCTAssertEqual(m.balloons.map(\.phase), [.waiting])
        m.durations.approval = 1
        try await Task.sleep(for: .milliseconds(90))
        XCTAssertTrue(m.balloons.isEmpty)
    }

    @MainActor func testDismissingNonLatestBalloonKeepsOtherTimerAndRoute() throws {
        let m = model()
        defer { m.stop() }
        m.accept([Signal(.t3, "approval", .waiting, baseline: true)])
        let approval = try XCTUnwrap(m.balloon)
        m.announce(Row(signal: Signal(.orca, "done", .completed), serial: 1))
        let result = try XCTUnwrap(m.balloon)
        m.hide(approval, ack: true)
        XCTAssertEqual(m.balloons.map(\.id), [result.id])
        XCTAssertEqual(m.waiting.count, 1)
        m.accept([Signal(.codex, "ask", .waiting, baseline: true)])
        XCTAssertEqual(m.balloons.count, 2)
        m.finishAlerts = false
        XCTAssertEqual(m.balloons.map(\.target), [Key(.codex, "ask")])
        m.quiet = true
        XCTAssertTrue(m.balloons.isEmpty)
    }

    @MainActor private func model() -> PetModel {
        let m = PetModel(preview: true)
        m.sounds = false
        m.quiet = false
        m.enabled = Set(Source.allCases)
        m.confirmAlerts = true
        m.finishAlerts = true
        m.expanded = true
        return m
    }

    @MainActor func testPinnedWaitResolvesAndRetainsNoAuthority() async throws {
        let m = model()
        defer { m.stop() }
        m.wave()
        m.accept([Signal(.codex, "x", .waiting, run: "1", label: "Project", detail: "等你回答")])
        try await Task.sleep(nanoseconds: 250_000_000)
        XCTAssertEqual(m.pose, .waiting)
        XCTAssertEqual(m.balloon?.title, "Codex · 等你回答")
        XCTAssertTrue(m.balloon?.pinned == true)
        m.expanded = false
        XCTAssertFalse(m.balloon?.sub.contains("Project") == true)
        m.hideCurrent(ack: true)
        XCTAssertEqual(m.waiting.count, 1)
        XCTAssertNil(m.balloon)
        m.accept([Signal(.codex, "x", .waiting, run: "1"), Signal(.t3, "y", .working)])
        XCTAssertNil(m.balloon)
        m.accept([Signal(.codex, "x", .working, run: "1"), Signal(.codex, "x", .waiting, run: "1")])
        try await Task.sleep(nanoseconds: 240_000_000)
        XCTAssertTrue(m.balloon?.pinned == true)
        m.accept([Signal(.codex, "x", .completed, run: "1"), Signal(.codex, "x", .completed, run: "1")])
        XCTAssertTrue(m.waiting.isEmpty)
        try await Task.sleep(nanoseconds: 580_000_000)
        XCTAssertEqual(m.balloon?.phase, .completed)
        XCTAssertEqual(m.recent.filter { $0.row.phase == .completed }.count, 1)
        XCTAssertEqual(m.pose, .cheering)
        m.hideCurrent()
        XCTAssertEqual(m.pose, .busy)
    }

    @MainActor func testNamesOnWaitCompletionAndSystemNotificationRespectBothToggles() async throws {
        let m = model()
        defer { m.stop() }
        XCTAssertTrue(m.showConversationNames)
        m.accept([Signal(.codex, "one", .working, run: "r", label: "Book", conversation: "修订目录")])
        m.accept([Signal(.codex, "one", .waiting, run: "r", label: "Book", detail: "需要授权")])
        try await Task.sleep(nanoseconds: 250_000_000)
        let waiting = try XCTUnwrap(m.waiting.first)
        let id = try XCTUnwrap(m.balloon?.id)
        @MainActor func check(_ title: String, _ project: String?, _ row: Row) throws {
            let note = try XCTUnwrap(m.balloon)
            XCTAssertEqual(note.sub, title)
            XCTAssertEqual(note.project, project)
            let content = SystemReminder(id: "id", note: note, row: row, thumbnail: nil).plain.content
            XCTAssertEqual(content.subtitle, project == nil ? "" : title)
            XCTAssertEqual(content.body, project ?? title)
            XCTAssertEqual(content.threadIdentifier, "codex")
            XCTAssertEqual(content.userInfo as? [String: String], ["app": "codex"])
            XCTAssertFalse(m.healthReport().contains("修订目录"))
        }
        try check("修订目录", "Book", waiting)
        XCTAssertEqual(m.names(waiting).hint, "Codex · 修订目录 · Book")
        m.showConversationNames = false
        try check("Book", nil, waiting)
        XCTAssertEqual(m.names(waiting).hint, "Codex · Book")
        m.expanded = false
        m.showConversationNames = true
        try check("点这里返回应用", nil, waiting)
        XCTAssertEqual(m.names(waiting).hint, "Codex")
        m.expanded = true
        try check("修订目录", "Book", waiting)
        XCTAssertEqual(m.balloon?.id, id)
        XCTAssertEqual(m.recent.count, 1)
        m.accept([Signal(.codex, "one", .completed, run: "r")])
        try await Task.sleep(nanoseconds: 650_000_000)
        let completed = try XCTUnwrap(m.glance().done.first)
        try check("修订目录", "Book", completed.row)
        m.accept([Signal(.codex, "one", .completed, run: "r", conversation: "检查目录")])
        XCTAssertEqual(m.glance().done.first?.id, completed.id)
        XCTAssertEqual(m.glance().done.first?.row.conversation, "检查目录")
        XCTAssertEqual(m.recent.count, 2)
        XCTAssertEqual(m.unread.count, 2)
        try check("检查目录", "Book", completed.row)
        m.showConversationNames = false
        try check("Book", nil, completed.row)
        XCTAssertEqual(m.names(completed.row).title, "Book")
    }
    @MainActor func testNameFallbacksAndPrivacyAcrossSources() throws {
        let m = model()
        defer { m.stop() }
        for source in Source.allCases {
            func row(_ project: String, _ name: String?) -> Row {
                Row(signal: Signal(source, "id", .waiting, label: project, conversation: name), serial: 1)
            }
            m.showConversationNames = true
            XCTAssertEqual(m.names(row("Workspace", "Topic")).title, "Topic")
            XCTAssertEqual(m.names(row("Workspace", "Topic")).project, "Workspace")
            XCTAssertNil(m.names(row("Workspace", "Workspace")).project)
            XCTAssertEqual(m.names(row("Workspace", "  ")).title, "Workspace")
            XCTAssertEqual(m.names(row("", "Topic")).title, "Topic")
            XCTAssertNil(m.names(row("", "Topic")).project)
            XCTAssertEqual(m.names(row("", nil)).title, source.name)
            m.showConversationNames = false
            XCTAssertEqual(m.names(row("", "Topic")).title, source.name)
            XCTAssertTrue(m.expanded)
            XCTAssertEqual(m.names(row("Workspace", "Topic")).title, "Workspace")
        }
    }

    @MainActor func testQuietAndContinuationDoNotAlert() async throws {
        let m = model()
        defer { m.stop() }
        m.accept([Signal(.codex, "d", .completed, run: "1", baseline: true)])
        XCTAssertTrue(m.recent.isEmpty)
        m.accept([
            Signal(.t3, "a", .working, run: "1"), Signal(.t3, "a", .completed, run: "1"),
            Signal(.t3, "a", .working, run: "2"),
        ])
        m.accept([Signal(.orca, "b", .waiting), Signal(.orca, "b", .working)])
        try await Task.sleep(nanoseconds: 590_000_000)
        XCTAssertNil(m.balloon)
        m.quiet = true
        m.accept([Signal(.codex, "d", .waiting, run: "2")])
        XCTAssertNil(m.balloon)
        m.quiet = false
        XCTAssertEqual(m.balloon?.phase, .waiting)
        m.toggle(.codex, false)
        XCTAssertNil(m.balloon)
        XCTAssertTrue(m.waiting.isEmpty)
        XCTAssertEqual(m.workingCount, 2)
    }

    @MainActor func testBurstAndWaitingRestore() async throws {
        let m = model()
        defer { m.stop() }
        m.accept([Signal(.codex, "pin", .waiting, baseline: true)])
        XCTAssertEqual(m.balloon?.source, .codex)
        m.accept([Signal(.orca, "orca", .ended), Signal(.t3, "test", .failed)])
        try await Task.sleep(nanoseconds: 720_000_000)
        XCTAssertEqual(m.balloon?.title, "2 项结束，1 项出错")
        XCTAssertEqual(m.recent.count, 2)
        m.hideCurrent()
        XCTAssertEqual(m.balloon?.target, Key(.codex, "pin"))
        m.confirmAlerts = false
        XCTAssertNil(m.balloon)
        m.confirmAlerts = true
        XCTAssertEqual(m.balloon?.source, .codex)
    }

    @MainActor func testAcknowledgeOneWaitShowsNext() {
        let m = model()
        defer { m.stop() }
        m.accept([
            Signal(.codex, "a", .waiting, at: Date().addingTimeInterval(-4), baseline: true),
            Signal(.codex, "b", .waiting, baseline: true),
        ])
        XCTAssertEqual(m.balloon?.target, Key(.codex, "b"))
        m.hideCurrent(ack: true)
        XCTAssertEqual(m.balloon?.target, Key(.codex, "a"))
        m.hideCurrent(ack: true)
        XCTAssertEqual(m.waiting.count, 2)
        XCTAssertNil(m.balloon)
    }
}
