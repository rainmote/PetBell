// High-frame-rate performances for the original CoreGraphics characters in DrawCompanions.swift.
// Compile through render-roles.sh. Space is 216 x 216 inside the centred crop, with the feet near y=198.
import AVFoundation
import Foundation

enum Action: String, CaseIterable {
    case breathe = "待机呼吸休闲", watch = "东张西望", stretch = "超大伸懒腰"
    case code = "写代码", tap = "工作状态-忙碌点按", note = "轻快记录"
    case think = "工作状态-思考冒泡", file = "工作状态-清点归档", pace = "工作状态-原地踱步张望"
    case joy = "工作状态-雀跃庆祝", oops = "工作状态-垂头叹气冒汗"
    case wave = "点击回应-元气挥手", hop = "点击回应-开心跃动"
    case lift = "被鼠标拖拽悬空反馈", dream = "睡觉-循环"

    var frames: Int {
        switch self {
        case .breathe, .watch: return 264
        case .stretch, .code, .note, .pace, .dream: return 240
        case .think, .file, .tap: return 216
        case .joy, .oops, .lift: return 120
        case .wave, .hop: return 36
        }
    }
}

let tau = CGFloat.pi * 2
func unit(_ v: CGFloat) -> CGFloat { min(1, max(0, v)) }
func ease(_ x: CGFloat) -> CGFloat {
    let v = unit(x)
    return v * v * (3 - 2 * v)
}
func rise(_ time: CGFloat, _ start: CGFloat, _ end: CGFloat) -> CGFloat {
    ease((time - start) / (end - start))
}
func hold(_ time: CGFloat, _ start: CGFloat, _ end: CGFloat, _ ramp: CGFloat) -> CGFloat {
    rise(time, start, start + ramp) * (1 - rise(time, end - ramp, end))
}
func pulse(_ time: CGFloat, _ center: CGFloat, _ width: CGFloat) -> CGFloat {
    ease(1 - abs(time - center) / width)
}
func arc(_ time: CGFloat, _ start: CGFloat, _ duration: CGFloat) -> CGFloat {
    let x = unit((time - start) / duration)
    return 4 * x * (1 - x)
}

