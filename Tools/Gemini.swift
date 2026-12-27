// 小紫. Each pose uses a reviewed 512 × 512 agy-meme image. See Resources/Credits.txt.
// Coordinates are texture pixels. The same action timeline and output crop drive all bundled roles.
import CoreGraphics
import Foundation
import ImageIO

private let art: [Action: Int] = [
    .breathe: 6, .watch: 33, .stretch: 21, .code: 47, .tap: 25, .note: 43, .think: 32,
    .file: 39, .pace: 34, .joy: 8, .oops: 29, .wave: 15, .hop: 1, .lift: 5, .dream: 44,
]
private typealias Vector = SIMD2<Float>
private typealias RGBA = SIMD4<UInt8>
private let rgb = CGColorSpace(name: CGColorSpace.sRGB)!
private func tint(_ hex: Int, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(
        srgbRed: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255,
        blue: CGFloat(hex & 255) / 255, alpha: alpha)
}
private func bitmap(_ width: Int = 512, _ height: Int = 512) -> CGContext {
    let ctx = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
        space: rgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.setLineJoin(.round)
    ctx.setLineCap(.round)
    return ctx
}
private func flip(_ c: CGContext) {
    c.translateBy(x: 0, y: CGFloat(c.height))
    c.scaleBy(x: 1, y: -1)
}
private func stamp(_ c: CGContext, _ image: CGImage, _ rect: CGRect) {
    c.saveGState()
    c.translateBy(x: rect.minX, y: rect.maxY)
    c.scaleBy(x: 1, y: -1)
    c.draw(image, in: CGRect(origin: .zero, size: rect.size))
    c.restoreGState()
}
private func disk(
    _ c: CGContext, _ x: CGFloat, _ y: CGFloat, _ r: CGFloat, _ col: Int, _ opacity: CGFloat = 1
) {
    c.setFillColor(tint(col, opacity))
    c.fillEllipse(in: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r))
}
private func glint(_ c: CGContext, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat, _ paint: Int = 0xffe9a4) {
    guard size > 0.35 else { return }
    c.saveGState()
    c.translateBy(x: x, y: y)
    c.scaleBy(x: size, y: size)
    c.move(to: CGPoint(x: 0, y: -1.22))
    for (cx, cy, x, y) in [
        (0.14, -0.1, 1.0, 0.0), (0.14, 0.1, 0, 1.22), (-0.14, 0.1, -1.0, 0), (-0.14, -0.1, 0, -1.22),
    ] {
        c.addQuadCurve(to: CGPoint(x: x, y: y), control: CGPoint(x: cx, y: cy))
    }
    c.closePath()
    c.setFillColor(tint(paint))
    c.setStrokeColor(tint(0xffffff))
    c.setLineWidth(0.32)
    c.drawPath(using: .fillStroke)
    c.restoreGState()
}
private struct Eye {
    let x: CGFloat, y: CGFloat, w: CGFloat, h: CGFloat, tilt: CGFloat
    init(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ tilt: CGFloat = 0) {
        self.x = x
        self.y = y
        self.w = w
        self.h = h
        self.tilt = tilt
    }
    // The moving upper lid covers the iris. The original pixels remain intact between blinks.
    func close(_ c: CGContext, _ v: CGFloat) {
        guard v > 0.014 else { return }
        c.saveGState()
        c.translateBy(x: x, y: y)
        c.rotate(by: tilt)
        let r = w * 1.04
        c.addEllipse(in: CGRect(x: -r, y: -h * 1.16, width: r * 2, height: h * 2.32))
        c.clip()
        let rim = -h + 1.35 * h * v
        let curve = h * (v * 1.33 - 0.78)
        c.move(to: CGPoint(x: -r, y: rim))
        c.addQuadCurve(to: CGPoint(x: r, y: rim), control: CGPoint(x: 0, y: rim + curve))
        c.addLine(to: CGPoint(x: r, y: -1.2 * h))
        c.addLine(to: CGPoint(x: -r, y: -1.2 * h))
        c.closePath()
        c.setFillColor(tint(0xffe0d4))
        c.fillPath()
        let lower = h * (1.15 - 0.84 * v)
        c.move(to: CGPoint(x: -r, y: lower))
        c.addQuadCurve(to: CGPoint(x: r, y: lower), control: CGPoint(x: 0, y: lower + h * 0.5))
        c.addLine(to: CGPoint(x: r, y: h * 1.3))
        c.addLine(to: CGPoint(x: -r, y: h * 1.3))
        c.closePath()
        c.setFillColor(tint(0xffdfd4))
        c.fillPath()
        c.move(to: CGPoint(x: -w, y: rim))
        c.addQuadCurve(to: CGPoint(x: w, y: rim), control: CGPoint(x: 0, y: rim + curve))
        c.setStrokeColor(tint(0x471332))
        c.setLineWidth(5.7)
        c.strokePath()
        c.restoreGState()
    }
}
private let eyes: [Action: [Eye]] = [
    .breathe: [Eye(197, 221, 24, 21, 0.11), Eye(284, 220, 25, 22, -0.13)],
    .code: [Eye(193, 251, 21, 21, 0.17), Eye(273, 248, 28, 23, -0.19)],
    .tap: [Eye(177, 231, 26, 21, 0.19), Eye(270, 228, 27, 22, -0.17)],
    .watch: [Eye(185, 225, 23, 22, 0.25)],
    .pace: [Eye(205, 236, 23, 21, -0.12), Eye(287, 212, 26, 21, -0.35)],
    .oops: [Eye(193, 211, 24, 24), Eye(276, 211, 27, 24)],
    .lift: [Eye(214, 201, 23, 22, 0.12), Eye(290, 197, 25, 22, -0.14)],
    .wave: [Eye(195, 234, 23, 21, 0.13)],
    .file: [Eye(147, 233, 24, 21, 0.13), Eye(243, 231, 26, 21, -0.11)],
]

