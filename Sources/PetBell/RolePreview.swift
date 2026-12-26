#if DEBUG
    import AppKit
    import SwiftUI
    import PetBellCore

    extension QA {
        /// Isolated preview, with no access to the user's reminder history or their actual wardrobe.
        static func roles(_ dir: URL, example: URL) async {
            let fm = FileManager.default
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let home = Home(root: dir.appendingPathComponent(UUID().uuidString), env: [:])
            defer { try? fm.removeItem(at: home.root) }
            let box = Wardrobe(home, media: nil, defaults: nil)
            var report: [String] = []
            box.use("orange")
            box.select("orange")
            box.pose = .waiting
            await snapshot(
                CharacterLibrary(wardrobe: box), size: CharacterLibrary.size,
                file: dir.appendingPathComponent("library.png"))
            await box.add([example])
            if let issue = box.issue {
                report.append("importFailed \(issue)")
                box.issue = nil
            }
            if box.selected.owned { box.rename(box.selected, to: "薄荷啾") }
            report.append(
                "roles \(box.roles.map(\.name)) selected \(box.selected.name) poses \(box.selected.count)")
            box.pose = .busy
            await snapshot(
                CharacterLibrary(wardrobe: box), size: CharacterLibrary.minimum,
                file: dir.appendingPathComponent("small.png"), dark: true)
            box.pose = .cheering
            await snapshot(
                CharacterLibrary(wardrobe: box), size: CharacterLibrary.size,
                file: dir.appendingPathComponent("example.png"))
            await box.add([example.appendingPathComponent("resting.png")])
            if let issue = box.issue {
                report.append("fileFailed \(issue)")
                box.issue = nil
            }
            if box.selected.owned { box.rename(box.selected, to: "薄荷啾 · 单文件示例") }
            box.pose = .waiting
            await snapshot(
                CharacterLibrary(wardrobe: box), size: CharacterLibrary.size,
                file: dir.appendingPathComponent("single.png"))
            box.toggleFrame(box.selected)
            await snapshot(
                CharacterLibrary(wardrobe: box), size: CharacterLibrary.size,
                file: dir.appendingPathComponent("circle.png"))
            let video = MediaView(frame: NSRect(x: 0, y: 0, width: 192, height: 208))
            var fallback = false
            video.onFallback = { fallback = $0 }
            for item in box.roles where item.id != "fallback" {
                for pose in PetPose.allCases {
                    video.set(pose, role: item)
                    try? await Task.sleep(nanoseconds: 460_000_000)
                    report.append("\(item.name) \(pose.rawValue) fallback=\(fallback) \(video.diagnostics)")
                }
            }
            for _ in 0..<20 {
                for item in box.roles { video.set(.busy, role: item) }
            }
            video.set(.resting, role: box.active, conserve: true)
            try? await Task.sleep(nanoseconds: 600_000_000)
            report.append("afterRapidSwitch \(box.active.name) \(video.diagnostics)")
            video.suspend()

            // Reuse the production overlay with an isolated settings domain and no providers.
            let demo = PetModel(home: home, preview: true)
            demo.sounds = false
            demo.messages = false
            demo.petVisible = true
            await demo.wardrobe.add([example])
            demo.wardrobe.use(demo.wardrobe.selectedID)
            let desktop = Desktop(demo)
            desktop.reset()
            for phase in [Phase.waiting, .completed] {
                demo.test(phase)
                try? await Task.sleep(nanoseconds: 320_000_000)
                let check = desktop.verificationState
                let state = "role=\(demo.wardrobe.active.name) event=\(phase.rawValue) pose=\(demo.pose.rawValue)"
                let panel =
                    "shown=\(check.visible) onScreen=\(check.anchored) nonActivating=\(check.nonActivating)"
                report.append("\(state) \(panel) \(desktop.surface.diagnostics)")
                if phase == .waiting {
                    let alert = demo.balloon?.id
                    demo.wardrobe.use("orange")
                    try? await Task.sleep(nanoseconds: 220_000_000)
                    report.append(
                        "switchWhileWaiting preserved=\(alert != nil && alert == demo.balloon?.id) pose=\(demo.pose.rawValue) \(desktop.surface.diagnostics)"
                    )
                    demo.wardrobe.use(demo.wardrobe.selectedID)
                }
                demo.hideCurrent(ack: true)
            }
            demo.petVisible = false
            desktop.shutdown()
            try? report.joined(separator: "\n").write(
                to: dir.appendingPathComponent("library.log"), atomically: true, encoding: .utf8)
        }
    }
#endif
