import PetBellCore
import SwiftUI

struct HealthView: View {
    @ObservedObject var model: PetModel
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                SectionHead(title: "本次运行")
                Spacer()
                Button {
                    model.requestRefresh()
                } label: {
                    Label(model.redetecting ? "检测中…" : "重新检测", systemImage: "arrow.clockwise")
                }.buttonStyle(ChipButtonStyle()).disabled(model.redetecting)
            }
            TimelineView(.periodic(from: .now, by: 5)) { _ in
                VStack(spacing: 0) {
                    ForEach(Source.allCases) { source in
                        statusRow(source)
                        if source != Source.allCases.last { Divider().padding(.leading, 51) }
                    }
                }.modifier(Tile())
            }
            HStack {
                Label("系统通知", systemImage: "bell")
                Spacer()
                Text(model.systemAccess).foregroundStyle(Color.mutedInk)
                if model.notificationsBlocked {
                    Button("设置") { model.showSystemSettings() }.buttonStyle(ChipButtonStyle())
                } else {
                    Button("偏好") { model.page = .settings }.buttonStyle(ChipButtonStyle())
                }
            }.font(.system(size: 12.5, weight: .medium)).padding(.horizontal, 12).frame(height: 43).modifier(
                Tile())
            if !model.serviceIssues.isEmpty {
                Text("权限助手缺失或钩子被全局禁用。请检查工具设置，或在接入页移除后重新启用。")
                    .font(.system(size: 11.5)).foregroundStyle(Color.honey).fixedSize(
                        horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("诊断信息").font(.system(size: 12.5, weight: .medium))
                    Text("仅含版本、接入和开关状态").font(.system(size: 11.5)).foregroundStyle(Color.mutedInk)
                }
                Spacer()
                Button("复制报告") { model.copyReport() }.buttonStyle(ChipButtonStyle())
            }.padding(.horizontal, 3)
            Text("上次事件仅统计启动后收到的状态变化。没有新任务时，监听仍会继续。").font(.system(size: 11.5))
                .foregroundStyle(Color.mutedInk).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private func statusRow(_ source: Source) -> some View {
        let status = model.links[source] ?? FeedInfo(.ready, "正在识别")
        let link = model.enabled.contains(source) ? status : FeedInfo(.disabled, "已关闭")
        HStack(spacing: 10) {
            PlatformGlyph(source: source, side: 29)
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(source.name).font(.system(size: 13, weight: .semibold))
                    Spacer()
                    Text(link.state.caption).font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(
                            link.state == .active ? Color.tealShade : link.state == .warning ? .honey : .mutedInk)
                }
                HStack(spacing: 4) {
                    if link.state == .active, let last = model.lastEvent[source] {
                        Text("上次事件")
                        Text(last, style: .time).monospacedDigit()
                    } else if link.state == .active {
                        Text("本次暂无事件")
                    } else {
                        Text(link.note).lineLimit(1)
                    }
                    if link.state == .active, source.desktopCompletionOnly {
                        Text("· 仅顶层任务完成")
                    } else if link.state == .active, model.lastHook[source] != nil {
                        Text(source == .orca ? "· 已收到推送" : "· 已收到钩子")
                    }
                }.font(.system(size: 11.5)).foregroundStyle(Color.mutedInk)
            }
        }.padding(.horizontal, 12).frame(height: 52)
    }
}

struct SetupView: View {
    @ObservedObject var model: PetModel
    @State private var systemAlerts = false
    private var options: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                BellMark(side: 42)
                Spacer()
                ToolButton(icon: "power", hint: "退出伴铃") { model.quit?() }
            }
            VStack(alignment: .leading, spacing: 7) {
                Text("让伴铃帮你看着任务").font(.system(size: 21, weight: .bold))
                Text("任务完成、出错或等你确认时，桌宠会提醒你。点气泡可以返回对应应用。")
                    .font(.system(size: 13)).lineSpacing(3).foregroundStyle(Color.mutedInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 8) {
                SectionHead(title: "选择自动接入的工具")
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible())], spacing: 6) {
                    ForEach(Source.allCases) { source in
                        HStack(spacing: 4) {
                            PlatformGlyph(source: source, side: 22)
                            Text(source.name).font(.system(size: 12, weight: .medium))
                                .lineLimit(1).minimumScaleFactor(0.85)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Toggle(
                                source.name,
                                isOn: Binding(
                                    get: { model.enabled.contains(source) },
                                    set: { model.toggle(source, $0) })
                            ).toggleStyle(PetSwitch(compact: true))
                        }.frame(height: 36).padding(.horizontal, 8).modifier(Tile(radius: 10))
                    }
                }
                DesktopCompletionNote()
            }
            VStack(alignment: .leading, spacing: 6) {
                Label("只在这台 Mac 上处理", systemImage: "lock.shield").font(.system(size: 12.5, weight: .semibold))
                Text("只读所选来源的任务状态。T3 可申请两小时只读连接。提醒摘要默认保留 24 小时。")
                Text("Codex 和 Claude Code 的授权提醒需在「接入」启用钩子。")
            }.font(.system(size: 11.5)).lineSpacing(2).foregroundStyle(Color.mutedInk)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Image(systemName: "bell.badge").foregroundStyle(Color.cornflower).frame(width: 28)
                Text("同时发送系统通知").font(.system(size: 13, weight: .medium))
                Spacer()
                Toggle("同时发送系统通知", isOn: $systemAlerts).toggleStyle(PetSwitch(compact: true))
            }
            .padding(.horizontal, 12).frame(height: 40).modifier(Tile())
            .disabled(model.enabled.isEmpty)
            .opacity(model.enabled.isEmpty ? 0.55 : 1)
            .onChange(of: model.enabled.isEmpty) { _, empty in
                if empty { systemAlerts = false }
            }
        }
    }
    var body: some View {
        VStack(spacing: 11) {
            ScrollView {
                options.padding(.horizontal, 22).padding(.vertical, 1)
            }.scrollBounceBehavior(.basedOnSize)
            Button {
                model.completeSetup(requestNotifications: systemAlerts)
            } label: {
                Text(model.enabled.isEmpty ? "仅使用桌宠" : "开始监听").font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.white).frame(maxWidth: .infinity).frame(height: 40)
                    .background(Color(red: 0.18, green: 0.35, blue: 0.84), in: RoundedRectangle(cornerRadius: 12))
            }.buttonStyle(.plain).keyboardShortcut(.defaultAction).padding(.horizontal, 22)
        }.padding(.vertical, 22)
            .frame(width: ControlPanel.size.width, height: model.panelHeight)
            .background(
                LinearGradient(colors: [.cloud, .paper, .paper], startPoint: .topLeading, endPoint: .bottom)
            )
            .foregroundStyle(Color.ink).clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(Color.stroke, lineWidth: 0.8))
    }
}
