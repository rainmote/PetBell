import Foundation
import XCTest

@testable import PetBellCore

private actor Recorder {
    var signals = [Signal]()
    var links = [FeedInfo]()
    func record(_ events: [Signal], link: FeedInfo) {
        for s in events where !s.baseline { print("T3 event:", s.phase.rawValue, s.detail) }
        signals += events
        links.append(link)
    }
    var ready: Bool { links.last?.note.contains("WebSocket") == true }
}

// This opt-in path requires an isolated fixture. It never submits a prompt in the user's home.
final class LiveTests: XCTestCase {
    func testIsolatedServer() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let dir = env["PETBELL_TEST_LAB"] else {
            throw XCTSkip("set PETBELL_TEST_LAB for the local test server")
        }
        let folder = URL(fileURLWithPath: dir, isDirectory: true)
        guard folder.lastPathComponent.hasPrefix("petbell-t3.") else {
            XCTFail("expected fixture")
            return
        }
        let root = folder.appendingPathComponent("env")
        let cli = root.appendingPathComponent("bin/t3")
        let project = folder.appendingPathComponent("project")
        let h = Home(root: folder, env: ["T3CODE_HOME": root.path])
        let settings = try XCTUnwrap(json(Data(contentsOf: root.appendingPathComponent("userdata/settings.json"))))
        guard let instances = settings["providerInstances"] as? Object,
            let stub = (instances["lab-codex"] as? Object)?["config"] as? Object,
            let path = stub["binaryPath"] as? String, let provider = stub["homePath"] as? String,
            URL(fileURLWithPath: path).resolvingSymlinksInPath().path
                == folder.appendingPathComponent("bin/codex").resolvingSymlinksInPath().path,
            URL(fileURLWithPath: provider).resolvingSymlinksInPath().path
                == folder.appendingPathComponent("provider").resolvingSymlinksInPath().path,
            let status = json(try Data(contentsOf: h.runtime)), T3Live.loopback(status) != nil
        else {
            XCTFail("isolated T3 fixture required")
            return
        }
        let report = Recorder()
        let live = T3Live(h) { s, l in await report.record(s, link: l) }
        func connect() async throws {
            await live.tick()
            for _ in 0..<55 {
                if await report.ready { return }
                try await Task.sleep(nanoseconds: 160_000_000)
            }
            throw NSError(domain: "PetBell.WebSocketTimeout", code: 1)
        }
        func start(_ text: String) async throws -> String {
            let response = await Command.read(
                cli,
                [
                    "thread", "start", project.path, text, "--base-dir", root.path,
                    "--title", "PetBell synthetic test", "--provider", "lab-codex", "--model", "gpt-5.4", "--json",
                ], timeout: 12)
            return try XCTUnwrap(response.flatMap { json($0)?["threadId"] as? String })
        }
        func waitFor(_ key: String, _ phase: Phase) async throws {
            for _ in 0..<60 {
                if await report.signals.contains(where: {
                    $0.key.session == key && $0.phase == phase && !$0.baseline
                }) {
                    return
                }
                try await Task.sleep(nanoseconds: 100_000_000)
            }
            XCTFail("T3 did not deliver \(phase)")
        }
        func alerts(_ id: String) async -> [Phase] {
            var ledger = Ledger()
            let events = await report.signals.filter { $0.key.session == id }
            return events.compactMap { ledger.push($0)?.row.phase }
        }
        try await connect()
        let first = try await start("local_test")
        try await waitFor(first, .working)
        try await waitFor(first, .completed)
        XCTAssertEqual(
            T3Database.read(h.t3DB, baseline: false)?.first { $0.key.session == first }?.phase, .completed)
        let question = try await start("need-approval")
        try await waitFor(question, .waiting)
        let liveWait = await report.signals.last { $0.key.session == question && $0.phase == .waiting }
        XCTAssertEqual(liveWait?.conversation, "PetBell synthetic test")
        let dbWait = T3Database.read(h.t3DB, baseline: false)?.first { $0.key.session == question }
        XCTAssertNotNil(dbWait?.requestID)
        XCTAssertEqual(liveWait?.requestID, dbWait?.requestID)
        XCTAssertEqual(dbWait?.conversation, "PetBell synthetic test")
        XCTAssertEqual(dbWait?.label, "PetBell fixture")
        XCTAssertEqual(liveWait?.label, dbWait?.label)
        XCTAssertEqual(
            T3Database.read(h.t3DB, baseline: false)?.first { $0.key.session == question }?.phase, .waiting)

