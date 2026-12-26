#if DEBUG
    import AppKit
    import PetBellCore
    import SwiftUI

    extension QA {
        /// Render native notification views with entirely fictional titles. No agent or notification is started.
        static func icons(_ dir: URL) async {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            func example(_ sources: [Source], phase: Phase, title: String, detail: String = "") -> PetModel {
                let model = PetModel(preview: true)
                model.sounds = false
                model.messages = false
                model.quiet = false
                model.expanded = true
                for (i, source) in sources.enumerated() {
                    let signal = Signal(source, "demo\(i)", phase, label: title, detail: detail)
                    model.announce(Row(signal: signal, serial: i + 1))
                }
                return model
            }
            let sets = [
                example([.openDesign], phase: .waiting, title: "选择海报配色", detail: "等你回答"),
                example([.codex], phase: .completed, title: "添加编辑器快捷键"),
                example([.t3], phase: .failed, title: "构建测试"),
                example([.orca], phase: .completed, title: "检查构建产物"),
                example([.claude], phase: .waiting, title: "更新发布说明"),
                example([.t3, .openDesign], phase: .completed, title: "设计预览"),
            ]
            let all =
                [example([.orca, .orca], phase: .completed, title: "单一来源")]
                + (3...5).map { example(Array(Source.allCases.prefix($0)), phase: .completed, title: "合并提醒") }
            func bubble(_ model: PetModel) -> some View {
                BalloonView(model: model, pointer: 125, above: true)
            }
            let board = VStack(spacing: -6) {
                ForEach(0..<3, id: \.self) { n in
                    HStack(spacing: 0) {
                        bubble(sets[2 * n])
                        bubble(sets[2 * n + 1])
                    }
                }
            }.padding(6).background(Color.paper, in: RoundedRectangle(cornerRadius: 24))
            for dark in [false, true] {
                await snapshot(
                    board, size: NSSize(width: 558, height: 282),
                    file: dir.appendingPathComponent(dark ? "reminders-dark.png" : "reminders.png"), dark: dark)
            }
            await snapshot(
                VStack(spacing: 0) { ForEach(all.indices, id: \.self) { bubble(all[$0]) } },
                size: NSSize(width: 273, height: 376), file: dir.appendingPathComponent("combined.png"))
            var report = [String]()
            for source in Source.allCases {
                guard let data = SourceIcons.shared.thumbnail(source),
                    let bitmap = NSBitmapImageRep(data: data)
                else {
                    report.append("\(source.rawValue) fallback")
                    continue
                }
                let note = Balloon(title: "示例", sub: "测试", phase: .completed, source: source)
                let reminder = SystemReminder(
                    id: UUID().uuidString, note: note, row: nil, thumbnail: data, directory: dir)
                var verified = false
                try? await reminder.deliver(ifCurrent: { true }) { request in
                    if let attachment = request.content.attachments.first {
                        verified = (try? Data(contentsOf: attachment.url)) == data
                    }
                }
                report.append(
                    "\(source.rawValue) \(bitmap.pixelsWide)x\(bitmap.pixelsHigh) bytes=\(data.count) attachment=\(verified)"
                )
            }
            try? report.joined(separator: "\n").write(
                to: dir.appendingPathComponent("icons.log"), atomically: true, encoding: .utf8)
            for model in sets + all { model.stop() }
        }
    }
#endif