private struct Texture {
    let image: CGImage
    let data: CGContext
    init(_ path: URL) throws {
        guard let source = CGImageSourceCreateWithURL(path as CFURL, nil),
            CGImageSourceGetCount(source) == 1,
            let meta = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any],
            meta[kCGImagePropertyPixelWidth as String] as? Int == 512,
            meta[kCGImagePropertyPixelHeight as String] as? Int == 512,
            let input = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else {
            throw NSError(
                domain: "AGY", code: 1,
                userInfo: [
                    NSLocalizedDescriptionKey: "请使用对应的 512×512 原始 WebP 文件  \(path.lastPathComponent)"
                ])
        }
        image = input
        data = bitmap()
        data.draw(input, in: CGRect(x: 0, y: 0, width: 512, height: 512))
    }
}

// Inverse skinning grid. Sample the original texture once per pixel, including the white sticker edge.
// Local rigid rotations, independent pin translations and radial dilation share a feathered perimeter.
private struct GeminiRig {
    static let cells = 128
    static let side = cells + 1
    var grid = [Vector](repeating: .zero, count: side * side)
    var x: CGFloat = 0, y: CGFloat = 0, angle: CGFloat = 0, sx: CGFloat = 1, sy: CGFloat = 1
    var blink: CGFloat = 0
    mutating func joint(
        _ x: CGFloat, _ y: CGFloat, _ rx: CGFloat, _ ry: CGFloat,
        _ dx: CGFloat = 0, _ dy: CGFloat = 0, turn: CGFloat = 0, zoom: CGFloat = 0, core: CGFloat = 0.12
    ) {
        let cx = Float(x)
        let cy = Float(y)
        let a = Float(rx)
        let b = Float(ry)
        let left = max(0, Int((cx - a) / 4))
        let right = min(Self.cells, Int((cx + a) / 4) + 1)
        let top = max(0, Int((cy - b) / 4))
        let bottom = min(Self.cells, Int((cy + b) / 4) + 1)
        let mid = Vector(cx, cy)
        let move = Vector(Float(dx), Float(dy))
        let inv = Vector(1 / a, 1 / b)
        let scale = Float(1 / (1 + zoom))
        let co = Float(cos(turn)) * scale
        let si = Float(sin(turn)) * scale
        let plateau = Float(core)
        for row in top...bottom {
            for col in left...right {
                let n = Self.side * row + col
                let rest = Vector(Float(4 * col), Float(4 * row)) - mid + grid[n]
                let norm = (rest - move) * inv
                let dist = norm.x * norm.x + norm.y * norm.y
                if dist >= 1 { continue }
                let phase = min(1, (1 - dist) / (1 - plateau))
                let w = phase * phase * (3 - 2 * phase)
                let p = rest - move
                let shifted = Vector(p.x * co + p.y * si, p.y * co - p.x * si)
                grid[n] += (shifted - rest) * w
            }
        }
    }
    // Head turns around its volume. Centre features travel farther than the silhouette.
    mutating func face(
        _ x: CGFloat, _ y: CGFloat, _ dx: CGFloat, _ dy: CGFloat, _ roll: CGFloat, _ gaze: CGFloat
    ) {
        joint(x, y, 237, 176, dx, dy, turn: roll, core: 0.34)
        joint(x, y + 30, 133, 88, gaze * 3, 0)
        joint(x - 43, y + 34, 39, 29, gaze * 1.7, 0)
        joint(x + 43, y + 33, 39, 29, gaze * 1.7, 0)
    }
    func sample(_ input: CGContext, _ output: CGContext) {
        let src = input.data!.assumingMemoryBound(to: RGBA.self)
        let dest = output.data!.assumingMemoryBound(to: RGBA.self)
        for row in 0..<512 {
            let fy = Float(row % 4) * 0.25
            var index = (row / 4) * Self.side
            var p = grid[index] * (1 - fy) + grid[index + Self.side] * fy
            for block in 0..<Self.cells {
                index += 1
                let q = grid[index] * (1 - fy) + grid[index + Self.side] * fy
                let step = (q - p) * 0.25
                for k in 0..<4 {
                    let col = block * 4 + k
                    let n = row * 512 + col
                    let pos = Vector(Float(col), Float(row)) + p
                    p += step
                    guard pos.x >= 0, pos.y >= 0, pos.x < 511, pos.y < 511 else {
                        dest[n] = .zero
                        continue
                    }
                    let a = Int(pos.x)
                    let b = Int(pos.y)
                    let i = b * 512 + a
                    let fx = pos.x - Float(a)
                    let fy = pos.y - Float(b)
                    let rgba =
                        (SIMD4<Float>(src[i]) * (1 - fx) + SIMD4<Float>(src[i + 1]) * fx) * (1 - fy)
                        + (SIMD4<Float>(src[i + 512]) * (1 - fx) + SIMD4<Float>(src[i + 513]) * fx) * fy
                    dest[n] = RGBA(truncatingIfNeeded: SIMD4<Int32>(rgba + 0.5))
                }
                p = q
            }
        }
    }
}

