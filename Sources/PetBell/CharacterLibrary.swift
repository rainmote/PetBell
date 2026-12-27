import SwiftUI

struct CharacterThumbnail: View {
    let role: Companion
    var side: CGFloat = 44
    @State private var image: CGImage?
    var body: some View {
        ZStack {
            if let image {
                Image(decorative: image, scale: 1).resizable().aspectRatio(
                    contentMode: role.wide || role.circular ? .fill : .fit)
            } else {
                Image(systemName: "pawprint.fill").foregroundStyle(Color.mutedInk.opacity(0.5))
            }
        }.frame(width: side, height: side).clipShape(
            RoundedRectangle(cornerRadius: role.circular ? side / 2 : side * 0.22)
        )
        .task(id: role) {
            image = nil
            let next = await CharacterFrames.shared.thumbnail(role)
            if !Task.isCancelled { image = next }
        }.accessibilityHidden(true)
    }
}

private struct CharacterPreview: NSViewRepresentable {
    var role: Companion
    var pose: PetPose
    var paused: Bool
    var occluded: Bool
    @Binding var unavailable: Bool
    func makeNSView(context: Context) -> MediaView {
        let view = MediaView(frame: .zero)
        view.setAccessibilityElement(false)
        return view
    }
    func updateNSView(_ view: MediaView, context: Context) {
        view.onFallback = { failed in
            Task { @MainActor in if unavailable != failed { unavailable = failed } }
        }
        if occluded { view.suspend() } else { view.set(pose, role: role, snapshot: paused) }
    }
    static func dismantleNSView(_ view: MediaView, coordinator: ()) {
        view.onFallback = nil
        view.suspend()
    }
}

private struct CharacterRow: View {
    var role: Companion
    var active: Bool
    var selected: Bool
    var choose: () -> Void
    @State private var hovered = false
    var body: some View {
        Button(action: choose) {
            HStack(spacing: 9) {
                CharacterThumbnail(role: role)
                VStack(alignment: .leading, spacing: 4) {
                    Text(role.name).font(.system(size: 13.5, weight: .semibold)).lineLimit(1)
                        .foregroundStyle(selected ? Color.ocean : .ink)
                    Text(role.origin).font(.system(size: 11.5)).foregroundStyle(Color.mutedInk)
                }
                Spacer(minLength: 2)
                if active {
                    Image(systemName: "checkmark.circle.fill").font(.system(size: 15, weight: .medium))
                        .foregroundStyle(Color.tealShade).accessibilityLabel("正在使用")
                }
            }.padding(.horizontal, 9).frame(height: 62)
                .background(
                    selected ? Color.cloud : hovered ? .mutedInk.opacity(0.08) : .clear,
                    in: RoundedRectangle(cornerRadius: 13, style: .continuous)
                )
                .contentShape(Rectangle())
        }.buttonStyle(.plain).onHover { hovered = $0 }.help(role.name)
            .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}

private struct CharacterRename: View {
    @ObservedObject var wardrobe: Wardrobe
    var role: Companion
    @State var name: String
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("重命名角色").font(.headline)
            TextField("角色名", text: $name).textFieldStyle(.roundedBorder).focused($focused)
            HStack {
                Text("\(name.count) / 32").font(.caption).foregroundStyle(
                    name.count > 32 ? Color.roseShade : .mutedInk)
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存") {
                    dismiss()
                    wardrobe.rename(role, to: name)
                }.keyboardShortcut(.defaultAction).disabled(RoleStore.clean(name).isEmpty || name.count > 32)
            }
        }.padding(22).frame(width: 310).onAppear { focused = true }
    }
}

private struct RoleButtonStyle: ButtonStyle {
    var primary = false
    @Environment(\.isEnabled) var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 13, weight: .semibold))
            .foregroundStyle(primary ? Color.white : .ocean)
            .padding(.horizontal, 15).frame(height: 35)
            .background(
                primary ? Color(red: 0.20, green: 0.36, blue: 0.84) : .cloud,
                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
            )
            .opacity(isEnabled ? (configuration.isPressed ? 0.77 : 1) : 0.5)
    }
}

