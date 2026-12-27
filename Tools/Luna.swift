// 月铃喵 · a moon messenger. The origin is on the centreline of the 216 pt square.
// Hands and props share one stage. Ears, hair, bell and tail follow the body on delayed beats.
import CoreGraphics
import Foundation

private let snow: Ink = 0xfffcff
private let gold: Ink = 0xffca53
private let dusk: Ink = 0x514696
private let dawn: Ink = 0xffb1ce
private let aurora: Ink = 0x77f6ea

private struct LunaPose {
    var x: CGFloat = 0, y: CGFloat = 0, lean: CGFloat = 0, length: CGFloat = 1
    var tilt: CGFloat = 0, bob: CGFloat = 0, glance: CGFloat = 0, look: CGFloat = 0
    var lid: CGFloat = 1, wink: CGFloat = 0, smile: CGFloat = 0, worry: CGFloat = 0
    var mouth: CGFloat = 0, stars: CGFloat = 0, blush: CGFloat = 0
    var ears: CGFloat = 0, locks: CGFloat = 0, bell: CGFloat = 0, tail: CGFloat = 0
    var step: CGFloat = 0, kick: CGFloat = 0, air: CGFloat = 0
    var left = CGPoint(x: -37, y: 152), right = CGPoint(x: 37, y: 152)
    var pads: CGFloat = 0, wave: CGFloat = 0, desk: CGFloat = 0
    var heart: CGFloat = 0, badge: CGFloat = 0
    var asleep = false

    mutating func reach(_ side: CGFloat, _ x: CGFloat, _ y: CGFloat, _ amount: CGFloat) {
        let hand = side < 0 ? left : right
        let to = CGPoint(x: hand.x + amount * (x - hand.x), y: hand.y + amount * (y - hand.y))
        if side < 0 { left = to } else { right = to }
    }
}

