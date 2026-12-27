// Original grape gumdrop. The crown, lenses, hands, axe and shoes have their own timing.
// Coordinates are in the visible 216-point crop, feet planted at y = 191.
import CoreGraphics
import Foundation

private let plum: Ink = 0x3b215d
private let vest: Ink = 0x28243d
private let gold: Ink = 0xffcc62
private let silk: Ink = 0xf43d5f
private let ice: Ink = 0xf7f5ff

private struct JellyPose {
    var x: CGFloat = 0, y: CGFloat = 0, lean: CGFloat = 0
    var squash: CGFloat = 0, wobble: CGFloat = 0, nod: CGFloat = 0
    var turn: CGFloat = 0, look: CGFloat = 0, lookY: CGFloat = 0
    var hat: CGFloat = 0, hatY: CGFloat = 0, tie: CGFloat = 0
    var shades: CGFloat = 1, blink: CGFloat = 1, wink: CGFloat = 0
    var smile: CGFloat = 0, open: CGFloat = 0, grimace: CGFloat = 0
    var left = CGPoint(x: 47, y: 151), right = CGPoint(x: 152, y: 150)
    var step: CGFloat = 0, kick: CGFloat = 0, float: CGFloat = 0
    var axe: CGFloat = 0.14, holster: CGFloat = 0
    var table: CGFloat = 0, light: CGFloat = 0, sleep: CGFloat = 0
}

extension Brush {
    // Use a continuous gradient clipped to the silhouette, with a separate dark key line.
    private func lacquer(_ shape: String, _ colors: [Ink], _ lineWidth: CGFloat = 3.3, _ diagonal: Bool = false) {
        trace(shape)
        let outline = c.path!
        let rect = outline.boundingBoxOfPath
        c.saveGState()
        c.clip()
        let gradient = CGGradient(
            colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
            colors: colors.map(color) as CFArray, locations: nil)!
        c.drawLinearGradient(
            gradient, start: CGPoint(x: rect.minX, y: rect.minY),
            end: CGPoint(x: diagonal ? rect.maxX : rect.minX, y: rect.maxY), options: [])
        c.restoreGState()
        if lineWidth > 0 {
            c.addPath(outline)
            paint(nil, ink, lineWidth)
        }
    }

    private func jellyHat() {
        lacquer(
            "M 54 53 Q 57 26 66 22 C 75 17 88 26 99 24 C 117 21 129 14 137 26 Q 142 36 145 53 Z",
            [0x5a536f, 0x332f4c, 0x1b192b], 3.8, true)
        path("M 65 34 Q 66 24 78 26 L 88 29 Q 69 27 64 42 Z", 0x87839e)
        path("M 83 29 Q 101 36 120 26 Q 109 38 88 33 Z", 0x181728)
        path("M 56 41 Q 98 47 142 39 L 145 53 Q 100 60 54 53 Z", silk, ink, 2.6)
        path("M 59 43 Q 75 46 90 46 L 89 49 Q 73 49 58 46 Z", 0xff8796)
        lacquer(
            "M 37 48 C 76 55 122 54 162 46 Q 170 45 166 53 C 155 71 53 73 34 56 Q 28 48 37 48 Z",
            [0x706984, 0x34314c, 0x131325], 3.7)
        path("M 41 53 Q 54 56 72 56 M 139 54 L 154 51", nil, 0xa8a2c0, 2.4)
        // Enamel crossed-hatchet pin.
        group(x: 127, y: 44, angle: 0.10) {
            oval(0, 0, 11.7, 11.7, gold, ink, 2.2)
            oval(0, 0, 9, 9, 0x412838)
            for side in [CGFloat(-1), 1] {
                group(sx: side) {
                    path("M -4 5 L 4 -5", nil, gold, 2.1)
                    path("M 1 -5 L 4 -8 Q 10 -6 7 -1 L 4 -2 Z", gold)
                }
            }
        }
    }

