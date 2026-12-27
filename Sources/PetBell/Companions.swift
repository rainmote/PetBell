import AVFoundation
import Foundation
import ImageIO
import PetBellCore
import UniformTypeIdentifiers

enum PetPose: String, CaseIterable, Sendable {
    case resting, busy, waiting, cheering, upset, wave, dragging, sleepy
    var names: [String] {
        switch self {
        case .resting: return ["待机呼吸休闲", "东张西望", "待机呼吸休闲", "超大伸懒腰"]
        case .busy: return ["写代码", "工作状态-忙碌点按", "轻快记录", "工作状态-思考冒泡", "工作状态-清点归档"]
        case .waiting: return ["工作状态-原地踱步张望", "工作状态-思考冒泡"]
        case .cheering: return ["工作状态-雀跃庆祝"]
        case .upset: return ["工作状态-垂头叹气冒汗"]
        case .wave: return ["点击回应-元气挥手", "点击回应-开心跃动"]
        case .dragging: return ["被鼠标拖拽悬空反馈"]
        case .sleepy: return ["睡觉-循环"]
        }
    }
    var atlasFrames: (row: Int, count: Int, duration: Double) {
        switch self {
        case .resting: return (0, 6, 0.26)
        case .busy: return (7, 6, 0.17)
        case .waiting: return (6, 6, 0.23)
        case .cheering: return (4, 5, 0.15)
        case .upset: return (5, 8, 0.21)
        case .wave: return (3, 4, 0.19)
        case .dragging: return (1, 8, 0.12)
        case .sleepy: return (0, 1, 1)
        }
    }
}

extension PetPose {
    var title: String {
        switch self {
        case .resting: return "待机"
        case .busy: return "忙碌"
        case .waiting: return "待确认"
        case .cheering: return "完成"
        case .upset: return "出错"
        case .wave: return "招手"
        case .dragging: return "拖动"
        case .sleepy: return "睡觉"
        }
    }
    var glyph: String {
        switch self {
        case .resting: return "cup.and.saucer"
        case .busy: return "keyboard"
        case .waiting: return "questionmark.bubble"
        case .cheering: return "party.popper"
        case .upset: return "exclamationmark.triangle"
        case .wave: return "hand.wave"
        case .dragging: return "hand.draw"
        case .sleepy: return "moon.zzz"
        }
    }
    var aliases: [String] {
        switch self {
        case .resting: return ["idle", "default"]
        case .busy: return ["working"]
        case .waiting: return ["approval"]
        case .cheering: return ["done", "completed"]
        case .upset: return ["error", "failed"]
        case .wave: return ["hello"]
        case .dragging: return ["drag"]
        case .sleepy: return ["sleep"]
        }
    }
}

