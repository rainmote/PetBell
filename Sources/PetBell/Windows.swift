import AppKit
import PetBellCore
import SwiftUI

@MainActor private final class FirstClickHost<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@MainActor private final class Overlay: NSPanel {
    private let controls: Bool
    init(_ size: NSSize, controls: Bool = false) {
        self.controls = controls
        super.init(
            contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = controls
        level = controls ? .statusBar : .floating
        isFloatingPanel = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isMovable = false
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    }
    override var canBecomeKey: Bool { controls }
    override var canBecomeMain: Bool { false }
}

/// An accessory app has no main menu to dispatch the standard close shortcut.
@MainActor private final class LibraryWindow: NSWindow {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
            event.charactersIgnoringModifiers == "w", attachedSheet == nil
        {
            performClose(nil)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}
extension NSRect {
    func contained(by region: NSRect, inset: CGFloat = 4) -> NSRect {
        var r = self
        r.origin.x = round(max(region.minX + inset, min(r.minX, region.maxX - width - inset)))
        r.origin.y = round(max(region.minY + inset, min(r.minY, region.maxY - height - inset)))
        return r
    }
}
@MainActor final class Desktop: NSObject, NSWindowDelegate {
    let model: PetModel
    let surface = MediaView(frame: .zero)
    private var icon: NSStatusItem!
    private let pet = Overlay(NSSize(width: 168, height: 168))
    private let bubble = Overlay(NSSize(width: 273, height: 94))
    private let controls = Overlay(ControlPanel.size, controls: true)
    private let glance = Overlay(NSSize(width: GlancePanel.width, height: 152))
    private var trigger = GlanceTrigger()
    private var nextMeasure: TimeInterval = 0
    private var menuShowing = false
    private var clickMonitor: Any?
    private var localMonitor: Any?
    private var mouseTimer: Timer?
    private var observers = [NSObjectProtocol]()
    private var anchor = NSPoint.zero
    private var anchored = false
    private var lastPointer: CGFloat = 0
    private var lastAbove = false
    private var lastBell: String = ""
    private var lastB: UUID?
    private var roleWindow: NSWindow?
    private var passThrough = false
    private var paused = false
    private var controlAtPet = false

