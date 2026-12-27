#if DEBUG
    import AppKit
    import PetBellCore
    import SwiftUI

    extension QA {
        static func glance(_ dir: URL) async {
            let fm = FileManager.default
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let testHome = Home(root: dir.appendingPathComponent(UUID().uuidString), env: [:])
            defer { try? fm.removeItem(at: testHome.root) }
            let model = PetModel(home: testHome, preview: true)
            model.wardrobe.use("orange")
            model.enabled = Set(Source.allCases)
            model.setupPending = false
            model.sounds = false
            model.expanded = true
            model.showConversationNames = true
            model.hoverEnabled = true
            model.quiet = false
            let appearance = GlancePanel(model: model)
            func take(_ file: String, dark: Bool = false) async {
                await snapshot(
                    appearance, size: GlancePanel.size(for: model.glance()),
                    file: dir.appendingPathComponent(file + ".png"), dark: dark)
            }
            await take("empty")
            let now = Date()
            model.accept([
                Signal(
                    .openDesign, "design", .waiting, run: "design", label: "品牌手册", conversation: "选择首页配色",
                    at: now.addingTimeInterval(-60), baseline: true, detail: "等你回答"),
                Signal(
                    .codex, "code", .working, run: "code", label: "NoteKit", conversation: "给编辑器添加快捷键",
                    at: now.addingTimeInterval(-162),
                    baseline: true),
                Signal(
                    .t3, "t3", .working, run: "t3", label: "NoteKit", conversation: "整理发布说明",
                    at: now.addingTimeInterval(-588),
                    baseline: true),
            ])
            for (source, title, age) in [
                (Source.orca, "检查构建产物", 610.0), (.claude, "修复登录页布局", 1320.0), (.openDesign, "首页设计", 3740.0),
            ] {
                let event = Signal(
                    source, title, .completed, run: title, label: source == .orca ? "Codex · NoteKit" : "Studio",
                    conversation: title, at: now.addingTimeInterval(-age))
                model.record(Notice(Row(signal: event, serial: 100 + Int(age)), at: event.at))
            }
            await take("list")
            await snapshot(
                ControlPanel(model: model), size: ControlPanel.size,
                file: dir.appendingPathComponent("activity-with-names.png"))
            await snapshot(
                BalloonView(model: model, pointer: 150, above: true), size: model.balloon?.size ?? .zero,
                file: dir.appendingPathComponent("waiting-with-names.png"))
            await take("dark", dark: true)
            model.showConversationNames = false
            await take("project-only")
            model.showConversationNames = true
            model.expanded = false
            await take("private")
            model.expanded = true
            model.accept([
                Signal(
                    .codex, "long-name", .working, run: "long",
                    label: "Example workspace with a very long project name",
                    conversation: "这条很长的对话名称需要保留开头与结尾，鼠标停在该项时还可以查看完整标题", baseline: true)
            ])
            await take("long-name")
            model.accept([Signal(.codex, "long-name", .idle, baseline: true)])
            var report = [String]()
            let desktop = Desktop(model)
            desktop.reset()
            let start = ProcessInfo.processInfo.systemUptime
            let frame = desktop.glanceState.pet
            let center = NSPoint(x: frame.midX, y: frame.midY)
            let away = NSPoint(x: frame.minX - 1000, y: frame.minY - 1000)
            func pointer(_ p: NSPoint, _ dt: Double, _ title: String) {
                desktop.checkPointer(p, time: start + dt)
                let s = desktop.glanceState
                let onScreen = NSScreen.screens.contains { $0.visibleFrame.contains(s.frame) }
                report.append(
                    "\(title) visible=\(s.visible) nonKey=\(!s.key) onScreen=\(onScreen) unopened=\(model.glance().done.count) unread=\(model.unread.count)"
                )
            }
            pointer(away, 0, "outside")
            pointer(center, 0.1, "entry")
            pointer(center, 0.2, "brief")
            pointer(center, 0.45, "dwell")
            let panel = desktop.glanceState.frame
            let inside = NSPoint(x: panel.midX, y: panel.midY)
            let edge = panel.midX < center.x ? panel.maxX : panel.minX
            let gap = NSPoint(x: (center.x + edge) / 2, y: center.y)
            pointer(gap, 0.55, "bridge")
            pointer(inside, 1.05, "panel")
            pointer(away, 1.2, "grace")
            pointer(away, 1.85, "leave")
            model.setPanelVisible(true)
            report.append(
                "activity visible opened=\(model.recent.filter(\.opened).count) unopened=\(model.glance().done.count) unread=\(model.unread.count)"
            )
            model.setPanelVisible(false)
            if let first = model.glance().done.first {
                model.returnTo(first.row.source, target: first.row.id, noticeID: first.id)
            }
            report.append("row clicked unopened=\(model.glance().done.count) live=\(model.glance().live.count)")
            func tracking(_ title: String) {
                report.append(
                    "\(title) tracking=\(desktop.trackingMouse) ignoresClicks=\(desktop.ignoresClicks) glance=\(desktop.glanceState.visible)"
                )
            }
            desktop.checkPointer(away, time: start + 1.95)
            desktop.checkPointer(center, time: start + 2)
            desktop.checkPointer(center, time: start + 2.5)
            tracking("interactive")
            desktop.togglePassThrough()
            desktop.refresh()
            tracking("pass-through")
            model.petVisible = false
            model.petVisible = true
            tracking("shown-pass-through")
            desktop.togglePassThrough()
            desktop.checkPointer(center, time: start + 3)
            tracking("resumed")
            model.petVisible = false
            tracking("hidden")
            desktop.reset()
            tracking("reset")
            desktop.shutdown()
            tracking("shutdown")
            model.petVisible = false
            for number in 1...15 {
                let event = Signal(
                    .openDesign, String(number), .completed, run: String(number), label: "设计稿 \(number)",
                    at: now.addingTimeInterval(-Double(number) * 120))
                model.record(Notice(Row(signal: event, serial: 1000 + number), at: event.at))
            }
            await take("scroll")
            try? report.joined(separator: "\n").write(
                to: dir.appendingPathComponent("pointer.log"), atomically: true, encoding: .utf8)
        }
    }
#endif
