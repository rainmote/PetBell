import Foundation

/// The Mac app redacts chat IDs. Its [Stream] clock starts at send time and runs
/// through both the final message tree and the end of the outer response loop.
/// A tool response, sync, CLI exit or background polling result cannot start a turn.
struct GeminiTurns {
    private struct Turn {
        let sent: Date
        var completedStream: Date?
    }
    private var pending = [Turn]()
    private let clock: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss.SSS"
        return formatter
    }()

    mutating func consume(_ line: String) -> Signal? {
        let sent =
            line.contains("[ChatMessageSender.swift sendChatMessage(")
            && line.contains("] Message acknowledged: chat ")
        let tree =
            line.contains("[RobinProcessQueryStreamer.swift finishGenerateResponse(")
            && line.contains(": isMessageTreeCompleted=")
        let finished =
            line.contains("[ChatQueryHandler.swift processStreamResponses(")
            && line.contains("] Loop exited normally after ")
        guard sent || tree || finished,
            !line.contains("isBackgroundTaskWakeup=true"), !line.contains("isSubagent=true"),
            let at = clock.date(from: String(line.prefix(19)))
        else { return nil }
        if sent {
            guard !pending.contains(where: { $0.sent == at }) else { return nil }
            pending.removeAll { at.timeIntervalSince($0.sent) > 36 * 3600 }
            if pending.count >= 64 { pending.removeFirst() }
            pending.append(Turn(sent: at))
            return nil
        }
        guard let elapsed = line.firstMatch(of: #/\[Stream\] \[([0-9]+(?:\.[0-9]+)?)s\]/#),
            let seconds = Double(elapsed.1), (0...36 * 3600).contains(seconds)
        else { return nil }
        let start = at.addingTimeInterval(-seconds)
        // Ignore ambiguous matches rather than attributing a parallel stream to the wrong turn.
        let matches = pending.indices.filter { abs(pending[$0].sent.timeIntervalSince(start)) < 0.25 }
        guard matches.count == 1, let index = matches.first else { return nil }
        if tree {
            pending[index].completedStream = line.contains(": isMessageTreeCompleted=true") ? start : nil
            return nil
        }
        guard let completed = pending[index].completedStream,
            abs(completed.timeIntervalSince(start)) < 0.01
        else { return nil }
        let turn = pending.remove(at: index)
        let id = String(Int64((turn.sent.timeIntervalSince1970 * 1000).rounded()))
        return Signal(.gemini, "turn/" + id, .completed, run: id, at: at)
    }
}

public actor GeminiFeed {
    private let directory: URL
    private var turns = GeminiTurns()
    private var inode: ino_t?
    private var offset: UInt64 = 0
    private var since: Date?

    public init(_ home: Home) { directory = home.geminiLogs }

    public func tick(appRunning: Bool, now: Date = Date()) -> ([Signal], FeedInfo) {
        guard appRunning else {
            if since != nil {
                turns = GeminiTurns()
                since = nil
                inode = nil
            }
            let installed = FileManager.default.fileExists(atPath: directory.path)
            return ([], installed ? FeedInfo(.ready, "已识别 · 等待启动") : FeedInfo(.offline, "未找到桌面日志"))
        }
        let cold = since == nil
        if cold { since = now }
        guard let files = try? FileManager.default.contentsOfDirectory(atPath: directory.path),
            let latest = files.filter({ $0.hasPrefix("diagnostic") && $0.hasSuffix(".log") }).max()
        else { return ([], FeedInfo(.ready, "等待桌面日志")) }
        guard let (file, stat) = LocalFile.regular(directory.appendingPathComponent(latest)) else {
            return ([], FeedInfo(.warning, "桌面日志不可读"))
        }
        defer { try? file.close() }
        let size = UInt64(stat.st_size)
        if inode != stat.st_ino || size < offset {
            inode = stat.st_ino
            offset = 0
        }
        let live = FeedInfo(.active, "桌面对话 · 只读")
        guard size > offset else { return ([], live) }
        // Seed unfinished turns from a bounded tail on startup. Leave a partial
        // line in the file instead of keeping any diagnostic text between polls.
        let limit: UInt64 = 2 * 1024 * 1024
        let clipped = size - offset > limit
        if clipped { offset = size - limit }
        do {
            try file.seek(toOffset: offset)
            guard let data = try file.read(upToCount: Int(size - offset)) else { return ([], live) }
            var events = [Signal]()
            var from = data.startIndex
            for i in data.indices where data[i] == 10 {
                defer { from = i + 1 }
                guard !(clipped && from == data.startIndex), i - from <= 16_384,
                    let event = turns.consume(String(decoding: data[from..<i], as: UTF8.self)),
                    !cold, let since, event.at >= since, event.at <= now.addingTimeInterval(5)
                else { continue }
                events.append(event)
            }
            offset += UInt64(from)
            if data.count - from > 16_384 { offset += UInt64(data.count - from) }
            return (events, live)
        } catch {
            return ([], FeedInfo(.warning, "桌面日志读取重试中"))
        }
    }
}
