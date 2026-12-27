import AVFoundation
import Foundation
import ImageIO
import PetBellCore

/// Immutable, decoded frames. ImageIO and AVFoundation run outside the main actor.
final class FrameSequence: Sendable {
    let frames: [CGImage]
    let delays: [Double]
    init(_ frames: [CGImage], _ delays: [Double]) {
        self.frames = frames
        self.delays = delays
    }
    var bytes: Int { frames.reduce(0) { $0 + $1.bytesPerRow * $1.height } }
}

enum CharacterImages {
    static func movie(_ url: URL) -> AVURLAsset {
        AVURLAsset(
            url: url,
            options: [
                AVURLAssetAllowsCellularAccessKey: false,
                AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue,
            ])
    }

    /// Imports accept local media, not aliases, playlists, reference files or arbitrary ImageIO documents.
    static func localVideo(_ url: URL) -> Bool {
        guard url.isFileURL, let (file, info) = LocalFile.regular(url) else { return false }
        defer { try? file.close() }
        guard (8...268435456).contains(info.st_size),
            let header = try? file.read(upToCount: 12), header.count >= 8,
            let box = String(data: header[4..<8], encoding: .ascii)
        else { return false }
        return ["ftyp", "wide", "mdat", "moov", "free", "skip"].contains(box)
    }

    /// The player's raw BGRA output is unrotated. Convert the track transform to AppKit's y-up coordinates.
    static func orientation(_ url: URL) async -> CGAffineTransform {
        guard localVideo(url), let track = try? await movie(url).loadTracks(withMediaType: .video).first,
            let t = try? await track.load(.preferredTransform)
        else { return .identity }
        let sx = hypot(t.a, t.b), sy = hypot(t.c, t.d)
        guard sx.isFinite, sy.isFinite, sx > 0, sy > 0 else { return .identity }
        return CGAffineTransform(a: t.a / sx, b: -t.b / sx, c: -t.c / sy, d: t.d / sy, tx: 0, ty: 0)
    }
    static func poster(_ url: URL, maxEdge: CGFloat = 640, at time: CMTime = .zero) async throws -> CGImage {
        guard localVideo(url) else { throw RoleError.video }
        let generator = AVAssetImageGenerator(asset: movie(url))
        generator.maximumSize = CGSize(width: maxEdge, height: maxEdge)
        generator.appliesPreferredTrackTransform = true
        // Default tolerances can return frame zero instead of the peak of a short gesture.
        if time != .zero {
            generator.requestedTimeToleranceBefore = .zero
            generator.requestedTimeToleranceAfter = .zero
        }
        return try await generator.image(at: time).image
    }

    private static func source(_ url: URL) throws -> (CGImageSource, Int, Int) {
        guard let bytes = LocalFile.read(url, max: 32 * 1024 * 1024),
            let src = CGImageSourceCreateWithData(
                bytes as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
            let type = CGImageSourceGetType(src) as String?,
            [
                "public.png", "public.jpeg", "public.heic", "public.heif", "com.compuserve.gif",
                "org.webmproject.webp",
            ].contains(type),
            CGImageSourceGetCount(src) > 0,
            let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
            let width = props[kCGImagePropertyPixelWidth] as? Int,
            let height = props[kCGImagePropertyPixelHeight] as? Int
        else { throw RoleError.invalid }
        guard (1...16384).contains(width), (1...16384).contains(height), width * height <= 64_000_000
        else { throw RoleError.imageSize }
        return (src, width, height)
    }

    static func rows(_ width: Int, _ height: Int) -> Int? {
        guard width >= 96, width % 8 == 0 else { return nil }
        return [9, 11].first { height % $0 == 0 && (height / $0) * 12 == (width / 8) * 13 }
    }

    static func sheet(_ url: URL) throws -> CGImage {
        let (src, width, height) = try source(url)
        guard CGImageSourceGetCount(src) == 1, rows(width, height) != nil,
            width * height <= 16_000_000,
            let image = CGImageSourceCreateImageAtIndex(src, 0, nil),
            let bitmap = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw RoleError.sheet }
        bitmap.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let result = bitmap.makeImage() else { throw RoleError.invalid }
        return result
    }

