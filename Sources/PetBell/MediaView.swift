import AVFoundation
import AppKit
import OSLog
import VideoToolbox

private final class PlaybackResources {
    var observer: NSObjectProtocol?
    var failure: NSObjectProtocol?
    var timer: Timer?
    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        if let failure { NotificationCenter.default.removeObserver(failure) }
        timer?.invalidate()
    }
}

/// A local, muted AVFoundation player. The source files are never transcoded or modified.
@MainActor final class MediaView: NSView {
    let painting = CALayer()
    private let player = AVQueuePlayer()
    private let resources = PlaybackResources()
    private var itemIDs = Set<ObjectIdentifier>()
    private var pose: PetPose?
    private var frameNumber = 0
    private var playlist: [URL] = []
    private var next = 0
    private var role: Companion?
    private var wide = false
    private var showingBackup = false
    private var loadJob: Task<Void, Never>?
    private var orientationJob: Task<Void, Never>?
    private var orientations: [String: CGAffineTransform] = [:]
    private var sequence: FrameSequence?
    private let stateMark = CALayer()
    private let stateSymbol = CALayer()
    var onImport: (([URL]) -> Void)? {
        didSet {
            if onImport == nil { unregisterDraggedTypes() } else { registerForDraggedTypes([.fileURL]) }
        }
    }
    private var still = false
    private var reduce = false
    private var economical = false
    private var epoch = 0
    private var drawn = 0
    private var lastDraw: CFTimeInterval = 0
    private var retries = 0
    #if DEBUG
        var diagnostics: String {
            let image = painting.contents.map { $0 as! CGImage }
            return
                "frames=\(drawn) time=\(player.currentTime().seconds) size=\(image?.width ?? 0)x\(image?.height ?? 0) alpha=\(image?.alphaInfo.rawValue ?? 0) queue=\(player.items().count)"
        }
    #endif
    private var mouseStart: NSPoint?
    private var origin: NSPoint?
    private var moved = false
    var dragging: Bool { mouseStart != nil }
    var onDrag: ((NSPoint, Bool) -> Void)?
    var onFallback: ((Bool) -> Void)?
    private let log = Logger(subsystem: "io.petbell.companion", category: "Playback")
    var onClick: (() -> Void)?
    var onMenu: ((NSEvent) -> Void)?
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        layer?.isOpaque = false
        layer?.masksToBounds = true
        painting.contentsGravity = .resizeAspect
        layer?.addSublayer(painting)
        stateMark.isHidden = true
        stateMark.shadowOffset = CGSize(width: 0, height: -1)
        stateMark.shadowOpacity = 0.12
        stateMark.shadowRadius = 2
        stateMark.borderWidth = 1.75
        stateMark.borderColor = NSColor.white.cgColor
        stateSymbol.contentsGravity = .resizeAspect
        stateMark.addSublayer(stateSymbol)
        layer?.addSublayer(stateMark)
        player.isMuted = true
        player.actionAtItemEnd = .advance
        player.automaticallyWaitsToMinimizeStalling = false
        player.preventsDisplaySleepDuringVideoPlayback = false
        resources.observer = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime, object: nil, queue: .main
        ) { [weak self] event in
            guard let item = event.object as? AVPlayerItem else { return }
            let id = ObjectIdentifier(item)
            Task { @MainActor in
                guard let self, self.itemIDs.remove(id) != nil else { return }
                self.replenish()
            }
        }
        resources.failure = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemFailedToPlayToEndTime, object: nil, queue: .main
        ) { [weak self] event in
            guard let item = event.object as? AVPlayerItem else { return }
            let id = ObjectIdentifier(item)
            Task { @MainActor in
                guard let self, self.itemIDs.remove(id) != nil else { return }
                self.fallback()
            }
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel("伴铃桌宠，点按查看任务，拖动调整位置")
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isOpaque: Bool { false }
    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let w = bounds.height * 640 / 360
        let diameter = min(bounds.width, bounds.height) * 0.79
        let circle = role?.circular == true && !showingBackup
        let extent: CGSize
        if circle {
            extent = CGSize(width: diameter, height: diameter)
        } else if !playlist.isEmpty && wide {
            extent = CGSize(width: w, height: bounds.height)
        } else {
            extent = bounds.insetBy(dx: bounds.width * 0.085, dy: bounds.height * 0.07).size
        }
        let vertical = abs(painting.affineTransform().b) > 0.5
        painting.bounds = CGRect(
            origin: .zero, size: vertical ? CGSize(width: extent.height, height: extent.width) : extent)
        painting.position = CGPoint(x: bounds.midX, y: bounds.midY)
        painting.contentsGravity = circle ? .resizeAspectFill : .resizeAspect
        painting.masksToBounds = circle
        painting.cornerRadius = circle ? diameter / 2 : 0
        let side = max(18, min(44, min(bounds.width, bounds.height) * 0.19))
        stateMark.frame = CGRect(x: bounds.width * 0.93 - side, y: bounds.height * 0.10, width: side, height: side)
        stateMark.cornerRadius = side / 2
        stateSymbol.frame = stateMark.bounds.insetBy(dx: side * 0.23, dy: side * 0.23)
        CATransaction.commit()
    }
    private func updateMark(_ pose: PetPose?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        stateMark.isHidden = pose == nil
        guard let pose else { return }
        let style: (String, NSColor)
        switch pose {
        case .waiting: style = ("questionmark", .systemOrange)
        case .cheering: style = ("checkmark", .systemGreen)
        case .upset: style = ("exclamationmark", .systemRed)
        case .busy: style = ("ellipsis", .systemBlue)
        case .sleepy: style = ("moon.fill", .systemIndigo)
        default: style = (pose.glyph, .systemBlue)
        }
        stateMark.backgroundColor = style.1.cgColor
        let config = NSImage.SymbolConfiguration(pointSize: 46, weight: .bold)
            .applying(.init(paletteColors: [.white]))
        let symbol = NSImage(systemSymbolName: style.0, accessibilityDescription: nil)?.withSymbolConfiguration(
            config)
        stateSymbol.contents = symbol?.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }
    private func replenish() {
        guard !playlist.isEmpty, !still, !reduce else { return }
        for _ in 0..<2 where player.items().count < 2 {
            let item = AVPlayerItem(asset: CharacterImages.movie(playlist[next % playlist.count]))
            // Deliver the movie's own transparent frames into this window's backing layer.
            // A separate AVPlayerLayer can report ready while leaving a borderless panel empty.
            let video = AVPlayerItemVideoOutput(pixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
            ])
            video.suppressesPlayerRendering = true
            item.add(video)
            item.preferredForwardBufferDuration = 1.5
            if !player.canInsert(item, after: nil) { break }
            itemIDs.insert(ObjectIdentifier(item))
            player.insert(item, after: nil)
            next += 1
        }
        if player.rate == 0 { player.play() }
    }
    func suspend() {
        orientationJob?.cancel()
        orientationJob = nil
        orientations.removeAll()
        loadJob?.cancel()
        loadJob = nil
        sequence = nil
        role = nil
        player.pause()
        itemIDs.removeAll()
        player.removeAllItems()
        resources.timer?.invalidate()
        resources.timer = nil
        pose = nil
        playlist = []
        epoch += 1
    }
    func set(_ newPose: PetPose, media: URL?, snapshot: Bool = false, conserve: Bool = false) {
        set(newPose, role: media.map { Companion.legacy($0) } ?? .fallback, snapshot: snapshot, conserve: conserve)
    }
    func set(_ newPose: PetPose, role newRole: Companion, snapshot: Bool = false, conserve: Bool = false) {
        let reduced =
            NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            || (conserve && (newPose == .resting || newPose == .sleepy))
        guard
            newPose != pose || role != newRole || snapshot != still || reduce != reduced || economical != conserve
        else { return }
        if role?.id != newRole.id { painting.contents = nil }
        suspend()
        pose = newPose
        role = newRole
        still = snapshot
        reduce = reduced
        economical = conserve
        frameNumber = 0
        next = 0
        drawn = 0
        wide = false
        showingBackup = false
        updateMark(newRole.usesDefault(newPose) ? newPose : nil)
        needsLayout = true
        switch newRole.material(for: newPose) {
        case .fallback:
            fallback()
            return
        case .sheet(let url):
            loadFrames(url, sprite: true, pose: newPose)
            return
        case .image(let url):
            loadFrames(url, sprite: false, pose: newPose)
            return
        case .movies(let files, let crop):
            wide = crop
            playlist = files.filter { CharacterImages.localVideo($0) }
        }
        guard let first = playlist.first else {
            fallback()
            return
        }
        needsLayout = true
        layoutSubtreeIfNeeded()
        drawn = 0
        retries = 0
        lastDraw = CACurrentMediaTime()
        if !reduce && !still {
            if newRole.owned {
                let stamp = epoch, files = playlist
                orientationJob = Task { [weak self] in
                    for file in files {
                        let rotation = await CharacterImages.orientation(file)
                        guard let self, stamp == self.epoch, !Task.isCancelled else { return }
                        self.orientations[file.lastPathComponent] = rotation
                    }
                }
            }
            replenish()
            let clock = Timer(timeInterval: 1.0 / (economical ? 12 : 24), repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.presentFrame() }
            }
            clock.tolerance = 0.002
            RunLoop.main.add(clock, forMode: .common)
            resources.timer = clock
        }
        // Built-in clips ease in from a common neutral pose. Pick a readable action for a static preview.
        var posterTime = CMTime.zero
        if case .premium = newRole.source, reduced || snapshot {
            posterTime = CMTime(value: newPose == .wave ? 10 : 22, timescale: 24)
        }
        let token = epoch
        loadJob = Task { [weak self] in
            let frame = try? await CharacterImages.poster(first, at: posterTime)
            guard let self, token == self.epoch, self.drawn == 0, !self.playlist.isEmpty else { return }
            if let image = frame {
                self.present(image)
                if self.still || self.reduce { self.onFallback?(false) }
            } else if self.still || self.reduce {
                self.fallback()
            }
        }
    }
    private func loadFrames(_ url: URL, sprite: Bool, pose: PetPose) {
        let token = epoch
        let cat = role?.id == "orange"
        loadJob = Task { [weak self] in
            let animation = try? await CharacterFrames.shared.sequence(url, sprite: sprite, pose: pose, cat: cat)
            guard let self, token == self.epoch, !Task.isCancelled else { return }
            guard let animation, !animation.frames.isEmpty else {
                self.fallback()
                return
            }
            self.sequence = animation
            self.showFrame()
            self.onFallback?(false)
        }
    }
    private func showFrame() {
        guard let sequence else { return }
        let index = frameNumber
        present(sequence.frames[index])
        drawn += 1
        guard !reduce, !still, sequence.frames.count > 1 else { return }
        frameNumber = (index + 1) % sequence.frames.count
        let delay = max(economical ? 1.0 / 12 : 1.0 / 30, sequence.delays[index])
        let clock = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.showFrame() }
        }
        clock.tolerance = min(delay * 0.1, 0.016)
        RunLoop.main.add(clock, forMode: .common)
        resources.timer = clock
    }
    private func present(_ image: CGImage?, rotation: CGAffineTransform = .identity) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if painting.affineTransform() != rotation {
            painting.setAffineTransform(rotation)
            needsLayout = true
        }
        painting.contents = image
        CATransaction.commit()
    }
    private func presentFrame() {
        guard !playlist.isEmpty, !reduce, !still else { return }
        let time = CACurrentMediaTime()
        if time - lastDraw > 2.4 {
            // Keep the last visible frame while rebuilding a stalled queue once.
            if retries > 0 {
                let status = player.currentItem?.status.rawValue ?? -1
                let rate = player.rate
                let error = (player.currentItem?.error as? NSError)?.code ?? 0
                log.error(
                    "Video stalled. AV status=\(status,privacy:.public) rate=\(rate,privacy:.public) code=\(error,privacy:.public)"
                )
                fallback()
                return
            }
            retries += 1
            lastDraw = time
            itemIDs.removeAll()
            player.removeAllItems()
            replenish()
        }
        guard let item = player.currentItem else {
            replenish()
            return
        }
        if item.status == .failed {
            let code = (item.error as? NSError)?.code ?? 0
            log.error("Video read error code=\(code,privacy:.public)")
            fallback()
            return
        }
        var rotation = CGAffineTransform.identity
        if role?.owned == true, let url = (item.asset as? AVURLAsset)?.url {
            guard let transform = orientations[url.lastPathComponent] else { return }
            rotation = transform
        }
        guard let video = item.outputs.first as? AVPlayerItemVideoOutput else { return }
        let itemTime = video.itemTime(forHostTime: time)
        guard itemTime.isValid, video.hasNewPixelBuffer(forItemTime: itemTime),
            let buffer = video.copyPixelBuffer(forItemTime: itemTime, itemTimeForDisplay: nil)
        else { return }
        var image: CGImage?
        guard VTCreateCGImageFromCVPixelBuffer(buffer, options: nil, imageOut: &image) == noErr, let image else {
            return
        }
        present(image, rotation: rotation)
        if drawn == 0 { onFallback?(false) }
        drawn += 1
        lastDraw = time
        retries = 0
    }
    private func fallback() {
        guard pose != nil else { return }
        showingBackup = true
        onFallback?(role != .fallback)
        if role != .fallback { updateMark(nil) }
        frameNumber = 0
        resources.timer?.invalidate()
        player.pause()
        playlist = []
        itemIDs.removeAll()
        player.removeAllItems()
        needsLayout = true
        present(Assets.fallbackImage)
    }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard onImport != nil,
            sender.draggingPasteboard.canReadObject(
                forClasses: [NSURL.self],
                options: [.urlReadingFileURLsOnly: true])
        else { return [] }
        return .copy
    }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let onImport,
            let urls = sender.draggingPasteboard.readObjects(
                forClasses: [NSURL.self],
                options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty
        else { return false }
        onImport(urls)
        return true
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func accessibilityPerformPress() -> Bool {
        onClick?()
        return true
    }
    override func mouseDown(with e: NSEvent) {
        if e.modifierFlags.contains(.control) {
            onMenu?(e)
            return
        }
        mouseStart = NSEvent.mouseLocation
        origin = window?.frame.origin
        moved = false
    }
    override func mouseDragged(with e: NSEvent) {
        guard let start = mouseStart, let origin else { return }
        let dx = NSEvent.mouseLocation.x - start.x, dy = NSEvent.mouseLocation.y - start.y
        guard moved || hypot(dx, dy) > 3 else { return }
        moved = true
        onDrag?(NSPoint(x: origin.x + dx, y: origin.y + dy), false)
    }
    override func mouseUp(with e: NSEvent) {
        guard mouseStart != nil else { return }
        mouseStart = nil
        origin = nil
        if moved { onDrag?(window?.frame.origin ?? .zero, true) } else { onClick?() }
    }
    override func rightMouseDown(with e: NSEvent) { onMenu?(e) }
}
