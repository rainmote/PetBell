import PetBellCore
import SwiftUI

extension Notification.Name { static let petBellPanelDismissed = Notification.Name("PetBell.PanelDismissed") }

private struct BalloonDurationRow: View {
    let title: String
    let icon: String
    let tint: Color
    @Binding var seconds: Int
    @State private var draft: String?
    @FocusState private var editing: Bool

    private var summary: String {
        if seconds == 0 { return "常驻" }
        if seconds.isMultiple(of: 3600) { return "\(seconds / 3600) 小时" }
        if seconds.isMultiple(of: 60) { return "\(seconds / 60) 分钟" }
        return ""
    }
    private func commit() {
        if let draft, let value = Int(draft.trimmingCharacters(in: .whitespacesAndNewlines)),
            BalloonDurations.range.contains(value)
        {
            seconds = value
        }
        draft = nil
    }
    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: icon).foregroundStyle(tint).frame(width: 17)
            Text(title).fontWeight(.medium)
            Spacer()
            Text(summary).font(.system(size: 11.5)).foregroundStyle(Color.mutedInk)
            TextField(title, text: Binding(get: { draft ?? String(seconds) }, set: { draft = $0 }))
                .labelsHidden().textFieldStyle(.roundedBorder).multilineTextAlignment(.trailing)
                .monospacedDigit().frame(width: 61).focused($editing)
                .accessibilityLabel(title + "气泡秒数")
                .help("输入 0 到 86400 之间的整数，按回车保存")
                .onSubmit {
                    commit()
                    editing = false
                }
                .onChange(of: editing) { _, active in if !active { commit() } }
                .onChange(of: seconds) { _, _ in draft = nil }
                .onDisappear { commit() }
                .onReceive(NotificationCenter.default.publisher(for: .petBellPanelDismissed)) { _ in
                    commit()
                    editing = false
                }
            Text("秒").foregroundStyle(Color.mutedInk)
            Stepper(title + "气泡秒数", value: $seconds, in: BalloonDurations.range).labelsHidden()
        }.frame(height: 30)
    }
}