    private func littleAxe(_ light: CGFloat) {
        card(-4.8, -54, 9.6, 74, 4, 0xbe6034, ink, 3)
        path("M -1 -35 L -1 -12 M -1 8 L -1 16", nil, 0xffb56a, 2)
        card(-6, 14, 12, 7, 3, gold, ink, 2.4)
        lacquer(
            "M -10 -54 Q -12 -52 -11 -42 L -6 -40 L 4 -40 Q 14 -39 22 -29 Q 33 -39 29 -60 Q 17 -55 7 -55 Z",
            [0xf6faff, 0x85bfdc, 0x6495ba, 0xe8f7ff], 3.2, true)
        path("M 24 -57 Q 26 -45 18 -34 L 22 -29 Q 33 -40 29 -60 Z", ice, ink, 1.8)
        path("M 10 -51 L 17 -52 L 12 -44 L 7 -45 Z", 0xe0f8ff)
        card(-6, -56, 12, 18, 3, 0xffbd56, ink, 2.4)
        oval(0, -47, 2.4, 2.4, plum)
        star(27, -54, 2.1 + 3.5 * light, fill: 0xffffff)
    }

    private func jellyEyes(_ p: JellyPose) {
        for side in [CGFloat(1), -1] {
            group(at: 100, 0, sx: side) {
                let blink = max(0.02, p.blink * (1 - (side < 0 ? p.wink : 0)))
                let frown = p.grimace
                group(x: p.look * side, y: p.lookY) {
                    if blink < 0.16 {
                        path("M 64 97 Q 72 105 81 97", nil, ink, 3.6)
                    } else if p.smile > 0.6 {
                        path("M 64 99 Q 72 85 81 99", nil, ink, 4.1)
                    } else {
                        group(at: 72, 96, sy: blink) {
                            oval(72, 96, 9.2, 12.3, ink)
                            oval(72, 101, 6, 4.5, 0x6546ae)
                            oval(side > 0 ? 69 : 75, 91.3, 3.8, 3.8, ice)
                            oval(side > 0 ? 76 : 68, 100.5, 1.7, 1.7, ice)
                        }
                    }
                }
                if p.sleep < 0.5 {
                    group(y: 1.8 * p.lookY, at: 72, 77, angle: -0.66 * frown + 0.27 * p.shades) {
                        path("M 65 78 Q 71 74 79 77", nil, plum, 3.1)
                    }
                }
                oval(57, 114, 10.4, 5.3, 0xff7b9f)
                path("M 53 115 L 55 112 M 59 115 L 61 112", nil, 0xffcedd, 1.8)
            }
        }
        if p.grimace > 0.3 {
            path("M 92 120 Q 100 111 108 120", nil, ink, 3.6)
        } else if p.open > 0.16 {
            group(at: 100, 114, sx: 0.60 + 0.43 * p.open, sy: p.open) {
                path("M 88 112 Q 101 115 112 111 Q 111 127 101 127 Q 92 128 88 112 Z", 0x552240, ink, 2.6)
                path("M 94 122 Q 101 116 108 121 C 105 127 98 127 94 122 Z", 0xff788d)
            }
        } else if p.sleep > 0.5 {
            oval(100, 116, 3.4, 4.1, plum)
        } else {
            path("M 89 114 Q 99 123 111 111 M 109 110 L 113 112", nil, ink, 3.2)
        }
        if p.shades > 0.01 {
            let r = p.shades
            group(y: -31 * (1 - r), at: 100, 94, angle: 0.29 * (1 - r), sx: 0.65 + 0.35 * r, sy: r) {
                path("M 48 91 L 38 87 M 152 91 L 162 87 M 90 94 Q 100 88 110 94", nil, ink, 5.4)
                for side in [CGFloat(1), -1] {
                    group(at: 100, 0, sx: side) {
                        lacquer(
                            "M 48 88 Q 48 82 69 82 Q 90 82 92 88 C 95 114 53 122 48 98 Z",
                            [0x544e77, 0x222341, 0x12142a], 3.5)
                        path("M 53 97 Q 58 111 73 108 Q 57 114 53 97", gold)
                        group(x: side * 3 * p.light) {
                            path(
                                "M 56 96 L 63 86 L 71 86 L 60 101 Z M 65 101 L 75 86 L 79 86 L 68 102 Z", 0x8797c6)
                        }
                        oval(50, 90, 2.4, 2.4, gold)
                    }
                }
            }
        }
    }