/// Each imported asset has an opaque, application-generated name. A role name never becomes a path.
struct Companion: Identifiable, Equatable, Sendable {
    enum Format: String, Codable, Sendable {
        case image, animation, movie, sheet, actions
        var title: String {
            switch self {
            case .image: return "图片"
            case .animation: return "动图"
            case .movie: return "视频"
            case .sheet: return "精灵表"
            case .actions: return "动作包"
            }
        }
    }
    enum Source: Equatable, Sendable {
        case fallback
        case library(URL)
        case bundled(URL)
        case premium([PetPose: [URL]])
        case imported(URL, Record)
    }
    struct Record: Codable, Equatable, Sendable {
        var schema = 1
        var name: String
        var format: Format
        var clips: [String: [String]]
        var cropWide: Bool
        var circular: Bool? = nil
    }
    enum Material: Equatable, Sendable {
        case fallback
        case sheet(URL)
        case image(URL)
        case movies([URL], wide: Bool)
    }
    let id: String
    let name: String
    let source: Source
    static let fallback = Companion(id: "fallback", name: Assets.fallbackName, source: .fallback)
    static func legacy(_ folder: URL, primary: Bool = true) -> Companion {
        Companion(
            id: primary ? "legacy" : "local-media",
            name: folder.lastPathComponent == "Media" ? "大肥鱼" : shortLabel(folder.lastPathComponent),
            source: .library(folder))
    }
    /// Only use complete, build-verified packs. Ignore unrelated files and preserve the import playlist order.
    static func premium(id: String, name: String, in root: URL) -> Companion? {
        let folder = root.appendingPathComponent(name, isDirectory: true)
        guard RoleStore.directory(root), RoleStore.directory(folder) else { return nil }
        var files: [String: URL] = [:]
        for stem in Set(PetPose.allCases.flatMap(\.names)) {
            let filename = stem + ".mov"
            let url = folder.appendingPathComponent(filename)
            guard CharacterImages.localVideo(url) else { return nil }
            files[filename] = url
        }
        return Companion(id: id, name: name, source: .premium(RoleStore.matchedClips(files)))
    }
    static func imported(_ folder: URL, _ record: Record) -> Companion {
        Companion(id: folder.lastPathComponent, name: record.name, source: .imported(folder, record))
    }
    var owned: Bool {
        if case .imported = source { return true }
        return false
    }
    var canEdit: Bool {
        if case .imported(_, let record) = source { return record.format != .sheet }
        return false
    }
    var circular: Bool {
        if case .imported(_, let record) = source { return canEdit && record.circular == true }
        return false
    }
    var wide: Bool {
        switch source {
        case .library, .premium: return true
        case .imported(_, let record): return record.cropWide
        default: return false
        }
    }
    var format: Format {
        switch source {
        case .fallback, .bundled: return .sheet
        case .library, .premium: return .actions
        case .imported(_, let record): return record.clips.count > 1 ? .actions : record.format
        }
    }
    var origin: String {
        switch source {
        case .fallback, .bundled: return "内置"
        case .library: return "本地视频"
        case .premium: return "内置 · 精品级"
        case .imported: return format.title
        }
    }
    var count: Int {
        if case .imported(_, let record) = source, record.format != .sheet { return record.clips.count }
        if case .fallback = source { return 1 }
        return PetPose.allCases.count
    }
    func usesDefault(_ pose: PetPose) -> Bool {
        guard pose != .resting else { return false }
        switch source {
        case .imported(_, let record): return record.format != .sheet && record.clips[pose.rawValue] == nil
        case .fallback: return true
        default: return false
        }
    }
    func material(for pose: PetPose) -> Material {
        switch source {
        case .fallback: return .fallback
        case .library(let url): return .movies(Assets.clips(url, pose: pose), wide: true)
        case .bundled(let url): return .sheet(url)
        case .premium(let clips): return .movies(clips[pose] ?? [], wide: true)
        case .imported(let folder, let rec):
            let clips = rec.clips[pose.rawValue] ?? rec.clips[PetPose.resting.rawValue] ?? []
            let paths = clips.map { folder.appendingPathComponent($0) }
            guard let first = paths.first else { return .fallback }
            if rec.format == .sheet { return .sheet(first) }
            if RoleStore.isVideo(first) { return .movies(paths, wide: rec.cropWide) }
            return .image(first)
        }
    }
}

enum RoleError: LocalizedError {
    case badType, invalid, imageSize, animationSize, video, folder, sheet, name, missing, fileSize, tooMany, unsafe
    var errorDescription: String? {
        switch self {
        case .badType: return "不支持这个格式。请选择图片、GIF、MOV、MP4 或角色文件夹。"
        case .invalid: return "图片解码失败。请换一张可以在「预览」中打开的图片。"
        case .imageSize: return "图片过大，请使用 6400 万像素以内的图片，单边不超过 16384 像素。"
        case .animationSize: return "动图帧数或分辨率过大。请改用较短的动图或 MOV 视频。"
        case .video: return "无法播放这段视频。请用本机可播放的 MOV 或 MP4 文件。"
        case .folder: return "找不到待机形象。请加入 resting.png、idle.gif、resting.mov 或 pet.json。"
        case .sheet: return "精灵表需为 8 列、9 或 11 行，每格宽高比 12∶13，例如 1536 × 2288。"
        case .name: return "请输入 1 至 32 个字符的角色名。"
        case .missing: return "角色文件已失效，请重新导入。"
        case .fileSize: return "单张图片最多 32 MB，单段视频最多 256 MB，整套素材最多 512 MB。"
        case .tooMany: return "角色库已满。请先移除一个自定义角色。"
        case .unsafe: return "请选择本机的原始文件或文件夹，不能使用替身、链接或外部路径。"
        }
    }
}