extension Brush {
    // All gestures ease back to their resting pose before a neighbouring clip starts.
    func perform(_ action: Action, frame: Int) {
        let u = CGFloat(frame) / CGFloat(action.frames - 1)
        let duration = CGFloat(action.frames) / 24
        let s = u * duration
        let turn = tau * u
        let breath = turn * max(1, (duration / (bird ? 2.6 : 3.2)).rounded())
        let awake = hold(s, 0, duration, 0.35)
        var r = Rig()
        var x: CGFloat = 0, y: CGFloat = 0, angle: CGFloat = 0
        var stretch = 0.021 * sin(breath)
        var wide: CGFloat = 1
        var pivot: CGFloat = 185
        var prop: CGFloat = 0
        r.nod = -1.45 * sin(breath - 0.45) - 0.63
        r.tilt = 0.028 * sin(turn * 2)
        r.tail = 0.16 * sin(breath) + 0.045 * sin(3 * breath)
        r.crest = 0.16 * sin(breath - 0.3) + 0.046
        r.scarf = 0.135 * sin(breath + 0.6) - 0.076
        r.left += 0.07 * sin(breath)
        r.right += 0.08 * sin(breath)
        for blink in [CGFloat(1.28), 4.82, 5.14, 8.44] where blink + 0.16 < duration {
            r.eyelid *= 1 - pulse(s, blink, 0.135)
        }
        let liftAngle: CGFloat = bird ? 1.96 : 2.25
        switch action {
        case .breathe:
            let glance = hold(s, 2, 4.2, 0.38) - hold(s, 6.15, 8.7, 0.55)
            r.gaze = 3.5 * glance
            r.gazeY = -1.8 * abs(glance)
            r.turn = 1.8 * glance
            r.tilt += 0.085 * glance
            r.tail += 0.12 * sin(7 * turn) * abs(glance)
            r.crest += 0.19 * pulse(s, 4.35, 0.48)
            r.smile = hold(s, 9.35, 10.16, 0.15) > 0.5
            r.mouth = 0.45 * pulse(s, 9.72, 0.57)
        case .watch:
            // Follow a butterfly, then reach for it with a paw or wing.
            let reach = hold(s, 5.3, 8.3, 0.6)
            let sign = bird ? CGFloat(-1) : 1
            let gaze = sign * sin(turn * 1.5) * awake
            r.gaze = gaze * 5.8
            r.gazeY = -3.5 * awake
            r.turn = 4 * gaze
            r.tilt = 0.16 * gaze
            angle = 0.036 * gaze
            x = 3.3 * gaze
            r.mouth = 0.5 * reach
            let paw = reach * (liftAngle + 0.28 * sin(8 * turn))
            if bird { r.right += paw } else { r.left += paw }
        case .stretch:
            let compress = pulse(s, 2.35, 1.3) + 0.6 * pulse(s, 7.7, 0.7)
            let reach = hold(s, 2.45, 7.9, 1.6)
            r.eyelid *= 1 - hold(s, 1.65, 7.9, 0.43)
            r.mouth = 1.3 * hold(s, 2.55, 7.3, 1.4)
            r.nod += 6 * compress - 4.3 * reach
            r.tilt += 0.11 * sin(turn * 2) * reach
            stretch += 0.068 * reach - 0.078 * compress
            wide += 0.045 * compress - 0.032 * reach
            r.left += liftAngle * reach
            r.right += (liftAngle + 0.24) * hold(s, 2.7, 7.62, 1.35)
            r.crest -= 0.22 * reach
            r.tail += 0.24 * reach
        case .code, .tap, .note, .file:
            prop = hold(s, 0, duration, 0.52)
            let inspect = hold(u, 0.59, 0.74, 0.045)
            let task = prop * (1 - inspect)
            r.gazeY = 4.2 * task - inspect * 2
            r.nod += 4.6 * task - 1.7 * inspect
            r.gaze = 4.4 * sin(3 * turn) * task + 4 * inspect
            r.tilt += 0.095 * inspect
            r.crest += task * 0.08 * sin(turn * 9)
            r.leftX = 8 * prop
            r.rightX = 8 * prop
            r.left -= 0.58 * prop
            r.right -= 0.58 * prop
            switch action {
            case .code:
                let strokes = sin(29 * turn + 1.5 * sin(5 * turn))
                r.leftY = -4 * prop + 5.5 * strokes * task
                r.rightY = -4 * prop - 5.5 * strokes * task
                r.tilt += 0.035 * sin(5 * turn) * task
                r.smile = inspect > 0.6
            case .tap:
                let beat = sin(12 * turn)
                r.leftY = (-6 + 9 * beat) * prop
                r.rightY = (-6 - 9 * beat) * prop
                r.leftX = 4 * prop
                r.rightX = 4 * prop
                angle = -0.045 * sin(6 * turn) * prop
                r.tilt += 0.067 * beat * prop
            case .note:
                // Track the pencil while writing, then lift the tip for the return stroke.
                let pen = penPosition(u)
                r.rightX = ((bird ? 22 : 8) - pen.x * 0.82) * prop
                r.rightY = (12 + pen.y * 0.75) * prop
                r.gaze = 0.16 * pen.x * task
                r.tilt -= 0.10 * task
                r.leftY = 3 * sin(3 * turn)
                r.mouth = 0.44 * inspect
            case .file:
                let sort = sin(turn * 4)
                r.turn = 4 * sort * prop
                r.gaze = 5 * sort * prop
                angle = 0.055 * sort * prop
                r.leftY = -14 * max(0, -sort) * prop
                r.rightY = -14 * max(0, sort) * prop
                r.left += 0.8 * max(0, -sort) * prop
                r.right += 0.8 * max(0, sort) * prop
            default: break
            }
        case .think:
            let ponder = hold(s, 0.1, 8.7, 0.68)
            let idea = hold(s, 6.1, 8.62, 0.48)
            r.tilt -= 0.16 * ponder - 0.21 * idea
            r.gaze = 4.4 * ponder
            r.gazeY = -4 * ponder
            r.nod += 2.6 * sin(turn * 3) * ponder
            r.rightX = 15 * ponder
            r.rightY = -19 * ponder
            r.right -= 0.57 * ponder
            r.left += liftAngle * idea
            r.mouth = 0.73 * idea
            r.smile = idea > 0.78
            y = -6 * pulse(s, 6.52, 0.43)
        case .pace:
            let walk = hold(u, 0.03, 0.43, 0.07) + hold(u, 0.52, 0.94, 0.07)
            x = (bird ? 15 : 10) * sin(turn * 2) * walk
            let direction = cos(turn * 2) * walk
            r.step = 7 * sin(turn * (bird ? 14 : 10)) * walk
            y = -abs(r.step) * 0.53
            r.left += r.step * 0.05
            r.right -= r.step * 0.05
            r.gaze = direction * 5.4
            r.turn = direction * 3.9
            r.tilt = direction * 0.12 - 0.15 * pulse(u, 0.47, 0.095)
            r.mouth = 0.53 * awake
            r.left += liftAngle * pulse(u, 0.47, 0.085)
            r.scarf += direction * 0.22
        case .joy, .hop:
            let start: CGFloat = action == .joy ? 0.52 : 0.25
            let air: CGFloat = action == .joy ? 0.84 : 0.56
            let launch = arc(s, start, air)
            let jump = launch + (action == .joy ? arc(s, 1.65, 0.62) * 0.63 : 0)
            let squash =
                pulse(s, start - 0.11, 0.14) + 0.72 * pulse(s, start + air + 0.085, 0.15)
                + (action == .joy ? 0.6 * pulse(s, 2.37, 0.14) : 0)
            y = -18 * jump
            stretch -= 0.10 * squash
            wide += 0.055 * squash
            let cheer = hold(s, start - 0.1, action == .joy ? 3.88 : 1.24, 0.27)
            r.left += (liftAngle + 0.19 * sin(turn * 6)) * cheer
            r.right += (liftAngle + 0.19 * sin(turn * 6 + 0.7)) * cheer
            r.smile = cheer > 0.45
            r.mouth = cheer * 0.97
            r.float = jump * 2
            r.crest -= 0.25 * jump
            r.scarf += 0.4 * jump
            if bird {
                let flap = 0.51 * sin(s * tau * 3.5) * jump
                r.left += flap
                r.right += flap
            } else {
                r.tail -= 0.39 * jump
            }
            angle = 0.062 * sin(turn * 2) * jump
        case .oops:
            let startle = pulse(s, 0.49, 0.38)
            let slump = hold(s, 0.68, 4.9, 0.82)
            r.worried = slump > 0.15
            r.eyelid *= (1 - 0.36 * slump) * (1 - pulse(s, 2.39, 0.48))
            r.nod += 10 * slump - 3.5 * startle
            r.gazeY = 3.5 * slump
            r.mouth = startle
            r.turn = slump * sin(3 * turn) * 3
            r.tilt += 0.13 * slump
            r.crest += 0.3 * slump
            r.left += 0.98 * startle + 0.29 * slump
            r.right += 0.98 * startle + 0.29 * slump
            y = -6 * startle
            stretch -= 0.062 * slump
        case .wave:
            let hello = hold(u, 0.02, 0.98, 0.19)
            r.right += (liftAngle + 0.59 * sin(3 * turn)) * hello
            r.rightY = -3.5 * hello
            r.tilt -= 0.105 * hello
            r.wink = u > 0.22 && u < 0.52
            r.mouth = 0.85 * hello
            angle = -0.058 * hello
            r.scarf -= 0.2 * hello
        case .lift:
            pivot = 32
            y = -5 + 2.8 * cos(4 * turn)
            angle = 0.12 * sin(3 * turn)
            r.step = 6.7 * sin(turn * 8)
            r.float = 7
            if bird {
                let flutter = 1.35 + 0.55 * sin(13 * turn)
                r.left += flutter
                r.right += flutter
            } else {
                r.left += 0.88 + 0.43 * sin(7 * turn)
                r.right += 0.88 - 0.43 * sin(7 * turn)
            }
            r.tilt = -0.082 * sin(turn * 3)
            r.gazeY = -4
            r.gaze = 3.4 * cos(turn * 3)
            r.mouth = 0.51 + 0.27 * cos(4 * turn)
            r.crest -= 0.27 * sin(turn * 3)
            r.scarf += 0.54 * sin(turn * 3 - 0.46)
            r.tail = 0.27 * sin(turn * 3 - 1)
        case .dream:
            r.sleep = 1
            r.eyelid = 0
            r.nod = 10 + 2.3 * cos(3 * turn)
            r.tilt = -0.064 + 0.022 * sin(3 * turn)
            r.left -= 0.38
            r.right -= 0.38
            r.crest = -0.20 + 0.095 * sin(turn * 3)
            r.tail = 0.14 + 0.095 * sin(turn * 3 - 0.8)
            stretch = -0.076 + 0.032 * sin(3 * turn)
            wide = 1.03 - 0.013 * sin(3 * turn)
        }

        rig = r
        t = breath
        group(x: 12, y: 13) {
            if action != .lift {
                let shrink = 1 + min(0, y) * 0.014
                c.saveGState()
                c.setAlpha(0.16)
                oval(95 + x, 185, 62 * shrink, 6.2 * shrink, ink)
                c.restoreGState()
            }
            group(x: x, y: y, at: 95, pivot, angle: angle, sx: wide, sy: 1 + stretch) {
                if bird { chickBody() } else { catBody() }
            }
            props(action, s, u, prop)
        }
    }
}

