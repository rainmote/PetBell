import AVFoundation
import Foundation
import ImageIO
import PetBellCore
import VideoToolbox

private enum Mode: String, Encodable {
    case sample, basic, full

    var title: String {
        switch self {
        case .sample: return "试样"
        case .basic: return "基础版"
        case .full: return "轮播版"
        }
    }
}

private struct Problem: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

private struct Media: Encodable {
    let name: String
    let bytes: Int
    let width: Int
    let height: Int
    let frames: Int
    let seconds: Double
    let fps: Double?
    let averageFPS: Double
    let changes: Int
    let changesPerSecond: Double
    let firstBlank: Int?
    let firstOpaque: Int?
    let touchesEdge: Bool
    let hasMotion: Bool
}

// Compare adjacent previews and retain both endpoints for the actual playlist boundaries.
private final class FrameCheck {
    private let side = 96
    private let context: CGContext
    private var first: Data?
    private var previous: Data?
    private var changes = 0
    private var count = 0
    private var blank: Int?
    private var opaque: Int?
    private var motion = false
    private var edge = false

    init() throws {
        guard
            let bitmap = CGContext(
                data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue)
        else { throw Problem("无法创建预览缓冲区。") }
        bitmap.setBlendMode(.copy)
        bitmap.interpolationQuality = .medium
        context = bitmap
    }

    func add(_ image: CGImage, wide: Bool = false, rotated: Bool = false) throws {
        let rect = CGRect(x: 0, y: 0, width: side, height: side)
        var target = rect
        if wide {
            // MediaView fits into a 16:9 layer clipped by a square window.
            let ratio = CGFloat(image.width) / CGFloat(image.height)
            let scale = min(16.0 / 9, max(1, rotated ? 1 / ratio : ratio))
            let inset = rect.width * (1 - scale) / 2
            target = rect.insetBy(dx: rotated ? 0 : inset, dy: rotated ? inset : 0)
        }
        context.draw(image, in: target)
        guard let data = context.data else { throw Problem("无法读取预览画面。") }
        count += 1
        let current = Data(bytes: data, count: side * side * 4)
        if let previous {
            if current != previous {
                motion = true
                if changedPercent(previous, current) >= 0.5 { changes += 1 }
            }
        } else {
            first = current
        }
        previous = current
        let pixels = UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt32.self), count: side * side)
        if blank == nil && !pixels.contains(where: { $0 >> 24 > 0 }) { blank = count }
        if opaque == nil && !pixels.contains(where: { $0 >> 24 < 255 }) { opaque = count }
        if !edge {
            for i in 0..<side {
                let alpha =
                    pixels[i] | pixels[pixels.count - 1 - i] | pixels[i * side] | pixels[(i + 1) * side - 1]
                if alpha >> 24 >= 64 {
                    edge = true
                    break
                }
            }
        }
    }

    func inspect(_ url: URL, bytes: Int, wide: Bool) async throws -> (Media, AnimationQuality.Clip) {
        let width: Int, height: Int, seconds: Double, fps: Double?
        if RoleStore.isVideo(url) {
            guard CharacterImages.localVideo(url) else { throw RoleError.video }
            let asset = CharacterImages.movie(url)
            guard let track = try await asset.loadTracks(withMediaType: .video).first,
                try await asset.load(.isPlayable)
            else { throw RoleError.video }
            let (size, rate, range, transform) = try await track.load(
                .naturalSize, .nominalFrameRate, .timeRange, .preferredTransform)
            guard size.width.isFinite, size.height.isFinite, min(size.width, size.height) > 0,
                max(size.width, size.height) <= 8192, size.width * size.height <= 17_000_000
            else { throw Problem("视频尺寸超过限制，单边最多 8192 像素，整帧最多 1700 万像素。") }
            width = Int(size.width)
            height = Int(size.height)
            seconds = range.duration.seconds
            fps = rate.isFinite && rate > 0 ? Double(rate) : nil
            _ = try await CharacterImages.poster(url, maxEdge: 400)
            let reader = try AVAssetReader(asset: asset)
            let output = AVAssetReaderTrackOutput(
                track: track,
                outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
            output.alwaysCopiesSampleData = false
            guard reader.canAdd(output) else { throw RoleError.video }
            reader.add(output)
            guard reader.startReading() else { throw RoleError.video }
            while let sample = output.copyNextSampleBuffer() {
                try autoreleasepool {
                    var image: CGImage?
                    guard let buffer = CMSampleBufferGetImageBuffer(sample),
                        VTCreateCGImageFromCVPixelBuffer(buffer, options: nil, imageOut: &image) == noErr,
                        let image
                    else { throw Problem("第 \(count + 1) 帧解码失败，请重新导出视频。") }
                    try add(image, wide: wide, rotated: abs(transform.b) > 0.5)
                }
            }
            guard reader.status == .completed else { throw Problem("读到第 \(count) 帧后视频中断，请重新导出。") }
        } else {
            let sequence = try CharacterImages.decode(url, firstOnly: false)
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                let w = props[kCGImagePropertyPixelWidth] as? Int,
                let h = props[kCGImagePropertyPixelHeight] as? Int
            else { throw RoleError.invalid }
            width = w
            height = h
            seconds = sequence.frames.count == 1 ? 0 : sequence.delays.reduce(0, +)
            fps = nil
            for frame in sequence.frames { try add(frame) }
        }
        guard let first, let previous, seconds.isFinite, seconds > 0 || count == 1 else {
            throw Problem("没有可解码帧或时长无效。")
        }
        let clip = AnimationQuality.Clip(
            frames: count, seconds: seconds, changes: changes, first: first, last: previous)
        let media = Media(
            name: url.lastPathComponent, bytes: bytes, width: width, height: height, frames: count,
            seconds: seconds, fps: fps, averageFPS: clip.averageFPS, changes: changes,
            changesPerSecond: clip.changesPerSecond, firstBlank: blank, firstOpaque: opaque, touchesEdge: edge,
            hasMotion: motion)
        return (media, clip)
    }
}