    private func jellyHead(_ p: JellyPose) {
        group(x: p.turn, y: p.nod, at: 100, 132, angle: p.wobble, sx: 1 + p.squash * 0.4, sy: 1 - p.squash * 0.38)
        {
            lacquer(
                "M 100 43 C 136 43 151 58 161 90 C 171 124 157 139 131 142 Q 100 147 69 142 C 36 138 29 117 40 86 C 49 58 64 43 100 43 Z",
                [0x9351de, 0xdfadff, 0xb87bfa, 0x9359ef, 0xed8bff], 4)
            path("M 40 109 Q 43 136 79 138 Q 123 146 150 131 Q 129 148 69 140 Q 43 134 40 109 Z", 0xffbcfc)
            path("M 45 85 Q 51 59 74 56 Q 57 66 53 83 Q 48 88 45 85 Z", 0xfceaff)
            oval(46, 92, 2.6, 3.1, 0xfdf1ff)
            path("M 146 71 Q 157 82 157 100 Q 153 91 149 86 Z", 0xf7d6ff)
            for (k, point) in [
                CGPoint(x: 53, y: 125), CGPoint(x: 141, y: 123), CGPoint(x: 132, y: 129), CGPoint(x: 76, y: 67),
            ].enumerated() {
                let z = CGFloat(k)
                let radius: CGFloat = k % 2 == 0 ? 2.1 : 3.4
                oval(point.x, point.y + 1.2 * sin(t + z), radius, radius, 0xdbabff)
                oval(point.x - 0.6, point.y - 0.9 + 1.2 * sin(t + z), radius * 0.38, radius * 0.38, ice)
            }
            group(x: p.turn * 0.6, y: p.lookY * 0.25) { jellyEyes(p) }
            group(y: p.hatY, at: 100, 49, angle: -0.082 + p.hat) { jellyHat() }
        }
    }

    private func jellySuit(_ p: JellyPose) {
        for sign in [CGFloat(1), -1] {
            let step = max(0, sign * p.step)
            group(x: -sign * p.kick, y: p.float - step, at: 100, 178, sx: sign) {
                group(at: 78, 176, angle: 0.055 * step - 0.022 * p.float) {
                    card(65, 163, 24, 23, 9, vest, ink, 3)
                    lacquer(
                        "M 58 186 C 57 177 68 173 76 176 Q 91 175 91 187 Q 89 193 62 191 Q 57 190 58 186 Z",
                        [0x635e7f, 0x1a1a30], 3.3)
                    path("M 64 182 Q 68 178 74 180", nil, 0xa9a4c7, 2.4)
                    path("M 62 188 L 87 188", nil, 0x756483, 1.8)
                }
            }
        }
        lacquer(
            "M 52 131 Q 45 153 51 172 Q 58 181 92 178 L 100 172 L 108 178 Q 144 183 150 169 Q 154 143 145 130 Z",
            [0x54506a, 0x221e35, 0x3c3754], 3.8)
        path("M 72 133 L 100 173 L 129 132 Z", ice, ink, 2.4)
        for sign in [CGFloat(1), -1] {
            group(at: 100, 0, sx: sign) {
                path("M 62 136 L 84 139 L 99 173 L 69 156 L 76 151 L 63 149 Z", 0x58546f, ink, 2.3)
                path("M 78 139 L 90 156 L 100 143", 0xffffff, ink, 1.8)
            }
        }
        group(at: 100, 145, angle: p.tie) {
            path("M 94 143 L 106 143 L 103 150 L 107 163 L 100 171 L 93 163 L 97 150 Z", silk, ink, 2.2)
            path("M 96 158 L 104 156", nil, gold, 2.4)
        }
        path("M 122 158 L 128 152 L 131 156 L 136 153 L 137 160 Z", silk)
        path("M 121 160 L 139 162", nil, ink, 2.7)
        path("M 60 157 Q 67 172 80 166", nil, gold, 2)
        oval(60, 157, 2.3, 2.3, gold)
    }

