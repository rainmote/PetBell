#if DEBUG
    import AppKit
    import SwiftUI
    import AVFoundation
    import PetBellCore

    @MainActor enum QA {
        static func snapshot<V: View>(_ view: V, size: NSSize, file: URL, dark: Bool = false) async {
            let frame = NSRect(origin: .zero, size: size)
            let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.isOpaque = false
            window.backgroundColor = .clear
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            window.isReleasedWhenClosed = false
            let host = NSHostingView(rootView: view)
            host.frame = frame
            window.contentView = host
            window.setFrameOrigin(NSPoint(x: -3500, y: -3500))
            window.orderFrontRegardless()
            try? await Task.sleep(nanoseconds: 180_000_000)
            host.layoutSubtreeIfNeeded()
            host.displayIfNeeded()
            if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                host.cacheDisplay(in: host.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: file)
            }
            window.orderOut(nil)
        }
        static func run(_ dir: URL) async {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let model = PetModel(preview: true)
            model.enabled = Set(Source.allCases)
            model.messages = false
            model.quiet = false
            model.expanded = true
            model.showConversationNames = true
            let size = ControlPanel.size
            model.setupPending = true
            await snapshot(ControlPanel(model: model), size: size, file: dir.appendingPathComponent("setup.png"))
            model.setupPending = false
            await snapshot(ControlPanel(model: model), size: size, file: dir.appendingPathComponent("empty.png"))
            model.previewItems()
            for page in Page.allCases {
                model.page = page
                await snapshot(
                    ControlPanel(model: model), size: size,
                    file: dir.appendingPathComponent(page.rawValue + ".png"))
            }
            model.page = .settings
            model.panelHeight = 481
            await snapshot(
                ControlPanel(model: model), size: NSSize(width: size.width, height: model.panelHeight),
                file: dir.appendingPathComponent("compact.png"))
            model.panelHeight = size.height
            model.page = .activity
            await snapshot(
                ControlPanel(model: model), size: size, file: dir.appendingPathComponent("dark.png"), dark: true)
            await snapshot(
                BalloonView(model: model, pointer: 170, above: true), size: model.balloon?.size ?? .zero,
                file: dir.appendingPathComponent("balloon.png"))
            let view = MediaView(frame: NSRect(x: 0, y: 0, width: 180, height: 180))
            let w = NSWindow(contentRect: view.bounds, styleMask: .borderless, backing: .buffered, defer: false)
            w.isOpaque = false
            w.backgroundColor = .clear
            w.contentView = view
            w.setFrameOrigin(NSPoint(x: -3200, y: -3200))
            w.orderFrontRegardless()
            var report = [String]()
            for pose in [PetPose.resting, .busy, .waiting, .cheering, .upset, .dragging, .wave, .sleepy] {
                view.set(pose, role: model.wardrobe.active)
                try? await Task.sleep(nanoseconds: 480_000_000)
                report.append("\(pose.rawValue) \(view.diagnostics)")
            }
            if ProcessInfo.processInfo.environment["PETBELL_QA_LOOP"] == "1" {
                view.set(.busy, role: model.wardrobe.active)
                for _ in 0..<24 {
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                    report.append("continuous \(view.diagnostics)")
                }
            }
            view.set(.resting, role: model.wardrobe.active, conserve: true)
            try? await Task.sleep(nanoseconds: 550_000_000)
            report.append("conserveIdle \(view.diagnostics)")
            view.set(.busy, role: model.wardrobe.active, conserve: true)
            try? await Task.sleep(nanoseconds: 600_000_000)
            report.append("conserveWork \(view.diagnostics)")
            let broken = dir.appendingPathComponent("InvalidMovie")
            try? FileManager.default.createDirectory(at: broken, withIntermediateDirectories: true)
            try? Data("invalid".utf8).write(to: broken.appendingPathComponent("resting.mov"))
            var recovered = false
            view.onFallback = { recovered = $0 }
            view.set(.resting, media: broken, snapshot: true)
            try? await Task.sleep(nanoseconds: 500_000_000)
            report.append("corruptFallback recovered=\(recovered) \(view.diagnostics)")
            view.onFallback = nil
            // Check the very same NSPanel and timer used by the menu's "try" actions.
            view.suspend()
            w.orderOut(nil)
            let demo = PetModel(preview: true)
            demo.sounds = false
            demo.messages = false
            let desktop = Desktop(demo)
            desktop.reset()
            for phase in [Phase.waiting, .completed] {
                demo.test(phase)
                try? await Task.sleep(nanoseconds: 200_000_000)
                let state = desktop.verificationState
                report.append(
                    "panel \(phase.rawValue) shown=\(state.visible) onScreen=\(state.anchored) nonActivating=\(state.nonActivating) pose=\(demo.pose.rawValue)"
                )
                demo.hideCurrent(ack: true)
                report.append("panel dismissed=\(!desktop.verificationState.visible)")
            }
            demo.petVisible = false
            desktop.shutdown()
            try? report.joined(separator: "\n").write(
                to: dir.appendingPathComponent("video.log"), atomically: true, encoding: .utf8)
        }
    }
#endif
