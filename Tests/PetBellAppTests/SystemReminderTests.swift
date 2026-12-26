import AppKit
import PetBellCore
import UserNotifications
import XCTest

@testable import PetBell

final class SystemReminderTests: XCTestCase {
    private var root: URL!
    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("petbell-notice-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws {
        if let root {
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), [])
            try? FileManager.default.removeItem(at: root)
        }
    }
    @MainActor private func png() throws -> Data {
        let icons = SourceIcons { _ in
            NSImage(size: NSSize(width: 64, height: 64), flipped: false) { frame in
                NSColor.systemBlue.setFill()
                frame.fill()
                return true
            }
        }
        return try XCTUnwrap(icons.thumbnail(.codex))
    }
    @MainActor private func fixture(_ data: Data?, dir: URL? = nil) -> SystemReminder {
        let row = Row(signal: Signal(.codex, "never-export", .completed, label: "hidden-title"), serial: 2)
        let balloon = Balloon(title: "Codex · 任务完成了", sub: "点这里返回应用", phase: .completed, source: .codex)
        return SystemReminder(id: "notice-id", note: balloon, row: row, thumbnail: data, directory: dir ?? root)
    }

    @MainActor func testPNGIsLocalPrivateAnonymousAndUniquePerDelivery() async throws {
        let data = try png()
        let event = fixture(data)
        var files = Set<URL>()
        for _ in 1...2 {
            try await event.deliver(ifCurrent: { true }) { request in
                let content = request.content
                XCTAssertEqual(request.identifier, "notice-id")
                XCTAssertEqual(content.threadIdentifier, "codex")
                XCTAssertEqual(content.userInfo as? [String: String], ["app": "codex"])
                XCTAssertEqual(content.body, "点这里返回应用")
                XCTAssertEqual(content.attachments.count, 1)
                let attachment = try XCTUnwrap(content.attachments.first)
                let file = attachment.url
                XCTAssertTrue(file.isFileURL)
                XCTAssertEqual(file.pathExtension, "png")
                XCTAssertEqual(attachment.type, "public.png")
                XCTAssertEqual(attachment.identifier, "source")
                XCTAssertTrue(files.insert(file).inserted)
                XCTAssertFalse(file.lastPathComponent.contains("notice-id"))
                XCTAssertFalse(file.lastPathComponent.contains("codex"))
                let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
                XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
                XCTAssertEqual(try Data(contentsOf: file), data)
            }
            XCTAssertTrue(files.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) })
        }
        XCTAssertTrue(event.plain.content.attachments.isEmpty)
    }

    @MainActor func testAttachmentRejectionFallsBackOnceWithSameIDAndRoute() async throws {
        let reminder = fixture(try png())
        var calls = [Int]()
        try await reminder.deliver(ifCurrent: { true }) { request in
            calls.append(request.content.attachments.count)
            XCTAssertEqual(request.identifier, reminder.plain.identifier)
            XCTAssertEqual(request.content.title, reminder.plain.content.title)
            XCTAssertEqual(request.content.body, reminder.plain.content.body)
            XCTAssertEqual(request.content.threadIdentifier, "codex")
            XCTAssertEqual(request.content.userInfo as? [String: String], ["app": "codex"])
            if calls.count == 1 { throw NSError(domain: UNErrorDomain, code: UNError.attachmentCorrupt.rawValue) }
        }
        XCTAssertEqual(calls, [1, 0])
    }

    @MainActor func testMissingIconLargeFileOrUnwritableFolderStillSendsPlainOnce() async throws {
        let events = [
            fixture(nil), fixture(Data()), fixture(Data(repeating: 1, count: 262145)),
            fixture(try png(), dir: root.appendingPathComponent("missing")),
        ]
        for event in events {
            var sizes = [Int]()
            try await event.deliver(ifCurrent: { true }) { sizes.append($0.content.attachments.count) }
            XCTAssertEqual(sizes, [0])
        }
    }

    @MainActor func testRescindedWaitCannotBeReissuedByFallback() async throws {
        let event = fixture(try png())
        var current = true
        var calls = 0
        try await event.deliver(ifCurrent: { current }) { request in
            calls += 1
            XCTAssertEqual(request.content.attachments.count, 1)
            current = false
            throw NSError(domain: UNErrorDomain, code: UNError.attachmentMoveIntoDataStoreFailed.rawValue)
        }
        try await event.deliver(ifCurrent: { current }) { _ in calls += 1 }
        XCTAssertEqual(calls, 1)
    }

    @MainActor func testDeniedNotificationsNeverRetriedAndFilesRemoved() async throws {
        let event = fixture(try png())
        var calls = 0
        do {
            try await event.deliver(ifCurrent: { true }) { _ in
                calls += 1
                throw NSError(domain: UNErrorDomain, code: UNError.notificationsNotAllowed.rawValue)
            }
            XCTFail("The permission error must reach the caller")
        } catch {
            XCTAssertEqual((error as NSError).code, UNError.notificationsNotAllowed.rawValue)
        }
        XCTAssertEqual(calls, 1)
    }

    @MainActor func testDemoAttachmentHasNoSourceRoutingInformation() async throws {
        let note = Balloon(title: "示例", sub: "点按收起", phase: .waiting, demo: true, representedSources: [.orca])
        let sample = SystemReminder(id: "demo", note: note, row: nil, thumbnail: try png(), directory: root)
        try await sample.deliver(ifCurrent: { true }) { request in
            XCTAssertTrue(request.content.userInfo.isEmpty)
            XCTAssertTrue(request.content.threadIdentifier.isEmpty)
            XCTAssertEqual(request.content.attachments.count, 1)
            // Mimic Notification Center consuming the file before invoking its completion handler.
            try FileManager.default.removeItem(at: XCTUnwrap(request.content.attachments.first?.url))
        }
    }
}
