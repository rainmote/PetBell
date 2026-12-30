import Foundation
import XCTest

@testable import PetBellCore

final class GeminiTests: XCTestCase {
    private let send = "[ChatMessageSender.swift sendChatMessage(_:):1069] Message acknowledged: chat [REDACTED]"
    private let tree =
        "[RobinProcessQueryStreamer.swift finishGenerateResponse(isMessageTreeCompleted:host:):1865]"
    private let loop = "[ChatQueryHandler.swift processStreamResponses(connection:sessionId:):2861]"
    private func ack(_ time: String) -> String { "20261230-1000\(time) [main] \(send)" }
    private func response(_ time: String, _ seconds: String, complete: Bool = true) -> String {
        "20261230-1000\(time) [worker] \(tree) [Stream] [\(seconds)s] RECV#1: isMessageTreeCompleted=\(complete)"
    }
    private func end(_ time: String, _ seconds: String) -> String {
        "20261230-1000\(time) [worker] \(loop) [Stream] [\(seconds)s] Loop exited normally after 3 responses"
    }

    func testOuterResponseLoopCompletesExactlyOnce() throws {
        var turns = GeminiTurns()
        let signals = [
            ack("01.015"), response("03.340", "2.341"), response("03.500", "2.500"),
            "20261230-100003.504 [worker] ClientGenerateResponseStream.endOfData",
            end("03.650", "2.650"), end("03.652", "2.652"),
            "20261230-100004.000 [main] ChatStore: Async response completed. isCompleted=true",
        ].compactMap { turns.consume($0) }
        XCTAssertEqual(signals.map(\.source), [.gemini])
        let event = try XCTUnwrap(signals.first)
        XCTAssertEqual(event.phase, .completed)
        XCTAssertTrue(event.label.isEmpty)
        XCTAssertNil(event.conversation)
        XCTAssertFalse(event.run.isEmpty)
        XCTAssertNil(LocalLink.thread(event.key))
    }

    func testParallelChatsAreMatchedByStreamOriginAndChildCompletionDoesNotCloseParent() {
        var turns = GeminiTurns()
        XCTAssertNil(turns.consume(ack("00.004")))
        XCTAssertNil(turns.consume(ack("02.008")))
        // Inner operations have no desktop send receipt.
        XCTAssertNil(turns.consume(response("06.000", "1.000")))
        XCTAssertNil(turns.consume(end("06.100", "1.100")))
        XCTAssertNil(turns.consume(response("08.000", "6.000")))
        XCTAssertNil(turns.consume(response("08.020", "8.020")))
        let shorter = turns.consume(end("08.040", "6.040"))
        let longer = turns.consume(end("08.080", "8.080"))
        XCTAssertNotNil(shorter)
        XCTAssertNotNil(longer)
        XCTAssertNotEqual(shorter?.key, longer?.key)
    }

    func testWorkerMarkersDuringResponseCannotFinishTheUserTurn() {
        for flag in [" isSubagent=true", " isBackgroundTaskWakeup=true"] {
            var turns = GeminiTurns()
            XCTAssertNil(turns.consume(ack("01.001")))
            XCTAssertNil(turns.consume(response("02.000", "1") + flag))
            XCTAssertNil(turns.consume(end("02.030", "1.030")))
            XCTAssertNil(turns.consume(response("03.000", "2")))
            XCTAssertNil(turns.consume(end("03.030", "2.030") + flag))
            XCTAssertEqual(turns.consume(end("04.000", "3"))?.phase, .completed)
        }
    }

    func testAmbiguousReceiptsDoNotAssignAResponseToEitherChat() {
        var turns = GeminiTurns()
        for line in [ack("01.000"), ack("01.020"), response("02.000", "1"), end("03.000", "2")] {
            XCTAssertNil(turns.consume(line))
        }
    }

    func testNoNotificationForPartialAbortedBackgroundOrUnmatchedStreams() {
        var turns = GeminiTurns()
        for line in [
            ack("01.000") + " isSubagent=true", response("02.000", "1"), end("03.000", "2"),
            ack("04.000") + " isBackgroundTaskWakeup=true", response("05.000", "1"), end("06.000", "2"),
            ack("07.000"), response("08.000", "1", complete: false), end("09.000", "2"),
            ack("10.000"), response("11.000", "1"),
            end("12.000", "2").replacingOccurrences(
                of: "exited normally", with: "cancelled"),
            ack("13.000"), end("14.000", "1"), response("15.000", "2"), end("16.000", "2.910"),
            "20261230-100017.000 [main] ChatStore: Async response completed. isCompleted=true",
            "20261230-100017.000 [main] [Subagent.swift done()] Message acknowledged: chat [REDACTED]",
            response("18.000", "1"), end("19.000", "2"),
        ] { XCTAssertNil(turns.consume(line), line) }
    }

    func testDesktopOnlySilentBaselinePartialLineRotationAndReopen() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let home = Home(root: root, env: [:])
        let feed = GeminiFeed(home)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss.SSS"
        let now = try XCTUnwrap(formatter.date(from: "20261230-100003.000"))
        let missing = await feed.tick(appRunning: false, now: now)
        XCTAssertEqual(missing.1.state, .offline)
        XCTAssertFalse(fm.fileExists(atPath: home.geminiLogs.path))
        try fm.createDirectory(at: home.geminiLogs, withIntermediateDirectories: true)
        let first = home.geminiLogs.appendingPathComponent("diagnostic20261230-100000-A.log")
        let second = home.geminiLogs.appendingPathComponent("diagnostic20261230-100004-B.log")
        let old = [ack("00.000"), response("01.000", "1"), end("02.000", "2"), ack("02.500")]
        try Data((old.joined(separator: "\n") + "\n").utf8).write(to: first)
        let initial = await feed.tick(appRunning: true, now: now)
        XCTAssertEqual(initial.1.state, .active)
        XCTAssertTrue(initial.0.isEmpty)
        let live = response("03.500", "1") + "\n" + end("04.000", "1.500")
        try Data((live + "\n").utf8).write(to: home.geminiLogs.appendingPathComponent("launcher.log"))
        try Data(live.utf8).write(to: second)
        let partial = await feed.tick(appRunning: true, now: now.addingTimeInterval(1))
        XCTAssertTrue(partial.0.isEmpty)
        let out = try FileHandle(forWritingTo: second)
        defer { try? out.close() }
        try out.seekToEnd()
        try out.write(contentsOf: Data([10]))
        let next = await feed.tick(appRunning: true, now: now.addingTimeInterval(2))
        XCTAssertEqual(next.0.map(\.source), [.gemini])
        let repeated = await feed.tick(appRunning: true, now: now.addingTimeInterval(3))
        XCTAssertTrue(repeated.0.isEmpty)
        let stopped = await feed.tick(appRunning: false, now: now.addingTimeInterval(4))
        XCTAssertEqual(stopped.1.state, .ready)
        let reopened = await feed.tick(appRunning: true, now: now.addingTimeInterval(5))
        XCTAssertTrue(reopened.0.isEmpty)
    }
}