        // Drop the socket while blocked, observe completion over SQLite and reconnect.
        await live.tick(allowWebsocket: false)
        for _ in 0..<50 {
            try await Task.sleep(nanoseconds: 150_000_000)
            await live.tick(allowWebsocket: false)
            if await report.signals.last(where: { $0.key.session == question })?.phase == .completed { break }
        }
        let db = await report.links.last
        XCTAssertEqual(db?.note, "本机只读数据库")
        let fallback = await alerts(question)
        XCTAssertEqual(fallback, [.waiting, .completed])
        try await connect()
        let a = await alerts(first), b = await alerts(question)
        XCTAssertEqual(a, [.completed])
        XCTAssertEqual(b, [.waiting, .completed])
        await live.stop()
    }

    func testLocalAlmaReadOnly() async throws {
        guard ProcessInfo.processInfo.environment["PETBELL_ALMA_READ"] == "1" else {
            throw XCTSkip("optional native Alma desktop check")
        }
        let home = Home()
        XCTAssertNotNil(AlmaHost.find(home))
        if let rollout = ProcessInfo.processInfo.environment["PETBELL_ALMA_ROLLOUT"] {
            let file = URL(fileURLWithPath: rollout)
            XCTAssertTrue(CLIHost.managesRollout(file, home: home))
        }
        for key in ["HC_TERMINAL_ID", "HERDR_PANE_ID"] {
            let raw: Object = ["session_id": "s", "hook_event_name": "PermissionRequest"]
            XCTAssertNil(BridgeEvent.permission(.codex, raw: raw, environment: [key: "p"]))
        }
        let feed = AlmaFeed(home) { events, owned in
            print("Alma native events", events.count, "managed CLI sessions", owned.count)
            XCTAssertTrue(events.allSatisfy { $0.source == .alma })
        }
        var link = await feed.tick()
        for _ in 0..<35 {
            if link.state == .active { break }
            try await Task.sleep(for: .milliseconds(200))
            link = await feed.tick()
        }
        await feed.stop()
        XCTAssertEqual(link.state, .active)
    }

    func testLocalReadOnly() async throws {
        guard ProcessInfo.processInfo.environment["PETBELL_LOCAL_READ"] == "1" else {
            throw XCTSkip("optional local read")
        }
        let home = Home()
        if let cli = home.cli(.orca) {
            var orca = OrcaTracker()
            let result = await Command.read(cli, ["agent", "list", "--environment", "local", "--json"])
            let data = try XCTUnwrap(result)
            let events = try XCTUnwrap(orca.list(data))
            print("Orca", events.count, events.filter { $0.phase.active }.count)
            print("Orca named", events.filter { $0.conversation?.isEmpty == false }.count)
            XCTAssertTrue(events.allSatisfy { $0.baseline })
        }
        for s in [Source.codex, .claude] {
            let feed = JournalFeed(home, source: s)
            let (signals, link) = await feed.tick(hosts: [.t3, .openDesign])
            print(s, "named", signals.filter { $0.conversation?.isEmpty == false }.count)
            print(s, link.state, "initial", signals.count, "active", signals.filter { $0.phase.active }.count)
            XCTAssertTrue(signals.allSatisfy { $0.baseline })
        }
        let designDB = home.openDesignData.appendingPathComponent("app.sqlite")
        if FileManager.default.fileExists(atPath: designDB.path) {
            let design = OpenDesignFeed(home)
            let initial = await design.tick(appRunning: true)
            XCTAssertEqual(initial.1.state, .active)
            XCTAssertTrue(initial.0.allSatisfy(\.baseline))
            print("Open Design", initial.0.count, "active", initial.0.filter { $0.phase.active }.count)
            print("Open Design named", initial.0.filter { $0.conversation?.isEmpty == false }.count)
            let check = await design.tick(appRunning: true, force: true)
            XCTAssertEqual(check.1.state, .active)
        }
        if FileManager.default.fileExists(atPath: home.t3DB.path) {
            let events = try XCTUnwrap(T3Database.read(home.t3DB, baseline: true))
            print("T3", events.count, "active", events.filter { $0.phase.active }.count)
            print("T3 named", events.filter { $0.conversation?.isEmpty == false }.count)
        }
    }
}