/// The preview is independent of live notifications and never acknowledges a pending approval.
struct CharacterLibrary: View {
    static let size = NSSize(width: 728, height: 532)
    static let minimum = NSSize(width: 660, height: 484)
    @ObservedObject var wardrobe: Wardrobe
    @State private var renaming: Companion?
    @State private var removing: Companion?
    @State private var clearing: Companion?
    @State private var target = false
    @State private var unavailable = false
    @State private var help = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var role: Companion { wardrobe.selected }
    private var active: Bool { role.id == wardrobe.activeID }
    private var pose: PetPose { wardrobe.pose }
    private var inherited: Bool { role.usesDefault(pose) }
    private var acceptsAction: Bool { role.canEdit && !wardrobe.busy }
    private var statusLine: String {
        if unavailable { return "素材无法显示，已启用备用形象" }
        if inherited { return "沿用待机形象" }
        if role.canEdit { return pose == .resting ? "默认形象" : "已设置单独素材" }
        if case .premium = role.source { return "内置精品动作" }
        return role.origin == "内置" ? "内置动作" : "角色自带动作"
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar.frame(width: 220).background(Color.paper)
            Rectangle().fill(Color.stroke).frame(width: 1)
            VStack(spacing: 0) {
                top
                stage
                actions
                footer
            }.padding(.horizontal, 23).padding(.top, 36).padding(.bottom, 21)
                .frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.surface)
        }.frame(minWidth: Self.minimum.width, minHeight: Self.minimum.height)
            .foregroundStyle(Color.ink).ignoresSafeArea()
            .overlay {
                if target {
                    RoundedRectangle(cornerRadius: 15).fill(Color.surface.opacity(0.94))
                        .overlay(
                            RoundedRectangle(cornerRadius: 15).strokeBorder(
                                Color.cornflower, style: StrokeStyle(lineWidth: 2, dash: [7, 5]))
                        )
                        .overlay {
                            VStack(spacing: 14) {
                                Image(systemName: "square.and.arrow.down").font(.system(size: 36))
                                Text("松开以导入角色").font(.title3.bold())
                            }.foregroundStyle(Color.ocean)
                        }.padding(8).allowsHitTesting(false)
                }
            }
            .dropDestination(for: URL.self) { urls, _ in
                guard !wardrobe.busy, !urls.isEmpty, urls.allSatisfy(\.isFileURL) else { return false }
                Task { await wardrobe.add(urls) }
                return true
            } isTargeted: {
                target = $0 && !wardrobe.busy
            }
            .sheet(item: $renaming) { item in CharacterRename(wardrobe: wardrobe, role: item, name: item.name) }
            .alert(
                "移除「\(removing?.name ?? "")」？",
                isPresented: Binding(
                    get: { removing != nil },
                    set: { if !$0 { removing = nil } }), presenting: removing
            ) { item in
                Button("取消", role: .cancel) {}
                Button("移到废纸篓", role: .destructive) { wardrobe.remove(item) }
            } message: { item in
                Text(
                    "仅将伴铃保存的副本移到废纸篓，原文件会保留。" + (item.id == wardrobe.activeID ? "桌宠将切回\(wardrobe.defaultRole.name)。" : "")
                )
            }
            .alert(
                "让「\(pose.title)」沿用待机形象？",
                isPresented: Binding(
                    get: { clearing != nil },
                    set: { if !$0 { clearing = nil } }), presenting: clearing
            ) { item in
                Button("取消", role: .cancel) {}
                Button("沿用待机", role: .destructive) {
                    let action = pose
                    Task { await wardrobe.replace(item, pose: action, file: nil) }
                }
            } message: { _ in
                Text("将移除这个动作的单独素材，保留原文件。以后会在待机形象旁显示状态图标。")
            }
            .alert(
                "未能更新角色库",
                isPresented: Binding(
                    get: { wardrobe.issue != nil },
                    set: { if !$0 { wardrobe.issue = nil } })
            ) {
                Button("知道了", role: .cancel) {}
            } message: {
                Text(wardrobe.issue ?? "")
            }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                Text("角色库").font(.system(size: 20, weight: .bold))
                Text("\(wardrobe.roles.count)").font(.system(size: 12, weight: .semibold, design: .rounded))
                    .foregroundStyle(Color.mutedInk).monospacedDigit()
                Spacer()
                ToolButton(icon: "questionmark.circle", hint: "支持的素材与命名规则", side: 24) { help.toggle() }
                    .popover(isPresented: $help, arrowEdge: .trailing) { instructions }
            }.padding(.horizontal, 19).padding(.top, 42).padding(.bottom, 15)
            ScrollViewReader { scroll in
                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(wardrobe.roles) { item in
                            CharacterRow(
                                role: item, active: item.id == wardrobe.activeID, selected: item.id == role.id
                            ) {
                                wardrobe.select(item.id)
                            }.id(item.id)
                        }
                    }.padding(.horizontal, 12).padding(.vertical, 2)
                }.onChange(of: wardrobe.selectedID) { _, id in scroll.scrollTo(id) }
                    .onAppear { scroll.scrollTo(wardrobe.selectedID) }
            }
            VStack(spacing: 10) {
                Button {
                    wardrobe.choose()
                } label: {
                    HStack(spacing: 6) {
                        if let progress = wardrobe.progress {
                            ProgressView().controlSize(.small)
                            Text(progress).lineLimit(1)
                        } else {
                            Image(systemName: "plus")
                            Text("导入角色")
                        }
                    }.frame(maxWidth: .infinity)
                }.buttonStyle(RoleButtonStyle()).disabled(wardrobe.busy).keyboardShortcut("o", modifiers: .command)
                Text("也可拖入图片、视频或文件夹").font(.system(size: 11)).foregroundStyle(Color.mutedInk)
            }.padding(.horizontal, 17).padding(.top, 12).padding(.bottom, 22)
        }
    }
    private var instructions: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("用自己的素材做桌宠").font(.headline)
            Text("一张图片就能使用。支持 PNG、JPEG、HEIC、GIF、APNG、WebP、MOV 和 MP4。透明背景效果更好。")
            Text("想给不同状态配动作，可以逐项更换，也可以把文件放在同一文件夹，按下表命名后导入。")
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 5) {
                ForEach(0..<4) { i in
                    GridRow {
                        ForEach([PetPose.allCases[i], PetPose.allCases[i + 4]], id: \.self) { item in
                            Text(item.title)
                            Text(item.rawValue).font(.system(size: 11, design: .monospaced)).foregroundStyle(
                                Color.ocean)
                        }
                    }
                }
            }
            Text("只需提供待机。也支持含 pet.json 和精灵表的文件夹。导入的素材保存在本机，原文件不受影响。")
                .foregroundStyle(Color.mutedInk)
        }.font(.system(size: 12.5)).lineSpacing(2).padding(18).frame(width: 320)
    }

    private var top: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 5) {
                Text(role.name).font(.system(size: 21, weight: .bold)).lineLimit(1).help(role.name)
                Text("\(role.origin) · \(role.count) 个动作").font(.system(size: 12)).foregroundStyle(Color.mutedInk)
            }
            Spacer(minLength: 2)
            if role.owned {
                Menu {
                    Button("重命名…") { renaming = role }
                    Divider()
                    Button("移除角色…", role: .destructive) { removing = role }
                } label: {
                    Image(systemName: "ellipsis.circle").font(.system(size: 18)).foregroundStyle(Color.mutedInk)
                }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().frame(width: 30, height: 34)
                    .help("管理角色").accessibilityLabel("管理角色").disabled(wardrobe.busy)
            }
            if active {
                Label("正在使用", systemImage: "checkmark.circle.fill").font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Color.tealShade).fixedSize()
            } else {
                Button("设为桌宠") { wardrobe.use(role.id) }.buttonStyle(RoleButtonStyle(primary: true))
                    .disabled(wardrobe.busy || unavailable).fixedSize()
            }
        }.frame(height: 48).padding(.bottom, 17)
    }

    private var stage: some View {
        GeometryReader { geometry in
            let edge = min(geometry.size.width, geometry.size.height)
            ZStack {
                LinearGradient(
                    colors: [Color.dynamic(0xeaf1ff, 0x222f48), Color.dynamic(0xf4f6ff, 0x2f354c)],
                    startPoint: .topLeading, endPoint: .bottomTrailing)
                Circle().fill(Color.dynamic(0xffffff, 0x697ea3).opacity(0.11)).frame(width: edge * 1.36).offset(
                    y: edge * 0.51)
                ForEach(0..<4) { i in
                    Image(systemName: "sparkle").font(.system(size: [17.0, 9, 14, 9][i]))
                        .foregroundStyle(
                            i == 2 ? Color.dynamic(0xe1b46e, 0xd8a859) : Color.dynamic(0xb0c6ee, 0x586d9d)
                        )
                        .offset(x: edge * [-0.55, -0.43, 0.5, 0.59][i], y: edge * [-0.18, -0.24, -0.26, 0.12][i])
                }.accessibilityHidden(true)
                Ellipse().fill(Color.dynamic(0x718cca, 0x071023).opacity(0.16))
                    .frame(width: edge * 0.54, height: edge * 0.065).offset(y: edge * 0.364).blur(radius: 2)
                CharacterPreview(
                    role: role, pose: pose, paused: wardrobe.paused, occluded: wardrobe.occluded,
                    unavailable: $unavailable
                )
                .frame(width: edge, height: edge).allowsHitTesting(false).accessibilityHidden(true)
            }.frame(width: geometry.size.width, height: geometry.size.height)
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(alignment: .bottomLeading) {
                    if role.canEdit {
                        Button {
                            wardrobe.toggleFrame(role)
                        } label: {
                            Label(
                                role.circular ? "显示全图" : "圆形裁剪",
                                systemImage: role.circular ? "rectangle" : "circle"
                            )
                            .font(.system(size: 11.5, weight: .medium)).foregroundStyle(Color.ink)
                            .padding(.horizontal, 10).frame(height: 29)
                            .background(Color.surface.opacity(0.88), in: Capsule())
                        }.buttonStyle(.plain).padding(12).disabled(!acceptsAction)
                            .help("只改变显示方式，保留所有动作的原始素材")
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if !reduceMotion && role.format != .image {
                        ToolButton(
                            icon: wardrobe.paused ? "play.fill" : "pause.fill",
                            hint: wardrobe.paused ? "播放预览" : "暂停预览", side: 30
                        ) { wardrobe.paused.toggle() }
                        .background(Color.surface.opacity(0.8), in: Circle()).padding(12)
                    }
                }
        }
    }

    private var actions: some View {
        HStack(spacing: 3) {
            ForEach(PetPose.allCases, id: \.self) { item in
                let chosen = item == pose
                Button {
                    wardrobe.pose = item
                    wardrobe.paused = false
                } label: {
                    VStack(spacing: 6) {
                        Image(systemName: item.glyph).font(.system(size: 16, weight: .medium)).frame(height: 19)
                        Text(item.title).font(.system(size: 11.5, weight: chosen ? .semibold : .regular))
                            .lineLimit(1)
                    }.foregroundStyle(chosen ? Color.ocean : .mutedInk)
                        .frame(maxWidth: .infinity).frame(height: 57)
                        .background(
                            chosen ? Color.cloud : .clear,
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                        )
                        .contentShape(Rectangle())
                }.buttonStyle(.plain).help("预览\(item.title)").accessibilityLabel("预览\(item.title)")
                    .accessibilityAddTraits(chosen ? [.isSelected] : [])
            }
        }.padding(.vertical, 14)
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Text(statusLine).font(.system(size: 12)).foregroundStyle(unavailable ? Color.roseShade : .mutedInk)
                .lineLimit(1).help(statusLine)
            Spacer(minLength: 2)
            if role.canEdit {
                if !inherited && pose != .resting {
                    Button("沿用待机") {
                        clearing = role
                    }.buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(Color.mutedInk)
                        .disabled(!acceptsAction).help("移除这个动作的自定义素材")
                }
                Button("更换\(pose.title)素材…") { wardrobe.choose(replacing: pose) }
                    .buttonStyle(ChipButtonStyle()).disabled(!acceptsAction)
            } else {
                Label("仅预览，不发送提醒", systemImage: "bell.slash").font(.system(size: 11.5)).foregroundStyle(
                    Color.mutedInk)
            }
        }.frame(height: 30)
    }
}