struct DesktopCompletionNote: View {
    var body: some View {
        Text("Gemini 和 Antigravity 仅提醒桌面端主任务完成。")
            .font(.system(size: 11.5)).lineSpacing(2).foregroundStyle(Color.mutedInk)
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct ControlPanel: View {
    static let size = NSSize(width: 358, height: 604)
    @ObservedObject var model: PetModel
    @State var confirmation: Source?
    private var status: String {
        if model.quiet { return model.quietText }
        if !model.waiting.isEmpty { return "\(model.waiting.count) 项等你确认" }
        if model.workingCount > 0 { return "\(model.workingCount) 项任务进行中" }
        return model.connectedCount > 0 ? "正在监听 \(model.connectedCount) 个来源" : "等待连接"
    }
    var body: some View {
        if model.setupPending {
            SetupView(model: model)
        } else {
            panel
        }
    }
    private var panel: some View {
        VStack(spacing: 0) {
            HStack(spacing: 11) {
                BellMark(side: 37)
                VStack(alignment: .leading, spacing: 3) {
                    Text("伴铃").font(.system(size: 18, weight: .bold))
                    HStack(spacing: 5) {
                        Circle().fill(
                            model.quiet ? Color.mutedInk : !model.waiting.isEmpty ? Color.honey : Color.tealShade
                        ).frame(width: 6, height: 6)
                        Text(status).font(.system(size: 11.5, weight: .medium)).foregroundStyle(Color.mutedInk)
                    }
                }
                Spacer()
                ToolButton(icon: "pawprint", hint: "角色库") { model.openRoles?() }
                ToolButton(
                    icon: model.quiet ? "moon.fill" : "moon", hint: model.quiet ? "恢复提醒" : "开启免打扰",
                    tint: model.quiet ? .cornflower : .mutedInk
                ) { model.quiet.toggle() }
                .contextMenu {
                    Button("免打扰 15 分钟") { model.snooze(minutes: 15) }
                    Button("免打扰 1 小时") { model.snooze(minutes: 60) }
                    if model.quiet { Button("恢复提醒") { model.quiet = false } }
                }
                ToolButton(
                    icon: model.sounds ? "speaker.wave.2" : "speaker.slash", hint: model.sounds ? "关闭提示音" : "打开提示音"
                ) { model.sounds.toggle() }
                ToolButton(icon: "xmark", hint: "关闭面板", side: 25) { model.hidePanel?() }
            }.padding(.horizontal, 18).padding(.top, 18).padding(.bottom, 16)
            HStack(spacing: 4) {
                ForEach(Page.allCases, id: \.self) { page in
                    Button {
                        model.page = page
                        model.systemNote = ""
                        if page == .links { model.syncHooks() }
                    } label: {
                        HStack(spacing: 6) {
                            Image(
                                systemName: page == .activity
                                    ? "waveform.path.ecg"
                                    : page == .links
                                        ? "link" : page == .health ? "stethoscope" : "slider.horizontal.3"
                            )
                            .font(.system(size: 12, weight: .medium))
                            Text(page.rawValue).font(.system(size: 12.5, weight: .semibold))
                            if page == .activity && !model.unread.isEmpty {
                                Circle().fill(Color.cornflower).frame(width: 5, height: 5).accessibilityLabel(
                                    "有未读提醒")
                            }
                        }
                        .foregroundStyle(model.page == page ? Color.ocean : .mutedInk)
                        .frame(maxWidth: .infinity).frame(height: 30)
                        .background(
                            model.page == page ? Color.surface : Color.clear, in: RoundedRectangle(cornerRadius: 9)
                        )
                        .shadow(color: model.page == page ? Color.ink.opacity(0.08) : .clear, radius: 2, y: 1)
                        .contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }.padding(3).background(
                Color.mutedInk.opacity(0.085), in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            ).padding(.horizontal, 16)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    switch model.page {
                    case .activity: activity
                    case .links: connections
                    case .settings: preferences
                    case .health:
                        if !model.systemNote.isEmpty { feedback }
                        HealthView(model: model)
                    }
                }.padding(.horizontal, 16).padding(.vertical, 15).frame(
                    maxWidth: .infinity, alignment: .topLeading)
            }.scrollIndicators(.automatic).id(model.page)
            Rectangle().fill(Color.stroke).frame(height: 0.7)
            HStack(spacing: 10) {
                Button {
                    model.petVisible.toggle()
                } label: {
                    Label(model.petVisible ? "隐藏桌宠" : "显示桌宠", systemImage: model.petVisible ? "eye.slash" : "eye")
                        .font(.system(size: 12, weight: .medium)).foregroundStyle(Color.mutedInk)
                }.buttonStyle(.plain)
                Spacer()
                Button("试提醒") { model.test(.completed) }.buttonStyle(ChipButtonStyle())
                ToolButton(icon: "power", hint: "退出伴铃") { model.quit?() }
            }.padding(.horizontal, 19).frame(height: 54)
        }
        .frame(width: Self.size.width, height: model.panelHeight)
        .background(alignment: .top) {
            LinearGradient(colors: [.cloud, .paper], startPoint: .topLeading, endPoint: .bottomTrailing).frame(
                height: 125)
        }
        .background(Color.paper)
        .foregroundStyle(Color.ink)
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(
                Color.stroke.opacity(0.9), lineWidth: 0.9)
        )
        .tint(.cornflower).controlSize(.small)
        .accessibilityHidden(confirmation != nil)
        .allowsHitTesting(confirmation == nil)
        .overlay {
            if let source = confirmation { permissionDialog(source) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .petBellPanelDismissed)) { _ in confirmation = nil }
    }
    @ViewBuilder private var activity: some View {
        if model.quiet {
            HStack(spacing: 8) {
                Image(systemName: "moon.stars.fill")
                Text("仅记录动态，暂时不弹出提醒。")
                Spacer()
                Button("恢复") { model.quiet = false }.buttonStyle(.plain).fontWeight(.semibold)
            }.font(.system(size: 12)).foregroundStyle(Color.ocean).padding(12).background(
                Color.cloud, in: RoundedRectangle(cornerRadius: 12))
        }
        if !model.running.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                SectionHead(title: "当前任务", count: model.running.count)
                VStack(spacing: 0) {
                    ForEach(model.running) { row in
                        TaskLine(model: model, row: row, live: true)
                        if row.id != model.running.last?.id { insetRule }
                    }
                }.modifier(Tile())
            }
        }
        let history = model.recent.filter { item in
            !model.running.contains(where: { $0.serial == item.row.serial })
        }
        if !history.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    SectionHead(title: "最近提醒")
                    Spacer()
                    Button("清空") { model.clear() }.buttonStyle(.plain).foregroundStyle(Color.mutedInk).font(
                        .system(size: 11.5))
                }
                VStack(spacing: 0) {
                    ForEach(history) { note in
                        TaskLine(model: model, row: note.row, live: false, noticeID: note.id)
                        if note.id != history.last?.id { insetRule }
                    }
                }.modifier(Tile())
            }
        } else if model.running.isEmpty {
            VStack(spacing: 12) {
                ZStack {
                    Circle().fill(Color.cloud).frame(width: 68, height: 68)
                    Image(systemName: "bell.badge.waveform").font(.system(size: 30, weight: .medium))
                        .foregroundStyle(Color.cornflower)
                }
                Text("暂时没有活动任务").font(.system(size: 16, weight: .semibold))
                Text("任务结束或需要你确认时，\n我会在桌面提醒你。").font(.system(size: 12.5)).multilineTextAlignment(.center)
                    .foregroundStyle(Color.mutedInk).lineSpacing(4)
                Button("查看接入状态") { model.page = .links }.buttonStyle(ChipButtonStyle())
            }.frame(maxWidth: .infinity).frame(minHeight: model.quiet ? 292 : 382)
        }
        if !model.running.isEmpty && history.isEmpty {
            Text("点按任务可返回对应应用。").font(.system(size: 11.5)).foregroundStyle(Color.mutedInk).padding(.horizontal, 4)
        }
    }
    private var insetRule: some View {
        Rectangle().fill(Color.stroke.opacity(0.86)).frame(height: 0.7).padding(.leading, 55)
    }
    @ViewBuilder private var connections: some View {
        VStack(spacing: 0) {
            ForEach(Source.allCases) { source in
                let link = model.links[source] ?? FeedInfo(.ready, "正在识别")
                HStack(spacing: 11) {
                    PlatformGlyph(source: source, side: 31)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(source.name).font(.system(size: 13.5, weight: .semibold))
                        HStack(spacing: 5) {
                            Circle().fill(
                                link.state == .active
                                    ? Color.tealShade : link.state == .warning ? .honey : .mutedInk.opacity(0.5)
                            ).frame(width: 5.5, height: 5.5)
                            Text(link.note).lineLimit(1).minimumScaleFactor(0.85)
                        }.font(.system(size: 11.5)).foregroundStyle(Color.mutedInk)
                    }
                    Spacer()
                    Toggle(
                        source.name,
                        isOn: Binding(get: { model.enabled.contains(source) }, set: { model.toggle(source, $0) })
                    )
                    .toggleStyle(PetSwitch(compact: true))
                }.padding(.horizontal, 13).frame(height: 48)
                if source != Source.allCases.last { insetRule }
            }
        }.modifier(Tile())
        DesktopCompletionNote()
        VStack(alignment: .leading, spacing: 8) {
            SectionHead(title: "权限弹窗增强")
            VStack(spacing: 0) {
                ForEach([Source.codex, .claude]) { src in
                    HStack {
                        Text(src.name).font(.system(size: 12.5, weight: .medium))
                        if model.serviceIssues.contains(src) {
                            Text("需检查").font(.system(size: 11)).foregroundStyle(Color.honey)
                        }
                        Spacer()
                        Button(!model.enabled.contains(src) ? "来源已关" : model.hooks.contains(src) ? "移除钩子" : "启用钩子")
                        { confirmation = src }
                        .disabled(!model.enabled.contains(src))
                        .buttonStyle(
                            ChipButtonStyle(tint: model.hooks.contains(src) ? Color.mutedInk : .cornflower))
                    }.padding(.horizontal, 12).frame(height: 39)
                    if src == .codex { Divider().padding(.leading, 12) }
                }
            }.modifier(Tile())
            Text("补充日志中缺失的权限提醒，仍由你在原应用中确认。")
                .font(.system(size: 11.5)).lineSpacing(2).foregroundStyle(Color.mutedInk).fixedSize(
                    horizontal: false, vertical: true)
            if !model.systemNote.isEmpty { feedback }
        }
        VStack(alignment: .leading, spacing: 7) {
            Toggle(isOn: $model.useWS) {
                HStack {
                    Text("T3 只读实时连接")
                    Spacer()
                }
            }.toggleStyle(PetSwitch()).font(.system(size: 12.5, weight: .medium))
            Text("使用两小时只读会话。关闭后只查本机状态库。").font(.system(size: 11.5)).foregroundStyle(Color.mutedInk).fixedSize(
                horizontal: false, vertical: true)
        }.padding(.vertical, 10).padding(.horizontal, 12).modifier(Tile())
        if model.enabled.contains(.orca) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Orca 实时插件").font(.system(size: 12.5, weight: .medium))
                    Spacer()
                    Text(model.orcaPush ? "已收到推送" : model.orcaAccess.plugin.rawValue)
                        .font(.system(size: 11.5)).foregroundStyle(Color.mutedInk)
                }
                if model.orcaAccess.statusHooks == false {
                    Text("Orca 的状态钩子已关闭，部分终端任务可能无法识别。").foregroundStyle(Color.honey)
                }
                Text("可选，补充两次检查之间的短任务。插件以当前用户身份运行，只申请读取代理状态。是否安装由你在 Orca 中决定。")
                    .foregroundStyle(Color.mutedInk)
                HStack(spacing: 8) {
                    Button("查看源码") {
                        if let url = model.orcaExtension { NSWorkspace.shared.open(url) }
                    }.buttonStyle(ChipButtonStyle(tint: .mutedInk))
                    Button("复制安装命令") { model.reviewPlugin() }.buttonStyle(ChipButtonStyle())
                }
                if model.systemNote.contains("命令") { Text(model.systemNote).foregroundStyle(Color.ocean) }
            }.font(.system(size: 11.5)).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
                .padding(12).modifier(Tile())
        }
    }
    @ViewBuilder private var preferences: some View {
        VStack(spacing: 7) {
            HStack {
                Text("桌宠大小").fontWeight(.medium)
                Spacer()
                Text("\(Int(model.size)) pt").foregroundStyle(Color.mutedInk).monospacedDigit()
                Button("放回右下角") { model.resetPosition?() }.buttonStyle(ChipButtonStyle())
            }
            SizeControl(size: $model.size)
            Divider()
            HStack {
                CharacterThumbnail(role: model.wardrobe.active, side: 30)
                Text(model.mediaName).fontWeight(.medium).lineLimit(1).help(model.mediaName)
                Spacer()
                Button("角色库…") { model.openRoles?() }.buttonStyle(ChipButtonStyle())
            }
        }.font(.system(size: 12.5)).padding(.vertical, 10).padding(.horizontal, 13).modifier(Tile())
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text("气泡停留时间").fontWeight(.semibold)
                Spacer()
                Button("恢复默认") { model.durations = BalloonDurations() }
                    .buttonStyle(ChipButtonStyle())
                    .help("审批与提问常驻，完成与出错显示 3 分钟")
            }
            BalloonDurationRow(
                title: "审批与提问", icon: "hand.raised", tint: .honey, seconds: $model.durations.approval)
            Divider()
            BalloonDurationRow(
                title: "完成与出错", icon: "checkmark.circle", tint: .tealShade, seconds: $model.durations.completion)
            Text("设为 0 秒可常驻。审批或提问处理后自动收起。")
                .font(.system(size: 11.5)).foregroundStyle(Color.mutedInk).fixedSize(
                    horizontal: false, vertical: true)
        }.font(.system(size: 12.5)).padding(.vertical, 10).padding(.horizontal, 13).modifier(Tile())
        VStack(spacing: 0) {
            switchRow("悬停查看任务", icon: "cursorarrow.rays", value: $model.hoverEnabled)
            switchRow("需要确认", icon: "hand.raised", value: $model.confirmAlerts)
            switchRow("完成与出错", icon: "checkmark.circle", value: $model.finishAlerts)
            switchRow("提示音", icon: "speaker.wave.2", value: $model.sounds)
            switchRow("显示项目与任务名称", icon: "text.alignleft", value: $model.expanded)
            switchRow(
                "显示对话名称", icon: "bubble.left.and.bubble.right",
                value: Binding(
                    get: { model.expanded && model.showConversationNames },
                    set: { model.showConversationNames = $0 })
            )
            .disabled(!model.expanded).opacity(model.expanded ? 1 : 0.5)
            .help(model.expanded ? "在任务速览、动态、气泡和系统通知中显示对话名。关闭后仅显示项目名。" : "请先打开「显示项目与任务名称」")
            switchRow(
                "同时发送系统通知", icon: "bell",
                value: Binding(get: { model.messages }, set: { model.chooseNotifications($0) }))
            switchRow("保留 24 小时提醒摘要", icon: "clock.arrow.circlepath", value: $model.remember)
            switchRow("节能模式", icon: "leaf", value: $model.conservePower)
            switchRow(
                "登录时打开", icon: "power", value: Binding(get: { model.launchAtLogin }, set: { model.setLogin($0) }),
                last: true)
        }.modifier(Tile())
        if !model.systemNote.isEmpty { feedback }
        if model.notificationsBlocked || model.loginApproval {
            HStack {
                if model.notificationsBlocked { Button("打开通知设置") { model.showSystemSettings() } }
                if model.loginApproval { Button("批准登录项") { model.showSystemSettings(login: true) } }
            }.buttonStyle(ChipButtonStyle())
        }
        Text(model.remember ? "本机最多保留 40 条摘要，重启后隐藏名称。关闭保留或清空动态可删除已存摘要。" : "提醒仅保留在本次运行的内存中。")
            .font(.system(size: 11.5)).foregroundStyle(Color.mutedInk).lineSpacing(2)
            .fixedSize(horizontal: false, vertical: true)
        HStack {
            Button("预览完成") { model.test(.completed) }.buttonStyle(ChipButtonStyle(tint: .tealShade))
            Button("预览等待确认") { model.test(.waiting) }.buttonStyle(ChipButtonStyle(tint: .honey))
        }
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text("伴铃 " + PetModel.version + " · 本机处理").fontWeight(.medium)
                Spacer()
                SwiftUI.Link(
                    "外部视频来源 ↗",
                    destination: URL(string: "https://github.com/PC2005-cloud/dsh-pet")!)
            }
            if model.media != nil {
                Text("大肥鱼 · @上善无形、@ZipZipPipe · CC BY-NC-SA 4.0").font(.system(size: 11))
            } else {
                Text("可在角色库切换内置角色或导入自己的形象").font(.system(size: 11))
            }
        }.font(.system(size: 11.5)).foregroundStyle(Color.mutedInk).padding(.horizontal, 3).fixedSize(
            horizontal: false, vertical: true)
    }
    private func switchRow(_ title: String, icon: String, value: Binding<Bool>, last: Bool = false) -> some View {
        VStack(spacing: 0) {
            Toggle(isOn: value) {
                HStack(spacing: 9) {
                    Image(systemName: icon).foregroundStyle(Color.mutedInk).frame(width: 17)
                    Text(title).font(.system(size: 12.5, weight: .medium))
                    Spacer()
                }
            }.toggleStyle(PetSwitch()).frame(height: 34).padding(.horizontal, 13)
            if !last { Divider().padding(.leading, 39) }
        }
    }
    private var feedback: some View {
        HStack(spacing: 8) {
            Text(model.systemNote).font(.system(size: 11.5, weight: .medium)).lineSpacing(2).foregroundStyle(
                Color.ocean
            ).fixedSize(horizontal: false, vertical: true)
            Spacer()
            ToolButton(icon: "xmark", hint: "关闭消息", side: 20) { model.systemNote = "" }
        }.padding(10).background(Color.cloud, in: RoundedRectangle(cornerRadius: 12))
    }
    private func permissionDialog(_ src: Source) -> some View {
        let active = model.hooks.contains(src)
        return ZStack {
            Color.black.opacity(0.22).clipShape(RoundedRectangle(cornerRadius: 22)).onTapGesture {
                confirmation = nil
            }
            VStack(alignment: .leading, spacing: 12) {
                PlatformGlyph(source: src, side: 36)
                Text(active ? "移除伴铃权限钩子？" : "接收 " + src.name + " 权限请求？").font(.system(size: 16, weight: .semibold))
                Text(
                    active
                        ? "将从配置中移除伴铃添加的 PermissionRequest 条目。其他工具的钩子会保留。"
                        : "伴铃会先备份配置，再添加一个本地 PermissionRequest 钩子。它只负责提醒，不会替你授权。"
                )
                .font(.system(size: 12.5)).foregroundStyle(Color.mutedInk).lineSpacing(3).fixedSize(
                    horizontal: false, vertical: true)
                Text((Hooks(model.home).path(src).path as NSString).abbreviatingWithTildeInPath).lineLimit(2)
                    .truncationMode(.middle).font(.system(size: 12, design: .monospaced)).foregroundStyle(
                        Color.mutedInk)
                if src == .codex && !active {
                    Text("添加后需在 Codex 的 /hooks 中审核。").font(.system(size: 12, weight: .medium)).foregroundStyle(
                        Color.ocean)
                }
                HStack {
                    Spacer()
                    Button("取消") { confirmation = nil }.buttonStyle(ChipButtonStyle(tint: .mutedInk))
                    Button(active ? "移除" : "备份并启用") {
                        model.changeHook(src, enable: !active)
                        confirmation = nil
                    }
                    .buttonStyle(ChipButtonStyle(tint: active ? .roseShade : .cornflower))
                }.padding(.top, 4)
            }.padding(20).frame(width: 300).foregroundStyle(Color.ink).modifier(Tile(radius: 19))
        }
    }
}

