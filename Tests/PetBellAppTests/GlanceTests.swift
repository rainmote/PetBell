import AppKit
import Foundation
import PetBellCore
import XCTest

@testable import PetBell

final class GlanceTests: XCTestCase {
    @MainActor private func model(_ store: HistoryStore? = nil) -> PetModel {
        let m = PetModel(preview: true, history: store)
        m.enabled = Set(Source.allCases)
        m.sounds = false
        m.quiet = false
        m.setupPending = false
        m.confirmAlerts = true
        m.finishAlerts = true
        m.hoverEnabled = true
        return m
    }
    private func notice(
        _ source: Source, phase: Phase = .completed, at: Date, key: String = "a", sequence: Int = 1,
        opened: Bool = false
    ) -> Notice {
        let signal = Signal(source, key, phase, run: "run-\(sequence)", label: "private label", at: at)
        return Notice(Row(signal: signal, serial: sequence), at: at, opened: opened)
    }
    func testOnlyUnopenedSuccessfulCompletionsWithinOneHour() {
        let now = Date()
        let keep = notice(.t3, at: now.addingTimeInterval(-3599.99))
        let first = notice(.openDesign, at: now)
        let rows = [
            keep, notice(.orca, at: now.addingTimeInterval(-3600)), notice(.t3, at: now.addingTimeInterval(10)),
            notice(.codex, phase: .cancelled, at: now), notice(.t3, phase: .failed, at: now),
            notice(.orca, phase: .ended, at: now),
            notice(.claude, phase: .waiting, at: now), notice(.orca, at: now, opened: true), first,
            notice(.codex, at: now),
        ]
        let s = GlanceSnapshot(active: [], recent: rows, enabled: [.t3, .openDesign, .claude, .orca], now: now)
        XCTAssertEqual(s.done.map(\.id), [first.id, keep.id])
        XCTAssertFalse(s.empty)
        XCTAssertTrue(
            GlanceSnapshot(
                active: [], recent: rows, enabled: [.t3, .openDesign], now: now.addingTimeInterval(3700)
            ).empty)
    }
    @MainActor func testActivityIsIndependentOfOpeningOneCompletionAndSingleSessionRounds() async {
        let m = model(), now = Date()
        let old = notice(.codex, at: now.addingTimeInterval(-300), sequence: 1)
        let newer = notice(.codex, at: now.addingTimeInterval(-60), sequence: 2)
        m.record(old)
        m.record(newer)
        m.accept([
            Signal(.codex, "a", .working, run: "run-3", baseline: true),
            Signal(.openDesign, "b", .waiting, baseline: true),
        ])
        XCTAssertEqual(m.glance().live.map(\.phase), [.waiting, .working])
        XCTAssertEqual(m.glance().done.map(\.id), [newer.id, old.id])
        XCTAssertEqual(m.unread.count, 2)
        m.setPanelVisible(true)
        XCTAssertTrue(m.unread.isEmpty)
        XCTAssertEqual(m.glance().done.count, 2)
        m.returnTo(.codex, target: old.row.id, noticeID: old.id)
        XCTAssertEqual(m.glance().done.map(\.id), [newer.id])
        XCTAssertEqual(m.glance().live.count, 2)
        m.returnTo(.codex, target: newer.row.id)
        XCTAssertEqual(m.glance().done.map(\.id), [newer.id])
        m.toggle(.codex, false)
        XCTAssertEqual(m.glance().live.map(\.source), [.openDesign])
        XCTAssertTrue(m.glance().done.isEmpty)
        m.toggle(.codex, true)
        XCTAssertEqual(m.glance().done.map(\.id), [newer.id])
        m.clear()
        XCTAssertTrue(m.glance().done.isEmpty)
        m.stop()
    }
    @MainActor func testActualBubbleAndSystemNotificationCarryVisitIdentity() async throws {
        let m = model()
        m.accept([Signal(.codex, "a", .completed, run: "1")])
        try await Task.sleep(nanoseconds: 660_000_000)
        let first = try XCTUnwrap(m.balloon)
        XCTAssertEqual(first.noticeID, m.glance().done.first?.id)
        m.hideCurrent(ack: true)
        XCTAssertEqual(m.glance().done.count, 1, "Closing is not opening a task")
        m.accept([Signal(.codex, "a", .completed, run: "2")])
        try await Task.sleep(nanoseconds: 660_000_000)
        let second = try XCTUnwrap(m.balloon)
        XCTAssertNotEqual(second.noticeID, first.noticeID)
        m.openedNotification(try XCTUnwrap(first.noticeID).uuidString, source: .codex)
        XCTAssertEqual(m.glance().done.map(\.id), [second.noticeID!])
        XCTAssertEqual(m.balloon?.id, second.id)
        m.returnTo(.codex, target: second.target, noticeID: second.noticeID)
        XCTAssertTrue(m.glance().done.isEmpty)
        XCTAssertNil(m.balloon)
        m.stop()
    }