struct RoleStore: Sendable {
    let root: URL
    init(_ home: Home) { root = home.support.appendingPathComponent("Characters", isDirectory: true) }
    static let images = ["png", "gif", "webp", "jpg", "jpeg", "heic", "heif", "apng"]
    static let videos = ["mov", "mp4", "m4v"]
    static let types = images + videos
    static let maximumBytes = 512 * 1024 * 1024
    static let maxCount = 128
    static func isVideo(_ url: URL) -> Bool { videos.contains(url.pathExtension.lowercased()) }
    static func byteLimit(_ url: URL) -> Int { (isVideo(url) ? 256 : 32) * 1024 * 1024 }
    static func clean(_ input: String) -> String {
        let filtered = input.unicodeScalars.prefix(256).filter {
            !$0.properties.isBidiControl && !CharacterSet.controlCharacters.contains($0)
        }
        return String(
            String(String.UnicodeScalarView(filtered)).trimmingCharacters(in: .whitespacesAndNewlines).prefix(32))
    }
    static func unique(_ base: String, among names: Set<String>) -> String {
        var name = clean(base)
        if name.isEmpty { name = "新角色" }
        var result = name
        var n = 2
        while names.contains(result) {
            let suffix = " \(n)"
            result = String(name.prefix(32 - suffix.count)) + suffix
            n += 1
        }
        return result
    }
    static func directory(_ url: URL) -> Bool {
        guard url.isFileURL,
            let attrs = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isAliasFileKey])
        else { return false }
        return attrs.isDirectory == true && attrs.isSymbolicLink == false && attrs.isAliasFile != true
    }
    private static func leaf(_ name: String) -> Bool {
        !name.isEmpty && name.utf8.count <= 255 && name != "." && name != ".."
            && !name.contains("/") && !name.contains("\\") && !name.utf8.contains(0)
    }
    private func recordPath(_ folder: URL) -> URL { folder.appendingPathComponent("role.json") }
    private func entry(_ folder: URL) -> Companion? {
        guard UUID(uuidString: folder.lastPathComponent) != nil, Self.directory(folder),
            let data = LocalFile.read(recordPath(folder), max: 32768),
            let record = try? JSONDecoder().decode(Companion.Record.self, from: data),
            record.schema == 1, !record.name.isEmpty, record.name == Self.clean(record.name),
            record.clips["resting"]?.isEmpty == false, record.clips.count <= PetPose.allCases.count
        else { return nil }
        for (pose, items) in record.clips {
            guard PetPose(rawValue: pose) != nil, (1...8).contains(items.count) else { return nil }
            for name in items {
                guard Self.leaf(name), Self.types.contains((name as NSString).pathExtension),
                    UUID(uuidString: (name as NSString).deletingPathExtension) != nil
                else { return nil }
            }
        }
        return .imported(folder, record)
    }
    func read() -> [Companion] {
        guard Self.directory(root),
            let files = try? FileManager.default.contentsOfDirectory(
                at: root, includingPropertiesForKeys: nil,
                options: .skipsHiddenFiles)
        else { return [] }
        return files.sorted { $0.lastPathComponent < $1.lastPathComponent }
            .lazy.compactMap { entry(root.appendingPathComponent($0.lastPathComponent, isDirectory: true)) }
            .prefix(Self.maxCount)
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
    private func verifyOwned(_ role: Companion) throws -> (URL, Companion.Record) {
        guard case let .imported(dir, record) = role.source, UUID(uuidString: role.id) != nil,
            Self.directory(root),
            dir.standardizedFileURL.path == root.appendingPathComponent(role.id).standardizedFileURL.path,
            let saved = entry(dir), saved == role
        else { throw RoleError.missing }
        return (dir, record)
    }
    private func write(_ record: Companion.Record, to dir: URL) throws {
        try LocalFile.write(try JSONEncoder().encode(record), to: recordPath(dir))
    }
    func rename(_ role: Companion, to name: String) throws -> Companion {
        var (dir, record) = try verifyOwned(role)
        let label = Self.clean(name)
        guard !label.isEmpty else { throw RoleError.name }
        record.name = label
        try write(record, to: dir)
        return .imported(dir, record)
    }
    func frame(_ role: Companion, circular: Bool) throws -> Companion {
        var (dir, record) = try verifyOwned(role)
        guard role.canEdit else { throw RoleError.unsafe }
        record.circular = circular
        try write(record, to: dir)
        return .imported(dir, record)
    }
    func remove(
        _ role: Companion,
        trash: (URL) throws -> Void = { url in
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
        }
    ) throws {
        let (dir, _) = try verifyOwned(role)
        try trash(dir)
    }

    /// Only a leaf filename is accepted from pet.json. No executable fields or remote resources are interpreted.
    private static func atlas(in folder: URL) throws -> (String?, URL)? {
        let manifest = folder.appendingPathComponent("pet.json")
        if FileManager.default.fileExists(atPath: manifest.path) {
            guard let bytes = LocalFile.read(manifest, max: 65536), let info = json(bytes),
                let filename = info["spritesheetPath"] as? String, leaf(filename),
                ["png", "webp"].contains((filename as NSString).pathExtension.lowercased())
            else { throw RoleError.unsafe }
            return (info["displayName"] as? String, folder.appendingPathComponent(filename))
        }
        for ext in ["webp", "png"] {
            let sheet = folder.appendingPathComponent("spritesheet." + ext)
            if FileManager.default.fileExists(atPath: sheet.path) { return (nil, sheet) }
        }
        return nil
    }
    private static func package(_ url: URL) throws -> (String, Bool, [PetPose: [URL]]) {
        guard url.isFileURL, url.host == nil || url.host == "" || url.host == "localhost",
            let props = try? url.resourceValues(forKeys: [.isSymbolicLinkKey, .isAliasFileKey, .isDirectoryKey]),
            props.isSymbolicLink == false, props.isAliasFile != true
        else { throw RoleError.unsafe }
        let manifest = url.lastPathComponent.lowercased() == "pet.json"
        if props.isDirectory != true && !manifest {
            let name = url.deletingPathExtension().lastPathComponent
            let sheet = name.lowercased() == "spritesheet"
            return (sheet ? url.deletingLastPathComponent().lastPathComponent : name, sheet, [.resting: [url]])
        }
        let base = manifest ? url.deletingLastPathComponent() : url
        guard directory(base) else { throw RoleError.unsafe }
        if let (name, asset) = try atlas(in: base) {
            return (name ?? base.lastPathComponent, true, [.resting: [asset]])
        }
        var files: [String: URL] = [:]
        guard
            let list = FileManager.default.enumerator(
                at: base, includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants, .skipsPackageDescendants])
        else {
            throw RoleError.folder
        }
        for case let asset as URL in list {
            guard types.contains(asset.pathExtension.lowercased()) else { continue }
            let key = asset.lastPathComponent.precomposedStringWithCanonicalMapping.lowercased()
            files[key] = asset
            if files.count > 2048 { throw RoleError.folder }
        }
        let dictionary = matchedClips(files)
        guard dictionary[.resting] != nil else { throw RoleError.folder }
        return (base.lastPathComponent, false, dictionary)
    }
    /// Keep the same precedence and playlist order for import and the offline role checker.
    static func matchedClips(_ files: [String: URL]) -> [PetPose: [URL]] {
        var dictionary: [PetPose: [URL]] = [:]
        for pose in PetPose.allCases {
            let names = [pose.rawValue, pose.title] + pose.aliases + pose.names
            var chosen: [URL] = []
            for n in names {
                guard let candidate = types.lazy.compactMap({ files[n + "." + $0] }).first else { continue }
                if !isVideo(candidate) {
                    if chosen.isEmpty { chosen.append(candidate) }
                    break
                }
                if !chosen.contains(candidate) { chosen.append(candidate) }
            }
            if !chosen.isEmpty { dictionary[pose] = chosen }
        }
        return dictionary
    }
    private static func copy(_ from: URL, into folder: URL, bytes: inout Int) throws -> URL {
        let ext = from.pathExtension.lowercased()
        guard from.isFileURL, (from.host ?? "").isEmpty || from.host == "localhost", types.contains(ext) else {
            throw RoleError.badType
        }
        guard let (file, st) = LocalFile.regular(from) else { throw RoleError.unsafe }
        defer { try? file.close() }
        let limit = byteLimit(from)
        guard st.st_size > 0 else { throw RoleError.invalid }
        guard st.st_size <= limit, bytes <= maximumBytes - Int(st.st_size) else { throw RoleError.fileSize }
        let dest = folder.appendingPathComponent(UUID().uuidString + "." + ext)
        let fd = open(dest.path, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw CocoaError(.fileWriteUnknown) }
        let out = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var copied = 0
        do {
            while let block = try file.read(upToCount: 262144), !block.isEmpty {
                try Task.checkCancellation()
                copied += block.count
                guard copied <= st.st_size else { throw RoleError.unsafe }
                try out.write(contentsOf: block)
            }
            try out.close()
            guard copied == st.st_size else { throw RoleError.unsafe }
            bytes += copied
            return dest
        } catch {
            try? out.close()
            try? FileManager.default.removeItem(at: dest)
            throw error
        }
    }
    private static func validate(_ url: URL, sheet: Bool) async throws -> Companion.Format {
        if isVideo(url) {
            guard !sheet else { throw RoleError.sheet }
            guard CharacterImages.localVideo(url) else { throw RoleError.video }
            let asset = CharacterImages.movie(url)
            do {
                let tracks = try await asset.loadTracks(withMediaType: .video)
                guard let first = tracks.first, try await asset.load(.isPlayable) else { throw RoleError.video }
                let size = try await first.load(.naturalSize)
                guard size.width.isFinite, size.height.isFinite, min(size.width, size.height) > 0,
                    max(size.width, size.height) <= 8192, size.width * size.height <= 17_000_000
                else { throw RoleError.video }
                let g = AVAssetImageGenerator(asset: asset)
                g.maximumSize = CGSize(width: 400, height: 400)
                _ = try await g.image(at: .zero)
            } catch { throw RoleError.video }
            return .movie
        }
        if sheet {
            _ = try CharacterImages.sheet(url)
            return .sheet
        }
        let sequence = try CharacterImages.decode(url, firstOnly: false)
        return sequence.frames.count > 1 ? .animation : .image
    }

    func install(_ url: URL, names: Set<String>) async throws -> Companion {
        let (base, sheet, files) = try Self.package(url)
        try LocalFile.privateFolder(root.deletingLastPathComponent())
        try LocalFile.privateFolder(root)
        if read().count >= Self.maxCount { throw RoleError.tooMany }
        let id = UUID().uuidString
        let stage = root.appendingPathComponent(".adding-" + id, isDirectory: true)
        let dest = root.appendingPathComponent(id, isDirectory: true)
        try LocalFile.privateFolder(stage)
        defer { try? FileManager.default.removeItem(at: stage) }
        var rec = Companion.Record(
            name: Self.unique(base, among: names), format: .image, clips: [:], cropWide: false)
        var size = 0
        for pose in PetPose.allCases {
            guard let list = files[pose] else { continue }
            for input in list {
                let copy = try Self.copy(input, into: stage, bytes: &size)
                let type = try await Self.validate(copy, sheet: sheet)
                rec.clips[pose.rawValue, default: []].append(copy.lastPathComponent)
                if pose == .resting {
                    rec.format = type
                    if input.lastPathComponent == "待机呼吸休闲.mov" { rec.cropWide = true }
                }
            }
        }
        try Task.checkCancellation()
        try write(rec, to: stage)
        try FileManager.default.moveItem(at: stage, to: dest)
        return .imported(dest, rec)
    }

    func change(_ role: Companion, pose: PetPose, asset: URL?) async throws -> Companion {
        var (dir, rec) = try verifyOwned(role)
        guard role.canEdit, asset != nil || pose != .resting else { throw RoleError.unsafe }
        let removed = rec.clips.removeValue(forKey: pose.rawValue) ?? []
        var copied: URL?
        do {
            if let asset {
                var used = 0
                for filename in Set(rec.clips.values.flatMap { $0 }) {
                    guard let (file, stat) = LocalFile.regular(dir.appendingPathComponent(filename)) else {
                        continue
                    }
                    try? file.close()
                    used += Int(min(stat.st_size, Int64(Self.maximumBytes)))
                }
                let url = try Self.copy(asset, into: dir, bytes: &used)
                copied = url
                let format = try await Self.validate(url, sheet: false)
                if pose == .resting {
                    rec.format = format
                    rec.cropWide = false
                }
                rec.clips[pose.rawValue] = [url.lastPathComponent]
            }
            try Task.checkCancellation()
            _ = try verifyOwned(role)
            try write(rec, to: dir)
        } catch {
            if let copied { try? FileManager.default.removeItem(at: copied) }
            throw error
        }
        let kept = Set(rec.clips.values.flatMap { $0 })
        for file in Set(removed).subtracting(kept) {
            try? FileManager.default.removeItem(at: dir.appendingPathComponent(file))
        }
        return .imported(dir, rec)
    }
}
