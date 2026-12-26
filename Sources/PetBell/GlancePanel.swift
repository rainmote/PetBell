import PetBellCore
import SwiftUI

/// A non-key, read-only overview. Only the individual row button records a visit.
struct GlancePanel: View {
    @ObservedObject var model: PetModel
    static let width: CGFloat = 336
    static let rowHeight: CGFloat = 51
    static let groupHeight: CGFloat = 30
    static let maximum: CGFloat = 418
    static func size(for state: GlanceSnapshot) -> NSSize {
        let groups = (state.live.isEmpty ? 0 : 1) + (state.done.isEmpty ? 0 : 1)
        let rows = state.live.count + state.done.count
        let content = CGFloat(groups) * groupHeight + CGFloat(rows) * rowHeight
        return NSSize(width: width, height: state.empty ? 152 : min(maximum, 57 + content))
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 7) {
                Image(systemName: "list.bullet.rectangle").font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Color.ocean)
                Text("任务速览").font(.system(size: 14.5, weight: .bold))
                Spacer()
                Button {
                    model.showActivity?()
                } label: {
                    HStack(spacing: 3) {
                        Text("全部动态")
                        Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold))
                    }.font(.system(size: 11.5, weight: .medium)).foregroundStyle(Color.cornflower)
                        .padding(.vertical, 6).contentShape(Rectangle())
                }.buttonStyle(.plain)
                ToolButton(icon: "xmark", hint: "关闭速览", side: 23) { model.hideGlance?() }
            }.padding(.leading, 16).padding(.trailing, 10).frame(height: 46)
            Rectangle().fill(Color.stroke).frame(height: 1)
            TimelineView(.periodic(from: .now, by: 1)) { tick in
                let snapshot = model.glance(now: tick.date)
                if snapshot.empty {
                    VStack(spacing: 7) {
                        Image(systemName: "checkmark.circle").font(.system(size: 21, weight: .medium))
                            .foregroundStyle(Color.tealShade)
                        Text("暂无进行中的任务").font(.system(size: 13, weight: .medium))
                        Text("近 1 小时没有未点开的完成任务").font(.system(size: 11.5)).foregroundStyle(Color.mutedInk)
                    }.frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView(.vertical) {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            if !snapshot.live.isEmpty {
                                group("进行中", count: snapshot.live.count)
                                ForEach(snapshot.live) { row in
                                    GlanceLine(model: model, row: row, notice: nil, now: tick.date)
                                }
                            }
                            if !snapshot.done.isEmpty {
                                group("已完成", count: snapshot.done.count, hint: "近 1 小时 · 未点开")
                                ForEach(snapshot.done) { note in
                                    GlanceLine(model: model, row: note.row, notice: note, now: tick.date)
                                }
                            }
                        }.padding(.horizontal, 8)
                    }.scrollBounceBehavior(.basedOnSize)
                }
            }.padding(.bottom, 10)
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .foregroundStyle(Color.ink)
            .background(Color.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color.stroke, lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
    private func group(_ label: String, count: Int, hint: String? = nil) -> some View {
        HStack(spacing: 5) {
            Text(label).font(.system(size: 11.8, weight: .semibold))
            Text("\(count)").font(.system(size: 11.5, weight: .semibold, design: .rounded)).monospacedDigit()
            Spacer()
            if let hint { Text(hint).font(.system(size: 11)) }
        }.foregroundStyle(Color.mutedInk).padding(.horizontal, 9).padding(.top, 4).frame(height: Self.groupHeight)
    }
}

private struct GlanceLine: View {
    @ObservedObject var model: PetModel
    let row: Row
    let notice: Notice?
    let now: Date
    @State private var hovered = false
    private var names: TaskNames { model.names(row) }
    private var subtitle: String {
        if let project = names.project { return row.source.name + " · " + project }
        let phase = row.phase == .waiting ? model.caption(row) : row.phase == .working ? "运行中" : "已完成"
        return (names.primary == nil ? "" : row.source.name + " · ") + phase
    }
    private var timeText: String {
        if let notice {
            let elapsed = max(0, Int(now.timeIntervalSince(notice.at)))
            if elapsed < 60 { return "刚刚" }
            return "\(elapsed/60) 分钟前"
        }
        if row.phase == .waiting { return names.project == nil ? "待处理" : model.caption(row) }
        let elapsed = max(0, Int(now.timeIntervalSince(row.at)))
        if elapsed < 60 { return "刚刚" }
        if elapsed < 3600 { return "\(elapsed/60) 分钟" }
        return "\(elapsed/3600) 小时"
    }
    var body: some View {
        Button {
            model.returnTo(row.source, target: row.serial < 0 ? nil : row.id, noticeID: notice?.id)
        } label: {
            HStack(spacing: 10) {
                PlatformGlyph(source: row.source, side: 30)
                VStack(alignment: .leading, spacing: 4) {
                    Text(names.title).font(.system(size: 12.9, weight: .semibold))
                        .lineLimit(1).truncationMode(.middle)
                    HStack(spacing: 4) {
                        Image(
                            systemName: row.phase == .working
                                ? "circle.fill" : row.phase == .waiting ? "hand.raised.fill" : "checkmark"
                        )
                        .font(.system(size: row.phase == .working ? 5.3 : 9.3, weight: .bold))
                        .foregroundStyle(row.phase.tint)
                        Text(subtitle).lineLimit(1).truncationMode(.middle).font(.system(size: 11.3))
                            .foregroundStyle(row.phase == .waiting ? Color.honey : Color.mutedInk)
                    }
                }
                Spacer(minLength: 1)
                HStack(spacing: 5) {
                    Text(timeText).font(.system(size: 11.2, weight: .medium)).monospacedDigit().lineLimit(1)
                        .foregroundStyle(row.phase == .waiting ? Color.honey : Color.mutedInk)
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(hovered ? Color.cornflower : Color.mutedInk.opacity(0.55))
                }.fixedSize()
            }.padding(.horizontal, 9).frame(height: GlancePanel.rowHeight)
                .background(
                    hovered ? Color.cloud : row.phase == .waiting ? Color.honey.opacity(0.062) : Color.clear,
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                )
                .contentShape(Rectangle())
        }.buttonStyle(.plain).onHover { hovered = $0 }.help("打开 " + names.hint)
            .accessibilityLabel(
                "\(names.hint)，\(row.phase == .waiting ? model.caption(row) : model.caption(row) + "，" + timeText)"
            )
    }
}