private struct Performance {
    let a: Action
    let t: CGFloat
    let s: CGFloat
    let life: CGFloat
    let breath: CGFloat
    let active: CGFloat
    let u: CGFloat
    init(_ action: Action, _ phase: CGFloat) {
        a = action
        u = phase
        life = CGFloat(action.frames) / 24
        t = phase * tau
        s = phase * life
        breath = t * max(1, (life / 3.35).rounded())
        active = hold(phase, 0, 1, 0.075)
    }
    func pose() -> GeminiRig {
        var r = GeminiRig()
        let b = sin(breath)
        let f = sin(t * 2)
        let sway = sin(t * 3)
        let spring = sin(breath - 0.6) + 0.6 * cos(breath)
        r.sy = 1 + 0.008 * b
        r.sx = 1 - 0.003 * b
        r.y = -1.8 * b
        r.x = 1.5 * f
        r.angle = 0.008 * f
        for beat in [CGFloat(1.44), 4.26, 4.55, 7.86, 9.75] where beat + 0.16 < life {
            r.blink = max(r.blink, pulse(s, beat, 0.146))
        }
        var hx: CGFloat = 244
        var hy: CGFloat = 190
        var dx: CGFloat = 2.3 * f
        var dy: CGFloat = -3.6 * b
        var roll: CGFloat = 0.027 * f
        var gaze: CGFloat = 0
        var wind: CGFloat = 5.2 * spring + 1.45 * sin(t * 6)
        let twitch = 0.082 * (pulse(u, 0.16, 0.038) + pulse(u, 0.23, 0.025) - pulse(u, 0.73, 0.043))
        switch a {
        case .breathe:
            let peek = hold(s, 1.85, 3.65, 0.42) - hold(s, 6.16, 7.8, 0.41)
            let play = hold(s, 3.8, 6.56, 0.54) + hold(s, 8.51, 10.73, 0.48)
            let pat = sin(t * 9) * play
            gaze = peek
            dx += 5 * peek
            roll += 0.064 * peek + 0.04 * pat
            for side in [CGFloat(-1), 1] {
                let x: CGFloat = side < 0 ? 136 : 361
                r.joint(
                    x, 285, 90, 93, side * (1.7 * b + 3 * play), side * pat * 12 - 8 * play - 3 * b,
                    turn: side * 0.07 * play + 0.06 * pat, zoom: play * 0.035, core: 0.33)
            }
            r.joint(341, 451, 104, 61, -6 * f, 5 * spring, turn: 0.06 * sway)
            r.joint(217, 427, 44, 50, 0, -5 * max(0, pat))
        case .watch:
            let scan = sin(t * 3) * active
            r.joint(
                115, 444, 77, 56, 11 * scan, 5 * abs(scan) - 3 * abs(sin(t * 12)), turn: 0.11 * sin(14 * t),
                core: 0.22)
            let inspect = hold(s, 3, 4.51, 0.47) + hold(s, 7.75, 9.64, 0.56)
            gaze = scan
            dx += 7 * scan
            dy += 6 * inspect
            roll += 0.068 * scan - 0.049 * inspect
            r.joint(
                284, 220, 99, 103, 6 * scan, -4.6 * inspect, turn: 0.056 * scan, zoom: 0.083 * inspect,
                core: 0.4)
            r.joint(323, 306, 67, 82, 6 * scan, -3 * inspect, turn: 0.07 * scan)
            r.joint(341, 449, 98, 62, 7 * sway, 3.2 * spring)
        case .stretch:
            let inhale = hold(s, 1.74, 7.93, 1.4)
            let tuck = pulse(s, 1.49, 1.08) + 0.74 * pulse(s, 8.06, 0.86)
            let stretch = sin(2 * t) * inhale
            dy += 7 * tuck - 5 * inhale
            roll += 0.058 * stretch
            r.sy += 0.021 * inhale - 0.034 * tuck
            r.angle += 0.025 * stretch
            for sign in [CGFloat(-1), 1] {
                r.joint(
                    sign < 0 ? 112 : 399, 274, 129, 127, sign * (7 * inhale - 9 * tuck),
                    10 * tuck - 23 * inhale + 8 * sign * stretch, turn: sign * (-0.15 * inhale + 0.1 * tuck),
                    core: 0.24)
            }
            r.joint(73, 123, 61, 63, -1.5 * b, -7 * b, zoom: 0.075 * sin(6 * t))
            r.joint(348, 443, 106, 61, -6 * stretch, -5 * b)
        case .code:
            let glance = hold(s, 2.83, 3.74, 0.22) + hold(s, 6.35, 7.59, 0.3)
            let type = active * (1 - glance)
            let beat = sin(30 * t + 1.5 * sin(4 * t)) * type
            let read = sin(t * 4) * type
            hx = 235
            hy = 216
            dx += 5 * read
            dy += 3 * type + 2.1 * sin(t * 7) * type - 8 * glance
            roll += 0.064 * glance - 0.028 * read
            gaze = read - 0.66 * type
            r.joint(
                245, 398, 55, 33, 4.6 * read, -3.4 * beat - 1.3 * type, turn: 0.061 * beat, core: 0.23)
            r.joint(210, 383, 25, 31, 0, 2.7 * beat)
            r.joint(454, 288, 68, 114, 8 * sway, 12 * spring, turn: 0.08 * f)
            r.joint(357, 235, 44, 56, 0, 0, zoom: 0.022 * sin(11 * t))
        case .tap:
            let pause = hold(s, 3.9, 4.67, 0.23)
            let power = active * (1 - pause)
            let impact = sin(19 * t + sin(3 * t)) * power
            hx = 230
            hy = 194
            roll += 0.036 * impact
            dy += 5 * abs(impact) - 7 * pause
            wind += 2 * impact
            for side in [CGFloat(-1), 1] {
                let press = side * impact
                r.joint(
                    side < 0 ? 145 : 272, side < 0 ? 338 : 353, 65, 68, -2 * press,
                    10.5 * press - 4.5 * power - 12 * pause, turn: 0.088 * press, core: 0.22)
            }
            r.joint(181, 393, 167, 53, 0, 1.8 * abs(impact), turn: 0.018 * impact)
            r.joint(227, 269, 49, 33, 0, 0, zoom: 0.109 * impact)
            r.joint(414, 86, 64, 69, 0, -4.2 * impact, turn: 0.11 * impact, zoom: 0.096 * impact)
            r.joint(433, 238, 78, 118, 6.9 * sin(5 * t), -7 * impact, turn: 0.089 * sway)
        case .note:
            hx = 230
            hy = 214
            let line = (u * 10).truncatingRemainder(dividingBy: 1)
            let lift = arc(line, 0.71, 0.29)
            let cursor = active * (ease(line / 0.71) - rise(line, 0.71, 1) - 0.5)
            let scratch = sin(35 * t) * active
            gaze = cursor
            roll -= 0.047 * cursor
            dy += 2.6 * sin(10 * t)
            r.joint(
                147, 390, 92, 92, cursor * 20, 2 * scratch - 6.3 * lift, turn: 0.07 * scratch, core: 0.18)
            r.joint(128, 325, 64, 84, 11 * cursor + 6 * scratch, -7 * lift, turn: 0.083 * scratch)
            r.joint(264, 402, 69, 70, -2 * f, 3.2 * sway, turn: 0.028 * sway)
        case .think:
            let doubt = hold(u, 0.16, 0.45, 0.08) - hold(u, 0.55, 0.76, 0.064)
            let idea = pulse(u, 0.834, 0.098)
            hy = 208
            roll += 0.091 * doubt
            dy += 3.4 * doubt - 11 * idea
            dx += 4 * doubt
            gaze = doubt
            r.joint(245, 315, 53, 73, -4 * doubt, -4 * idea + 3 * sin(9 * t), turn: 0.08 * doubt)
            r.joint(263, 64, 63, 70, 3.7 * sway, -5.4 * sin(5 * t), zoom: 0.086 * sin(5 * t))
            r.joint(354, 453, 97, 56, 7 * spring, -2 * f)
        case .file:
            hx = 199
            hy = 192
            let sweep = active * sin(3 * t)
            let tick = sin(9 * t) * active
            roll -= 0.061 * sweep
            dx += 5 * sweep
            gaze = 0.7 * sweep
            r.joint(390, 165, 144, 177, 8 * sweep, -12 * sweep, turn: 0.052 * sweep, core: 0.39)
            r.joint(302, 306, 75, 90, 4 * sweep, -4 * sweep, turn: 0.08 * sweep)
            r.joint(379, 153, 49, 56, tick * 4, 3 * sin(8 * t), turn: 0.15 * tick)
            r.joint(204, 270, 58, 28, 0, 0, zoom: 0.065 * sin(6 * t))
        case .pace:
            let query = hold(u, 0.14, 0.39, 0.08) - hold(u, 0.56, 0.85, 0.09)
            gaze = query
            dx += 7 * query
            roll += 0.11 * query
            dy += 4.1 * sin(4 * t)
            r.joint(204, 303, 49, 71, 3 * query, -4 * sin(t * 5), turn: -0.07 * query)
            r.joint(339, 453, 104, 58, 7.4 * sway, -3.5 * f)
            r.joint(217, 431, 45, 54, 0, -6 * max(0, sin(7 * t)), turn: 0.069 * sin(7 * t))
            for (i, p) in [(93, 249), (414, 102), (423, 198)].enumerated() {
                let wave = sin(t * 4 - CGFloat(i) * 2) * active
                r.joint(
                    CGFloat(p.0), CGFloat(p.1), 55, 65, 1.5 * wave, 7.3 * wave, turn: 0.094 * wave,
                    zoom: 0.091 * wave)
            }
        case .joy:
            hx = 283
            hy = 155
            let air = arc(s, 0.43, 0.87) + arc(s, 2.67, 0.77)
            let tuck =
                pulse(s, 0.31, 0.29) + pulse(s, 1.37, 0.24) + pulse(s, 2.58, 0.27) + pulse(s, 3.52, 0.24)
            r.y -= 24 * air
            r.sy -= 0.054 * tuck
            r.angle += 0.038 * sin(3 * t)
            dy += 6 * tuck
            wind += 5 * air
            let burst = pulse(s, 0.62, 0.26) + pulse(s, 2.84, 0.27)
            r.joint(185, 224, 94, 94, 8 * burst, 7 * burst, turn: 0.095 * burst)
            r.joint(115, 140, 112, 138, -10 * burst, -10 * burst, zoom: 0.066 * burst)
            r.joint(323, 387, 93, 76, 4 * f, -11 * air, turn: 0.098 * sway)
            r.joint(385, 302, 84, 81, 5 * sway, 7 * f)
        case .oops:
            let panic = hold(s, 0.15, 2.49, 0.49)
            let shiver = sin(19 * t) * panic
            let slump = hold(s, 2.32, 4.78, 0.68)
            roll -= 0.069 * slump
            dx += 3.3 * shiver
            dy += 9 * slump
            r.x += 2.9 * shiver
            r.sy -= 0.036 * slump
            r.joint(137, 210, 63, 83, 2 * shiver, -6 * panic)
            r.joint(348, 209, 66, 79, -2 * shiver, -6 * panic)
            r.joint(408, 83, 64, 71, 0, 5 * sway, turn: 0.19 * sin(7 * t))
            r.joint(84, 147, 53, 65, -7.1 * panic, 7 * sway, turn: 0.08 * sway)
            r.joint(423, 182, 55, 60, 7 * panic, -8 * sway, turn: -0.1 * sway)
            r.joint(236, 252, 47, 29, 0, 0, zoom: 0.13 * shiver)
        case .wave:
            let wave = sin(t * 3) * active
            r.blink = pulse(u, 0.68, 0.107)
            dy -= 4 * active
            roll += 0.078 * sin(t)
            r.joint(174, 294, 69, 78, 7 * wave, -5 * active, turn: 0.22 * wave, core: 0.21)
            r.joint(351, 368, 68, 71, 4 * wave, -10 * wave, turn: -0.22 * wave)
            r.joint(78, 251, 55, 69, 0, -4 * wave, zoom: 0.14 * wave)
            r.joint(430, 226, 55, 64, 0, 4 * wave, zoom: -0.135 * wave)
        case .hop:
            let jump = arc(u, 0.19, 0.56)
            let land = pulse(u, 0.124, 0.12) + pulse(u, 0.805, 0.16)
            hx = 249
            hy = 153
            dy += 4 * land
            roll -= 0.063 * jump
            r.y -= 28 * jump
            r.sy -= 0.062 * land
            wind += 4 * jump
            r.joint(254, 290, 124, 97, 0, -9 * jump, zoom: 0.108 * jump + 0.042 * f, core: 0.35)
            for sign in [CGFloat(-1), 1] {
                r.joint(
                    252 + sign * 32, 446, 52, 67, sign * 6 * jump, -5 * jump, turn: -sign * 0.084 * jump)
            }
        case .lift:
            hx = 253
            hy = 166
            r.x = 10 * sin(t)
            r.y = -13 * sin(t * 2)
            r.angle = -0.051 * sin(t * 2 + 0.4)
            r.blink = max(r.blink, pulse(s, 2.7, 0.15))
            wind += 3 * sin(7 * t)
            r.joint(394, 218, 69, 75, 3 * sway, -9 * sway, turn: 0.134 * sway)
            r.joint(118, 420, 104, 62, -10 * sin(12 * t), 2.4 * sin(7 * t), zoom: 0.08 * sin(15 * t))
            r.joint(91, 338, 71, 80, 3 * sway, 6 * sin(4 * t))
        case .dream:
            hx = 220
            hy = 185
            dx = 1.82 * b
            dy = -4.8 * b
            roll = 0.022 * spring
            r.x = 0
            r.y = 0
            r.angle = 0
            r.sy = 1
            r.sx = 1
            wind = 1.3 * b
            r.joint(345, 312, 157, 152, 2.6 * b, -6 * b, zoom: 0.018 * b)
            r.joint(182, 345, 117, 99, 0, -3 * b, zoom: 0.015 * b)
            r.joint(198, 283, 49, 41, -2 * spring, 0, zoom: 0.163 * spring, core: 0.36)
            r.joint(213, 444, 59, 62, 5.2 * sin(2 * t), -2.1 * b)
        }
        r.face(hx, hy, dx, dy, roll, gaze)
        if a != .dream {
            r.joint(hx - 105, hy - 105, 73, 82, 0, -1.7 * b, turn: twitch)
            r.joint(hx + 105, hy - 105, 74, 82, 0, -1.4 * b, turn: -twitch * 0.75)
            r.joint(hx, hy - 130, 68, 60, 4.5 * spring, -2.1 * spring, turn: 0.086 * spring)
            r.joint(hx - 123, hy + 137, 74, 130, wind, 2.1 * f, turn: 0.025 * sway)
            r.joint(hx + 137, hy + 143, 78, 130, wind, -2.1 * f, turn: -0.026 * sway)
        }
        return r
    }
}

