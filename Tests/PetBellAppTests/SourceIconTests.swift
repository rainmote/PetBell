import AppKit
import PetBellCore
import UserNotifications
import XCTest

@testable import PetBell

final class SourceIconTests: XCTestCase {
    @MainActor private func icon() -> NSImage {
        NSImage(size: NSSize(width: 32, height: 32), flipped: false) { rect in
            NSColor(srgbRed: 0.25, green: 0.5, blue: 1, alpha: 1).setFill()
            rect.fill()
            return true
        }
    }
    @MainActor private func sample(_ source: Source, _ id: Int, phase: Phase = .completed) -> Row {
        Row(signal: Signal(source, "fixture-\(id)", phase, run: "run-\(id)", label: "Hidden Project"), serial: id)
    }

    func testAppMappingKeepsClaudeCLISeparateFromItsTerminal() {
        XCTAssertEqual(Source.t3.iconBundleIDs, ["com.t3tools.t3code", "com.t3tools.t3code.nightly"])
        XCTAssertEqual(Source.orca.iconBundleIDs.first, "com.stablyai.orca")
        XCTAssertEqual(Source.alma.iconBundleIDs, ["com.yetone.alma"])
        XCTAssertEqual(Source.gemini.iconBundleIDs, ["com.google.GeminiMacOS"])
        XCTAssertEqual(Source.antigravity.iconBundleIDs, ["com.google.antigravity"])
        XCTAssertEqual(Source.codex.iconBundleIDs.first, "com.openai.codex")
        XCTAssertEqual(Source.openDesign.iconBundleIDs.first, "io.open-design.desktop")
        for source in Source.allCases where source != .claude {
            XCTAssertEqual(source.launchBundleIDs, source.iconBundleIDs)
        }
        XCTAssertTrue(Source.claude.launchBundleIDs.contains("com.apple.Terminal"))
        XCTAssertFalse(Source.claude.iconBundleIDs.contains("com.apple.Terminal"))
        XCTAssertFalse(Source.claude.iconBundleIDs.contains("com.mitchellh.ghostty"))
    }

    @MainActor func testIconsAreMaterializedOnceIncludingCachedMissesAndRefresh() throws {
        var counts = [Source: Int]()
        let icons = SourceIcons { source in
            counts[source, default: 0] += 1
            return source == .t3 ? nil : self.icon()
        }
        let source = Source.openDesign
        let original = try XCTUnwrap(icons.image(source))
        XCTAssertTrue(icons.image(source) === original)
        let data = try XCTUnwrap(icons.thumbnail(source))
        let png = try XCTUnwrap(NSBitmapImageRep(data: data))
        XCTAssertEqual(png.pixelsWide, 128)
        XCTAssertEqual(png.pixelsHigh, 128)
        XCTAssertGreaterThan(try XCTUnwrap(png.colorAt(x: 64, y: 64)).alphaComponent, 0.9)
        XCTAssertEqual(icons.thumbnail(source), data)
        XCTAssertNil(icons.image(.t3))
        XCTAssertNil(icons.thumbnail(.t3))
        XCTAssertEqual(counts, [source: 1, .t3: 1])
        icons.refresh(bundleID: "unrelated.application")
        XCTAssertTrue(icons.image(source) === original)
        icons.refresh(bundleID: "io.open-design.desktop")
        XCTAssertFalse(icons.image(source) === original)
        XCTAssertNil(icons.image(.t3))
        XCTAssertEqual(counts, [source: 2, .t3: 2])
    }

