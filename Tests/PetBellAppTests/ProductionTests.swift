import Foundation
import PetBellCore
import XCTest

@testable import PetBell

final class ProductionTests: XCTestCase {
    @MainActor private func make(_ store: HistoryStore? = nil) -> PetModel {
        let model = PetModel(preview: true, history: store)
        model.enabled = Set(Source.allCases)
        model.quiet = false
        model.confirmAlerts = true
        model.finishAlerts = true
        return model
    }
    @MainActor func testOnboardingDoesNotEnableNotificationsOrHooksInPreview() {
        let model = make()
        defer { model.stop() }
        model.setupPending = true
        model.enabled = []
        model.messages = false
        model.completeSetup(requestNotifications: true)
        XCTAssertFalse(model.setupPending)
        XCTAssertTrue(model.enabled.isEmpty)
        XCTAssertEqual(model.page, .links)
        XCTAssertFalse(model.messages)
        XCTAssertFalse(model.choosingNotifications)
        XCTAssertTrue(model.hooks.isEmpty)
        model.page = .activity
        model.completeSetup()
        XCTAssertEqual(model.page, .activity)
    }

    @MainActor func testRestartKeepsAnonymousUnreadWithoutReplaying() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("petbell-history-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = HistoryStore(Home(root: root, env: [:]))
        let m = make(store)
        m.snooze(minutes: 15)
        m.accept([Signal(.codex, "never-store", .completed, label: "Secret task")])
        try await Task.sleep(nanoseconds: 600_000_000)
        XCTAssertNil(m.balloon)
        XCTAssertEqual(m.unread.count, 1)
        m.stop()
        let restart = make(store)
        XCTAssertEqual(restart.unread.count, 1)
        XCTAssertEqual(restart.recent.first?.row.label, "")
        XCTAssertTrue(restart.running.isEmpty)
        XCTAssertNil(restart.balloon)
        restart.page = .settings
        restart.setPanelVisible(true)
        XCTAssertEqual(restart.unread.count, 1)
        restart.page = .activity
        XCTAssertEqual(restart.unread.count, 0)
        restart.stop()
        XCTAssertTrue(try store.load().unread.isEmpty)
        let off = make(store)
        off.remember = false
        off.stop()
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.url.path))
        XCTAssertEqual(off.recent.count, 1)
        off.clear()
        XCTAssertEqual(off.recent.count, 0)
        off.stop()
    }

    @MainActor func testTimedMuteRestoresUnresolvedPromptOnly() async throws {
        let m = make()
        defer { m.stop() }
        let started = Date()
        m.snooze(minutes: 15, now: started)
        m.accept([Signal(.codex, "a", .waiting), Signal(.t3, "b", .completed)])
        try await Task.sleep(nanoseconds: 610_000_000)
        XCTAssertNil(m.balloon)
        XCTAssertEqual(m.recent.count, 2)
        m.resumeIfDue(now: started.addingTimeInterval(899))
        XCTAssertTrue(m.quiet)
        m.resumeIfDue(now: started.addingTimeInterval(901))
        XCTAssertFalse(m.quiet)
        XCTAssertNil(m.quietUntil)
        XCTAssertEqual(m.balloon?.phase, .waiting)
        m.hideCurrent(ack: true)
        XCTAssertEqual(m.unread.count, 1)
        m.trimHistory(now: started.addingTimeInterval(86420))
        XCTAssertTrue(m.unread.isEmpty)
        XCTAssertTrue(m.recent.isEmpty)
    }

    @MainActor func testNoFlashNoHistoryAfterImmediateResolutionOrDisable() async throws {
        let m = make()
        defer { m.stop() }
        m.accept([Signal(.codex, "a", .waiting), Signal(.codex, "a", .working)])
        m.accept([Signal(.orca, "b", .ended), Signal(.orca, "b", .cancelled)])
        m.accept([Signal(.claude, "c", .waiting)])
        m.toggle(.claude, false)
        try await Task.sleep(nanoseconds: 600_000_000)
        XCTAssertTrue(m.recent.isEmpty)
        XCTAssertTrue(m.unread.isEmpty)
        XCTAssertNil(m.balloon)
    }

    @MainActor func testAlmaClaimsEarlyHookAndLaterJournalOnlyForTheSameProvider() async throws {
        let m = make()
        defer { m.stop() }
        let codex = Key(.codex, "managed")
        m.accept([Signal(.codex, "managed", .waiting)])
        m.takeAlma([Signal(.alma, "pane/1", .waiting, run: "r")], owned: [codex], generation: 0)
        m.accept([Signal(.codex, "managed", .completed), Signal(.claude, "managed", .working)])
        try await Task.sleep(for: .milliseconds(610))
        XCTAssertEqual(m.waiting.map(\.source), [.alma])
        XCTAssertEqual(m.running.filter { $0.phase == .working }.map(\.source), [.claude])
        XCTAssertEqual(m.recent.map(\.row.source), [.alma])
        XCTAssertEqual(m.balloon?.source, .alma)
        XCTAssertEqual(m.balloon?.iconSources, [.alma])
        m.takeAlma([Signal(.alma, "pane/1", .completed, run: "r")], owned: [codex], generation: 0)
        m.accept([Signal(.codex, "managed", .waiting)])
        try await Task.sleep(for: .milliseconds(620))
        XCTAssertEqual(m.recent.map(\.row.source), [.alma, .alma])
        XCTAssertEqual(m.recent.first?.row.phase, .completed)
        XCTAssertTrue(m.waiting.isEmpty)
    }

    @MainActor func testLateAlmaSnapshotRetractsOnlyMatchingCodexCompletion() async throws {
        let m = make()
        defer { m.stop() }
        let key = Key(.codex, "managed")
        m.accept([
            Signal(.codex, key.session, .completed, run: "r", label: "Project"),
            Signal(.codex, "direct", .completed, run: "other", label: "Project"),
        ])
        try await Task.sleep(for: .milliseconds(640))
        XCTAssertEqual(m.recent.count, 2)
        let duplicate = try XCTUnwrap(m.recent.first { $0.row.id == key })
        m.notificationTargets[duplicate.id.uuidString] = key
        m.takeAlma([Signal(.alma, "pane/p", .completed)], owned: [key], generation: 0)
        XCTAssertNil(m.notificationTargets[duplicate.id.uuidString])
        XCTAssertEqual(m.balloon?.target, Key(.codex, "direct"))
        XCTAssertFalse(m.unread.contains(duplicate.id))
        XCTAssertEqual(m.glance().done.map(\.row.id.session), ["direct"])
        try await Task.sleep(for: .milliseconds(640))
        XCTAssertEqual(m.recent.map(\.row.source), [.alma, .codex])
        XCTAssertEqual(m.unread.count, 2)
    }

    @MainActor func testAlmaPaneReleaseDoesNotReplayCodexOrMuteNextIndependentTurn() async throws {
        let m = make()
        defer { m.stop() }
        let key = Key(.codex, "shared")
        m.takeAlma([Signal(.alma, "pane/p", .working)], owned: [key], generation: 0)
        m.accept([Signal(.codex, key.session, .working, run: "managed")])
        m.takeAlma([Signal(.alma, "pane/p", .completed)], owned: [], generation: 0)
        m.accept([Signal(.codex, key.session, .completed, run: "managed")])
        try await Task.sleep(for: .milliseconds(640))
        XCTAssertEqual(m.recent.map(\.row.source), [.alma])
        m.accept([
            Signal(.codex, key.session, .working, run: "next"),
            Signal(.codex, key.session, .completed, run: "next"),
        ])
        try await Task.sleep(for: .milliseconds(640))
        XCTAssertEqual(m.recent.map(\.row.source), [.codex, .alma])
        XCTAssertEqual(m.recent.first?.row.signal.run, "next")
    }

    @MainActor func testDiagnosticDataIsAllowListed() {
        let m = make()
        defer { m.stop() }
        m.info(.codex, FeedInfo(.warning, "/Users/private"))
        m.systemNote = "secret error text"
        m.accept([Signal(.codex, "secret key", .waiting, label: "classified", baseline: true, detail: "prompt")])
        let report = m.healthReport()
        for denied in ["private", "Users", "secret", "classified", "prompt", "session_id", "http://", "Bearer"] {
            XCTAssertFalse(report.contains(denied))
        }
        XCTAssertTrue(report.contains("Codex 需检查"))
    }
}