extension Brush {
    func card(
        _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ radius: CGFloat, _ fill: Ink,
        _ line: Ink? = nil, _ width: CGFloat = 2.7
    ) {
        c.addPath(
            CGPath(
                roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerWidth: radius, cornerHeight: radius,
                transform: nil))
        paint(fill, line, width)
    }

    func appear(_ x: CGFloat, _ y: CGFloat, _ scale: CGFloat, _ angle: CGFloat = 0, _ body: () -> Void) {
        guard scale > 0.01 else { return }
        group(x: x, y: y, angle: angle, sx: scale, sy: scale, draw: body)
    }

    func question() {
        path(
            "M -20 5 C -26 -8 -16 -23 1 -23 C 17 -23 25 -13 24 0 C 23 15 13 22 -1 20 L -14 26 L -13 16 Q -19 11 -20 5 Z",
            0xffdf7e, ink, 3.3)
        path("M -6 -6 C -6 -16 11 -15 9 -6 C 9 -1 1 -1 1 3", nil, ink, 4.5)
        oval(1, 10, 2.6, 2.6, ink)
    }

    func penPosition(_ u: CGFloat) -> CGPoint {
        let cursor = 12 * u
        let line = Int(cursor) % 4
        let f = cursor.truncatingRemainder(dividingBy: 1)
        let back = rise(f, 0.73, 1)
        let x = -24 + 46 * (ease(f / 0.73) - back)
        let y = -34 + 8 * (CGFloat(line) + (line == 3 ? -3 : 1) * back) - 8 * arc(f, 0.73, 0.27)
        return CGPoint(x: x, y: y)
    }