    private static func delay(_ src: CGImageSource, _ index: Int) -> Double {
        let props = CGImageSourceCopyPropertiesAtIndex(src, index, nil) as? [CFString: Any]
        for (key, rawKey, adjustedKey) in [
            (kCGImagePropertyGIFDictionary, kCGImagePropertyGIFUnclampedDelayTime, kCGImagePropertyGIFDelayTime),
            (kCGImagePropertyPNGDictionary, kCGImagePropertyAPNGUnclampedDelayTime, kCGImagePropertyAPNGDelayTime),
            (
                kCGImagePropertyWebPDictionary, kCGImagePropertyWebPUnclampedDelayTime,
                kCGImagePropertyWebPDelayTime
            ),
        ] {
            if let info = props?[key] as? [CFString: Any],
                let time = (info[rawKey] ?? info[adjustedKey]) as? Double, time.isFinite && time > 0
            {
                return min(30, max(1.0 / 30, time))
            }
        }
        return 0.1
    }

    static func decode(_ url: URL, firstOnly: Bool) throws -> FrameSequence {
        let (src, width, height) = try source(url)
        let total = CGImageSourceGetCount(src)
        guard total <= 360, width * height * total <= 320_000_000 else { throw RoleError.animationSize }
        let count = firstOnly ? 1 : total
        let limit = min(firstOnly ? 144 : 640, Int(sqrt(Double(48 * 1024 * 1024 / (4 * count)))))
        let options =
            [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: limit,
            ] as CFDictionary
        var frames: [CGImage] = []
        var delays: [Double] = []
        for i in 0..<count {
            try Task.checkCancellation()
            try autoreleasepool {
                guard let image = CGImageSourceCreateThumbnailAtIndex(src, i, options) else {
                    throw RoleError.invalid
                }
                frames.append(image)
                delays.append(delay(src, i))
            }
        }
        return FrameSequence(frames, delays)
    }
}

/// UUID filenames are immutable. A replacement always receives a new URL and a fresh cache entry.
actor CharacterFrames {
    static let shared = CharacterFrames()
    private let cache = NSCache<NSURL, FrameSequence>()
    init() {
        cache.totalCostLimit = 80 * 1024 * 1024
        cache.countLimit = 20
    }
    func load(_ url: URL, sprite: Bool) throws -> FrameSequence {
        try Task.checkCancellation()
        if let hit = cache.object(forKey: url as NSURL) { return hit }
        let result =
            try sprite
            ? FrameSequence([CharacterImages.sheet(url)], [1])
            : CharacterImages.decode(url, firstOnly: false)
        cache.setObject(result, forKey: url as NSURL, cost: result.bytes)
        return result
    }

    func sequence(_ url: URL, sprite: Bool, pose: PetPose, cat: Bool) throws -> FrameSequence {
        let result = try load(url, sprite: sprite)
        guard sprite, let atlas = result.frames.first,
            let rows = CharacterImages.rows(atlas.width, atlas.height)
        else { return result }
        let width = atlas.width / 8, height = atlas.height / rows
        let row = cat && pose == .sleepy ? 8 : pose.atlasFrames.row
        let count = cat && pose == .sleepy ? 6 : pose.atlasFrames.count
        let delay = cat && pose == .sleepy ? 0.4 : pose.atlasFrames.duration
        let frames = (0..<count).compactMap {
            atlas.cropping(to: CGRect(x: $0 * width, y: row * height, width: width, height: height))
        }
        guard frames.count == count else { throw RoleError.sheet }
        return FrameSequence(frames, Array(repeating: delay, count: count))
    }

    func thumbnail(_ role: Companion) async -> CGImage? {
        guard !Task.isCancelled else { return nil }
        switch role.material(for: .resting) {
        case .fallback: return Assets.fallbackImage
        case .sheet(let url): return try? sequence(url, sprite: true, pose: .resting, cat: false).frames.first
        case .image(let url): return try? CharacterImages.decode(url, firstOnly: true).frames.first
        case .movies(let files, _):
            guard let url = files.first else { return nil }
            return try? await CharacterImages.poster(url, maxEdge: 240)
        }
    }
}