extension Performance {
    // Independent detail layers are re-sampled from the supplied art, never from a previous frame.
    func props(_ c: CGContext, _ image: CGImage) {
        let v = active
        func rotate(_ x: CGFloat, _ y: CGFloat, _ radius: CGFloat, _ angle: CGFloat) {
            c.saveGState()
            c.addEllipse(in: CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2))
            c.clip()
            c.translateBy(x: x, y: y)
            c.rotate(by: angle)
            stamp(c, image, CGRect(x: -x, y: -y, width: 512, height: 512))
            c.restoreGState()
        }
        switch a {
        case .think:
            rotate(98, 210, 38, 2 * t)
            rotate(114, 144, 25, -3 * t)
            rotate(422, 229, 30, -2 * t)
        case .watch:
            glint(c, 260 + 22 * sin(t * 3), 189 - 3 * cos(t * 3), v * max(0, 8 * cos(t * 5)), 0xf1ffff)
        case .code:
            glint(c, 125, 389, (4 + 6 * sin(6 * t)) * v, 0xc9f8ff)
            glint(c, 358, 236, 7 * v * max(0, sin(11 * t)), 0xffffff)
        case .tap:
            let power = v * (1 - hold(s, 3.9, 4.67, 0.23))
            let beat = sin(19 * t + sin(3 * t))
            for side in [CGFloat(-1), 1] {
                glint(c, side < 0 ? 116 : 268, side < 0 ? 364 : 389, max(0, beat * side) * 8 * power)
            }
        case .note:
            glint(c, 122, 321, 10 * v * max(0, sin(t * 10)), 0xdcffff)
        case .file:
            glint(c, 423, 118, 10 * v * max(0, sin(6 * t)))
            glint(c, 399, 211, 9 * v * max(0, -sin(6 * t)), 0xadffdf)
        case .hop:
            glint(c, 220, 255, 10 * v * (1 + sin(t * 3)), 0xffcef6)
        default: break
        }
    }
    func particles(_ c: CGContext) {
        func comet(_ x: CGFloat, _ y: CGFloat, _ radius: CGFloat, _ col: Int) {
            if x > 19 && x < 493 && y > 17 && y < 488 { glint(c, x, y, radius, col) }
        }
        let tones = [0xffb2cf, 0x7ee7ff, 0xffcf6a, 0xc99eff]
        switch a {
        case .breathe, .stretch, .hop, .wave:
            for i in 0..<5 {
                let j = CGFloat(i)
                let r = max(0, sin(t * 3 + j * 2.5))
                let x: CGFloat = i % 2 == 0 ? 55 : 457
                comet(
                    x + 9 * sin(t * 2 + j), 118 + 62 * j - 18 * r, active * r * (i % 2 == 0 ? 10 : 7),
                    tones[i % 4])
            }
        case .lift:
            for i in 0..<9 {
                let v = (u * 3 + CGFloat(i) / 9).truncatingRemainder(dividingBy: 1)
                let x = CGFloat(112 + (i * 73) % 410) - 115 * v
                let y = CGFloat((i * 191) % 380) + 95 * v
                comet(x, y, (5 + CGFloat(i % 6)) * hold(v, 0, 1, 0.19), tones[i % 4])
            }
        case .joy:
            for event in [CGFloat(0.43), 2.67] {
                for i in 0..<35 {
                    let z = CGFloat(i)
                    let p = (s - event - 0.026 * CGFloat(i % 7)) / 1.81
                    let life = hold(p, 0, 1, 0.12)
                    if life <= 0 { continue }
                    let vx = CGFloat((i * 97) % 420) - 117
                    let vy = CGFloat((i * 37) % 182) + 200
                    let x = 155 + vx * p + 14 * sin(z + 7 * p)
                    let y = 180 - vy * p + 560 * p * p
                    if x < 21 || x > 491 || y < 21 || y > 491 || (x > 170 && x < 380 && y < 261) { continue }
                    if i % 3 == 0 {
                        comet(x, y, 9 * life, tones[i % 4])
                        continue
                    }
                    c.saveGState()
                    c.translateBy(x: x, y: y)
                    c.rotate(by: p * 11 + z)
                    c.scaleBy(x: life, y: life)
                    c.setFillColor(tint(tones[i % 4]))
                    c.setStrokeColor(tint(0xffffff))
                    c.setLineWidth(2)
                    c.addPath(
                        CGPath(
                            roundedRect: CGRect(x: -3, y: -7, width: 6, height: 14), cornerWidth: 2,
                            cornerHeight: 2, transform: nil))
                    c.drawPath(using: .fillStroke)
                    c.restoreGState()
                }
            }
        case .dream:
            for i in 0..<3 {
                let v = (u * 2 + CGFloat(i) / 3).truncatingRemainder(dividingBy: 1)
                let length = hold(v, 0, 1, 0.16) * (0.68 + 0.44 * v)
                if length < 0.012 { continue }
                c.saveGState()
                c.translateBy(x: 355 + 83 * v, y: 137 - 98 * v)
                c.rotate(by: sin(6 * v) * 0.17)
                c.scaleBy(x: length, y: length)
                for (color, width) in [(0xffffff, 11.5), (0x7e73cb, 6.2)] {
                    c.setLineWidth(width)
                    c.setStrokeColor(tint(color))
                    c.move(to: CGPoint(x: -10, y: -11))
                    c.addLine(to: CGPoint(x: 10, y: -11))
                    c.addLine(to: CGPoint(x: -10, y: 11))
                    c.addLine(to: CGPoint(x: 10, y: 11))
                    c.strokePath()
                }
                c.restoreGState()
            }
        default: break
        }
    }
}