    @MainActor func testLocalProviderMarkRejectsLinksAndActiveContent() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = root.appendingPathComponent("Example.app")
        let folder = app.appendingPathComponent(
            "Contents/Resources/open-design-web-standalone/apps/web/public/agent-icons")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("claude.svg")
        let data = Data(
            #"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24"><path fill="red" d="M1 1H23V23H1Z"/></svg>"#
                .utf8)
        XCTAssertNil(SourceIcons.localClaudeMark(in: app))
        try data.write(to: file)
        XCTAssertTrue(try XCTUnwrap(SourceIcons.localClaudeMark(in: app)).isValid)
        try Data("<svg><path/><script/></svg>".utf8).write(to: file)
        XCTAssertNil(SourceIcons.localClaudeMark(in: app))
        try FileManager.default.removeItem(at: file)
        let outside = root.appendingPathComponent("outside.svg")
        try data.write(to: outside)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: outside)
        XCTAssertNil(SourceIcons.localClaudeMark(in: app))
    }

    @MainActor func testDesktopCompletionIconsAndReturnTargets() throws {
        let m = PetModel(preview: true)
        defer { m.stop() }
        m.enabled = [.gemini, .antigravity]
        m.sounds = false
        m.messages = false
        XCTAssertNotEqual(Source.gemini.mark, Source.antigravity.mark)
        for (source, name) in [(Source.gemini, "Gemini"), (.antigravity, "Antigravity")] {
            XCTAssertNotNil(NSImage(systemSymbolName: source.mark, accessibilityDescription: nil))
            let row = sample(source, 1)
            let visit = UUID()
            m.announce(row, noticeID: visit)
            let balloon = try XCTUnwrap(m.balloon)
            XCTAssertTrue(balloon.title.hasPrefix(name + " · "))
            XCTAssertEqual(balloon.iconSources, [source])
            XCTAssertEqual(balloon.source, source)
            XCTAssertEqual(balloon.target, row.id)
            XCTAssertEqual(balloon.noticeID, visit)
            m.returnTo(source, target: balloon.target, noticeID: visit)
            XCTAssertNil(m.balloon)
        }
    }

    @MainActor func testDesktopDiagnosticsReportScopeWithoutFeedNotes() {
        let m = PetModel(preview: true)
        defer { m.stop() }
        m.enabled = [.gemini, .antigravity]
        m.info(.gemini, FeedInfo(.active, "private feed note"))
        m.toggle(.antigravity, false)
        let report = m.healthReport()
        XCTAssertTrue(report.contains("Gemini 监听中 · 本机桌面应用 · 仅顶层任务完成"))
        XCTAssertTrue(report.contains("Antigravity 已关闭 · 本机桌面应用 · 仅顶层任务完成"))
        XCTAssertFalse(report.contains("private feed note"))
    }

    @MainActor func testSingleWaitingAndResumedReminderRetainSourceAndRoute() throws {
        let m = PetModel(preview: true)
        defer { m.stop() }
        m.quiet = false
        m.sounds = false
        m.messages = false
        m.enabled = Set(Source.allCases)
        m.confirmAlerts = true
        for source in Source.allCases where !source.desktopCompletionOnly {
            let row = sample(source, 1, phase: .waiting)
            let visit = UUID()
            m.announce(row, noticeID: visit)
            XCTAssertEqual(m.balloon?.iconSources, [source])
            XCTAssertEqual(m.balloon?.source, source)
            XCTAssertEqual(m.balloon?.target, row.id)
            XCTAssertEqual(m.balloon?.noticeID, visit)
            m.hideCurrent()
        }
        m.accept([Signal(.openDesign, "w", .waiting, baseline: true)])
        m.announce(sample(.t3, 3))
        XCTAssertEqual(m.balloon?.iconSources, [.t3])
        m.hideCurrent()
        XCTAssertEqual(m.balloon?.iconSources, [.openDesign])
        XCTAssertTrue(try XCTUnwrap(m.balloon).pinned)
    }

    @MainActor func testGroupedIconsAreUniqueNewestFirstAndNeverHijackActivity() throws {
        let m = PetModel(preview: true)
        defer { m.stop() }
        m.sounds = false
        m.messages = false
        m.announce(sample(.orca, 1))
        m.announce(sample(.orca, 2))
        let one = try XCTUnwrap(m.balloon)
        XCTAssertNil(one.source)
        XCTAssertNil(one.target)
        XCTAssertEqual(one.iconSources, [.orca])
        XCTAssertEqual(one.sub, "Orca · 查看动态")
        m.announce(sample(.codex, 3, phase: .failed))
        XCTAssertEqual(m.balloon?.iconSources, [.codex, .orca])
        XCTAssertEqual(m.balloon?.phase, .failed)
        XCTAssertEqual(m.balloon?.sub, "Codex、Orca")
        m.announce(sample(.openDesign, 4))
        m.announce(sample(.t3, 5))
        m.announce(sample(.claude, 6))
        m.announce(sample(.orca, 7))
        let group = try XCTUnwrap(m.balloon)
        XCTAssertEqual(group.iconSources, [.orca, .claude, .t3, .openDesign, .codex])
        XCTAssertEqual(group.sub, "5 个应用 · 查看动态")
        XCTAssertNil(group.target)
        XCTAssertNil(group.source)
        XCTAssertNil(group.noticeID)
    }

    @MainActor func testSampleIsClearlyMarkedAndHasNoLiveDestination() {
        let m = PetModel(preview: true)
        defer { m.stop() }
        m.sounds = false
        m.messages = false
        m.enabled = [.orca]
        m.test(.waiting)
        XCTAssertEqual(m.balloon?.iconSources, [.orca])
        XCTAssertEqual(m.balloon?.demo, true)
        XCTAssertTrue(m.balloon?.title.contains("示例") == true)
        XCTAssertNil(m.balloon?.source)
        XCTAssertNil(m.balloon?.target)
        XCTAssertTrue(m.recent.isEmpty)
        m.enabled.removeAll()
        m.test(.completed)
        XCTAssertTrue(m.balloon?.iconSources.isEmpty == true)
    }
}