    private func sleeve(_ hand: CGPoint, left: Bool) {
        let base = CGPoint(x: left ? 59 : 141, y: 141)
        let bend = ease((base.y - hand.y - 26) / 46)
        let away: CGFloat = left ? -1 : 1
        let elbow = CGPoint(x: (hand.x + base.x) / 2 + away * 22 * bend, y: (hand.y + base.y) / 2 + 12 * bend)
        for (size, tone) in [(CGFloat(26), ink), (20, vest)] {
            c.move(to: base)
            c.addQuadCurve(to: hand, control: elbow)
            paint(nil, tone, size)
        }
        group(x: hand.x, y: hand.y, angle: atan2(elbow.y - hand.y, elbow.x - hand.x)) {
            card(6, -9, 8, 18, 4, ice, ink, 2)
        }
    }

    private func fist(_ hand: CGPoint) {
        group(x: hand.x, y: hand.y) {
            lacquer(
                "M -12 0 C -13 -16 13 -15 12 0 C 12 15 -12 16 -12 0 Z",
                [0xf2caff, 0xb979fa, 0x9654e1], 3.2)
            oval(-3.4, -5, 3.7, 2.3, ice)
            path("M 3 5 Q 6 4 7 1", nil, 0xfbb0ff, 2)
        }
    }
}

extension Brush {
    func performJelly(_ action: Action, frame: Int) {
        let u = CGFloat(frame) / CGFloat(action.frames - 1)
        let duration = CGFloat(action.frames) / 24
        let s = duration * u, cycle = u * tau
        t = cycle * max(1, (duration / 2.8).rounded())
        var p = JellyPose()
        p.light = (1 + sin(2 * t)) * 0.5
        p.squash = 0.021 * sin(t)
        p.lean = 0.016 * sin(cycle * 2)
        p.wobble = 0.018 * sin(t)
        p.hat = 0.023 * sin(t - 0.6)
        p.tie = 0.10 * sin(t + 0.3)
        p.axe += 0.053 * sin(t + 0.1)
        p.left.y += 2.1 * sin(t)
        p.right.y += 2.2 * sin(t - 0.4)
        for time in [CGFloat(1.17), 3.68, 6.25, 6.56, 9.13] where time + 0.2 < duration {
            p.blink *= 1 - pulse(s, time, 0.15)
        }
        jellyMotion(&p, action, s, u, cycle, duration)
        let writing = action == .note && p.table > 0.5
        c.saveGState()
        defer { c.restoreGState() }
        c.translateBy(x: 0, y: 4)
        if action != .lift {
            c.saveGState()
            c.setAlpha(0.17)
            oval(100 + p.x, 191, 59 + min(0, p.y) * 0.9, 6.2, ink)
            c.restoreGState()
        }
        let pivot: CGFloat = action == .lift ? 40 : 189
        group(x: p.x, y: p.y, at: 100, pivot, angle: p.lean, sx: 1 + 0.50 * p.squash, sy: 1 - p.squash) {
            // Pass the handle behind the shoulder before moving the hand away.
            if p.holster >= 0.5 {
                let stow = 2 * p.holster - 1
                appear(152 - 12 * stow, 150 + 10 * stow, 1 - 0.13 * stow, 0.17 + stow * (0.27 + 0.05 * sin(t))) {
                    littleAxe(p.light)
                }
            }
            jellySuit(p)
            jellyHead(p)
            sleeve(p.left, left: true)
            sleeve(p.right, left: false)
            if p.holster < 0.5 { group(x: p.right.x, y: p.right.y, angle: p.axe) { littleAxe(p.light) } }
            if !writing { fist(p.right) }
            fist(p.left)
        }
        if action == .watch {
            let g = sin(1.5 * cycle)
            let x = 101 + 82 * g
            let y = 24 + 53 * g * g - 8 * sin(cycle * 6)
            let spin = cos(9 * cycle)
            appear(x, y, hold(u, 0.02, 0.98, 0.09), 0.22 * sin(2 * cycle)) {
                group(sx: 0.17 + 0.83 * abs(spin)) {
                    oval(0, 0, 12, 12, 0xffb630, ink, 2.1)
                    oval(0, 0, 9, 9, 0xffe687, 0xe78519, 1.5)
                    star(0, 0, 6.4, fill: 0xfff9d6)
                }
            }
        } else {
            if action == .wave {
                group(at: 100, 0, sx: -1) { props(action, s, u, p.table) }
            } else {
                group(x: 5, y: 7) {
                    props(action, s, u, p.table)
                    if writing {
                        let tip = penPosition(u)
                        group(x: 95, y: 184, angle: -0.08, sx: p.table, sy: p.table) {
                            fist(CGPoint(x: tip.x + 21, y: tip.y - 13))
                        }
                    }
                }
            }
        }
    }
}