    func props(_ action: Action, _ s: CGFloat, _ u: CGFloat, _ prop: CGFloat) {
        let cycle = u * tau
        let accent: Ink = bird ? 0xff856d : 0x42c6b2
        let paper: Ink = 0xfff9e9
        switch action {
        case .watch:
            let speed = sin(cycle * 1.5) * (bird ? -1 : 1)
            let bx = 95 + 74 * speed
            let by = 19 + 46 * speed * speed + 5 * sin(cycle * 6)
            appear(bx, by, hold(u, 0.02, 0.99, 0.10), 0.36 * cos(1.5 * cycle)) {
                let beat = 0.70 + 0.27 * sin(cycle * 37)
                for sign in [-1.0, 1.0] {
                    group(sx: CGFloat(sign) * beat) {
                        oval(7, -4, 7.6, 8, 0xffb0b8, ink, 1.8)
                        oval(6, 5, 5.2, 5.6, 0xffda74, ink, 1.8)
                        oval(9, -5, 2.6, 2.6, paper)
                    }
                }
                oval(0, 1, 2, 6, ink)
                path("M -4 -9 L 0 -4 L 4 -9", nil, ink, 1.7)
            }
        case .stretch:
            for sign in [-1.0, 1.0] {
                appear(95 + CGFloat(sign) * 75, 52, hold(s, 3.2, 7.5, 0.7), 0.11 * sin(6 * cycle)) {
                    group(sx: CGFloat(sign)) { path("M -4 0 L 0 -11 M 2 5 L 12 -1", nil, ink, 3.6) }
                }
            }
        case .code, .tap, .note, .file:
            appear(95, 184, prop) {
                switch action {
                case .code:
                    card(-48, -43, 96, 44, 6, 0x839bea, ink, 3.5)
                    card(-42, -37, 84, 31, 4, 0x394679)
                    let rows: [Ink] = [0x67dfc8, 0xffc579, 0xe4ddff, 0x75dcfb]
                    for i in 0..<4 {
                        let y = CGFloat(i) * 6.3 - 33
                        let p = CGFloat(i)
                        let w = 14 + 10 * (1 + sin(3 * cycle + p))
                        card(-35 + (i % 2 == 0 ? 0 : 6), y, w, 3.1, 1.5, rows[i])
                    }
                    path(
                        "M 18 -26 L 12 -20 L 18 -14 M 30 -26 L 36 -20 L 30 -14 M 27 -30 L 22 -11", nil, paper, 2.5)
                    card(-56, -4, 112, 9, 4, 0xd6e5ff, ink, 3)
                    card(-11, -2, 22, 3, 1, 0x839bea)
                case .tap:
                    card(-65, -17, 130, 20, 8, 0x8594b3, ink, 3)
                    for k in 0..<4 {
                        let px = -59 + CGFloat(k) * 30
                        let phase = k % 2 == 0 ? sin(12 * cycle) : -sin(12 * cycle)
                        let py = -29 + 7 * max(0, phase)
                        card(px, py, 27, 19, 5, k % 2 == 0 ? 0xffcf72 : 0xb0f1db, ink, 2.6)
                        card(px + 5, py + 4, 16, 3, 1.5, paper)
                        if phase > 0.5 { star(px + 13, py - 8, 4.3 * phase, fill: 0xffcc53) }
                    }
                case .note:
                    group(angle: -0.08) {
                        card(-45, -47, 90, 52, 5, 0xe7a960, ink, 3)
                        card(-40, -48, 80, 48, 4, paper, ink, 2.3)
                        for i in 0..<6 { card(-32 + CGFloat(i) * 12, -52, 4, 10, 2, 0x7494ae, ink, 1.3) }
                        for i in 0..<4 {
                            let y = -36 + CGFloat(i) * 8
                            let stroke = ease(((u * 3).truncatingRemainder(dividingBy: 1) * 4 - CGFloat(i)) / 0.73)
                            card(-33, y, 5, 4, 2, accent)
                            if stroke > 0.01 { card(-24, y, 46 * stroke, 3, 1.5, 0x6d879c) }
                        }
                        let tip = penPosition(u)
                        group(x: tip.x, y: tip.y, angle: 0.83 + 0.08 * sin(24 * cycle)) {
                            path("M -5 -10 L -5 -50 L 5 -50 L 5 -10 L 0 0 Z", 0xffd061, ink, 2.4)
                            path("M -5 -10 L 5 -10 L 0 0 Z", paper, ink, 1.6)
                            card(-5, -54, 10, 9, 3, 0xf98785, ink, 2.2)
                            oval(0, -2, 1.8, 2.4, ink)
                        }
                    }
                case .file:
                    let progress = (u * 4).truncatingRemainder(dividingBy: 1)
                    let sign: CGFloat = Int(u * 4) % 2 == 0 ? -1 : 1
                    card(-43, -42, 40, 15, 5, 0xffb556, ink)
                    card(-43, -36, 86, 38, 5, 0xffb556, ink)
                    appear(
                        sign * 53 * (1 - ease(progress)), -38 - 23 * sin(progress * CGFloat.pi) + 23 * progress,
                        hold(progress, 0, 1, 0.16), sign * 0.48 * (1 - progress)
                    ) {
                        card(-22, -15, 44, 30, 4, paper, ink)
                        path("M -20 -12 L 0 1 L 20 -12", nil, ink, 2.1)
                        oval(0, 1, 4, 4, accent, ink, 1.6)
                    }
                    path("M -42 3 L -49 -25 Q -50 -31 -43 -31 L 43 -31 Q 50 -31 49 -25 L 42 3 Z", 0xffd369, ink, 3)
                    card(-19, -24, 38, 18, 5, paper, ink, 2.3)
                    path("M -8 -15 L -2 -10 L 8 -20", nil, 0x298979, 3.3)
                default: break
                }
            }
            if action == .code {
                appear(161, 39, hold(u, 0.56, 0.78, 0.07)) {
                    oval(0, 0, 15, 15, 0xa3f1c2, ink, 2.8)
                    path("M -8 0 L -2 6 L 8 -6", nil, ink, 3.3)
                }
            }
        case .think:
            let appearTime = hold(s, 0.05, 8.92, 0.42)
            let idea = rise(s, 6.0, 6.43)
            appear(162, 35 + 3 * sin(3 * cycle), appearTime) {
                oval(-28, 27, 3.6, 3.6, paper, ink, 2)
                oval(-19, 19, 5.6, 5.6, paper, ink, 2.1)
                oval(0, 0, 24, 20, paper, ink, 2.8)
                for i in 0..<3 {
                    let r = (1 - idea) * (3.1 + 1.45 * sin(6 * cycle - CGFloat(i) * 1.2))
                    if r > 0.1 { oval(CGFloat(i - 1) * 11, 0, r, r, ink) }
                }
                appear(0, 0, idea) {
                    oval(0, -3, 10, 10, 0xffd65f, ink, 2.5)
                    card(-5, 5, 10, 7, 2, 0x86b2d0, ink, 2.3)
                    oval(-4, -6, 2, 3, paper)
                    for sign in [CGFloat(-1), 1] { star(sign * 23, -14, 5 + sin(9 * cycle)) }
                }
            }
        case .pace:
            appear(
                161, 34 + 3 * sin(4 * cycle), hold(u, 0, 1, 0.045) * (0.9 + 0.07 * sin(5 * cycle)),
                0.12 * sin(3 * cycle)
            ) { question() }
        case .joy, .hop:
            let start: CGFloat = action == .joy ? 0.42 : 0.18
            let life: CGFloat = action == .joy ? 3.7 : 1.19
            for k in 0..<(action == .joy ? 12 : 5) {
                let z = CGFloat(k)
                let p = (s - start - 0.055 * CGFloat(k % 4)) / life
                let sign: CGFloat = k % 2 == 0 ? 1 : -1
                let size = hold(p, 0, 1, 0.16) * (0.9 + 0.14 * sin(p * 13 + z))
                let x = 95 + sign * (70 + 12 * sin(4 * p + z * 2.5))
                let y = 59 + CGFloat(k % 3) * 28 - 38 * sin(CGFloat.pi * p) + 44 * p * p
                appear(x, y, size, 0.28 * sin(cycle * 5 + z)) {
                    if action == .hop {
                        path("M 0 10 C -26 -5 -8 -18 0 -8 C 8 -18 26 -5 0 10 Z", 0xff8499, ink, 2.2)
                        oval(-6, -5, 2, 2, paper)
                    } else if k % 3 == 1 {
                        card(-2, -5, 5, 11, 2, accent, ink, 1.4)
                    } else {
                        star(0, 0, k % 2 == 1 ? 7 : 9, fill: k % 4 < 2 ? 0xffce63 : accent)
                    }
                }
            }
        case .oops:
            appear(159, 32, hold(s, 0.14, 2.23, 0.25), -0.10) {
                oval(0, 0, 16, 16, 0xff8883, ink, 2.7)
                path("M 0 -9 L 0 1", nil, paper, 4.2)
                oval(0, 8, 2.3, 2.3, paper)
            }
            for i in 0..<2 {
                let p = (s - 1.0 - 1.35 * CGFloat(i)) / 1.64
                appear(144 + 3 * sin(4 * cycle), 72 + 41 * p * p, hold(p, 0, 1, 0.23)) {
                    path("M 0 -12 C 2 -6 9 1 8 6 C 7 15 -8 14 -8 5 Q -7 0 0 -12 Z", 0x85d9ff, ink, 2.5)
                    oval(-3, 4, 2, 3, 0xffffff)
                }
            }
        case .wave:
            appear(166, 65, hold(u, 0.15, 0.88, 0.2), sin(3 * cycle) * 0.23) {
                path("M -3 -1 L 4 -12 M 2 5 L 16 1 M 3 12 L 11 16", nil, ink, 3.6)
            }
        case .dream:
            for k in 0..<3 {
                let f = (u * 3 + CGFloat(k) / 3).truncatingRemainder(dividingBy: 1)
                appear(135 + f * 35, 70 - 56 * f, hold(f, 0, 1, 0.18) * (0.54 + 0.52 * f), 0.18 * sin(f * tau)) {
                    path("M -7 -8 L 7 -8 L -7 8 L 7 8", nil, ink, 4.5)
                }
            }
        case .lift:
            for sign in [CGFloat(-1), 1] {
                appear(95 + sign * 72, 48 + 4 * sin(4 * cycle), 0.8 + 0.16 * cos(6 * cycle), 0.21 * sign) {
                    path("M 0 0 Q 5 -9 0 -17 M 9 1 Q 14 -11 9 -22", nil, ink, 2.7)
                }
            }
        case .breathe: break
        }
    }
}

