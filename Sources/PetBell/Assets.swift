import AVFoundation
import AppKit
import PetBellCore

enum Assets {
    static let resources: URL = {
        #if DEBUG
            if Bundle.main.bundleURL.pathExtension != "app" {
                return URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                    .deletingLastPathComponent().appendingPathComponent("Resources")
            }
        #endif
        return Bundle.main.resourceURL ?? Bundle.main.bundleURL.appendingPathComponent("Contents/Resources")
    }()
    static let fallbackName = "伴铃图标"
    static func locate(_ requested: String?, home: Home, explicit: Bool = false) -> URL? {
        let saved = requested.flatMap { $0.hasPrefix("/") ? URL(fileURLWithPath: $0) : nil }
        let library = home.support.appendingPathComponent("Media")
        let candidates = [explicit ? saved : nil, library, saved]
        return candidates.compactMap { $0 }.first(where: { valid($0) })
    }
    private static func localMovie(_ url: URL) -> Bool {
        guard url.isFileURL,
            let attrs = try? url.resourceValues(forKeys: [
                .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .isReadableKey,
            ]),
            attrs.isRegularFile == true, attrs.isSymbolicLink == false, attrs.isReadable == true,
            let size = attrs.fileSize, size > 0 && size <= 256 * 1024 * 1024
        else { return false }
        return true
    }
    static func valid(_ root: URL) -> Bool {
        localMovie(root.appendingPathComponent("待机呼吸休闲.mov"))
            || localMovie(root.appendingPathComponent("resting.mov"))
    }
    static func clips(_ folder: URL?, pose: PetPose) -> [URL] {
        guard let root = folder else { return [] }
        let files = (pose.names + [pose.rawValue]).map { root.appendingPathComponent($0 + ".mov") }.filter {
            localMovie($0)
        }
        return files.isEmpty
            ? ["待机呼吸休闲.mov", "resting.mov"].map { root.appendingPathComponent($0) }.filter(localMovie) : files
    }
    static let bell: CGImage? = {
        let path = resources.appendingPathComponent("Bell.png")
        guard let source = CGImageSourceCreateWithURL(path as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }()
}
