import PetBellCore
import SwiftUI

private struct Pointer: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: 0, y: 0))
        path.addCurve(
            to: CGPoint(x: rect.midX, y: rect.maxY), control1: CGPoint(x: 4, y: 0),
            control2: CGPoint(x: rect.midX - 3, y: rect.maxY))
        path.addCurve(
            to: CGPoint(x: rect.width, y: 0), control1: CGPoint(x: rect.midX + 3, y: rect.maxY),
            control2: CGPoint(x: rect.width - 4, y: 0))
        return path
    }
}
struct BalloonView: View {
    @ObservedObject var model: PetModel
    var pointer: CGFloat
    var above: Bool
    var body: some View {
        if let b = model.balloon {
            let tint: Color = b.phase == .idle ? .cornflower : b.phase.tint
            ZStack(alignment: .topLeading) {
                HStack(spacing: 4) {
                    Button {
                        if b.demo {
                            model.hideCurrent(ack: true)
                        } else if let app = b.source {
                            model.returnTo(app, target: b.target, noticeID: b.noticeID)
                        } else {
                            model.hideCurrent()
                            model.page = .activity
                            model.openPanel?()
                        }
                    } label: {
                        ReminderLabel(b: b)
                    }.buttonStyle(.plain).help(b.demo ? "收起示例" : b.source == nil ? "查看动态" : b.spokenSummary)
                        .accessibilityLabel(b.spokenSummary)
                    ToolButton(icon: "xmark", hint: "收起提醒", side: 21) { model.hideCurrent(ack: true) }
                }
                .padding(.leading, 12).padding(.trailing, 8).frame(
                    width: b.size.width - 24, height: b.size.height - 32
                )
                .background(Color.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(
                        tint.opacity(0.17), lineWidth: 0.8)
                )
                .offset(y: above ? 0 : 8)
                Pointer().fill(Color.surface).frame(width: 22, height: 9)
                    .rotationEffect(.degrees(above ? 0 : 180)).offset(
                        x: pointer - 11, y: above ? b.size.height - 33 : 0)
            }.frame(width: b.size.width - 24, height: b.size.height - 24, alignment: .topLeading)
                .shadow(color: Color.black.opacity(0.13), radius: 7, y: 3)
                .frame(width: b.size.width, height: b.size.height)
        }
    }
}

/// The application is the primary visual cue. A small symbol still distinguishes outcome without relying on color.
private struct ReminderGlyph: View {
    let sources: [Source]
    let phase: Phase

    private var badgeColor: Color {
        switch phase {
        case .waiting: return .dynamic(0xc0670a, 0xc56a0b)
        case .completed: return .dynamic(0x06816b, 0x087a69)
        case .failed: return .dynamic(0xcc4050, 0xc73c4b)
        default: return .dynamic(0x55647d, 0x52607a)
        }
    }
    private var badge: some View {
        Image(systemName: phase == .waiting ? "questionmark" : phase.symbol)
            .font(.system(size: 9, weight: .bold))
            .foregroundStyle(.white).frame(width: 15, height: 15)
            .background(badgeColor, in: Circle())
            .overlay(Circle().stroke(Color.surface, lineWidth: 1.6))
            .accessibilityHidden(true)
    }

    var body: some View {
        if sources.count == 1, let source = sources.first {
            PlatformGlyph(source: source, side: 38)
                .overlay(alignment: .bottomTrailing) { badge.offset(x: 2, y: 1) }
        } else if sources.count == 2 {
            ZStack {
                PlatformGlyph(source: sources[1], side: 27).offset(x: -8, y: -7)
                PlatformGlyph(source: sources[0], side: 27)
                    .background(Color.surface, in: RoundedRectangle(cornerRadius: 8))
                    .offset(x: 8, y: 7)
            }.frame(width: 43, height: 41)
        } else if !sources.isEmpty {
            let columns = sources.count > 4 ? 3 : 2
            let side: CGFloat = columns == 3 ? 18 : 21
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    ForEach(sources.prefix(columns)) { PlatformGlyph(source: $0, side: side) }
                }
                HStack(spacing: 0) {
                    ForEach(sources.dropFirst(columns)) { PlatformGlyph(source: $0, side: side) }
                }
            }
        } else {
            Image(systemName: phase.symbol).font(.system(size: 16, weight: .bold))
                .foregroundStyle(phase.tint).frame(width: 35, height: 35)
                .background(phase.tint.opacity(0.11), in: Circle())
        }
    }
}

private extension Balloon {
    var spokenSummary: String {
        guard iconSources.count > 2 else { return [title, sub, project].compactMap { $0 }.joined(separator: "，") }
        let names = iconSources.map(\.name).joined(separator: "、")
        return title + "，" + names + "，查看动态"
    }
}
private struct ReminderLabel: View {
    let b: Balloon
    var body: some View {
        let subtitleScale: CGFloat = b.iconSources.count == 2 ? 0.88 : 1
        HStack(spacing: 10) {
            ReminderGlyph(sources: b.iconSources, phase: b.phase)
            VStack(alignment: .leading, spacing: b.project == nil ? 4 : 3) {
                Text(b.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.ink)
                    .minimumScaleFactor(0.85)
                Text(b.sub).font(
                    .system(
                        size: b.project == nil ? 11.5 : 12.5,
                        weight: b.project == nil ? .regular : .medium)
                )
                .foregroundStyle(b.project == nil ? Color.mutedInk : Color.ink)
                .minimumScaleFactor(subtitleScale).truncationMode(.middle)
                if let project = b.project {
                    Text(project).font(.system(size: 11)).foregroundStyle(Color.mutedInk).truncationMode(.middle)
                }
            }.lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
        }.frame(maxHeight: .infinity).contentShape(Rectangle())
    }
}