extension Brush {
    // Draw in local coordinates so highlights stay attached when a joint turns.
    private func glaze(
        _ shape: String, _ top: CGFloat, _ bottom: CGFloat, _ palette: [Ink], _ edge: Ink? = nil,
        _ width: CGFloat = 2.3
    ) {
        let gradient = CGGradient(
            colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: palette.map(color) as CFArray,
            locations: nil)!
        c.saveGState()
        trace(shape)
        c.clip()
        c.drawLinearGradient(
            gradient, start: CGPoint(x: 0, y: top), end: CGPoint(x: 0, y: bottom),
            options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        c.restoreGState()
        if let edge { path(shape, nil, edge, width) }
    }

    private func crescent(_ size: CGFloat) {
        group(sx: size, sy: size) {
            glaze(
                "M 1 -13 C -17 -14 -18 12 -1 13 Q 10 14 14 3 C 2 9 -8 -4 1 -13 Z",
                -10, 12, [0xfff9b5, gold, 0xff9457], ink, 2)
            path("M -8 -5 Q -11 1 -7 5", nil, snow, 2)
            star(8, -7, 6, fill: 0xffef91)
        }
    }

    private func lunaEye(_ p: LunaPose, _ side: CGFloat) {
        let open = p.lid * (side > 0 ? 1 - p.wink : 1)
        let pupil = side * p.glance
        group(x: side * 21, y: 93, sx: side) {
            group(y: 1.6 * p.worry - 1.6 * p.smile, angle: 0.36 * p.worry) {
                path("M -8 -16 Q -1 -20 6 -17", nil, 0x864e79, 1.9)
            }
            oval(10, 12, 8.7 + p.blush * 2, 3.7 + 2 * p.blush, 0xffa7b2)
            path("M 6 11 L 5 13 M 10 11 L 9 13 M 14 11 L 13 13", nil, 0xf07591, 1.1)
            if open < 0.35 {
                if p.smile > 0.25 || (side > 0 && p.wink > 0.4) {
                    path("M -9 4 Q 1 -6 11 2 L 15 -1", nil, ink, 3.6)
                } else {
                    path("M -9 1 Q 2 8 12 0 L 15 -2", nil, ink, 3.2)
                }
                return
            }
            group(y: 2 * (1 - open), sy: open) {
                let eye = "M -12 0 C -12 -17 13 -17 13 -1 C 12 15 -11 16 -12 0 Z"
                path(eye, snow)
                c.saveGState()
                trace(eye)
                c.clip()
                group(x: pupil * 0.88, y: p.look, sy: 1 / open) {
                    glaze(
                        "M -10 0 C -11 -19 10 -19 10 0 C 10 15 -10 15 -10 0 Z",
                        -10, 11, [0x221c58, 0x3654b4, 0x10b9cb, 0xacfff6], ink, 1.3)
                    oval(0, -2, 4.9, 8.1, 0x232051)
                    path("M -7 4 Q -2 12 7 4 Q 0 15 -7 4", aurora)
                    oval(-side * 4.6, -5, 3.6, 3.8, snow)
                    oval(side * 5.2, 2, 1.75, 1.9, snow)
                    star(-side * 2, 7.5, 2.1, fill: 0xffeb95)
                    if p.stars > 0.02 { star(0, -1, p.stars * 8.4, fill: 0xffed6c) }
                }
                c.restoreGState()
                path(
                    "M -13 2 C -13 -10 -4 -15 7 -12 Q 12 -10 16 -14 L 14 -9 L 18 -10 Q 15 -5 13 0 Q 11 -10 1 -10 Q -9 -10 -13 2 Z",
                    ink, ink, 1.2)
                path("M 5 11 Q 9 10 11 7", nil, 0x7c4767, 1.3)
            }
        }
    }

    private func lunaFace(_ p: LunaPose) {
        group(x: p.glance * 0.87, y: p.look * 0.42) {
            for side in [CGFloat(-1), 1] { lunaEye(p, side) }
            group(y: 108) {
                if p.mouth > 0.09 {
                    group(sx: 0.65 + 0.35 * p.smile, sy: p.mouth) {
                        path("M -7 -2 Q 0 0 7 -2 C 6 11 -6 11 -7 -2 Z", 0xbe486c, ink, 2)
                        path("M -4 4 Q 0 0 4 4 Q 0 10 -4 4 Z", 0xff9bab)
                        path("M 2 -1 L 4 2 L 6 -1 Z", snow)
                    }
                } else if p.worry > 0.3 {
                    path("M -6 2 Q -2 -3 1 0 Q 3 -2 6 1", nil, ink, 2.2)
                } else {
                    path("M -6 0 Q -3 4 0 0 Q 3 4 6 0", nil, ink, 2.1)
                }
            }
        }
    }

    private func lunaEar(_ angle: CGFloat) {
        group(at: 41, 59, angle: angle) {
            glaze(
                "M 15 48 Q 29 31 52 25 C 57 24 61 52 54 74 L 21 66 Z",
                28, 67, [0x74ceff, 0x6171da, dusk], ink, 2.7)
            path("M 27 49 Q 39 36 51 32 Q 56 43 49 62 Z", dawn, 0x513375, 1.8)
            path("M 38 47 L 43 43 L 43 47 L 51 44 L 48 51 L 54 50 L 48 60 Z", snow)
            path("M 34 38 L 39 35", nil, snow, 1.8)
        }
    }

    private func lunaHair() {
        // Rounded bob with a short comet-shaped forelock and two separately swinging ends.
        glaze(
            "M -53 77 C -50 21 49 21 54 77 C 59 108 48 112 59 120 Q 51 141 25 130 L -27 130 Q -52 140 -59 119 Q -51 111 -53 77 Z",
            60, 132, [dusk, 0x45347c, 0xb582eb], ink, 2.6)
    }

    private func lunaHead(_ p: LunaPose) {
        for side in [CGFloat(-1), 1] {
            group(sx: side) { lunaEar(p.ears + p.locks * side) }
        }
        glaze(
            "M -47 80 C -47 42 48 43 47 80 C 51 113 26 122 0 122 C -28 122 -51 112 -47 80 Z",
            72, 120, [0xffc8c4, 0xffefdb, 0xffe2d9], ink, 2.4)
        lunaFace(p)
        for side in [CGFloat(-1), 1] {
            group(at: 0, 74, angle: p.locks, sx: side) {
                glaze(
                    "M 40 57 C 61 67 51 101 66 106 L 58 108 Q 62 117 70 113 C 72 129 48 139 36 117 Q 44 121 47 114 Q 36 109 40 92 Q 42 79 28 69 Z",
                    59, 129, [0x4868cb, 0x7374ec, 0xc490fc, 0xffb6dc], ink, 2.3)
                path("M 46 81 Q 44 108 55 112 Q 57 123 46 124 Q 59 130 66 118 Q 54 124 53 102 Z", 0x975cce)
                path("M 46 85 Q 46 96 50 101 M 55 117 Q 54 125 47 124", nil, 0xffd5ff, 1.9)
            }
        }
        group(x: p.glance * 0.53) {
            glaze(
                "M -51 89 C -62 61 -34 32 3 37 C 37 35 60 59 51 87 Q 39 83 26 64 Q 24 73 32 78 Q 11 78 2 60 Q 0 73 12 82 Q -9 83 -17 68 Q -28 85 -39 84 Q -39 87 -45 92 L -44 81 Z",
                37, 89, [0x5382df, 0x7c9dff, 0x8d82f5, 0xcfaaff], ink, 2.4)
            path(
                "M -39 78 Q -22 68 -19 54 M 2 61 Q 1 56 4 51 M 26 65 L 23 56 M -14 64 Q -10 75 -2 76", nil, dusk,
                1.45)
            path(
                "M -43 61 Q -39 52 -26 49 L -30 55 L -23 52 L -25 57 Z M -14 51 Q -8 48 -1 50 L -3 55 L -12 56 L -11 53 L -16 55 Z M 8 50 Q 15 50 19 53 L 18 58 L 7 54 Z",
                0xbfdcff)
            oval(-35, 58, 3.1, 1.8, snow)
            oval(-7, 52, 2.4, 1.3, snow)
            group(at: -5, 39, angle: p.locks * 1.7) {
                path("M -9 39 Q -13 26 -26 28 Q -10 17 -2 37", 0x7bd8ff, ink, 2.1)
            }
            group(x: 40, y: 62, angle: -0.2) { crescent(1.04) }
            group(x: -41, y: 72, angle: -0.48) {
                card(-3, -6, 4, 13, 2, aurora, ink, 1.4)
                card(4, -6, 4, 12, 2, 0xffbbd8, ink, 1.4)
            }
        }
    }

    private func lunaTail(_ p: LunaPose) {
        group(at: 26, 162, angle: p.tail) {
            glaze(
                "M 14 155 Q 48 181 58 147 C 64 119 92 124 84 148 C 76 181 47 198 15 177 Z", 126, 186,
                [0xfbd3ef, 0xb083fa, 0x6564d6, dusk], ink, 2.6)
            path("M 60 145 C 66 123 88 125 83 146 L 77 150 L 75 145 L 68 149 L 68 145 Z", 0xfff4fd)
            path("M 54 162 L 71 169 M 57 157 L 75 164", nil, dusk, 3)
            path("M 57 159 L 72 166", nil, gold, 3)
            path("M 49 181 Q 58 178 62 174", nil, 0xb3abff, 2.6)
        }
    }

    private func lunaOutfit(_ p: LunaPose) {
        for side in [CGFloat(-1), 1] {
            let stride = side * p.step
            let kick = p.kick + max(0, stride)
            group(x: 14 * side, y: 158 - 7 * kick, angle: -side * (0.1 + 0.43 * kick + stride * 0.2), sx: side) {
                card(-7, 0, 14, 29, 6, snow, ink, 2.2)
                card(-9, 14, 18, 8, 4, 0xbcb5fa, ink, 1.7)
                glaze(
                    "M -9 21 Q 4 24 10 19 Q 18 21 16 31 Q 12 37 -9 33 Q -12 29 -9 21 Z", 19, 34,
                    [0x7a86ed, dusk, ink], ink)
                path("M -8 30 Q 3 32 15 29", nil, aurora, 2)
                oval(6, 25, 2.2, 2.2, gold)
            }
        }
        // Coat, pleated hem, sailor cape and bell.
        glaze(
            "M -20 118 Q -14 143 -36 161 Q -28 172 -18 168 Q -11 174 0 170 Q 12 174 17 168 Q 29 172 36 161 Q 14 141 20 118 Z",
            130, 172, [ink, 0x524a9e, 0x9984ed], ink)
        for side in [CGFloat(-1), 1] {
            group(sx: side) {
                path("M 10 145 L 26 163 L 15 164 Z", dusk)
                path("M 1 166 Q 9 168 18 163 Q 27 166 32 160", nil, aurora, 2.4)
                path("M 2 119 Q 21 113 33 143 L 28 149 L 24 145 Q 14 150 2 139 Z", snow, ink, 2.1)
                path("M 3 121 Q 22 118 31 139 L 24 142 Q 13 146 3 136 Z", 0x4ecbd6, ink, 1.7)
                path("M 4 132 L 15 135 L 12 153 L 3 145 Z", 0xfa7aa1, ink, 1.9)
            }
        }
        group(at: 0, 127, angle: p.bell) {
            oval(0, 137, 9, 9, gold, ink, 2.1)
            oval(-3, 133, 3, 2, snow)
            path("M -8 139 L 8 139 M 0 141 L 0 145", nil, ink, 1.7)
            oval(0, 140, 2, 2, ink)
        }
        star(0, 157, 5.1, fill: 0xffdf87)
    }

    private func lunaSleeve(_ point: CGPoint, _ side: CGFloat) {
        let dx = point.x - 22 * side, dy = point.y - 133
        let length = max(8, hypot(dx, dy))
        group(x: 22 * side, y: 133, angle: atan2(-dx, dy), sx: side) {
            group(sy: length / 31) {
                path("M -9 -1 Q -2 -12 8 -4 C 8 7 16 15 11 28 L -10 28 Q -15 15 -9 -1 Z", dusk, ink, 2)
                path("M 4 6 Q 12 12 9 23 L 4 22 Z", 0x8589f2)
            }
            card(-12, length - 12, 24, 9, 4, aurora, ink, 2)
        }
    }

    private func lunaPaw(_ point: CGPoint, _ side: CGFloat, _ p: LunaPose) {
        let pads = side > 0 ? max(p.pads, p.wave) : p.pads
        let size = 0.86 + 0.36 * pads
        let tilt = side * (0.23 - 0.42 * pads) + p.locks * 3
        group(x: point.x, y: point.y, angle: tilt, sx: side * size, sy: size) {
            glaze(
                "M -11 0 Q -13 -10 -7 -10 Q -4 -16 2 -12 Q 11 -13 11 -3 C 16 12 -10 16 -11 0 Z", -11, 10,
                [snow, 0xf7f2ff, 0xc7c1ff], ink, 2.5)
            if pads > 0.2 {
                group(sx: pads, sy: pads) {
                    for i in -1...1 { oval(CGFloat(i * 6), i == 0 ? -7 : -4.7, 2, 2.5, 0xff8cb0) }
                    path("M 0 7 C -13 1 -3 -3 0 0 C 5 -4 11 2 0 7 Z", 0xff82ac)
                }
            } else {
                path("M -5 -6 L -5 -9 M 2 -7 L 2 -11", nil, 0xa09acc, 1.6)
            }
        }
    }

    private func lunaGifts(_ p: LunaPose) {
        appear(0, 143, p.heart, 0.08 * sin(t)) {
            glaze(
                "M 0 25 C -56 -4 -22 -42 0 -20 C 22 -42 56 -4 0 25 Z", -26, 24, [0xffb4df, 0xff5b9f, 0xbd50cd],
                ink, 2.4)
            path("M -22 -11 Q -21 -20 -14 -19", nil, 0xffefff, 4.3)
            star(16, 1, 6.5, fill: 0xfff3a0)
        }
        appear(-57, 90, p.badge, -0.1 + p.locks) {
            oval(0, 0, 20, 20, 0x238893, ink, 2.4)
            oval(0, -2, 17.5, 17.2, 0x39d5a0, 0xb3ffdc, 2)
            path("M -9 -2 L -3 4 L 10 -9", nil, snow, 5.2)
            star(-17, -15, 6)
        }
        if p.asleep {
            group(x: -4, y: 143, angle: -0.54) { crescent(1.87) }
        }
    }

    func performLuna(_ action: Action, frame: Int) {
        let u = CGFloat(frame) / CGFloat(action.frames - 1)
        let duration = CGFloat(action.frames) / 24
        let s = u * duration
        t = u * tau
        let p = lunaPose(action, s, u, duration)
        if action == .joy { group(x: 13, y: 7) { props(action, s, u, p.desk) } }
        if action != .lift {
            group(x: 108 + p.x, y: 192) {
                c.setAlpha(0.145 - 0.065 * p.air)
                oval(0, 0, 50 - 9 * p.air, 6, 0x413578)
            }
        }
        group(x: 108 + p.x, y: p.y, at: 0, 190, angle: p.lean, sx: 1 / sqrt(p.length), sy: p.length) {
            lunaTail(p)
            group(x: p.glance * 0.9, y: p.bob, at: 0, 114, angle: p.tilt) { lunaHair() }
            lunaOutfit(p)
            group(x: p.glance * 0.9, y: p.bob, at: 0, 114, angle: p.tilt) { lunaHead(p) }
            lunaSleeve(p.left, -1)
            lunaSleeve(p.right, 1)
            lunaGifts(p)
            lunaPaw(p.left, -1, p)
            if action == .note {
                // Keep notebook, pen and gripping hand in the same local coordinates.
                group(x: -95, y: 7) { props(action, s, u, p.desk) }
            }
            lunaPaw(p.right, 1, p)
        }
        switch action {
        case .watch:
            let swing = sin(1.5 * t)
            let y = 24 + 50 * swing * swing + 3 * sin(5 * t)
            appear(108 + 81 * swing, y, hold(u, 0.01, 0.99, 0.1), 0.3 * cos(1.5 * t)) {
                star(0, 0, 10 + 1.6 * sin(8 * t))
                star(-12 * cos(1.5 * t), -5, 4.2, fill: aurora)
            }
        case .dream:
            for i in 0..<3 {
                let f = (u * 3 + CGFloat(i) / 3).truncatingRemainder(dividingBy: 1)
                appear(
                    177 + 12 * sin(.pi * f), 88 - 69 * f, hold(f, 0, 1, 0.18) * (0.48 + f * 0.53),
                    0.16 * cos(f * tau)
                ) {
                    let z = "M -7 -8 L 7 -8 L -7 8 L 7 8"
                    path(z, nil, snow, 7.5)
                    path(z, nil, dusk, 4.7)
                }
            }
        case .breathe, .note, .joy: break
        default: group(x: 13, y: 7) { props(action, s, u, p.desk) }
        }
    }

    private func lunaPose(_ action: Action, _ s: CGFloat, _ u: CGFloat, _ duration: CGFloat) -> LunaPose {
        var p = LunaPose()
        let breath = t * max(1, (duration / 3.1).rounded())
        let active = hold(s, 0, duration, 0.35)
        p.bob = -2.25 * sin(breath)
        p.tilt = 0.029 * sin(t * 2)
        p.length = 1 + 0.011 * sin(breath)
        p.tail = -0.09 + 0.195 * sin(t * 3) + 0.05 * sin(t * 7)
        p.locks = 0.058 * sin(breath - 0.4)
        p.ears = 0.07 * sin(breath)
        p.bell = 0.15 * sin(breath + 0.5)
        p.left.y += 2 * sin(breath - 0.5)
        p.right.y += 2 * sin(breath - 0.5)
        for when in [CGFloat(1.68), 4.1, 4.42, 7.53, 9.27] where when + 0.18 < duration {
            p.lid *= 1 - pulse(s, when, 0.16)
        }
        switch action {
        case .breathe:
            let peek = hold(s, 2.1, 3.8, 0.51) - hold(s, 5.8, 7.6, 0.4)
            let knead = hold(s, 8.1, 10.6, 0.52)
            p.glance = 3.3 * peek
            p.look = -1.4 * abs(peek)
            p.tilt += 0.102 * peek
            p.ears += 0.31 * (pulse(s, 1.24, 0.25) + pulse(s, 5.4, 0.22))
            p.pads = knead
            p.smile = knead
            p.blush = knead
            p.lid *= 1 - hold(s, 8.6, 9.89, 0.2)
            for side in [CGFloat(-1), 1] {
                p.reach(side, side * 30, 129 + side * 5 * sin(12 * t), knead)
            }
        case .watch:
            let track = active * sin(1.5 * t)
            p.glance = 4 * track
            p.look = -3 * active + 1.6 * abs(track)
            p.tilt = 0.125 * track
            p.x = 5 * track
            p.stars = abs(track)
            p.mouth = abs(track) * 0.64
            for side in [CGFloat(-1), 1] {
                p.reach(side, side * 64, 104 + 3 * cos(9 * t), rise(track * side, 0.6, 1))
            }
        case .stretch:
            let high = hold(s, 2.2, 7.95, 1.35)
            let tuck = pulse(s, 2.1, 1.2) + 0.47 * pulse(s, 7.97, 0.72)
            p.length += 0.048 * high - 0.069 * tuck
            p.bob += 3 * tuck
            p.lean = 0.038 * high * sin(2 * t)
            p.tilt -= p.lean
            p.tail -= high * 0.24
            p.lid *= 1 - hold(s, 1.53, 8.24, 0.36)
            p.mouth = 1.12 * hold(s, 2.5, 6.6, 1.05)
            p.pads = high
            for side in [CGFloat(-1), 1] {
                p.reach(side, side * (66 + 7 * sin(high * .pi)), 92 + side * 6 * cos(2 * t), high)
            }
        case .code, .tap, .note, .file:
            lunaWork(&p, action, s, u, duration)
        case .think:
            let idea = hold(s, 5.9, 8.85, 0.39)
            p.glance = (2 + 1.6 * sin(t * 3)) * active
            p.look = -2.5 * active
            p.tilt = -0.14 * active + 0.23 * idea
            p.lid *= 1 - 0.37 * hold(s, 1.42, 5.95, 0.51)
            p.stars = idea
            p.mouth = 0.72 * idea
            p.ears -= 0.16 * idea
            p.reach(-1, -9, 120 + 2 * cos(t * 5), hold(s, 0.3, 6.32, 0.55))
            p.reach(1, 54, 106, idea)
        case .pace:
            let direction = active * sin(2 * t)
            p.x = direction * 8
            p.step = active * sin(8 * t)
            p.glance = 3.7 * cos(2 * t) * active
            p.tilt = p.glance * 0.024
            p.bell += p.step * 0.31
            p.y = -3 * abs(p.step)
            p.left.x -= 6 * p.step
            p.right.x -= 6 * p.step
            p.worry = active
        case .joy, .hop:
            let cheer = action == .joy
            let jump = cheer ? arc(s, 0.46, 0.76) + arc(s, 2.94, 0.63) : arc(s, 0.25, 0.72)
            let recoil =
                cheer
                ? pulse(s, 0.36, 0.3) + pulse(s, 1.31, 0.25) + pulse(s, 2.84, 0.22) + pulse(s, 3.64, 0.25)
                : pulse(s, 0.18, 0.17) + pulse(s, 1.06, 0.2)
            p.length -= 0.072 * recoil
            p.air = jump
            p.y = -11.5 * jump
            p.bob *= 1 - jump
            p.kick = 0.85 * jump
            p.tail -= 0.17 * jump
            p.ears += 0.19 * recoil
            p.locks += 0.094 * sin(3 * t)
            p.smile = active
            p.mouth = active
            p.blush = active
            if cheer {
                let show = hold(s, 0.52, 4.52, 0.43)
                p.badge = show
                p.tilt += 0.076 * sin(3 * t) * show
                p.stars = hold(s, 0.8, 2.83, 0.3)
                p.lid *= 1 - hold(s, 3, 3.88, 0.24)
                p.wave = show
                p.reach(-1, -53, 112, hold(s, 0.28, 4.82, 0.52))
                p.reach(1, 55 + 6 * sin(t * 4), 112 + 10 * cos(t * 4), show)
            } else {
                p.heart = hold(s, 0.18, 1.38, 0.34)
                p.lid *= 1 - hold(s, 0.32, 1.19, 0.16)
                for side in [CGFloat(-1), 1] { p.reach(side, side * 23, 145, p.heart) }
            }
        case .oops:
            let shock = hold(s, 0.1, 1.51, 0.38)
            let hide = hold(s, 1.15, 4.56, 0.55)
            p.worry = active
            p.mouth = 0.88 * shock
            p.glance = 2.15 * shock
            p.look = 3 * hide - 2.3 * shock
            p.blush = hide
            p.length -= 0.057 * hide
            p.bob += 5 * hide
            p.ears += 0.53 * hide
            p.tail += 0.28 * hide
            p.lid *= 1 - hold(s, 1.61, 3.22, 0.21)
            p.reach(-1, -21, 97 + 3 * sin(t * 3), hide)
            p.reach(1, 38, 125, shock)
        case .wave:
            let wave = hold(s, 0, 1.45, 0.28)
            p.wave = wave
            p.wink = hold(s, 0.28, 1, 0.22)
            p.tilt -= wave * 0.09
            p.mouth = wave
            p.smile = wave
            p.locks += wave * 0.073 * sin(3 * t)
            p.reach(1, 57 + 9 * sin(3 * t), 99 + 3 * cos(3 * t), wave)
        case .lift:
            p.lean = 0.058 * sin(t * 2)
            p.tilt = -p.lean * 0.8
            p.step = 0.64 * sin(5 * t)
            p.kick = 0.14
            p.ears += 0.17
            p.look = 2.7
            p.mouth = 0.65 + 0.16 * sin(4 * t)
            p.worry = 1
            p.pads = 1
            p.reach(-1, -55, 122 + 6 * sin(5 * t), 1)
            p.reach(1, 55, 122 - 6 * sin(5 * t), 1)
        case .dream:
            p.asleep = true
            p.lid = 0
            p.tilt = -0.15 + 0.037 * sin(t * 3)
            p.bob += 6
            p.length -= 0.115
            p.ears += 0.34 + 0.15 * pulse(u, 0.7, 0.04)
            p.tail = 0.17 + 0.08 * sin(t * 2)
            p.left = CGPoint(x: -24, y: 141)
            p.right = CGPoint(x: 13, y: 159)
        }
        return p
    }

    private func lunaWork(_ p: inout LunaPose, _ action: Action, _ s: CGFloat, _ u: CGFloat, _ duration: CGFloat) {
        let desk = hold(s, 0.1, duration - 0.1, 0.52)
        p.desk = desk
        p.look = 3.2 * desk
        p.glance = 2.7 * sin(3 * t) * desk
        p.bob += 3.1 * desk
        switch action {
        case .code:
            let check = hold(u, 0.55, 0.79, 0.063)
            p.look -= 5.5 * check
            p.glance += 3 * check
            p.smile = check
            p.mouth = 0.65 * check
            p.tilt += 0.086 * check
            let tap = 5 * sin(26 * t + sin(5 * t)) * (1 - check)
            for side in [CGFloat(-1), 1] { p.reach(side, side * 50, 156 + side * tap, desk) }
        case .tap:
            let beat = sin(12 * t)
            p.lean = -0.032 * sin(6 * t) * desk
            p.ears += 0.065 * beat * desk
            p.reach(-1, -45, 152 + 8 * beat, desk)
            p.reach(1, 45, 152 - 8 * beat, desk)
        case .note:
            // Same notebook transform and pen rotation as Brush.props.
            let tip = penPosition(u)
            let angle = 0.75 + 0.08 * sin(24 * t)
            let gripX = tip.x * cos(0.08) + tip.y * sin(0.08) + 25 * sin(angle)
            let gripY = tip.y * cos(0.08) - tip.x * sin(0.08) - 25 * cos(angle)
            p.glance = 0.13 * tip.x * desk
            p.tilt -= 0.076 * desk
            p.reach(-1, -46, 162, desk)
            p.reach(1, gripX, 191 + gripY, desk)
        case .file:
            let f = (u * 4).truncatingRemainder(dividingBy: 1)
            let side: CGFloat = Int(u * 4) % 2 == 0 ? -1 : 1
            let pick = hold(f, 0, 1, 0.23) * desk
            p.glance = side * 3 * pick * (1 - ease(f))
            p.tilt += side * 0.09 * pick
            p.reach(side, side * (21 + 48 * (1 - ease(f))), 159 - 24 * sin(f * .pi) + 19 * f, pick)
        default: break
        }
    }
}
