// Rebuild the two original vector characters with the system's CoreGraphics and ImageIO.
// swift Tools/DrawCompanions.swift Resources Resources/薄荷啾
import CoreGraphics
import Foundation
import ImageIO

typealias Ink = UInt32
let outline: Ink = 0x513330
let milk: Ink = 0xfff2d5
let amber: Ink = 0xffb253
let stripe: Ink = 0xe97835
let coral: Ink = 0xff8880
let sea: Ink = 0x42bdad
let mint: Ink = 0x85e2c2
let pine: Ink = 0x21565a
let cream: Ink = 0xfff9e9
let counts = [6, 8, 8, 4, 5, 8, 6, 6, 6, 6, 6]
let durations = [0.26, 0.12, 0.12, 0.19, 0.15, 0.21, 0.23, 0.17, 0.40, 0.25, 0.25]
func color(_ ink: Ink) -> CGColor {
    CGColor(
        srgbRed: CGFloat(ink >> 16) / 255, green: CGFloat((ink >> 8) & 255) / 255, blue: CGFloat(ink & 255) / 255,
        alpha: 1)
}
func canvas(_ w: Int, _ h: Int) -> CGContext {
    let c = CGContext(
        data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.translateBy(x: 0, y: CGFloat(h))
    c.scaleBy(x: 1, y: -1)
    c.setLineCap(.round)
    c.setLineJoin(.round)
    return c
}

// Continuous joint controls for the movie renderer. A nil rig retains the original atlas poses.
struct Rig {
    var turn: CGFloat = 0, nod: CGFloat = 0, tilt: CGFloat = 0
    var gaze: CGFloat = 0, gazeY: CGFloat = 0, eyelid: CGFloat = 1
    var sleep: CGFloat = 0, mouth: CGFloat = 0
    var wink = false, smile = false, worried = false
    var left: CGFloat = -0.43, right: CGFloat = -0.43
    var leftY: CGFloat = 0, rightY: CGFloat = 0
    var leftX: CGFloat = 0, rightX: CGFloat = 0
    var step: CGFloat = 0, float: CGFloat = 0
    var tail: CGFloat = 0, crest: CGFloat = 0, scarf: CGFloat = 0
}

final class Brush {
    let c: CGContext
    let bird: Bool
    let ink: Ink
    let fur: Ink
    let row: Int
    let i: Int
    var t: CGFloat
    var rig: Rig?
    init(_ c: CGContext, _ bird: Bool, _ row: Int, _ i: Int, lineColor: Ink? = nil) {
        self.c = c
        self.bird = bird
        ink = lineColor ?? (bird ? pine : outline)
        fur = bird ? mint : amber
        self.row = row
        self.i = i
        t = CGFloat(i) * 2 * .pi / CGFloat(counts[row])
    }
    func group(
        x: CGFloat = 0, y: CGFloat = 0, at a: CGFloat = 0, _ b: CGFloat = 0, angle: CGFloat = 0, sx: CGFloat = 1,
        sy: CGFloat = 1, draw: () -> Void
    ) {
        c.saveGState()
        c.translateBy(x: x + a, y: y + b)
        c.rotate(by: angle)
        c.scaleBy(x: sx, y: sy)
        c.translateBy(x: -a, y: -b)
        draw()
        c.restoreGState()
    }
    func paint(_ fill: Ink?, _ line: Ink?, _ width: CGFloat) {
        if let fill { c.setFillColor(color(fill)) }
        if let line {
            c.setStrokeColor(color(line))
            c.setLineWidth(width)
        }
        c.drawPath(using: fill == nil ? .stroke : (line == nil ? .fill : .fillStroke))
    }
    func oval(
        _ x: CGFloat, _ y: CGFloat, _ rx: CGFloat, _ ry: CGFloat, _ fill: Ink, _ line: Ink? = nil,
        _ width: CGFloat = 3.5
    ) {
        c.addEllipse(in: CGRect(x: x - rx, y: y - ry, width: rx * 2, height: ry * 2))
        paint(fill, line, width)
    }
    func path(_ d: String, _ fill: Ink? = nil, _ line: Ink? = nil, _ width: CGFloat = 3.5) {
        trace(d)
        paint(fill, line, width)
    }
    func trace(_ d: String) {
        var words = d.split(separator: " ").makeIterator()
        func n() -> CGFloat { CGFloat(Double(words.next()!)!) }
        func pt() -> CGPoint { CGPoint(x: n(), y: n()) }
        while let verb = words.next() {
            switch verb {
            case "M": c.move(to: pt())
            case "L": c.addLine(to: pt())
            case "Q":
                let a = pt()
                c.addQuadCurve(to: pt(), control: a)
            case "C":
                let a = pt(), b = pt()
                c.addCurve(to: pt(), control1: a, control2: b)
            case "Z": c.closePath()
            default: fatalError("Invalid path \(verb)")
            }
        }
    }
    func star(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat, fill: Ink = 0xffd660) {
        group(x: x, y: y, sx: r / 10, sy: r / 10) {
            path("M 0 -12 Q 2 -3 10 0 Q 2 2 0 12 Q -2 3 -10 0 Q -2 -2 0 -12 Z", fill, ink, 2.1)
        }
    }

    func draw() {
        let floating = row == 1 || row == 2
        let jump: CGFloat = row == 4 ? -16 * (1 - cos(t)) / 2 : floating ? -5 + 3 * cos(t) : 0
        let lean: CGFloat = floating ? 0.14 * sin(t) : row == 6 ? -0.085 + 0.04 * cos(t) : 0
        let breath: CGFloat = row == 8 ? 0.044 * cos(t) : 0.018 * cos(t)
        group(y: jump, at: 96, 130, angle: lean, sy: 1 + breath) {
            if bird { chickBody() } else { catBody() }
            if row == 7 { computer() }
        }
        switch row {
        case 4:
            star(21, 64 + sin(t) * 7, 9 + 1.8 * cos(t))
            star(162, 46 - cos(t) * 4, 10 + 2 * sin(t), fill: 0xff918a)
            star(175, 95 + sin(t) * 8, 6)
            star(19, 133 + sin(t) * 5, 5, fill: 0x61d7c6)
        case 5:
            group(x: 141 + sin(t) * 3, y: 74 + CGFloat(i) * 3) {
                path("M 0 -10 C 1 -5 8 1 7 5 C 6 15 -8 13 -7 5 Q -7 0 0 -10 Z", 0x85d9ff, ink, 2.6)
                oval(-2, 5, 1.6, 2.3, 0xffffff)
            }
        case 6:
            group(x: 154, y: 39 + cos(t) * 2.5, at: 0, 0, angle: 0.06 * sin(t)) {
                path(
                    "M -20 5 C -26 -8 -16 -23 1 -23 C 17 -23 25 -13 24 0 C 23 15 13 22 -1 20 L -14 26 L -13 16 Q -19 11 -20 5 Z",
                    0xffdf7e, ink, 3.3)
                path("M -6 -6 C -6 -16 11 -15 9 -6 C 9 -1 1 -1 1 3", nil, ink, 4.6)
                oval(1, 10, 2.6, 2.6, ink)
            }
        case 8:
            for k in 0...1 {
                group(
                    x: 146 + CGFloat(k) * 17, y: 51 - CGFloat(k) * 18 + sin(t) * 3, at: 0, 0, angle: 0.12,
                    sx: 1 - 0.2 * CGFloat(k), sy: 1 - 0.2 * CGFloat(k)
                ) {
                    path("M -6 -7 L 6 -7 L -6 7 L 6 7", nil, ink, 4)
                }
            }
        case 3:
            group(x: 154, y: 91 + 5 * sin(t), at: 0, 0, angle: sin(t) * 0.15) {
                path("M 1 -2 Q 6 -11 15 -12 M 5 7 L 18 6", nil, ink, 3.7)
            }
        default: break
        }
    }
    func catBody() {
        let lifted = row == 3 || row == 4
        let droop = row == 5 || row == 8
        // Curl the tail behind the far hip.
        group(at: 132, 164, angle: rig?.tail ?? (0.115 * sin(t))) {
            path(
                "M 121 163 C 150 171 159 154 151 142 C 141 124 162 111 173 128 C 192 159 165 190 119 179 Z", amber,
                ink, 4)
            path("M 147 154 Q 165 159 177 152 L 174 160 Q 165 165 149 161 Z", stripe)
            path("M 151 139 C 144 124 162 116 171 129 Q 171 136 151 139", milk)
        }
        path("M 57 110 C 37 133 42 166 50 176 C 67 190 124 190 139 174 C 151 162 146 129 131 111 Z", fur, ink, 4)
        oval(95, 154, 34, 29, milk)
        for side in [1.0, -1.0] {
            let foot =
                rig.map { $0.float - max(0, $0.step * CGFloat(side)) }
                ?? (row == 1 ? 5 + CGFloat(side) * cos(t) * 3 : 0)
            group(y: foot, at: 95, 163, sx: CGFloat(side)) {
                path("M 59 164 C 43 164 45 185 57 186 Q 82 190 78 175 Q 74 163 59 164 Z", milk, ink, 3.6)
                path("M 56 181 L 56 185 M 64 181 L 64 186", nil, ink, 2.5)
            }
        }
        // The band and pendant always follow the chest.
        path("M 56 118 Q 94 130 133 118 L 131 136 Q 91 150 58 135 Z", 0x55c4c2, ink, 3.5)
        oval(95, 143, 10, 10, 0xffd762, ink, 3)
        oval(95, 146, 2.8, 2.8, ink)
        path("M 95 147 L 95 152 M 89 141 L 101 141", nil, ink, 2.1)
        oval(91, 138, 2.8, 1.5, cream)
        group(
            x: rig?.turn ?? 0,
            y: rig?.nod ?? (droop ? 8 + sin(t) * 1.5 : row == 7 ? 3 + sin(t * 2) * 2 : 1.4 * cos(t)), at: 95, 122,
            angle: rig?.tilt ?? (row == 6 ? -0.052 : droop ? 0.055 : row == 3 ? -0.045 : 0),
            sy: rig.map { 1 - $0.sleep * 0.10 } ?? (row == 8 ? 0.9 : 1)
        ) {
            // Rounded triangular ears are part of the head outline.
            path(
                "M 34 72 C 29 54 32 26 39 23 Q 48 18 70 44 Q 95 37 118 44 C 133 26 145 20 151 24 C 158 30 160 54 156 71 C 181 113 148 135 96 134 C 44 135 11 112 34 72 Z",
                fur, ink, 4.5)
            for side in [1.0, -1.0] {
                group(at: 95, 0, sx: CGFloat(side)) {
                    path("M 41 61 Q 38 46 42 34 Q 51 36 59 49 Q 48 52 41 61 Z", 0xfd9181, ink, 2.6)
                    path(
                        "M 34 79 Q 59 82 49 88 L 30 87 Q 31 82 34 79 M 30 94 Q 53 91 48 98 Q 40 103 31 102 Z",
                        stripe)
                    path("M 58 69 Q 62 64 68 64", nil, 0x9b512d, 3.6)
                }
            }
            path(
                "M 76 45 C 77 65 86 63 85 44 M 89 44 C 91 68 101 68 101 44 M 105 44 C 103 63 114 65 114 45", stripe
            )
            path(
                "M 38 111 C 45 97 61 99 72 99 Q 84 98 89 92 Q 95 87 101 92 Q 108 100 121 99 Q 146 97 153 111 C 143 126 121 132 95 132 C 68 132 47 126 38 111",
                milk)
            face(0)
            for side in [1.0, -1.0] {
                group(at: 95, 0, sx: CGFloat(side)) {
                    path("M 40 103 L 24 101 M 41 110 L 28 114", nil, ink, 2.8)
                }
            }
            // A pair of leaves makes the orange cat recognizable even at menu size.
            group(at: 96, 42, angle: rig?.crest ?? (0.085 * sin(t))) {
                path("M 95 44 C 78 41 73 31 73 22 Q 94 21 95 44 Z", 0x80bf6d, ink, 3.4)
                path("M 95 44 C 94 27 105 20 119 23 Q 115 41 95 44 Z", 0xa5d570, ink, 3.4)
                path("M 96 43 L 106 33", nil, 0x4f8e53, 2)
            }
        }
        for side in [1.0, -1.0] {
            let raise = (lifted && side < 0) || row == 4 || (row == 6 && side < 0)
            let angle: CGFloat =
                rig.map { side > 0 ? $0.left : $0.right }
                ?? (raise ? (row == 6 ? 1.22 : 1.8 + 0.32 * sin(t)) : row == 1 ? 0.15 * sin(t) : -0.43)
            group(at: 95, 0, sx: CGFloat(side)) {
                group(
                    x: rig.map { side > 0 ? $0.leftX : $0.rightX } ?? 0,
                    y: rig.map { side > 0 ? $0.leftY : $0.rightY }
                        ?? (row == 7 ? cos(t * 3) * 5 * CGFloat(side) : 0),
                    at: 56, 134, angle: angle
                ) {
                    path("M 46 130 Q 37 142 44 154 C 52 166 70 156 65 144 Q 62 136 58 133", fur, ink, 3.7)
                    path("M 44 150 Q 50 140 62 144 C 70 155 51 166 44 150 Z", milk)
                    if raise || angle > 1.4 {
                        oval(53, 151, 4.4, 3.6, coral)
                        oval(48, 146, 1.5, 1.9, coral)
                        oval(53, 144, 1.5, 1.9, coral)
                        oval(58, 146, 1.5, 1.9, coral)
                    }
                }
            }
        }
    }

    func face(_ dy: CGFloat) {
        group(x: row == 6 ? sin(t) * 2 : 0, y: dy) {
            for side in [1.0, -1.0] {
                group(at: 95, 0, sx: CGFloat(side)) {
                    let shut =
                        rig.map { $0.eyelid < 0.15 || ($0.wink && side < 0) }
                        ?? (row == 8 || (row == 0 && i == 4) || (row == 3 && side < 0))
                    let happy = rig?.smile ?? (row == 4)
                    if shut {
                        path("M 59 88 Q 66 95 75 88", nil, ink, 4.3)
                    } else if happy {
                        path("M 59 90 Q 66 78 75 90", nil, ink, 4.3)
                    } else {
                        let glance: CGFloat =
                            row == 6 ? CGFloat(side) * 3 : row == 0 && (i == 2 || i == 3) ? -CGFloat(side) * 2 : 0
                        group(
                            x: rig.map { $0.gaze * CGFloat(side) } ?? glance,
                            y: rig?.gazeY ?? (row == 7 || row == 5 ? 4 : 0), at: 67, 87,
                            sy: rig?.eyelid ?? (row == 5 ? 0.7 : 1)
                        ) {
                            oval(67, 87, 8.6, 10.8, ink)
                            oval(67, 92, 5.6, 3.6, bird ? sea : 0xa4603f)
                            oval(side > 0 ? 64 : 70, 82.5, 3.3, 3.5, 0xffffff)
                            oval(side > 0 ? 70 : 64, 91, 1.6, 1.6, 0xffe9bf)
                        }
                    }
                    if row == 5 || rig?.worried == true { path("M 58 78 Q 67 79 74 73", nil, ink, 3.3) }
                    oval(52, 102, 8.7, 4.8, 0xff9384)
                    path("M 49 102 L 50 100 M 54 102 L 55 100", nil, 0xffc2a6, 1.8)
                }
            }
            if bird {
                if let r = rig, r.mouth > 0.1 {
                    oval(95, 97 + r.mouth * 4, 9, r.mouth * 10, 0xff8b62, ink, 2.5)
                } else if row == 4 || row == 3 || row == 6 {
                    oval(95, 100, 10, 10, 0xff8b62, ink, 2.5)
                }
                path("M 82 96 Q 94 82 108 96 Q 95 106 82 96 Z", 0xffc557, ink, 2.7)
            } else {
                if let r = rig, r.mouth > 0.1 {
                    oval(95, 108 + r.mouth * 5, 6.8, 9 * r.mouth, 0xff8b86, ink, 2.6)
                } else if row == 4 || row == 3 {
                    path("M 87 109 Q 95 104 103 109 C 102 124 88 124 87 109 Z", 0xff8b86, ink, 2.8)
                }
                if row == 5 || rig?.worried == true {
                    path("M 88 111 Q 95 105 102 111", nil, ink, 3.1)
                } else if row == 6 || row == 1 {
                    oval(95, 110, 3.9, 4.4, 0x955858, ink, 2.5)
                } else {
                    path("M 84 105 C 84 112 92 111 95 104 C 98 111 105 112 106 105", nil, ink, 3)
                }
                path("M 90 99 Q 95 96 100 99 Q 95 107 90 99 Z", 0xab5749, ink, 2.1)
            }
        }
    }
    func chickBody() {
        for side in [1.0, -1.0] {
            let foot =
                rig.map { $0.float - max(0, $0.step * CGFloat(side)) }
                ?? (row == 1 ? 5 + 3 * CGFloat(side) * sin(t) : 0)
            group(y: foot, at: 95, 0, sx: CGFloat(side)) {
                path("M 61 168 Q 43 179 56 184 L 71 184 C 81 181 79 170 73 167 Z", 0xffb955, ink, 3.5)
            }
        }
        group(
            y: rig.map { $0.sleep * 8 } ?? (row == 8 ? 8 : 0), at: 95, 167,
            sy: rig.map { 1 - $0.sleep * 0.17 } ?? (row == 8 ? 0.83 : 1)
        ) {
            // Mint-colored round bird with a wave crest and a coral neckerchief.
            path(
                "M 94 45 C 58 45 34 73 35 111 C 11 150 50 177 94 177 C 144 177 174 148 155 111 C 157 72 130 45 94 45 Z",
                fur, ink, 4.5)
            path("M 39 131 Q 96 178 152 131 C 147 184 48 184 39 131 Z", sea)
            path("M 55 157 C 56 121 133 120 135 157 C 114 182 76 182 55 157 Z", cream)
            group(
                x: (rig?.turn ?? 0) * 0.7, y: (rig?.nod ?? 0) * 0.45, at: 95, 90,
                angle: (rig?.tilt ?? 0) * 0.7
            ) {
                path("M 50 111 C 33 72 69 53 95 80 C 126 50 157 81 140 110 C 129 137 66 136 50 111 Z", cream)
                group(at: 96, 50, angle: rig?.crest ?? (0.13 * sin(t))) {
                    path(
                        "M 78 47 C 51 32 85 17 91 39 C 88 10 123 16 106 42 Q 125 30 127 44 Q 124 52 104 54", fur,
                        ink,
                        3.9)
                    path("M 84 48 Q 88 50 93 53 M 98 48 L 101 43", nil, sea, 3)
                }
                for side in [1.0, -1.0] {
                    group(at: 95, 0, sx: CGFloat(side)) {
                        path("M 52 65 L 56 60 M 61 62 L 65 58", nil, sea, 3.6)
                    }
                }
                face(1)
            }
            path("M 42 117 Q 94 136 148 117 L 146 133 Q 95 153 44 133 Z", 0xff826b, ink, 3.6)
            path("M 52 122 Q 95 139 140 122", nil, 0xffb18a, 3)
            group(at: 71, 134, angle: rig?.scarf ?? (0.12 * sin(t))) {
                path("M 68 132 Q 47 144 51 166 L 59 160 L 65 166 Q 77 157 77 137 Z", 0xff826b, ink, 3.2)
                path("M 55 151 L 68 156", nil, 0xffd791, 4)
                oval(73, 135, 9, 8, 0xff9b77, ink, 3)
            }
            for side in [1.0, -1.0] {
                let up = row == 4 || side < 0 && (row == 3 || row == 6)
                group(at: 95, 0, sx: CGFloat(side)) {
                    group(
                        x: rig.map { side > 0 ? $0.leftX : $0.rightX } ?? 0,
                        y: rig.map { side > 0 ? $0.leftY : $0.rightY }
                            ?? (row == 7 ? cos(t * 3) * 5 * CGFloat(side) : 0),
                        at: 44, 119,
                        angle: rig.map { side > 0 ? $0.left : $0.right }
                            ?? (up ? 1.25 + 0.22 * sin(t) : -0.42 + 0.11 * cos(t))
                    ) {
                        path("M 38 112 Q 14 130 30 150 Q 35 154 43 147 Q 50 144 52 128", fur, ink, 3.8)
                        path("M 30 143 L 36 133 M 39 144 L 45 132", nil, sea, 3)
                    }
                }
            }
        }
    }
    func computer() {
        group(y: 3) {
            path("M 47 183 L 42 143 Q 41 137 47 137 L 143 137 Q 148 137 147 144 L 141 181 Z", 0x8faff2, ink, 3.7)
            path("M 46 142 L 118 142 L 77 178 L 51 177 Z", 0xa4c4ff)
            path("M 38 178 L 151 178 C 154 182 149 187 144 187 L 45 187 Q 36 186 38 178 Z", 0xd6e5ff, ink, 3.4)
            star(95, 157, 7, fill: 0xfff7de)
        }
    }
}
#if PREMIUM
    do {
        try renderCompanions()
    } catch {
        FileHandle.standardError.write(Data("动画生成失败，\(error.localizedDescription)\n".utf8))
        exit(1)
    }
#else
    let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    let example = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
    for folder in [output, example] {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    func write(_ url: URL, _ frames: [CGImage], _ seconds: Double) {
        let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, frames.count, nil)!
        if frames.count > 1 {
            CGImageDestinationSetProperties(
                dest, [kCGImagePropertyPNGDictionary: [kCGImagePropertyAPNGLoopCount: 0]] as CFDictionary)
        }
        for frame in frames {
            let meta = [kCGImagePropertyPNGDictionary: [kCGImagePropertyAPNGDelayTime: seconds]]
            CGImageDestinationAddImage(dest, frame, frames.count > 1 ? meta as CFDictionary : nil)
        }
        precondition(CGImageDestinationFinalize(dest))
    }
    let cat = canvas(192 * 8, 208 * 11)
    for y in 0..<11 {
        for x in 0..<8 {
            cat.saveGState()
            cat.translateBy(x: CGFloat(192 * x), y: CGFloat(208 * y))
            cat.clip(to: CGRect(x: 0, y: 0, width: 192, height: 208))
            Brush(cat, false, y, x % counts[y]).draw()
            cat.restoreGState()
        }
    }
    write(output.appendingPathComponent("Orange.png"), [cat.makeImage()!], 0)
    let names = ["resting", "dragging", "", "wave", "cheering", "upset", "waiting", "busy", "sleepy"]
    for (row, name) in names.enumerated() where !name.isEmpty {
        let frames = (0..<counts[row]).map { column -> CGImage in
            let image = canvas(384, 416)
            image.scaleBy(x: 2, y: 2)
            Brush(image, true, row, column).draw()
            return image.makeImage()!
        }
        write(example.appendingPathComponent(name + ".png"), frames, durations[row])
    }
#endif