private struct Report: Encodable {
    let role: String
    let mode: Mode
    let minimumQuality: QualityTier?
    var quality: AnimationQuality?
    var playlists: [String: [String]] = [:]
    var fileCount = 0
    var importBytes = 0
    var wide = false
    var media: [Media] = []
    var errors: [String] = []
    var warnings: [String] = []
    var importVerified = false
    var automatedPassed = false
    var manualChecks: [String] = []

    mutating func check(_ directory: URL) async throws {
        guard RoleStore.directory(directory) else {
            throw Problem("请选择可读的角色文件夹，不能使用文件、替身或符号链接。")
        }
        let fm = FileManager.default
        let items = try fm.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.isSymbolicLinkKey, .isAliasFileKey, .isRegularFileKey],
            options: .skipsHiddenFiles)
        var files: [String: URL] = [:]
        var sizes: [URL: Int] = [:]
        for url in items.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let name = url.lastPathComponent
            let key = name.precomposedStringWithCanonicalMapping.lowercased()
            guard
                let props = try? url.resourceValues(forKeys: [
                    .isSymbolicLinkKey, .isAliasFileKey, .isRegularFileKey,
                ]),
                props.isSymbolicLink == false, props.isAliasFile != true, props.isRegularFile == true
            else {
                errors.append("「\(name)」不是普通文件。请将原始素材放在同一层，不使用子目录、链接或替身。")
                continue
            }
            if ["pet.json", "spritesheet.png", "spritesheet.webp"].contains(key) {
                errors.append("「\(name)」会触发精灵表导入，请将精灵表和动作包分开放置。")
                continue
            }
            // The legacy Media directory also carries attribution and checksums.
            if ["来源.txt", "license-upstream.txt", "sha256sums"].contains(key) { continue }
            guard RoleStore.types.contains(url.pathExtension.lowercased()) else {
                errors.append("「\(name)」不是支持的素材，请移出交付目录或转换为透明 APNG / MOV。")
                continue
            }
            if let old = files[key] {
                errors.append("「\(name)」与「\(old.lastPathComponent)」同名，导入会忽略大小写，请只保留一份。")
                continue
            }
            files[key] = url
            guard files.count <= 2048 else { throw Problem("素材数量超过导入器上限，请只保留本角色的成品。") }
            guard let (file, stat) = LocalFile.regular(url) else {
                errors.append("无法读取「\(name)」，请检查本机文件权限。")
                continue
            }
            try file.close()
            let limit = RoleStore.byteLimit(url)
            if stat.st_size == 0 {
                errors.append("「\(name)」是空文件，请重新导出。")
            } else if stat.st_size > limit {
                errors.append("「\(name)」为 \(stat.st_size) 字节，超过 \(limit / 1048576) MiB，请压缩或缩短。")
            } else {
                sizes[url] = Int(stat.st_size)
            }
        }
        fileCount = files.count
        let clips = RoleStore.matchedClips(files)
        checkPlan(clips, files: files)
        let ordered = PetPose.allCases.flatMap { clips[$0] ?? [] }
        importBytes = ordered.reduce(0) { $0 + (sizes[$1] ?? 0) }
        wide = clips[.resting]?.contains { $0.lastPathComponent == "待机呼吸休闲.mov" } == true
        if importBytes > RoleStore.maximumBytes {
            errors.append("导入副本共 \(importBytes) 字节，超过 512 MiB。共用片段按状态分别计入，请压缩后再检查画面。")
            return
        }
        var checked: [URL] = []
        var samples: [String: AnimationQuality.Clip] = [:]
        for url in ordered where !checked.contains(url) {
            guard let bytes = sizes[url] else { continue }
            if let copy = checked.first(where: {
                sizes[$0] == bytes && fm.contentsEqual(atPath: $0.path, andPath: url.path)
            }) {
                errors.append("「\(url.lastPathComponent)」与「\(copy.lastPathComponent)」内容相同，请提供不同动画。")
                continue
            }
            checked.append(url)
            do {
                let (result, sample) = try await FrameCheck().inspect(url, bytes: bytes, wide: wide)
                samples[result.name] = sample
                media.append(result)
                checkFrames(result)
            } catch {
                let reason =
                    (error as? RoleError) == .animationSize
                    ? "动图最多 360 帧，宽 × 高 × 帧数最多 3.2 亿，请降低分辨率或缩短。"
                    : error.localizedDescription
                errors.append("「\(url.lastPathComponent)」解码失败。\(reason)")
            }
        }
        if let wave = clips[.wave]?.first,
            let first = media.first(where: { $0.name == wave.lastPathComponent }), first.seconds > 3.5
        {
            warnings.append("「\(first.name)」超过点击回应的 3.5 秒，请确认关键动作在前 3.5 秒内完成。")
        }
        if errors.isEmpty {
            try await verifyImport(directory)
            importVerified = true
            if mode != .sample {
                guard let measured = AnimationQuality(clips: samples, playlists: playlists)
                else { throw Problem("播放列表与解码结果不一致，无法评级，请重新检查素材。") }
                quality = measured
                if let minimumQuality {
                    for metric in measured.metrics where !metric.passes(minimumQuality) {
                        errors.append(metric.summary(minimumQuality))
                    }
                }
            }
        }
    }

    private mutating func checkPlan(_ clips: [PetPose: [URL]], files: [String: URL]) {
        let selected = Set(clips.values.flatMap { $0 })
        for file in Set(files.values).subtracting(selected).map(\.lastPathComponent).sorted() {
            errors.append("「\(file)」未被导入，可能命名不匹配或被同名素材遮挡。请核对文件名并移走旧稿。")
        }
        for pose in PetPose.allCases {
            let names = (clips[pose] ?? []).map(\.lastPathComponent)
            playlists[pose.rawValue] = names
            if mode == .sample && pose != .resting {
                if !names.isEmpty { errors.append("试样只保留待机，请移出「\(pose.title)」素材或改用基础版。") }
            } else if mode == .full {
                var expected: [String] = []
                for name in pose.names where !expected.contains(name + ".mov") { expected.append(name + ".mov") }
                if names != expected {
                    let missing = expected.filter { !names.contains($0) }
                    let extra = names.filter { !expected.contains($0) }
                    if !missing.isEmpty {
                        errors.append("「\(pose.title)」缺少轮播文件 \(missing.joined(separator: "、"))，请按清单补齐。")
                    }
                    if !extra.isEmpty {
                        errors.append("「\(pose.title)」多出 \(extra.joined(separator: "、"))，请只保留约定的 MOV。")
                    }
                    if missing.isEmpty && extra.isEmpty {
                        errors.append("「\(pose.title)」轮播顺序应为 \(expected.joined(separator: " → "))。")
                    }
                }
            } else if names.isEmpty {
                errors.append("缺少「\(pose.title)」，请添加 \(pose.rawValue).png 或 \(pose.rawValue).mov。")
            } else if names.count > 1 {
                errors.append("「\(pose.title)」匹配到 \(names.count) 段，请只保留一段或使用 --mode full。")
            }
        }
        if mode == .basic && selected.count < clips.count {
            errors.append("基础版有多个状态共用同一素材，请为每个动作提供独立文件。")
        }
    }

    private mutating func checkFrames(_ item: Media) {
        if let n = item.firstBlank {
            errors.append("「\(item.name)」第 \(n) 帧可见区域全透明，请移除空白帧并检查裁切。")
        }
        if let n = item.firstOpaque {
            let note = "「\(item.name)」第 \(n) 帧无透明背景，请保留 Alpha 通道并检查底色。"
            if mode == .sample { warnings.append(note) } else { errors.append(note) }
        }
        if mode != .sample && !item.hasMotion {
            let reason = item.frames == 1 ? "只有 1 帧" : "逐帧检查未发现画面变化"
            errors.append("「\(item.name)」\(reason)，请导出有动作的动图或视频。")
        }
        if item.touchesEdge && item.firstOpaque == nil {
            warnings.append("「\(item.name)」画面触及显示边缘，请复核四肢和配饰是否被裁切。")
        }
    }

    // Exercise the production copy, decode and persisted record checks in an isolated home.
    private func verifyImport(_ directory: URL) async throws {
        let fm = FileManager.default
        let scratch = fm.temporaryDirectory.appendingPathComponent("petbell-role-\(UUID())", isDirectory: true)
        try fm.createDirectory(
            at: scratch, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: scratch) }
        let store = RoleStore(Home(root: scratch, env: [:]))
        let installed = try await store.install(directory, names: [])
        guard store.read() == [installed], installed.wide == wide,
            case .imported(let folder, let record) = installed.source, record.format != .sheet
        else { throw Problem("临时导入后无法正确读回角色，请检查目录内容。") }
        for pose in PetPose.allCases {
            let files = playlists[pose.rawValue] ?? []
            let copies = record.clips[pose.rawValue] ?? []
            guard copies.count == files.count, installed.usesDefault(pose) == files.isEmpty
            else { throw Problem("导入后「\(pose.title)」的片段数或沿用待机状态不符。") }
            for (name, copy) in zip(files, copies) {
                guard
                    fm.contentsEqual(
                        atPath: directory.appendingPathComponent(name).path,
                        andPath: folder.appendingPathComponent(copy).path)
                else { throw Problem("导入后「\(pose.title)」的「\(name)」内容或顺序不符，请检查是否正在修改素材。") }
            }
        }
    }

    mutating func finish() {
        automatedPassed = errors.isEmpty && importVerified
        if mode == .sample {
            manualChecks = ["设为桌宠，核对其余 7 个动作的待机形象与状态标记。"]
        } else {
            manualChecks = [
                "对照 8 个动作试播两轮，复核表情、循环接缝、深浅背景和裁切。",
                "检查三档大小、提醒、点击、拖动、睡眠节能及重启保留。",
                "核对交付版本、作者与素材使用范围。",
            ]
            if mode == .full { manualChecks.append("核对轮播顺序、共用思考片段和第二段招手。") }
            if minimumQuality == .premium || quality?.grade == "premium" {
                manualChecks.append("复核准备、主动作和收尾，确认身体与配饰独立联动，轮播内容有实质区别。")
            }
        }
    }

    func printText() {
        print("角色素材验收 · \(role) · \(mode.title)")
        print(
            "识别 \(fileCount) 个素材文件 · 预计导入 \(String(format: "%.2f", Double(importBytes) / 1048576)) MiB · \(wide ? "宽屏居中裁切" : "按比例显示")"
        )
        for pose in PetPose.allCases {
            guard let names = playlists[pose.rawValue] else { continue }
            let empty = mode == .sample && pose != .resting ? "沿用待机" : "缺失"
            print("  \(pose.title)  \(names.isEmpty ? empty : names.joined(separator: " → "))")
            for name in names {
                guard let item = media.first(where: { $0.name == name }) else { continue }
                let rate =
                    item.frames > 1
                    ? String(format: " · %.2f fps · %.2f 次有效变化/秒", item.averageFPS, item.changesPerSecond) : ""
                let prefix = names.count > 1 ? name + " · " : ""
                print(
                    "    \(prefix)\(item.width) × \(item.height) · \(item.frames) 帧 · \(String(format: "%.2f", item.seconds)) 秒\(rate)"
                )
            }
        }
        if importVerified { print("[通过] 临时导入并重新读取角色成功。") }
        if let quality {
            let target = minimumQuality ?? .premium
            print("动画品质 · \(quality.title) · \(quality.totalFrames) 帧 · \(quality.totalChanges) 次有效变化")
            print(minimumQuality == nil ? "仅对照精品级，不限制最低等级。" : "本次最低要求 · \(target.title)")
            for metric in quality.metrics {
                if metric.passes(target) {
                    print("[达标] \(metric.summary(target))")
                } else if minimumQuality == nil {
                    print("[差距] \(metric.summary(target))")
                }
            }
        } else {
            print(mode == .sample ? "试样不评级。" : "素材检查未通过，无法评级。")
        }
        for error in errors { print("[不通过] \(error)") }
        for warning in warnings { print("[提示] \(warning)") }
        print("自动验收\(automatedPassed ? "通过" : "未通过") · \(errors.count) 项错误 · \(warnings.count) 项提示")
        if automatedPassed {
            for item in manualChecks { print("[待人工验收] \(item)") }
        }
        print("验收标准见 Docs/角色制作与验收.md")
    }
}