extension Brush {
    private func jellyMotion(
        _ p: inout JellyPose, _ action: Action, _ s: CGFloat, _ u: CGFloat, _ cycle: CGFloat, _ duration: CGFloat
    ) {
        let active = hold(s, 0, duration, min(0.46, duration * 0.17))
        switch action {
        case .breathe:
            // A little brim salute after peeking over the glasses.
            let peek = hold(s, 2.1, 5.4, 0.54)
            let tip = hold(s, 7.4, 9.7, 0.53)
            let look = peek * cos(3 * s)
            p.shades -= peek
            p.look = 4.5 * look
            p.turn = 3 * look
            p.wobble += 0.07 * look - 0.04 * tip
            p.hat += tip * (0.13 + 0.036 * sin(10 * s))
            p.hatY = -1.4 * tip
            p.left = CGPoint(x: p.left.x - 13 * sin(tip * .pi) - 6 * tip, y: p.left.y - 92 * tip)
            p.tie += 0.14 * tip
            p.wink = pulse(s, 4.23, 0.30)
            let shuffle = hold(s, 5.35, 7.48, 0.32)
            let beat = shuffle * sin((s - 5.35) * tau)
            p.step = 8 * beat
            p.x = 5 * beat
            p.lean -= 0.072 * beat
            p.axe -= 0.1 * shuffle + 0.08 * beat
            p.squash += 0.037 * abs(beat)
            p.left.y -= 15 * shuffle + 9 * beat
            p.right.y -= 15 * shuffle - 9 * beat
        case .watch:
            // Spin a lucky gold coin from side to side and follow it with the eyes.
            let toss = sin(1.5 * cycle)
            let reach = hold(s, 4.35, 6.6, 0.8)
            p.shades = 1 - active
            p.look = 5.4 * toss * active
            p.lookY = -5 * active + 2 * abs(toss)
            p.turn = 4.5 * toss
            p.wobble += 0.085 * toss
            p.lean = 0.025 * toss
            p.left.x -= 20 * reach
            p.left.y -= 43 * reach
            p.open = 0.62 * reach
            p.axe -= 0.13 * reach
        case .stretch:
            let curl = pulse(s, 2.1, 1.12) + 0.56 * pulse(s, 7.7, 0.85)
            let rise = hold(s, 2.25, 7.8, 1.3)
            let yawn = hold(s, 2.74, 7.2, 0.8)
            p.shades -= hold(s, 0.54, 9.24, 0.64)
            p.holster = hold(s, 0.12, 9.86, 0.58)
            p.blink *= 1 - hold(s, 1.54, 7.84, 0.35)
            p.open = yawn
            p.squash = 0.105 * curl - 0.044 * rise + 0.012 * sin(t)
            p.hatY = 4 * rise
            p.wobble += 0.10 * rise * sin(cycle * 2)
            p.left.x -= 17 * rise
            p.right.x += 18 * rise
            p.left.y -= 65 * rise
            p.right.y -= 62 * hold(s, 2.6, 7.56, 1.24)
        case .code, .tap, .note, .file:
            p.table = hold(s, 0.16, duration - 0.16, 0.53)
            p.holster = hold(s, 0, duration, 0.42)
            p.shades -= active
            let inspect = hold(u, 0.59, 0.74, 0.055)
            let desk = p.table
            p.nod = desk * 3.2 - 4 * inspect
            p.look = 4 * sin(3 * cycle) * desk
            p.lookY = desk * 4 - 7 * inspect
            p.hat += 0.038 * sin(6 * cycle) * desk
            p.left.x += 26 * desk
            p.right.x -= 26 * desk
            p.left.y -= 7 * desk
            p.right.y -= 7 * desk
            switch action {
            case .code:
                let keys = 6 * sin(cycle * 27 + sin(4 * cycle)) * (desk - inspect)
                p.left.y += keys
                p.right.y -= keys
                p.smile = inspect
                p.lean += 0.035 * sin(cycle * 4) * desk
            case .tap:
                let beat = sin(12 * cycle)
                p.squash += 0.024 * cos(24 * cycle) * desk
                p.left.y += desk * (7 + 10 * beat)
                p.right.y += desk * (7 - 10 * beat)
                p.wobble += 0.048 * beat * desk
            case .note:
                let tip = penPosition(u)
                p.right.x += desk * (tip.x - 6)
                p.right.y += desk * (26 + tip.y)
                p.left.x -= 13 * desk
                p.wobble -= 0.055 * desk
                p.look = 0.19 * tip.x * desk
                p.open = inspect * 0.44
            case .file:
                let side = sin(cycle * 4) * desk
                p.turn = 4 * side
                p.look = 6 * side
                p.wobble += 0.06 * side
                p.left.x -= 21 * max(0, -side)
                p.right.x += 21 * max(0, side)
                p.left.y -= 15 * max(0, -side)
                p.right.y -= 15 * max(0, side)
            default: break
            }
        case .think:
            let idea = hold(s, 6.03, 8.72, 0.46)
            let muse = hold(s, 0.48, 8.66, 0.8)
            p.shades -= active
            p.holster = active
            p.wobble += -0.087 * muse + 0.17 * idea
            p.look = 3.5 * muse
            p.lookY = -4 * muse
            p.left.x += 34 * muse
            p.left.y -= 25 * muse
            p.right.x += 13 * idea
            p.right.y -= 54 * idea
            p.smile = idea
            p.open = 0.73 * idea
            p.squash += 0.061 * pulse(s, 6, 0.28)
            p.y -= 5 * arc(s, 6.18, 0.58)
        case .pace:
            let march = hold(u, 0.01, 0.44, 0.08) + hold(u, 0.53, 0.99, 0.08)
            let turn = cos(2 * cycle) * march
            let hand = pulse(u, 0.48, 0.093)
            p.holster = active
            p.shades -= active
            p.x = 11 * sin(2 * cycle) * march
            p.step = 8.3 * sin(10 * cycle) * march
            p.y -= 0.45 * abs(p.step)
            p.kick = 4 * cos(10 * cycle) * march
            p.look = 5.8 * turn
            p.turn = 4 * turn
            p.wobble += 0.086 * turn
            p.hat += 0.052 * turn
            p.tie += 0.25 * turn
            p.left.y += p.step - 70 * hand
            p.left.x -= 16 * hand
            p.right.y -= p.step
            p.open = 0.44 * active
        case .joy, .hop:
            let long = action == .joy
            let start: CGFloat = long ? 0.52 : 0.25
            let hang: CGFloat = long ? 0.72 : 0.61
            let leap = arc(s, start, hang)
            let land = start + hang
            let load = pulse(s, start - 0.11, 0.15) + 0.92 * pulse(s, land + 0.09, 0.15)
            let dance = long ? hold(s, 1.36, 4.77, 0.38) : 0
            let step = sin(6 * cycle) * dance
            p.shades -= hold(s, 0, long ? 1.84 : 1.49, 0.25)
            p.smile = active
            p.open = active
            p.y -= 17 * leap
            p.squash += 0.12 * load + 0.034 * leap
            p.squash += dance * (0.031 + 0.027 * cos(12 * cycle))
            p.float = leap * 2
            p.kick = leap * 7 + abs(step) * 5
            p.step = step * 11
            p.x = 7 * step
            p.lean += 0.089 * step
            p.hat -= 0.14 * step
            p.hatY = 3.8 * leap - 3.8 * pulse(s, land + 0.12, 0.25)
            p.tie += 0.41 * dance * sin(6 * cycle - 0.82)
            p.left.x -= 20 * leap + 8 * dance
            p.left.y -= 59 * leap + 14 * dance + 19 * step
            p.right.y -= 42 * leap + 19 * dance - 13 * step
            p.axe -= 0.09 * leap + 0.08 * dance + 0.14 * step
        case .oops:
            let gasp = pulse(s, 0.48, 0.39)
            let sigh = hold(s, 0.74, 4.9, 0.78)
            p.shades -= active
            p.holster = active
            p.squash += 0.095 * sigh
            p.wobble += 0.14 * sigh
            p.nod = 6 * sigh
            p.lookY = 4 * sigh
            p.grimace = sigh
            p.blink *= 1 - 0.38 * sigh - 0.62 * pulse(s, 2.36, 0.6)
            p.open = gasp
            p.hatY = -6 * gasp + 5 * sigh
            p.hat += 0.046 * sigh
            p.left.y -= 25 * gasp
            p.right.y -= 25 * gasp
            p.left.x -= 15 * gasp
            p.right.x += 15 * gasp
        case .wave:
            p.shades -= active
            p.wink = hold(s, 0.31, 0.91, 0.16)
            p.open = 0.76 * active
            p.wobble += 0.075 * active
            p.hat += 0.105 * active
            p.left.x -= active * (14 + 10 * cos(3 * cycle))
            p.left.y -= active * (56 + 8 * sin(3 * cycle))
            p.axe -= 0.055 * active
        case .lift:
            p.lean = 0.093 * sin(3 * cycle)
            p.squash = -0.016 + 0.017 * sin(5 * cycle)
            p.y = -5 + 2 * cos(4 * cycle)
            p.shades = 0
            p.open = 0.62 + 0.25 * cos(4 * cycle)
            p.lookY = -4
            p.look = 4 * sin(3 * cycle)
            p.hat -= p.lean
            p.holster = 1
            p.hatY = -3
            p.tie += 0.26 * sin(3 * cycle - 0.9)
            p.step = 7 * sin(7 * cycle)
            p.float = 6.4
            p.left.x -= 12 + 5 * sin(6 * cycle)
            p.right.x += 12 + 5 * sin(6 * cycle)
            p.left.y += 8 + 7 * sin(6 * cycle)
            p.right.y += 8 - 7 * sin(6 * cycle)
        case .dream:
            p.sleep = 1
            p.holster = 1
            p.shades = 0
            p.blink = 0
            p.hatY = 13 + 3.8 * cos(t)
            p.hat -= 0.12
            p.squash = 0.155 + 0.034 * sin(t)
            p.nod = 6 + 2 * cos(t)
            p.wobble -= 0.047
            p.left.x += 21
            p.right.x -= 21
            p.left.y += 9
            p.right.y += 9
        }
    }
}