struct RenderError: LocalizedError {
    let errorDescription: String?
    init(_ reason: String) { errorDescription = reason }
}

private typealias DrawFrame = (CGContext, Action, Int) -> Void

private enum AnimationSource {
    case frames(DrawFrame)
    case movies(URL)
}

private func renderer(for role: BundledRole, resources: URL) throws -> AnimationSource {
    switch role {
    case .gemini:
        let stage = try GeminiStage(resources.appendingPathComponent("Gemini"))
        return .frames(stage.draw)
    case .fish:
        return .movies(resources.appendingPathComponent("Fish"))
    case .orange, .mint:
        return .frames { Brush($0, role == .mint, 0, 0).perform($1, frame: $2) }
    case .luna:
        return .frames { Brush($0, false, 0, 0, lineColor: 0x29244d).performLuna($1, frame: $2) }
    case .jelly:
        return .frames { Brush($0, false, 0, 0, lineColor: 0x231936).performJelly($1, frame: $2) }
    }
}

private func encode(_ action: Action, draw: DrawFrame, bitRate: Int, to url: URL) throws {
    let width = 768, height = 432
    let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
    let settings: [String: Any] = [
        AVVideoCodecKey: AVVideoCodecType.hevcWithAlpha,
        AVVideoWidthKey: width, AVVideoHeightKey: height,
        AVVideoCompressionPropertiesKey: [
            AVVideoAverageBitRateKey: bitRate, AVVideoAllowFrameReorderingKey: false,
        ],
    ]
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(
        assetWriterInput: input,
        sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
        ])
    guard writer.canAdd(input) else { throw RenderError("此设备无法编码带透明通道的 HEVC 视频") }
    writer.add(input)
    guard writer.startWriting() else { throw writer.error ?? RenderError("无法创建视频") }
    writer.startSession(atSourceTime: .zero)
    guard let pool = adaptor.pixelBufferPool else { throw RenderError("无法创建像素缓冲池") }
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let flags = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
    func time(_ frame: Int) -> CMTime { CMTime(value: Int64(frame), timescale: 24) }
    for i in 0..<action.frames {
        let deadline = DispatchTime.now() + 30
        while !input.isReadyForMoreMediaData {
            guard writer.status == .writing, DispatchTime.now() < deadline else {
                throw writer.error ?? RenderError("等候编码器超时")
            }
            Thread.sleep(forTimeInterval: 0.001)
        }
        try autoreleasepool {
            var buffer: CVPixelBuffer?
            guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess,
                let buffer, CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess
            else {
                throw RenderError("无法分配视频帧")
            }
            do {
                defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
                guard
                    let c = CGContext(
                        data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height,
                        bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                        space: space, bitmapInfo: flags)
                else { throw RenderError("无法创建画布") }
                c.clear(CGRect(x: 0, y: 0, width: width, height: height))
                c.translateBy(x: CGFloat(width - height) / 2, y: CGFloat(height))
                c.scaleBy(x: 2, y: -2)
                c.setLineCap(.round)
                c.setLineJoin(.round)
                draw(c, action, i)
            }
            guard adaptor.append(buffer, withPresentationTime: time(i)) else {
                throw writer.error ?? RenderError("写入第 \(i) 帧失败")
            }
        }
    }
    writer.endSession(atSourceTime: time(action.frames))
    input.markAsFinished()
    let done = DispatchSemaphore(value: 0)
    writer.finishWriting { done.signal() }
    guard done.wait(timeout: .now() + 60) == .success, writer.status == .completed else {
        throw writer.error ?? RenderError("视频未能写入完成")
    }
}

