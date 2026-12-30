import AppKit
import PetBellCore
import SwiftUI

extension Source {
    /// Claude Code's host is usually a terminal. Its identity is independent of that host.
    var iconBundleIDs: [String] {
        switch self {
        case .t3: return ["com.t3tools.t3code", "com.t3tools.t3code.nightly"]
        case .orca: return ["com.stablyai.orca"]
        case .alma: return ["com.yetone.alma"]
        case .openDesign: return ["io.open-design.desktop"]
        case .codex: return ["com.openai.codex", "com.openai.chat"]
        case .claude: return ["com.anthropic.claudefordesktop"]
        case .gemini: return ["com.google.GeminiMacOS"]
        case .antigravity: return ["com.google.antigravity"]
        }
    }
    var launchBundleIDs: [String] {
        guard self == .claude else { return iconBundleIDs }
        return [
            "com.mitchellh.ghostty", "com.googlecode.iterm2", "dev.warp.Warp-Stable", "com.apple.Terminal",
            "com.microsoft.VSCode",
        ] + iconBundleIDs
    }
}

/// Resolve on this Mac. Never launch an application, visit a remote URL or accept an icon path from a task.
@MainActor final class SourceIcons: ObservableObject {
    static let shared = SourceIcons()
    private let load: (Source) -> NSImage?
    private var icons = [Source: NSImage]()
    private var missed = Set<Source>()
    private var thumbnails = [Source: Data]()
    init(loader: ((Source) -> NSImage?)? = nil) { load = loader ?? Self.installed }
    func image(_ source: Source) -> NSImage? {
        if let image = icons[source] { return image }
        guard !missed.contains(source) else { return nil }
        guard let icon = load(source), icon.isValid, icon.size.width > 0, icon.size.height > 0 else {
            missed.insert(source)
            return nil
        }
        // Materialize once at notification resolution. SwiftUI can otherwise pick the tiny
        // IconServices representation, causing blur or corrupt pixels on some external displays.
        guard let bitmap = Self.square({ icon.draw(in: $0) }) else {
            missed.insert(source)
            return nil
        }
        let prepared = NSImage(size: bitmap.size)
        prepared.addRepresentation(bitmap)
        icons[source] = prepared
        return prepared
    }
    func thumbnail(_ source: Source) -> Data? {
        if let data = thumbnails[source] { return data }
        guard let icon = image(source),
            let bitmap = icon.representations.first as? NSBitmapImageRep,
            let data = bitmap.representation(using: .png, properties: [:])
        else { return nil }
        thumbnails[source] = data
        return data
    }
    func refresh(bundleID: String? = nil) {
        if let bundleID, !Source.allCases.contains(where: { $0.iconBundleIDs.contains(bundleID) }) { return }
        guard !icons.isEmpty || !missed.isEmpty else { return }
        icons.removeAll()
        missed.removeAll()
        thumbnails.removeAll()
        objectWillChange.send()
    }

    private static func appURL(_ source: Source) -> URL? {
        let ids = source.iconBundleIDs
        for id in ids {
            if let app = NSRunningApplication.runningApplications(withBundleIdentifier: id).first?.bundleURL,
                app.isFileURL, app.pathExtension == "app"
            {
                return app
            }
        }
        for id in ids {
            if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id),
                app.isFileURL, app.pathExtension == "app"
            {
                return app
            }
        }
        return nil
    }
    private static func installed(_ source: Source) -> NSImage? {
        if let url = appURL(source) {
            let icon = NSWorkspace.shared.icon(forFile: url.path)
            if icon.isValid { return icon }
        }
        // On a CLI-only setup use the installed provider mark, never the user's terminal icon.
        guard source == .claude, let app = appURL(.openDesign) else { return nil }
        return localClaudeMark(in: app)
    }
    static func localClaudeMark(in app: URL) -> NSImage? {
        let relative = "Contents/Resources/open-design-web-standalone/apps/web/public/agent-icons/claude.svg"
        let url = app.appendingPathComponent(relative)
        guard app.isFileURL,
            url.resolvingSymlinksInPath().path.hasPrefix(app.resolvingSymlinksInPath().path + "/"),
            let bytes = LocalFile.read(url, max: 16384),
            let svg = String(data: bytes, encoding: .utf8), svg.contains("<svg"), svg.contains("<path"),
            !["<!", "href", "url(", "<image", "<script", "<style", "<foreignobject"].contains(
                where: svg.lowercased().contains),
            let mark = NSImage(data: bytes), mark.isValid,
            let bitmap = square({ canvas in
                let tile = canvas.insetBy(dx: 11, dy: 11)
                NSColor(srgbRed: 1, green: 0.947, blue: 0.906, alpha: 1).setFill()
                NSBezierPath(roundedRect: tile, xRadius: 24, yRadius: 24).fill()
                mark.draw(in: tile.insetBy(dx: 13, dy: 13))
            })
        else { return nil }
        let result = NSImage(size: bitmap.size)
        result.addRepresentation(bitmap)
        return result
    }
    private static func square(_ draw: (NSRect) -> Void) -> NSBitmapImageRep? {
        let side = 128
        guard
            let bitmap = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8, samplesPerPixel: 4,
                hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
            let context = NSGraphicsContext(bitmapImageRep: bitmap)
        else { return nil }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context
        context.imageInterpolation = .high
        let canvas = NSRect(origin: .zero, size: bitmap.size)
        context.cgContext.clear(canvas)
        draw(canvas)
        context.flushGraphics()
        return bitmap
    }
}

/// Original artwork remains full color. Missing apps retain a distinct local symbol, including in offline mode.
struct PlatformGlyph: View {
    let source: Source
    var side: CGFloat = 32
    @ObservedObject private var icons = SourceIcons.shared

    var body: some View {
        Group {
            if let icon = icons.image(source) {
                Image(nsImage: icon).renderingMode(.original).resizable().interpolation(.high)
                    .scaledToFit().scaleEffect(1.10)
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: side * 0.30, style: .continuous).fill(source.tint.opacity(0.10))
                    if source == .t3 {
                        Text("T3").font(.system(size: side * 0.44, weight: .bold, design: .rounded))
                    } else {
                        Image(systemName: source.mark).font(.system(size: side * 0.47, weight: .semibold))
                    }
                }.foregroundStyle(source.tint)
            }
        }.frame(width: side, height: side).accessibilityHidden(true)
    }
}