    init(_ model: PetModel) {
        self.model = model
        super.init()
        model.layout = { [weak self] in self?.refresh() }
        model.hidePanel = { [weak self] in self?.dismiss() }
        model.showActivity = { [weak self] in self?.openActivity() }
        model.hideGlance = { [weak self] in self?.closeGlance() }
        glance.title = "伴铃 · 任务速览"
        glance.hasShadow = true
        model.resetPosition = { [weak self] in self?.reset() }
        model.openRoles = { [weak self] in self?.openRoles() }
        surface.onImport = { [weak self] files in
            guard let self else { return }
            self.openRoles()
            Task { await self.model.wardrobe.add(files) }
        }
        model.openPanel = { [weak self] in self?.show(atPet: true) }
        model.quit = { NSApp.terminate(nil) }
        pet.contentView = surface
        pet.title = "伴铃 · 桌宠"
        controls.title = "伴铃 · 任务与设置"
        bubble.title = "伴铃 · 提醒"
        controls.contentView = FirstClickHost(rootView: ControlPanel(model: model))
        controls.contentView?.wantsLayer = true
        controls.contentView?.layer?.cornerRadius = 22
        controls.contentView?.layer?.cornerCurve = .continuous
        controls.contentView?.layer?.masksToBounds = true
        surface.onFallback = { [weak self] failed in
            guard let self, self.model.playbackUnavailable != failed else { return }
            self.model.playbackUnavailable = failed
            let message = "形象暂时无法显示，正在使用备用形象。请在角色库检查素材。"
            if failed {
                self.model.systemNote = message
            } else if self.model.systemNote == message {
                self.model.systemNote = ""
            }
        }
        surface.onClick = { [weak self] in
            guard let self else { return }
            if self.controls.isVisible {
                self.dismiss()
                return
            }
            self.model.wave()
            self.model.page = .activity
            self.show(atPet: true)
        }
        surface.onDrag = { [weak self] origin, finished in self?.move(to: origin, finished: finished) }
        surface.onMenu = { [weak self] event in self?.context(event) }
    }
    func launch() {
        icon = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        icon.button?.target = self
        icon.button?.action = #selector(statusClicked)
        icon.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        if let point = model.defaults.string(forKey: "anchor") {
            anchor = NSPointFromString(point)
            anchored =
                anchor.x.isFinite && anchor.y.isFinite
                && NSScreen.screens.contains { $0.visibleFrame.insetBy(dx: -2, dy: -2).contains(anchor) }
        }
        if !anchored { defaultAnchor() }
        refresh()
        observers.append(
            NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
            ) { [weak self] _ in
                Task { @MainActor in self?.checkScreens() }
            })
        for name in [
            NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification,
        ] {
            observers.append(
                NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) {
                    note in
                    guard
                        let application = note.userInfo?[NSWorkspace.applicationUserInfoKey]
                            as? NSRunningApplication,
                        let id = application.bundleIdentifier
                    else { return }
                    Task { @MainActor in SourceIcons.shared.refresh(bundleID: id) }
                })
        }
        for name in [
            NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification,
            NSWorkspace.screensDidSleepNotification, NSWorkspace.willSleepNotification,
            NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.sessionDidBecomeActiveNotification,
            NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
        ] {
            observers.append(
                NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) {
                    [weak self] n in
                    let eventName = n.name
                    Task { @MainActor in
                        guard let self else { return }
                        if [
                            NSWorkspace.screensDidSleepNotification, NSWorkspace.willSleepNotification,
                            NSWorkspace.sessionDidResignActiveNotification,
                        ].contains(eventName) {
                            self.paused = true
                            self.dismiss()
                        } else if eventName != NSWorkspace.accessibilityDisplayOptionsDidChangeNotification {
                            self.paused = false
                            self.model.resumeIfDue()
                            if eventName == NSWorkspace.didWakeNotification { self.model.requestRefresh() }
                        }
                        self.refresh()
                    }
                })
        }
        observers.append(
            NotificationCenter.default.addObserver(
                forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main
            ) { [weak self] _ in
                Task { @MainActor in self?.refresh() }
            })
        if model.setupPending { show(atPet: true) } else { model.start() }
    }
    private func screen(for point: NSPoint) -> NSScreen? {
        NSScreen.screens.first { $0.frame.contains(point) } ?? NSScreen.main ?? NSScreen.screens.first
    }
    private func defaultAnchor() {
        guard let bounds = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame else { return }
        anchor = NSPoint(x: bounds.maxX - model.size * 0.59 - 18, y: bounds.minY + 18)
        anchored = true
    }
    func reset() {
        defaultAnchor()
        model.petVisible = true
        passThrough = false
        refresh()
        model.save("anchor", NSStringFromPoint(anchor))
    }
    private func checkScreens() {
        if !NSScreen.screens.contains(where: { $0.frame.contains(anchor) }) { defaultAnchor() }
        refresh()
        if controls.isVisible { placeControls(atPet: controlAtPet) }
    }
    private func move(to p: NSPoint, finished: Bool) {
        if controls.isVisible { dismiss() }
        anchor = NSPoint(x: p.x + pet.frame.width / 2, y: p.y)
        if !finished && !model.drag { model.drag = true }
        if finished {
            model.drag = false
            model.save("anchor", NSStringFromPoint(anchor))
        }
        refresh()
    }
    func refresh() {
        guard let screen = screen(for: anchor) else {
            stopMouseTracking()
            return
        }
        let size = model.size
        let r = NSRect(x: anchor.x - size / 2, y: anchor.y, width: size, height: size)
        let rect = model.drag ? r : r.contained(by: screen.visibleFrame, inset: 2)
        if !model.drag { anchor = NSPoint(x: rect.midX, y: rect.minY) }
        if model.petVisible && !paused {
            if pet.frame != rect { pet.setFrame(rect, display: true) }
            surface.set(
                model.pose, role: model.wardrobe.active,
                conserve: model.conservePower || ProcessInfo.processInfo.isLowPowerModeEnabled)
            if !pet.isVisible { pet.orderFrontRegardless() }
        } else {
            closeGlance(lock: false)
            if pet.isVisible {
                surface.suspend()
                pet.orderOut(nil)
            }
        }
        if let b = model.balloon, (!model.quiet || b.demo), !model.drag, !paused {
            let region = screen.visibleFrame
            let size = BalloonView.size(for: model.balloons)
            let above = rect.maxY + size.height - 16 < region.maxY || rect.minY < region.minY + size.height - 16
            let y = above ? rect.maxY - 22 : rect.minY - size.height + 20
            let frame = NSRect(x: rect.midX - size.width / 2, y: y, width: size.width, height: size.height)
                .contained(by: region, inset: 0)
            let pointer = min(size.width - 51, max(27, rect.midX - frame.minX - 12))
            if lastB != b.id || lastPointer != pointer || lastAbove != above {
                bubble.contentView = FirstClickHost(
                    rootView: BalloonView(model: model, pointer: pointer, above: above))
                lastB = b.id
                lastAbove = above
                lastPointer = pointer
            }
            bubble.setFrame(frame, display: true)
            if !bubble.isVisible { bubble.orderFrontRegardless() }
        } else if bubble.isVisible {
            bubble.orderOut(nil)
        }
        updateMouseTracking()
        let name =
            model.quiet
            ? "bell.slash.fill"
            : !model.waiting.isEmpty || !model.unread.isEmpty
                ? "bell.badge.fill" : model.workingCount > 0 ? "bell.and.waves.left.and.right.fill" : "bell.fill"
        if name != lastBell {
            let image =
                NSImage(systemSymbolName: name, accessibilityDescription: "伴铃")
                ?? NSImage(systemSymbolName: "bell.fill", accessibilityDescription: "伴铃")
            image?.isTemplate = true
            icon?.button?.image = image
            lastBell = name
        }
        let count = model.waiting.isEmpty ? model.unread.count : model.waiting.count
        icon?.button?.title = count > 0 ? " " + String(count) : ""
        icon?.button?.toolTip =
            "伴铃 · \(model.workingCount) 项进行中 · \(model.waiting.count) 项待确认 · \(model.unread.count) 条未读"
        icon?.button?.imagePosition = count > 0 ? .imageLeft : .imageOnly
    }
    private func closeGlance(lock: Bool = true) {
        trigger.close(lock: lock)
        if glance.isVisible { glance.orderOut(nil) }
        if glance.contentView != nil { glance.contentView = nil }
        nextMeasure = 0
    }
    private func stopMouseTracking() {
        mouseTimer?.invalidate()
        mouseTimer = nil
    }
    private func updateMouseTracking() {
        guard model.petVisible, pet.isVisible, !paused, !passThrough else {
            stopMouseTracking()
            if passThrough {
                pet.ignoresMouseEvents = true
                closeGlance(lock: false)
            }
            return
        }
        // Hit-test transparent margins only while the pet can receive a click.
        if mouseTimer == nil {
            let clock = Timer(timeInterval: 1.0 / 18, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateMouse() }
            }
            clock.tolerance = 0.015
            RunLoop.main.add(clock, forMode: .common)
            mouseTimer = clock
        }
        updateMouse(force: true)
    }
    private func updateMouse(force: Bool = false) {
        trackGlance(point: NSEvent.mouseLocation, time: ProcessInfo.processInfo.systemUptime, force: force)
    }
    private func trackGlance(point p: NSPoint, time: TimeInterval, force: Bool = false) {
        guard pet.isVisible, !paused, !model.drag, !surface.dragging else {
            closeGlance()
            return
        }
        let f = pet.frame
        let x = (p.x - f.midX) / (f.width * 0.367), y = (p.y - f.midY) / (f.height * 0.423)
        let overPet = x * x + y * y <= 1.12
        let ignore = passThrough || !overPet
        if pet.ignoresMouseEvents != ignore { pet.ignoresMouseEvents = ignore }
        guard model.hoverEnabled, !passThrough, !model.setupPending, !controls.isVisible, !menuShowing,
            roleWindow?.isKeyWindow != true
        else {
            closeGlance(lock: overPet)
            return
        }
        let zone = GlancePlacement.zone(p, overPet: overPet, pet: f, panel: glance.isVisible ? glance.frame : nil)
        guard trigger.update(zone, at: time) else {
            if glance.isVisible { closeGlance(lock: false) }
            return
        }
        guard force || !glance.isVisible || time >= nextMeasure else { return }
        nextMeasure = time + 0.7
        guard let area = screen(for: anchor)?.visibleFrame else {
            closeGlance()
            return
        }
        let state = model.glance()
        var size = GlancePanel.size(for: state)
        size.height = min(size.height, area.height - 14)
        let rect = GlancePlacement.frame(
            pet: f, screen: area, bubble: bubble.isVisible ? bubble.frame : nil, size: size)
        // Keep a live list fixed under the pointer. A balloon timing out must not move the target.
        var target = rect
        if glance.isVisible, area.contains(glance.frame),
            !glance.frame.intersects(f.insetBy(dx: f.width * 0.13, dy: 0)),
            (!bubble.isVisible || !glance.frame.intersects(bubble.frame.insetBy(dx: 10, dy: 11)))
        {
            let old = glance.frame
            target = NSRect(x: old.minX, y: old.maxY - rect.height, width: rect.width, height: rect.height)
                .contained(by: area, inset: 6)
        }
        if glance.frame != target { glance.setFrame(target, display: true) }
        if !glance.isVisible {
            let content = FirstClickHost(rootView: GlancePanel(model: model))
            content.frame = NSRect(origin: .zero, size: target.size)
            content.sizingOptions = []
            glance.contentView = content
            glance.orderFrontRegardless()
        }
    }
    #if DEBUG
        var trackingMouse: Bool { mouseTimer?.isValid == true }
        var ignoresClicks: Bool { pet.ignoresMouseEvents }
        var glanceState: (frame: NSRect, pet: NSRect, visible: Bool, key: Bool) {
            (glance.frame, pet.frame, glance.isVisible, glance.canBecomeKey)
        }
        func checkPointer(_ position: NSPoint, time: TimeInterval) {
            trackGlance(point: position, time: time, force: true)
        }
    #endif
    @objc private func statusClicked() {
        closeGlance()
        if NSApp.currentEvent?.type == .rightMouseUp {
            menuShowing = true
            defer { menuShowing = false }
            let menu = makeMenu()
            icon.menu = menu
            icon.button?.performClick(nil)
            icon.menu = nil
            return
        }
        if controls.isVisible { dismiss() } else { show(atPet: false) }
    }
    func show(atPet: Bool) {
        closeGlance()
        if controls.isVisible { dismiss() }
        controlAtPet = atPet
        model.setPanelVisible(true)
        placeControls(atPet: atPet)
        controls.makeKeyAndOrderFront(nil)
        clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) {
            [weak self] _ in
            Task { @MainActor in self?.dismiss() }
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown]) {
            [weak self] event in
            guard let self else { return event }
            if event.type == .keyDown && event.keyCode == 53 {
                self.dismiss()
                return nil
            }
            if event.window === self.bubble { self.dismiss() }
            return event
        }
    }
    private func placeControls(atPet: Bool) {
        guard let fallback = screen(for: anchor) else { return }
        let rect: NSRect
        let width = ControlPanel.size.width
        let button = atPet ? nil : icon?.button
        let area = (button?.window?.screen ?? fallback).visibleFrame
        let height = min(ControlPanel.size.height, max(260, area.height - 16))
        if model.panelHeight != height { model.panelHeight = height }
        if let button, let window = button.window {
            let trigger = window.convertToScreen(button.convert(button.bounds, to: nil))
            rect = NSRect(x: trigger.midX - width / 2, y: area.maxY - height - 7, width: width, height: height)
                .contained(by: area, inset: 7)
        } else {
            let frame = pet.frame
            let x = frame.midX > area.midX ? frame.minX - width + 8 : frame.maxX - 8
            rect = NSRect(x: x, y: frame.midY - 170, width: width, height: height).contained(by: area, inset: 8)
        }
        controls.setFrame(rect, display: true)
    }
    func dismiss() {
        model.setPanelVisible(false)
        if let clickMonitor {
            NSEvent.removeMonitor(clickMonitor)
            self.clickMonitor = nil
        }
        if let localMonitor {
            NSEvent.removeMonitor(localMonitor)
            self.localMonitor = nil
        }
        if controls.isVisible {
            controls.orderOut(nil)
            NotificationCenter.default.post(name: .petBellPanelDismissed, object: nil)
        }
    }
    private func item(_ label: String, _ selector: Selector) -> NSMenuItem {
        let entry = NSMenuItem(title: label, action: selector, keyEquivalent: "")
        entry.target = self
        return entry
    }
    private func makeMenu() -> NSMenu {
        let menu = NSMenu(title: "伴铃")
        menu.addItem(item("查看任务", #selector(openActivity)))
        menu.addItem(item("接入状态", #selector(openLinks)))
        menu.addItem(item("角色库…", #selector(openRoles)))
        let quick = NSMenuItem(title: "快速切换角色", action: nil, keyEquivalent: "")
        let sub = NSMenu(title: quick.title)
        sub.autoenablesItems = false
        let byName = Dictionary(grouping: model.wardrobe.roles, by: \.name)
        for role in model.wardrobe.roles {
            let label = byName[role.name]?.count == 1 ? role.name : "\(role.name)（\(role.origin)）"
            let choice = item(label, #selector(chooseRole(_:)))
            choice.representedObject = role.id
            choice.state = role.id == model.wardrobe.activeID ? .on : .off
            choice.isEnabled = !model.wardrobe.busy
            sub.addItem(choice)
        }
        quick.submenu = sub
        menu.addItem(quick)
        menu.addItem(item("偏好设置…", #selector(openSettings)))
        menu.addItem(item("连接诊断…", #selector(openHealth)))
        menu.addItem(.separator())
        menu.addItem(item("试一试完成提醒", #selector(testDone)))
        menu.addItem(item("试一试等待确认", #selector(testWait)))
        menu.addItem(.separator())
        menu.addItem(item(model.quiet ? "恢复提醒" : "开启免打扰", #selector(toggleQuiet)))
        menu.addItem(item("免打扰 15 分钟", #selector(quietShort)))
        menu.addItem(item("免打扰 1 小时", #selector(quietHour)))
        menu.addItem(item(model.petVisible ? "隐藏桌宠" : "显示桌宠", #selector(togglePet)))
        menu.addItem(item(passThrough ? "关闭点击穿透" : "点击穿透（从菜单栏恢复）", #selector(togglePassThrough)))
        menu.addItem(item("放回右下角", #selector(homePet)))
        menu.addItem(.separator())
        menu.addItem(item("退出伴铃", #selector(finish)))
        return menu
    }
    private func context(_ e: NSEvent) {
        closeGlance()
        menuShowing = true
        defer { menuShowing = false }
        dismiss()
        NSMenu.popUpContextMenu(makeMenu(), with: e, for: surface)
    }
    @objc private func openActivity() {
        model.page = .activity
        show(atPet: true)
    }
    @objc private func openLinks() {
        model.page = .links
        show(atPet: true)
    }
    @objc private func openSettings() {
        model.page = .settings
        show(atPet: true)
    }
    @objc private func openHealth() {
        model.page = .health
        show(atPet: true)
    }
    @objc private func quietShort() { model.snooze(minutes: 15) }
    @objc private func quietHour() { model.snooze(minutes: 60) }
    @objc private func testDone() { model.test(.completed) }
    @objc private func testWait() { model.test(.waiting) }
    @objc private func toggleQuiet() { model.quiet.toggle() }
    @objc private func togglePet() { model.petVisible.toggle() }
    @objc func togglePassThrough() {
        passThrough.toggle()
        updateMouseTracking()
    }
    @objc private func homePet() { reset() }
    @objc private func finish() { NSApp.terminate(nil) }
    @objc private func chooseRole(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        model.wardrobe.select(id)
        model.wardrobe.use(id)
    }
    @objc private func openRoles() {
        closeGlance()
        dismiss()
        if roleWindow == nil {
            let wardrobe = model.wardrobe
            if !wardrobe.busy { wardrobe.select(wardrobe.activeID) }
            let panel = LibraryWindow(
                contentRect: NSRect(origin: .zero, size: CharacterLibrary.size),
                styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                backing: .buffered, defer: false)
            panel.isReleasedWhenClosed = false
            panel.title = "伴铃 · 角色库"
            panel.titleVisibility = .hidden
            panel.titlebarAppearsTransparent = true
            panel.isMovableByWindowBackground = false
            panel.contentMinSize = CharacterLibrary.minimum
            panel.contentView = NSHostingView(rootView: CharacterLibrary(wardrobe: wardrobe))
            panel.delegate = self
            panel.center()
            roleWindow = panel
            wardrobe.window = panel
            wardrobe.occluded = false
        }
        NSApp.activate(ignoringOtherApps: true)
        roleWindow?.deminiaturize(nil)
        roleWindow?.makeKeyAndOrderFront(nil)
    }
    func windowDidChangeOcclusionState(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === roleWindow else { return }
        model.wardrobe.occluded = !window.occlusionState.contains(.visible)
    }
    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === roleWindow else { return }
        window.contentView = nil
        window.delegate = nil
        roleWindow = nil
        model.wardrobe.window = nil
    }
    #if DEBUG
        var verificationState: (visible: Bool, rect: NSRect, anchored: Bool, nonActivating: Bool) {
            let correct = NSScreen.screens.contains { $0.visibleFrame.contains(bubble.frame) }
            return (bubble.isVisible, bubble.frame, correct, !bubble.canBecomeKey && !pet.canBecomeKey)
        }
    #endif
    func shutdown() {
        paused = true
        stopMouseTracking()
        closeGlance()
        roleWindow?.close()
        dismiss()
        model.stop()
        surface.suspend()
        if let icon { NSStatusBar.system.removeStatusItem(icon) }
        for o in observers {
            NotificationCenter.default.removeObserver(o)
            NSWorkspace.shared.notificationCenter.removeObserver(o)
        }
    }
}