func renderCompanions() throws {
    let args = CommandLine.arguments
    guard (3...4).contains(args.count) else { throw RenderError("需要指定输出目录，可选一个角色名") }
    let target = URL(fileURLWithPath: args[1], isDirectory: true)
    let roles = BundledRole.allCases.filter { args.count == 3 || $0.name == args[3] }
    guard !roles.isEmpty else {
        throw RenderError("未知角色，请选择 " + BundledRole.allCases.map(\.name).joined(separator: "、"))
    }
    for role in roles {
        let source = try renderer(for: role, resources: URL(fileURLWithPath: args[2], isDirectory: true))
        let bitRate = role == .gemini ? 4_200_000 : 2_000_000
        let name = role.name
        let folder = target.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for action in Action.allCases {
            let file = folder.appendingPathComponent(action.rawValue + ".mov")
            print("制作 \(name) / \(file.lastPathComponent)")
            fflush(stdout)
            do {
                switch source {
                case .frames(let draw):
                    try encode(action, draw: draw, bitRate: bitRate, to: file)
                case .movies(let folder):
                    try FileManager.default.copyItem(
                        at: folder.appendingPathComponent(file.lastPathComponent), to: file)
                }
            } catch {
                throw RenderError("\(file.path)  \(error.localizedDescription)")
            }
        }
    }
}