private struct TaskLine: View {
    @ObservedObject var model: PetModel
    let row: Row
    let live: Bool
    var noticeID: UUID? = nil
    @State private var hover = false
    var body: some View {
        let names = model.names(row)
        Button {
            model.returnTo(row.source, target: row.serial < 0 ? nil : row.id, noticeID: noticeID)
        } label: {
            HStack(spacing: 11) {
                PlatformGlyph(source: row.source, side: 31)
                VStack(alignment: .leading, spacing: 4) {
                    Text(names.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                        .truncationMode(.middle)
                    ViewThatFits(in: .horizontal) {
                        if let project = names.project, !live {
                            Text(row.source.name + " · " + project + " · " + statusText).fixedSize()
                            Text(project + " · " + statusText).fixedSize()
                        }
                        if let project = names.project, live {
                            TimelineView(.periodic(from: .now, by: 30)) { context in
                                let prefix = row.source.name + " · " + project
                                ViewThatFits(in: .horizontal) {
                                    Text(prefix + " · " + relative(context.date)).fixedSize()
                                    Text(prefix).truncationMode(.middle)
                                }
                            }
                        } else {
                            details(names)
                        }
                    }.lineLimit(1).font(.system(size: 11.5)).foregroundStyle(Color.mutedInk)
                }
                Spacer(minLength: 2)
                if hover {
                    Image(systemName: "arrow.up.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(
                        Color.cornflower
                    ).padding(.trailing, 3)
                } else if live {
                    Text(row.phase == .waiting ? (row.signal.detail.isEmpty ? "待确认" : row.signal.detail) : "进行中")
                        .font(.system(size: 11.5, weight: .medium)).foregroundStyle(row.phase.tint)
                        .fixedSize()
                        .padding(.horizontal, 8).padding(.vertical, 4).background(
                            row.phase.tint.opacity(0.09), in: Capsule())
                } else {
                    HStack(spacing: 6) {
                        Image(systemName: row.phase.symbol).font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(row.phase.tint)
                        Text(row.at, style: .time).font(.system(size: 11.5)).monospacedDigit().foregroundStyle(
                            Color.mutedInk)
                    }.fixedSize()
                }
            }.padding(.horizontal, 12).frame(height: 55).contentShape(Rectangle())
                .background(
                    hover ? Color.cornflower.opacity(0.055) : .clear, in: RoundedRectangle(cornerRadius: 12))
        }.buttonStyle(.plain).onHover { hover = $0 }.help("返回 " + names.hint)
    }
    private var statusText: String { row.phase == .waiting ? "收到确认请求" : row.phase.title }
    private func details(_ names: TaskNames) -> some View {
        HStack(spacing: 5) {
            if names.primary != nil {
                Text(names.project ?? row.source.name).truncationMode(.middle)
                Text("·")
            }
            if live {
                TimelineView(.periodic(from: .now, by: 30)) { context in
                    Text(relative(context.date))
                }
            } else {
                Text(statusText).fixedSize()
            }
        }
    }
    private func relative(_ date: Date) -> String {
        let mins = max(0, Int(date.timeIntervalSince(row.at) / 60))
        return mins < 1 ? "刚刚" : mins < 60 ? "\(mins) 分钟前" : "\(mins/60) 小时前"
    }
}