@main
private enum CheckRole {
    static func main() async {
        var args = CommandLine.arguments.dropFirst()
        var mode = Mode.basic
        var minimumQuality: QualityTier?
        var json = false
        var path: String?
        func usage() -> Never {
            FileHandle.standardError.write(Data("参数错误。请运行 ./Tools/check-role.sh --help 查看用法。\n".utf8))
            exit(2)
        }
        while let arg = args.popFirst() {
            switch arg {
            case "--json": json = true
            case "--min-quality":
                guard minimumQuality == nil, let raw = args.popFirst(), let tier = QualityTier(rawValue: raw)
                else { usage() }
                minimumQuality = tier
            case "--mode":
                guard let raw = args.popFirst(), let choice = Mode(rawValue: raw) else { usage() }
                mode = choice
            default:
                guard !arg.hasPrefix("-"), !arg.isEmpty, path == nil else { usage() }
                path = arg
            }
        }
        guard let path, mode != .sample || minimumQuality == nil else { usage() }
        let dir = URL(fileURLWithPath: path, isDirectory: true)
        let legacy = Home().support.appendingPathComponent("Media")
        let role =
            dir.standardizedFileURL.path == legacy.standardizedFileURL.path
            ? Companion.legacy(dir).name : dir.lastPathComponent
        var report = Report(role: role, mode: mode, minimumQuality: minimumQuality)
        do {
            try await report.check(dir)
        } catch {
            report.errors.append(error.localizedDescription)
        }
        report.finish()
        if json {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            do {
                FileHandle.standardOutput.write(try encoder.encode(report) + Data([10]))
            } catch {
                FileHandle.standardError.write(Data("无法生成 JSON 报告。\n".utf8))
                exit(2)
            }
        } else {
            report.printText()
        }
        exit(report.automatedPassed ? 0 : 1)
    }
}
