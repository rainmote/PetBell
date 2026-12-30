import PetBellCore
import SwiftUI

extension Color {
    static func dynamic(_ rgb: UInt32, _ dark: UInt32) -> Color {
        func make(_ value: UInt32) -> NSColor {
            NSColor(
                srgbRed: Double((value >> 16) & 255) / 255, green: Double((value >> 8) & 255) / 255,
                blue: Double(value & 255) / 255, alpha: 1)
        }
        return Color(
            nsColor: NSColor(name: nil) { appearance in
                make(appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : rgb)
            })
    }
    static let ink = dynamic(0x1d2b48, 0xedf1fc)
    static let mutedInk = dynamic(0x63738b, 0xa7b3cc)
    static let cornflower = dynamic(0x345eda, 0x99b6ff)
    static let ocean = dynamic(0x2451c7, 0x9fbfff)
    static let tealShade = dynamic(0x0b866e, 0x69dfbe)
    static let honey = dynamic(0xac5708, 0xffbe70)
    static let roseShade = dynamic(0xc14953, 0xff92a2)
    static let paper = dynamic(0xf8fafe, 0x1d2230)
    static let surface = dynamic(0xffffff, 0x282f40)
    static let stroke = dynamic(0xe1e7f2, 0x373f53)
    static let cloud = dynamic(0xe7f0ff, 0x293957)
}
extension Phase {
    var tint: Color {
        switch self {
        case .waiting: return .honey
        case .working: return .cornflower
        case .failed: return .roseShade
        case .completed, .ended: return .tealShade
        default: return .mutedInk
        }
    }
    var symbol: String {
        switch self {
        case .waiting: return "hand.raised.fill"
        case .working: return "ellipsis"
        case .failed: return "exclamationmark.triangle.fill"
        case .completed: return "checkmark"
        case .ended: return "flag.fill"
        case .cancelled: return "stop.fill"
        case .idle: return "bell.fill"
        }
    }
}
extension Source {
    var mark: String {
        switch self {
        case .t3: return "terminal"
        case .codex: return "chevron.left.forwardslash.chevron.right"
        case .orca: return "water.waves"
        case .alma: return "bubble.left.and.bubble.right"
        case .openDesign: return "pencil.and.outline"
        case .claude: return "sun.max.fill"
        case .gemini: return "sparkle"
        case .antigravity: return "arrow.up.circle.fill"
        }
    }
    var tint: Color {
        switch self {
        case .t3: return .dynamic(0xa03b82, 0xff9bce)
        case .codex: return .ocean
        case .orca: return .dynamic(0x047ca7, 0x62d8ff)
        case .alma: return .dynamic(0x6144bc, 0xc4afff)
        case .openDesign: return .dynamic(0x6852bb, 0xc4acff)
        case .claude: return .dynamic(0xbf5c2a, 0xffa373)
        case .gemini: return .dynamic(0x315bd5, 0x96b9ff)
        case .antigravity: return .dynamic(0x14764b, 0x75dba6)
        }
    }
}
struct ToolButton: View {
    let icon: String
    let hint: String
    var tint = Color.mutedInk
    var side: CGFloat = 29
    let action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: side / 2.12, weight: .medium))
                .foregroundStyle(tint).frame(width: side, height: side)
                .background(hover ? tint.opacity(0.115) : .clear, in: RoundedRectangle(cornerRadius: 8))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).onHover { hover = $0 }.help(hint).accessibilityLabel(hint)
    }
}

struct ChipButtonStyle: ButtonStyle {
    var tint: Color = .cornflower
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 12, weight: .medium))
            .foregroundStyle(tint)
            .padding(.horizontal, 10).frame(height: 28)
            .background(
                tint.opacity(configuration.isPressed ? 0.19 : 0.095),
                in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}
struct BellMark: View {
    var side: CGFloat = 34
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: side * 0.31, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [
                            Color(red: 0.39, green: 0.60, blue: 1), Color(red: 0.17, green: 0.31, blue: 0.79),
                        ], startPoint: .topLeading, endPoint: .bottomTrailing))
            Image(systemName: "bell.fill").font(.system(size: side * 0.53, weight: .semibold)).foregroundStyle(
                .white
            )
            .rotationEffect(.degrees(-10)).offset(x: -side * 0.035, y: side * 0.025)
            Image(systemName: "sparkle").font(.system(size: side * 0.29, weight: .bold)).foregroundStyle(
                Color(red: 1, green: 0.85, blue: 0.43)
            )
            .offset(x: side * 0.25, y: -side * 0.23)
        }.frame(width: side, height: side)
    }
}
struct SectionHead: View {
    let title: String
    var count: Int? = nil
    var body: some View {
        HStack(spacing: 6) {
            Text(title).font(.system(size: 12, weight: .semibold))
            if let count {
                Text(String(count)).font(.system(size: 11, weight: .semibold, design: .rounded)).padding(
                    .horizontal, 6
                )
                .padding(.vertical, 1).background(Color.mutedInk.opacity(0.1), in: Capsule())
            }
        }.foregroundStyle(Color.mutedInk)
    }
}
struct Tile: ViewModifier {
    var radius: CGFloat = 14
    func body(content: Content) -> some View {
        content.background(Color.surface, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous).stroke(Color.stroke, lineWidth: 0.8))
    }
}

struct PetSwitch: ToggleStyle {
    var compact = false
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 6) {
            if !compact { configuration.label.accessibilityHidden(true) }
            Button {
                configuration.isOn.toggle()
            } label: {
                Capsule().fill(configuration.isOn ? Color.cornflower : Color.mutedInk.opacity(0.28))
                    .frame(width: 32, height: 18)
                    .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                        Circle().fill(Color.white).frame(width: 14, height: 14)
                            .shadow(color: .black.opacity(0.16), radius: 1, y: 1).padding(2)
                    }
                    .animation(.easeOut(duration: 0.15), value: configuration.isOn)
            }.buttonStyle(.plain).accessibilityRepresentation {
                Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.switch)
            }.accessibilityValue(configuration.isOn ? "开" : "关")
        }
    }
}

struct SizeControl: View {
    @Binding var size: Double
    var body: some View {
        GeometryReader { proxy in
            let width = max(1, proxy.size.width - 16)
            let progress = min(1, max(0, (size - 98) / 170))
            ZStack(alignment: .leading) {
                Capsule().fill(Color.mutedInk.opacity(0.2)).frame(height: 4)
                Capsule().fill(Color.cornflower).frame(width: progress * width + 8, height: 4)
                Circle().fill(Color.white).frame(width: 16, height: 16)
                    .overlay(Circle().stroke(Color.cornflower, lineWidth: 2))
                    .shadow(color: Color.black.opacity(0.12), radius: 1.6, y: 1)
                    .offset(x: width * progress)
            }.frame(height: 20).contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0).onChanged { value in
                        size = round(98 + 170 * min(1, max(0, (value.location.x - 8) / width)))
                    })
        }.frame(height: 20)
            .accessibilityElement().accessibilityLabel("桌宠大小").accessibilityValue("\(Int(size)) 点")
            .accessibilityAdjustableAction { direction in
                size = min(268, max(98, size + (direction == .increment ? 6 : -6)))
            }
    }
}