final class GeminiStage {
    private let approved: Texture
    private var artSet = [Action: Texture]()
    private let input = bitmap(), rendered = bitmap()
    init(_ folder: URL) throws {
        approved = try Texture(folder.appendingPathComponent("0.webp"))
        for action in Action.allCases {
            guard let id = art[action] else { throw RenderError("缺少 小紫动作映射  \(action.rawValue)") }
            artSet[action] = try Texture(folder.appendingPathComponent("\(id).webp"))
        }
        flip(input)
    }
    struct Cue {
        let a: Action
        let phase: CGFloat
        let flip: CGFloat
    }
    // Two-sided sticker turns. Both sides arrive at their rest pose, including the shared
    // think → file / think → pace fork. Sleep, dragging, celebration and error loop in place.
    func cue(_ action: Action, _ frame: Int) -> Cue {
        let next: [Action: Action] = [
            .breathe: .watch, .watch: .stretch, .stretch: .breathe, .code: .tap, .tap: .note,
            .note: .think, .file: .code, .pace: .think, .wave: .hop, .hop: .wave,
        ]
        let start = action == .file || action == .pace ? 11 : 0
        let end = action.frames - 1 - (next[action] == nil ? 0 : (action.frames < 40 ? 7 : 11))
        if frame < start {
            let f = ease(CGFloat(frame) / CGFloat(start))
            return Cue(a: f < 0.5 ? .think : action, phase: 0, flip: f)
        }
        if frame > end, let following = next[action] {
            let f = ease(CGFloat(frame - end) / CGFloat(action.frames - 1 - end))
            return Cue(a: f < 0.5 ? action : following, phase: f < 0.5 ? 1 : 0, flip: f)
        }
        return Cue(a: action, phase: CGFloat(frame - start) / CGFloat(end - start), flip: 0)
    }
    func draw(_ c: CGContext, _ action: Action, _ frame: Int) {
        let cue = cue(action, frame)
        let perf = Performance(cue.a, cue.phase)
        let tex = artSet[cue.a]!
        let r = perf.pose()
        memcpy(input.data!, tex.data.data!, 512 * 512 * 4)
        for eye in eyes[cue.a] ?? [] { eye.close(input, r.blink) }
        perf.props(input, tex.image)
        r.sample(input, rendered)
        let img = rendered.makeImage()!
        let turn = cue.flip * CGFloat.pi
        let flaring = sin(turn)
        let cover = abs(cos(turn))
        let size: CGFloat = (cue.a == .hop || cue.a == .joy || cue.a == .lift) ? 0.393 : 0.416
        c.saveGState()
        c.translateBy(x: 108, y: 108)
        c.scaleBy(x: size, y: size)
        c.translateBy(x: -256, y: -256)
        c.setLineCap(.round)
        c.setLineJoin(.round)
        if cue.a == .lift { perf.particles(c) }
        c.saveGState()
        c.translateBy(x: 256 + r.x, y: 256 + r.y - 8 * flaring)
        c.rotate(by: r.angle - 0.038 * sin(2 * turn))
        c.scaleBy(x: r.sx * cover, y: r.sy * (1 - 0.043 * flaring))
        c.translateBy(x: -256, y: -256)
        c.interpolationQuality = .high
        stamp(c, img, CGRect(x: 0, y: 0, width: 512, height: 512))
        c.restoreGState()
        if cue.a != .lift { perf.particles(c) }
        if cue.a == .file { archive(c, perf) }
        if flaring > 0.01 {
            for i in 0..<6 {
                let z = CGFloat(i) * CGFloat.pi / 3 + turn * 1.3
                glint(
                    c, 256 + 158 * cos(z), 249 + 169 * sin(z), flaring * (i % 2 == 0 ? 13 : 7),
                    i % 2 == 0 ? 0xffcf72 : 0xb992ff)
            }
        }
        c.restoreGState()
    }
}

