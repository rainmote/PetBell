import AppKit
import Foundation

let root = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
func drawIcon(_ pixels: Int) throws -> Data {
    let r = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let g = NSGraphicsContext(bitmapImageRep: r)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = g
    let c = g.cgContext
    c.scaleBy(x: CGFloat(pixels) / 1024, y: CGFloat(pixels) / 1024)
    let base = NSBezierPath(roundedRect: NSRect(x: 99, y: 99, width: 826, height: 826), xRadius: 196, yRadius: 196)
    c.saveGState()
    c.setShadow(
        offset: CGSize(width: 0, height: -17), blur: 30, color: NSColor.black.withAlphaComponent(0.24).cgColor)
    NSColor.systemBlue.setFill()
    base.fill()
    c.restoreGState()
    NSGradient(colors: [
        NSColor(srgbRed: 0.38, green: 0.73, blue: 1, alpha: 1),
        NSColor(srgbRed: 0.24, green: 0.47, blue: 0.96, alpha: 1),
        NSColor(srgbRed: 0.14, green: 0.22, blue: 0.70, alpha: 1),
    ])!.draw(in: base, angle: -65)
    NSColor.white.withAlphaComponent(0.35).setStroke()
    base.lineWidth = 4
    base.stroke()
    c.saveGState()
    c.translateBy(x: 476, y: 496)
    c.rotate(by: 0.16)
    c.setShadow(
        offset: CGSize(width: 0, height: -9), blur: 14,
        color: NSColor(calibratedRed: 0.11, green: 0.17, blue: 0.5, alpha: 0.36).cgColor)
    let bell = NSBezierPath()
    bell.move(to: NSPoint(x: -194, y: -109))
    bell.curve(
        to: NSPoint(x: -165, y: 17), controlPoint1: NSPoint(x: -158, y: -79),
        controlPoint2: NSPoint(x: -166, y: -13))
    bell.curve(
        to: NSPoint(x: -40, y: 196), controlPoint1: NSPoint(x: -165, y: 123),
        controlPoint2: NSPoint(x: -108, y: 183))
    bell.curve(
        to: NSPoint(x: 40, y: 196), controlPoint1: NSPoint(x: -42, y: 261), controlPoint2: NSPoint(x: 42, y: 261))
    bell.curve(
        to: NSPoint(x: 165, y: 17), controlPoint1: NSPoint(x: 108, y: 183), controlPoint2: NSPoint(x: 165, y: 123))
    bell.curve(
        to: NSPoint(x: 194, y: -109), controlPoint1: NSPoint(x: 166, y: -13),
        controlPoint2: NSPoint(x: 158, y: -79))
    bell.curve(
        to: NSPoint(x: 174, y: -164), controlPoint1: NSPoint(x: 232, y: -149),
        controlPoint2: NSPoint(x: 207, y: -164))
    bell.line(to: NSPoint(x: -174, y: -164))
    bell.curve(
        to: NSPoint(x: -194, y: -109), controlPoint1: NSPoint(x: -207, y: -164),
        controlPoint2: NSPoint(x: -232, y: -149))
    NSColor.white.setFill()
    NSBezierPath(ovalIn: NSRect(x: -64, y: -247, width: 128, height: 124)).fill()
    bell.fill()
    c.restoreGState()
    let sparkle = NSBezierPath()
    func star(_ x: CGFloat, _ y: CGFloat, _ rad: CGFloat) {
        c.saveGState()
        c.translateBy(x: x, y: y)
        c.scaleBy(x: rad, y: rad)
        sparkle.removeAllPoints()
        sparkle.move(to: NSPoint(x: 0, y: 1))
        for i in 0..<4 {
            let a = CGFloat(i) * CGFloat.pi * 0.5
            let b = a + 0.5 * CGFloat.pi
            sparkle.curve(
                to: NSPoint(x: sin(b), y: cos(b)), controlPoint1: NSPoint(x: sin(a) * 0.28, y: cos(a) * 0.28),
                controlPoint2: NSPoint(x: sin(b) * 0.28, y: cos(b) * 0.28))
        }
        NSColor(srgbRed: 1, green: 0.85, blue: 0.39, alpha: 1).setFill()
        sparkle.fill()
        c.restoreGState()
    }
    star(714, 715, 109)
    c.saveGState()
    c.translateBy(x: 476, y: 496)
    c.rotate(by: 0.16)
    NSColor(srgbRed: 0.15, green: 0.27, blue: 0.60, alpha: 1).setFill()
    for x in [-68, 32] {
        NSBezierPath(roundedRect: NSRect(x: x, y: -32, width: 36, height: 57), xRadius: 18, yRadius: 18).fill()
    }
    c.restoreGState()
    NSGraphicsContext.restoreGraphicsState()
    return r.representation(using: .png, properties: [:])!
}
for scale in [1, 2] {
    for px in [16, 32, 128, 256, 512] {
        try drawIcon(px * scale).write(
            to: root.appendingPathComponent("icon_\(px)x\(px)" + (scale == 1 ? "" : "@2x") + ".png"))
    }
}
