import Darwin
import Foundation

@main
enum JournalBenchmark {
    private static func measure(_ label: String, count: Int = 11, block: () async -> Void) async {
        await block()
        var wall = [Double](), process = [Double]()
        for _ in 0..<count {
            let start = DispatchTime.now().uptimeNanoseconds
            let cpu = clock()
            await block()
            process.append(1000 * Double(clock() - cpu) / Double(CLOCKS_PER_SEC))
            wall.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
        }
        let mid = count / 2
        print(
            label,
            String(
                format: "wall median %.2f ms, CPU median %.2f ms, wall range %.2f-%.2f", wall.sorted()[mid],
                process.sorted()[mid], wall.min()!, wall.max()!))
    }

    static func main() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("petbell-bench-\(UUID())")
        defer { try? fm.removeItem(at: root) }
        let home = Home(root: root, env: [:])
        let now = Date()
        let parent = home.claude.appendingPathComponent("projects")
        let folders = try (0..<50).map { i -> URL in
            let folder = parent.appendingPathComponent("-fixture-\(i)")
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            return folder
        }
        for i in 0..<96 {
            let file = folders[i % folders.count].appendingPathComponent("live-\(i).jsonl")
            let row: Object = [
                "type": "user", "uuid": "u\(i)", "sessionId": "s\(i)", "timestamp": now.timeIntervalSince1970,
            ]
            try (JSONSerialization.data(withJSONObject: row) + Data([10])).write(to: file)
        }
        var written = 0
        for old in [0, 1000, 5000] {
            for i in written..<old {
                let file = folders[i % folders.count].appendingPathComponent("archive-\(i).jsonl")
                guard
                    fm.createFile(
                        atPath: file.path, contents: Data(),
                        attributes: [.modificationDate: now.addingTimeInterval(-86400 * 5)])
                else { fatalError() }
            }
            written = old
            let feed = JournalFeed(home, source: .claude)
            let (initial, _) = await feed.tick(now: now)
            precondition(initial.count == 96)
            await measure("Claude \(old) old, 96 current, discover") {
                let (events, _) = await feed.tick(now: now, discoverNew: true)
                precondition(events.isEmpty)
            }
            await measure("Claude \(old) old, 96 current, tick") {
                let (events, _) = await feed.tick(now: now)
                precondition(events.isEmpty)
            }
        }
        let clockLabel = DateFormatter()
        clockLabel.locale = Locale(identifier: "en_US_POSIX")
        clockLabel.calendar = Calendar(identifier: .gregorian)
        clockLabel.dateFormat = "yyyy/MM/dd"
        let folder = home.codex.appendingPathComponent("sessions/" + clockLabel.string(from: now))
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let stamp = iso.string(from: now.addingTimeInterval(-1))
        func line(_ type: String, _ payload: Object) throws -> Data {
            let row: Object = ["timestamp": stamp, "type": type, "payload": payload]
            return try JSONSerialization.data(withJSONObject: row) + Data([10])
        }
        var data = try line("session_meta", ["id": "benchmark", "originator": "Codex Desktop"])
        data += try line("event_msg", ["type": "task_started", "turn_id": "a"])
        for n in 0..<1000 {
            data += try line(
                "response_item", ["type": "function_call_output", "call_id": "c\(n)", "output": "ok"])
        }
        data += try line("event_msg", ["type": "task_complete", "turn_id": "a"])
        try data.write(to: folder.appendingPathComponent("fixture.jsonl"))
        await measure("Codex cold, 1000 tool outputs") {
            let reader = JournalFeed(home, source: .codex)
            let (rows, _) = await reader.tick(now: now)
            precondition(rows.count == 1 && rows.first?.phase == .completed && rows.first?.baseline == true)
        }
        let times = (0..<1000).map { "2026-12-26T12:34:56." + String(format: "%03d", $0) + "Z" }
        await measure("ISO timestamps 1000") {
            var sum: Double = 0
            for t in times { sum += eventDate(t, fallback: .distantPast).timeIntervalSince1970 }
            precondition(sum > 1e12)
        }
    }
}