extension GeminiStage {
    // File each catch and stamp it with the green check from the sixteenth original.
    private func archive(_ c: CGContext, _ perf: Performance) {
        let v = perf.u * 3
        let p = v - floor(v)
        let scale = hold(p, 0.065, 0.97, 0.14)
        if scale < 0.01 { return }
        let down = rise(p, 0.19, 0.57)
        let stampIn = hold(p, 0.52, 1, 0.09)
        c.saveGState()
        c.translateBy(x: 97, y: 421 - 3 * stampIn)
        c.scaleBy(x: scale, y: scale)
        c.rotate(by: -0.095)
        func badge(
            _ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, _ fill: Int, _ border: Int,
            _ stroke: CGFloat
        ) {
            let rect = CGRect(x: x, y: y, width: width, height: height)
            c.addPath(CGPath(roundedRect: rect, cornerWidth: 7, cornerHeight: 7, transform: nil))
            c.setFillColor(tint(fill))
            c.setStrokeColor(tint(border))
            c.setLineWidth(stroke)
            c.drawPath(using: .fillStroke)
        }
        badge(-55, -34, 110, 72, 0xffbd6b, 0xffffff, 15)
        badge(-55, -34, 110, 72, 0xffbd6b, 0x442456, 4)
        c.saveGState()
        c.translateBy(x: 24 * (1 - down), y: -77 + 68 * down)
        c.rotate(by: (1 - down) * 0.35)
        badge(-36, -26, 72, 51, 0xfffdfa, 0x442456, 3)
        c.setLineWidth(4)
        c.setStrokeColor(tint(0x7c73c6))
        for n in 0..<3 {
            c.move(to: CGPoint(x: -22, y: -11 + n * 11))
            c.addLine(to: CGPoint(x: n == 2 ? 4 : 22, y: -11 + n * 11))
            c.strokePath()
        }
        c.restoreGState()
        badge(-56, -19, 112, 59, 0xffda88, 0x442456, 4)
        if stampIn > 0.015 {
            c.saveGState()
            let pulse = stampIn * (0.63 + 0.08 * sin(.pi * stampIn))
            c.translateBy(x: 0, y: 6)
            c.scaleBy(x: pulse, y: pulse)
            disk(c, 0, 0, 46, 0xffffff)
            disk(c, 0, 0, 42, 0x382047)
            c.addEllipse(in: CGRect(x: -38, y: -38, width: 76, height: 76))
            c.clip()
            stamp(c, approved.image, CGRect(x: -122, y: -269, width: 512, height: 512))
            c.restoreGState()
        }
        c.restoreGState()
    }
}
