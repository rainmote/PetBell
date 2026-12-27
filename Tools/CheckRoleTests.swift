// Invoked by check-role.sh --self-test. Test the actual exit code and JSON contract without a user library.
import Foundation
import ImageIO

let fm = FileManager.default
let checker = URL(fileURLWithPath: CommandLine.arguments[1])
let bird = URL(fileURLWithPath: CommandLine.arguments[2])
let scratch = fm.temporaryDirectory.appendingPathComponent("角色 验收-\(UUID())")

func require(_ success: Bool, _ message: String) throws {
    if !success {
        throw NSError(domain: "CheckRoleTests", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}

@discardableResult
func check(
    _ dir: URL, _ mode: String, _ expected: [String] = [], minimum: String? = nil,
    imported: Bool? = nil
) throws -> [String: Any] {
    let process = Process()
    process.executableURL = checker
    process.arguments = ["--json", "--mode", mode, dir.path] + (minimum.map { ["--min-quality", $0] } ?? [])
    let pipe = Pipe()
    process.standardOutput = pipe
    try process.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    let report = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
    let messages = (report["errors"] as? [String] ?? []).joined(separator: "\n")
    try require(process.terminationStatus == (expected.isEmpty ? 0 : 1), "退出码不符。\(messages)")
    try require(report["automatedPassed"] as? Bool == expected.isEmpty, "自动验收结果不符。\(messages)")
    try require(report["importVerified"] as? Bool == (imported ?? expected.isEmpty), "临时导入结果不符。\(messages)")
    for word in expected { try require(messages.contains(word), "报告缺少「\(word)」。\(messages)") }
    return report
}

func png(_ name: String, opaque: Bool = false, blank: Bool = false) throws {
    let bitmap = CGContext(
        data: nil, width: 48, height: 48, bitsPerComponent: 8, bytesPerRow: 192,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    if !blank {
        bitmap.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        let inset = opaque ? 0 : 8
        bitmap.fill(CGRect(x: inset, y: inset, width: 48 - 2 * inset, height: 48 - 2 * inset))
    }
    let file = scratch.appendingPathComponent(name)
    let dest = CGImageDestinationCreateWithURL(file as CFURL, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, bitmap.makeImage()!, nil)
    try require(CGImageDestinationFinalize(dest), "无法创建测试图片。")
}

// Exercise both tiers and the shared clip without redistributing third-party media.
func gradeTests() throws {
    let order = [
        "resting": ["a", "b", "c"], "busy": ["d", "e", "f", "g", "h"], "waiting": ["i", "g"],
        "wave": ["j", "k"], "cheering": ["l"], "upset": ["m"], "dragging": ["n"], "sleepy": ["o"],
    ]
    let start = Data(repeating: 0, count: 400)
    var end = start
    end[0] = 15
    try require(changedPercent(start, end) == 0, "通道微小波动不应视作有效变化。")
    func clip(_ changes: Int) -> AnimationQuality.Clip {
        .init(frames: 240, seconds: 10, changes: changes, first: start, last: end)
    }
    var clips = Dictionary(uniqueKeysWithValues: Set(order.values.joined()).map { ($0, clip(60)) })
    for i in 0..<30 { end[4 * i] = 16 }
    clips["c"] = clip(60)
    let top = AnimationQuality(clips: clips, playlists: order)
    try require(top?.grade == "premium", "达到临界值应通过精品级。")
    try require(
        top?.totalSeconds == 150 && top?.totalFrames == 3600 && top?.seams.count == 16,
        "共用文件应只统计一次，每个播放位置都要检查接缝。")
    try require(
        top?.playlistSeconds["waiting"] == 20 && top?.playlistSeconds["busy"] == 50,
        "共用片段应分别计入两组轮播。")
    try require(
        top?.seams.contains { $0.from == "c" && $0.to == "a" && $0.percent == 30 } == true,
        "漏检末段回到首段的接缝。")
    clips["c"] = clip(59)
    try require(
        AnimationQuality(clips: clips, playlists: order)?.grade == "basic",
        "高帧率下重复帧过多也应降级。")
    for i in 30..<41 { end[4 * i] = 255 }
    clips["c"] = clip(60)
    try require(
        AnimationQuality(clips: clips, playlists: order)?.grade == "belowBasic",
        "超过接缝上限应标为未达基础级。")
}

func run() throws {
    try fm.createDirectory(at: scratch, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: scratch) }
    try gradeTests()
    let success = try check(bird, "basic")
    try require(success["fileCount"] as? Int == 8, "基础包应有 8 个文件。")
    try require((success["media"] as? [[String: Any]])?.count == 8, "未完成全部 APNG 解码。")
    let grade = success["quality"] as? [String: Any]
    try require(
        grade?["grade"] as? String == "basic" && grade?["totalFrames"] as? Int == 49,
        "薄荷啾应通过基础级，允许 APNG 播放时长的浮点误差。")
    try check(bird, "basic", minimum: "basic")
    let strict = try check(bird, "basic", ["最低平均帧率", "忙碌一轮", "去重总时长"], minimum: "premium", imported: true)
    try require((strict["quality"] as? [String: Any])?["grade"] as? String == "basic", "未达指定品质时应保留实际等级。")
    let invalid = try check(scratch, "basic", ["resting.mov", "busy.mov", "sleepy.mov"])
    try require(invalid["quality"] == nil, "无效的动作包不能评级。")
    try png("IDLE.png")
    let sample = try check(scratch, "sample")
    try require(sample["quality"] == nil, "试样不能评级。")
    try check(scratch, "basic", ["只有 1 帧", "缺少「忙碌」"])
    try png("busy.png", opaque: true)
    try png("waiting.png", blank: true)
    try Data([1, 2, 3]).write(to: scratch.appendingPathComponent("cheering.mov"))
    try fm.copyItem(
        at: scratch.appendingPathComponent("IDLE.png"), to: scratch.appendingPathComponent("upset.png"))
    try fm.createSymbolicLink(
        at: scratch.appendingPathComponent("wave.png"), withDestinationURL: bird.appendingPathComponent("wave.png")
    )
    try fm.createDirectory(at: scratch.appendingPathComponent("子目录"), withIntermediateDirectories: false)
    for name in ["dragging.png", "pet.json", "busy-2.mov"] {
        try Data().write(to: scratch.appendingPathComponent(name))
    }
    let big = scratch.appendingPathComponent("sleepy.png")
    try Data().write(to: big)
    let handle = try FileHandle(forWritingTo: big)
    try handle.truncate(atOffset: 32 * 1024 * 1024 + 1)
    try handle.close()
    try check(
        scratch, "basic",
        [
            "无透明背景", "全透明", "解码失败", "内容相同", "链接", "子目录", "空文件", "精灵表", "未被导入", "超过 32 MiB",
        ])
    let full = scratch.appendingPathComponent("轮播")
    try fm.createDirectory(at: full, withIntermediateDirectories: false)
    try Data([1, 2, 3]).write(to: full.appendingPathComponent("工作状态-思考冒泡.mov"))
    try Data([1]).write(to: full.appendingPathComponent("待机呼吸休闲.mov"))
    let report = try check(full, "full", ["东张西望.mov", "原地踱步张望.mov", "点击回应-开心跃动.mov"])
    try require(report["wide"] as? Bool == true, "未识别宽屏裁切。")
    try require(report["importBytes"] as? Int == 7, "共享视频按两份计算，重复的待机呼吸只计一份。")
    try require(report["fileCount"] as? Int == 2, "不应重复统计文件数。")
    for name in ["工作状态-思考冒泡.mov", "待机呼吸休闲.mov"] {
        let video = try FileHandle(forWritingTo: full.appendingPathComponent(name))
        try video.truncate(atOffset: 180 * 1024 * 1024)
        try video.close()
    }
    try check(full, "full", ["超过 512 MiB"])
    print("角色验收脚本自测通过。")
}

@main enum CheckRoleTests {
    static func main() {
        do {
            try run()
        } catch {
            FileHandle.standardError.write(Data("自测失败。\(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }
}