    @MainActor func testOpenDesignSilentBaselineAndClickSurviveRestartEvenWithClockSkew() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        let store = HistoryStore(Home(root: base, env: [:]))
        let m = model(store)
        let finish = Date().addingTimeInterval(-260)
        let a = Signal(
            .openDesign, "opaque-A", .completed, run: "task-A", label: "Confidential draft", at: finish,
            baseline: true)
        var b = Signal(
            .openDesign, "opaque-B", .completed, run: "task-B", label: "Mockup", at: finish, baseline: true)
        m.accept([a, b])
        m.restoreDesignCompletions([a, b])
        m.restoreDesignCompletions([a, b])
        XCTAssertEqual(m.glance().done.count, 2)
        XCTAssertTrue(m.unread.isEmpty)
        XCTAssertNil(m.balloon)
        let clicked = try XCTUnwrap(b.designCompletionID)
        m.markOpened(clicked)
        m.stop()
        let text = try String(contentsOf: store.url, encoding: .utf8)
        for secret in ["opaque-A", "task-A", "task-B", "Confidential", "Mockup"] {
            XCTAssertFalse(text.contains(secret))
        }
        let again = model(store)
        b.at = finish.addingTimeInterval(0.025)
        again.restoreDesignCompletions([a, b])
        XCTAssertEqual(again.recent.count, 2)
        XCTAssertEqual(again.glance().done.first?.row.label, "Confidential draft")
        XCTAssertEqual(again.glance().done.count, 1)
        again.clear()
        again.restoreDesignCompletions([a, b])
        XCTAssertTrue(again.recent.isEmpty)
        again.stop()
    }

    @MainActor func testRecordedBurstKeepsEarlierUnopenedRowsUntilTheyExpire() async {
        let m = model()
        let now = Date()
        for i in 0..<61 { m.record(notice(.orca, at: now.addingTimeInterval(Double(-i)), sequence: i)) }
        XCTAssertEqual(m.recent.count, HistoryStore.capacity)
        XCTAssertEqual(m.glance(now: now).done.count, 61)
        let last = m.glance(now: now).done.last!
        m.markOpened(last.id)
        XCTAssertEqual(m.glance(now: now).done.count, 60)
        m.trimHistory(now: now.addingTimeInterval(3600))
        XCTAssertTrue(m.glanceOverflow.isEmpty)
        XCTAssertTrue(m.glance(now: now.addingTimeInterval(3600)).done.isEmpty)
        m.stop()
    }

    @MainActor func testOpenDesignTransitionsReachRealModelAndQuestionDismissesOnAnswer() async throws {
        let m = model()
        var tracker = OpenDesignTracker()
        let start = Date()
        m.accept(tracker.batch([Signal(.openDesign, "one", .working, run: "task-1", at: start)], now: start))
        XCTAssertEqual(m.workingCount, 1)
        XCTAssertNil(m.balloon)
        m.accept(tracker.batch([Signal(.openDesign, "one", .waiting, run: "task-1", detail: "等你回答")]))
        try await Task.sleep(nanoseconds: 260_000_000)
        XCTAssertEqual(m.balloon?.phase, .waiting)
        XCTAssertEqual(m.glance().live.map(\.phase), [.waiting])
        m.accept(tracker.batch([Signal(.openDesign, "two", .working, run: "task-2")]))
        XCTAssertNil(m.balloon)
        XCTAssertEqual(m.glance().live.map(\.phase), [.working])
        m.accept(tracker.batch([Signal(.openDesign, "two", .completed, run: "task-2")]))
        try await Task.sleep(nanoseconds: 650_000_000)
        XCTAssertEqual(m.balloon?.phase, .completed)
        XCTAssertTrue(m.glance().live.isEmpty)
        let note = try XCTUnwrap(m.glance().done.first)
        XCTAssertEqual(note.row.source, .openDesign)
        XCTAssertEqual(note.id, m.balloon?.noticeID)
        m.returnTo(.openDesign, target: note.row.id, noticeID: note.id)
        XCTAssertTrue(m.glance().empty)
        m.stop()
    }
    func testHoverDwellCursorBridgeAndReentry() {
        var t = GlanceTrigger()
        XCTAssertFalse(t.update(.pet, at: 0))
        XCTAssertFalse(t.update(.outside, at: 0.12))
        XCTAssertFalse(t.update(.pet, at: 0.15))
        XCTAssertFalse(t.update(.pet, at: 0.21))
        XCTAssertTrue(t.update(.pet, at: 0.50))
        XCTAssertTrue(t.update(.passage, at: 0.51))
        XCTAssertTrue(t.update(.passage, at: 1.18))
        XCTAssertTrue(t.update(.panel, at: 1.22))
        XCTAssertTrue(t.update(.outside, at: 1.23))
        XCTAssertTrue(t.update(.panel, at: 1.37))
        t.close()
        XCTAssertFalse(t.update(.pet, at: 2))
        XCTAssertFalse(t.update(.pet, at: 4))
        XCTAssertFalse(t.update(.outside, at: 4.1))
        XCTAssertFalse(t.update(.pet, at: 4.2))
        XCTAssertTrue(t.update(.pet, at: 4.55))
        XCTAssertTrue(t.update(.outside, at: 5))
        XCTAssertFalse(t.update(.outside, at: 5.4))
    }
    @MainActor func testPlacementRespectsNegativeDisplaysCornersSmallScreensAndBubble() {
        let regions = [
            NSRect(x: -1800, y: 30, width: 1790, height: 950), NSRect(x: 0, y: 0, width: 1024, height: 720),
            NSRect(x: 0, y: 0, width: 640, height: 330),
        ]
        for screen in regions {
            for x in [screen.minX, screen.midX - 76, screen.maxX - 152] {
                for y in [screen.minY, screen.midY - 76, screen.maxY - 152] {
                    let pet = NSRect(x: x, y: y, width: 152, height: 152)
                    let bubble = NSRect(x: pet.midX - 136, y: pet.maxY - 20, width: 272, height: 94).contained(
                        by: screen)
                    let frame = GlancePlacement.frame(
                        pet: pet, screen: screen, bubble: bubble,
                        size: NSSize(width: GlancePanel.width, height: GlancePanel.maximum))
                    XCTAssertTrue(screen.contains(frame))
                    if screen.width >= 1000 {
                        XCTAssertFalse(frame.intersects(bubble.insetBy(dx: 10, dy: 10)))
                        XCTAssertFalse(frame.intersects(pet.insetBy(dx: 18, dy: 18)))
                    }
                    XCTAssertEqual(
                        GlancePlacement.zone(
                            NSPoint(x: frame.midX, y: frame.midY), overPet: false, pet: pet, panel: frame), .panel)
                }
            }
        }
    }
}
