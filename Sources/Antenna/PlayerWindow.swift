import AVFoundation
import AntennaCore
import AppKit
import Combine
import SwiftUI

/// Borderless, normal-level window that shows only the video.
final class PlayerWindow: NSWindow {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        Offscreen.isOn ? frameRect : super.constrainFrameRect(frameRect, to: screen)
    }

    static let cornerRadius: CGFloat = 10
    var isPlayerFullScreen = false
    /// Minimizing moves a picture into the Dock, so tests replace it.
    lazy var miniaturizeWindow: (Any?) -> Void = { [unowned self] in miniaturize($0) }

    init(frame: NSRect) {
        super.init(contentRect: frame, styleMask: [.borderless, .resizable, .miniaturizable], backing: .buffered, defer: false)
        level = .normal // never floating; no "always on top" exists in v1
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isMovableByWindowBackground = false // dragging is handled by PlayerRootView so the mute button never drags
        isReleasedWhenClosed = false
        title = "Antenna"
        contentAspectRatio = NSSize(width: 16, height: 9)
        minSize = NSSize(width: FrameRules.minSize.width, height: FrameRules.minSize.height)
        collectionBehavior = [.managed, .participatesInCycle, .fullScreenNone]
        tabbingMode = .disallowed
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    // AppKit's own Close and Minimize press the title bar buttons, which a borderless window does not have.
    override func performClose(_ sender: Any?) { close() }
    override func performMiniaturize(_ sender: Any?) { miniaturizeWindow(sender) }
    override func validateMenuItem(_ item: NSMenuItem) -> Bool {
        item.action == #selector(performClose(_:)) || item.action == #selector(performMiniaturize(_:)) || super.validateMenuItem(item)
    }
}

// MARK: - Coordinate helpers

enum ScreenGeometry {
    /// Height of the primary display (the one at AppKit origin 0,0), used to flip between AppKit and Quartz coordinates.
    static var primaryHeight: CGFloat {
        (NSScreen.screens.first { $0.frame.origin == .zero } ?? NSScreen.screens.first)?.frame.height ?? 0
    }

    /// AppKit (bottom-left origin) -> global top-left origin.
    static func topLeftRect(fromAppKit r: NSRect) -> CGRect {
        CGRect(x: r.minX, y: primaryHeight - r.maxY, width: r.width, height: r.height)
    }

    /// Global top-left origin -> AppKit (bottom-left origin).
    static func appKitRect(fromTopLeft r: CGRect) -> NSRect {
        NSRect(x: r.minX, y: primaryHeight - r.minY - r.height, width: r.width, height: r.height)
    }

    static var displays: [DisplayInfo] {
        NSScreen.screens.map {
            DisplayInfo(name: $0.localizedName, frame: topLeftRect(fromAppKit: $0.frame), isMain: $0.frame.origin == .zero,
                        visible: topLeftRect(fromAppKit: $0.visibleFrame))
        }
    }

    /// NSWindow.screen can lag a programmatic move. Use the actual window frame
    /// when choosing where full-screen playback, the guide, and Quick Switch open.
    @MainActor static func display(containing frame: NSRect) -> NSScreen? {
        func overlap(_ screen: NSScreen) -> CGFloat {
            let intersection = frame.intersection(screen.frame)
            return intersection.isNull ? 0 : intersection.width * intersection.height
        }
        return NSScreen.screens.filter { overlap($0) > 0 }.max { overlap($0) < overlap($1) }
    }
}

// MARK: - Root view

/// Holds the video, the mute button, the hover bar and the "Channel unavailable" line.
/// Handles dragging, edge resizing, pointer tracking and the player keys.
final class PlayerRootView: NSView {
    private let model: AppModel
    private let videoView: VideoView
    private let muteButton: MuteButtonView
    private let barHost: PassThroughHostingView<HoverBarView>
    private let unavailableHost: PassThroughHostingView<RegionStatusView>
    private var statusScale: CGFloat = 1
    /// The pirate, from the opening of the window until the first picture; nil for the rest of the app's life.
    private(set) var startScreen: PirateStartView?
    private var start = StartScreenProgress()
    private var startSeenLongEnough = false
    private let castHost: PassThroughHostingView<CastStatusView>
    private let overlayState = OverlayState()
    private var cancellables: Set<AnyCancellable> = []
    private var fadeWork: DispatchWorkItem?
    private var pointerInside = false
    private var pointer: CGPoint? // top-left origin, view coordinates
    private var floatingControlSize = CGSize(width: 668, height: 376)
    /// Test hook: a simulated pointer location (top-left origin). When set, real pointer events are ignored.
    var simulatedPointer: CGPoint? { didSet { pointerInside = simulatedPointer != nil; pointer = simulatedPointer; updateOverlays(animated: false) } }
    var onOpenGuide: () -> Void = {}
    var onQuickSwitch: () -> Void = {}
    var onToggleFullScreen: () -> Void = {}
    var onToggleBatman: () -> Void = {}
    var isPlayerFullScreen = false {
        didSet {
            overlayState.isFullScreen = isPlayerFullScreen
            layer?.cornerRadius = isPlayerFullScreen || isDocked ? 0 : PlayerWindow.cornerRadius
            window?.invalidateCursorRects(for: self)
            needsLayout = true
        }
    }
    var fullScreenSafeInsets = NSEdgeInsets() { didSet { needsLayout = true } }
    var videoRectForShot: NSRect { videoView.frame }
    /// True while the view lives in the guide window: no window drag/resize, no hover bar; the mute button stays.
    var isDocked = false {
        didSet {
            guard isDocked != oldValue else { return }
            layer?.cornerRadius = isDocked ? 0 : PlayerWindow.cornerRadius
            window?.invalidateCursorRects(for: self)
            if isDocked { skipStartScreen() }
            updateOverlays(animated: false)
        }
    }

    static let resizeBand: CGFloat = 6

    init(model: AppModel) {
        self.model = model
        videoView = VideoView(controller: model.playerController)
        muteButton = MuteButtonView()
        barHost = PassThroughHostingView(rootView: HoverBarView(model: model, overlay: overlayState, openGuide: {}, quickSwitch: {}, toggleFullScreen: {}, toggleBatman: {}))
        unavailableHost = PassThroughHostingView(rootView: RegionStatusView(controller: model.playerController, reload: {}))
        castHost = PassThroughHostingView(rootView: CastStatusView(session: model.casting))
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = PlayerWindow.cornerRadius
        layer?.masksToBounds = true
        layer?.backgroundColor = NSColor.black.cgColor

        barHost.rootView = HoverBarView(model: model, overlay: overlayState, openGuide: { [weak self] in self?.onOpenGuide() },
                                        quickSwitch: { [weak self] in self?.onQuickSwitch() },
                                        toggleFullScreen: { [weak self] in self?.onToggleFullScreen() },
                                        toggleBatman: { [weak self] in self?.onToggleBatman() })
        unavailableHost.rootView = RegionStatusView(controller: model.playerController, reload: { [weak model] in model?.playerController.reload() })
        muteButton.onToggle = { [weak model] in model?.toggleMute() }

        for v in [videoView, barHost, unavailableHost, castHost, muteButton] as [NSView] { addSubview(v) }
        barHost.alphaValue = 0
        unavailableHost.isHidden = true
        videoView.onPictureChange = { [weak self] in self?.updateOverlays(animated: true) }

        model.objectWillChange.sink { [weak self] _ in
            DispatchQueue.main.async { self?.updateOverlays(animated: true) }
        }.store(in: &cancellables)
        updateOverlays(animated: false)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    var barVisible: Bool { barHost.alphaValue > 0.5 && !barHost.isHidden }
    var muteVisible: Bool { !muteButton.isHidden }
    var muteButtonRectForProof: NSRect { muteButton.frame }
    var barRectForProof: NSRect { barHost.frame }
    var unavailableVisible: Bool { !unavailableHost.isHidden }

    override func layout() {
        super.layout()
        let safe = isPlayerFullScreen ? FullScreenLayout.safeRect(in: bounds, insets: fullScreenSafeInsets) : bounds
        videoView.frame = isPlayerFullScreen ? FullScreenLayout.picture(in: safe) : bounds
        if !isPlayerFullScreen { floatingControlSize = safe.size }
        let scale: CGFloat = isPlayerFullScreen ? 1.5 : 1
        let mute = MuteButtonGeometry.rect(in: floatingControlSize)
        let side = mute.width * scale
        let margin = (floatingControlSize.height * MuteButtonGeometry.marginFraction).rounded(.down) * scale
        muteButton.frame = NSRect(x: safe.maxX - margin - side, y: safe.maxY - margin - side, width: side, height: side)
        let barHeight = min(safe.height, max(26, (floatingControlSize.height * 0.075).rounded()) * scale)
        barHost.frame = NSRect(x: safe.minX, y: safe.minY, width: safe.width, height: barHeight)
        if scale != statusScale {
            statusScale = scale
            unavailableHost.rootView = RegionStatusView(controller: model.playerController, scale: scale,
                                                        reload: { [weak model] in model?.playerController.reload() })
        }
        let u = NSSize(width: min(bounds.width, 360 * scale), height: 100 * scale)
        unavailableHost.frame = NSRect(x: (bounds.width - u.width) / 2, y: (bounds.height - u.height) / 2, width: u.width, height: u.height)
        castHost.frame = unavailableHost.frame
        startScreen?.frame = bounds
        updateOverlays(animated: false)
    }

    // MARK: Start screen

    /// Once, when the app opens its window.
    func showStartScreen() {
        guard startScreen == nil, !start.ended else { return }
        let view = PirateStartView(frame: bounds)
        guard view.isReady else { start.skip(); return }
        addSubview(view, positioned: .above, relativeTo: castHost)
        // The controls stay on top, as they are over any picture.
        addSubview(barHost, positioned: .above, relativeTo: view)
        addSubview(muteButton, positioned: .above, relativeTo: barHost)
        view.onSeenChange = { [weak self] in self?.updateOverlays(animated: false) }
        startScreen = view
        // Silent like its pictures: the channel is heard once it can be seen.
        model.playerController.holdsSound = true
        // Counted from the first turn of the run loop, when the window is up.
        DispatchQueue.main.async {
            DispatchQueue.main.asyncAfter(deadline: .now() + StartScreenProgress.shortest) { [weak self] in
                self?.startSeenLongEnough = true
                self?.updateOverlays(animated: true)
            }
        }
        updateOverlays(animated: false)
    }

    func skipStartScreen() {
        guard let view = startScreen else { return }
        start.skip(); startScreen = nil
        model.playerController.holdsSound = false
        view.leave(fading: false)
        updateOverlays(animated: false)
    }

    private func updateStartScreen() {
        guard let view = startScreen else { return }
        let player = model.playerController
        let stopped = player.playSessionCount > 0 && player.phase == .idle
        // No frame is drawn for a window nobody sees: there the playing channel itself is the last step.
        var reached = player.startStep
        if case .playing = player.phase, !view.isSeen { reached = .picture }
        start.observe(channel: model.current?.id, reached: reached, seenLongEnough: startSeenLongEnough,
                      over: player.isUnavailable || player.showsReloadButton || stopped || model.casting.isActive || model.casting.notice != nil || model.isBatmanActive)
        view.show(start.fraction, channel: model.current?.name)
        guard start.ended else { return }
        startScreen = nil
        player.holdsSound = false
        view.leave(fading: start.step == .picture)
    }

    // MARK: Overlays

    func updateOverlays(animated: Bool) {
        updateStartScreen()
        muteButton.muted = model.isSilent
        muteButton.isHidden = !HoverZone.showsMuteButton(pointerInside: pointerInside, muted: model.isSilent)
        castHost.isHidden = !model.casting.isActive && model.casting.notice == nil
        videoView.isHidden = model.casting.isActive
        unavailableHost.isHidden = startScreen != nil || model.casting.isActive || model.casting.notice != nil || (!model.playerController.showsReloadButton && !model.playerController.showsLoading && model.playerController.connectingCountry == nil)
        let overPicture = videoView.showsPicture
        if unavailableHost.rootView.overPicture != overPicture { unavailableHost.rootView.overPicture = overPicture }
        let safe = isPlayerFullScreen ? FullScreenLayout.safeRect(in: bounds, insets: fullScreenSafeInsets) : bounds
        // The strip beside the notch lies above the safe area and belongs to the bar.
        let safePointer = pointer.map { CGPoint(x: $0.x - safe.minX, y: max(0, $0.y - safe.minY)) }
        let wantBar = !isDocked && pointerInside && HoverZone.showsBar(at: safePointer, in: safe.size)
        barHost.isHidden = isDocked // a see-through bar still takes clicks
        if wantBar {
            fadeWork?.cancel()
            fadeWork = nil
            setBarAlpha(1, animated: animated)
        } else if barHost.alphaValue > 0, fadeWork == nil {
            if !animated || simulatedPointer != nil {
                setBarAlpha(0, animated: false)
            } else {
                let work = DispatchWorkItem { [weak self] in
                    self?.fadeWork = nil
                    self?.setBarAlpha(0, animated: true)
                }
                fadeWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + HoverZone.fadeDelay, execute: work)
            }
        }
    }

    private func setBarAlpha(_ a: CGFloat, animated: Bool) {
        guard barHost.alphaValue != a else { return }
        if animated {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.2
                barHost.animator().alphaValue = a
            }
        } else {
            barHost.alphaValue = a
        }
    }

    // MARK: Pointer tracking

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for t in trackingAreas { removeTrackingArea(t) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect, .cursorUpdate], owner: self))
    }

    private func pointerMoved(_ event: NSEvent, inside: Bool) {
        guard simulatedPointer == nil else { return }
        pointerInside = inside
        pointer = inside ? convert(event.locationInWindow, from: nil) : nil
        if !inside { fadeWork?.cancel(); fadeWork = nil }
        updateOverlays(animated: true)
    }

    override func mouseEntered(with event: NSEvent) { pointerMoved(event, inside: true) }
    override func mouseMoved(with event: NSEvent) { pointerMoved(event, inside: bounds.contains(convert(event.locationInWindow, from: nil))) }
    override func mouseExited(with event: NSEvent) { pointerMoved(event, inside: false) }

    // MARK: Resize cursors

    override func resetCursorRects() {
        guard !isDocked, !isPlayerFullScreen else { return }
        let b = Self.resizeBand
        let w = bounds.width, h = bounds.height
        func add(_ r: NSRect, _ p: NSCursor.FrameResizePosition) {
            addCursorRect(r, cursor: NSCursor.frameResize(position: p, directions: .all))
        }
        add(NSRect(x: b, y: 0, width: w - 2 * b, height: b), .top)
        add(NSRect(x: b, y: h - b, width: w - 2 * b, height: b), .bottom)
        add(NSRect(x: 0, y: b, width: b, height: h - 2 * b), .left)
        add(NSRect(x: w - b, y: b, width: b, height: h - 2 * b), .right)
        add(NSRect(x: 0, y: 0, width: b, height: b), .topLeft)
        add(NSRect(x: w - b, y: 0, width: b, height: b), .topRight)
        add(NSRect(x: 0, y: h - b, width: b, height: b), .bottomLeft)
        add(NSRect(x: w - b, y: h - b, width: b, height: b), .bottomRight)
    }

    // MARK: Drag and resize

    override func mouseDown(with event: NSEvent) {
        skipStartScreen()
        guard let window, !isDocked else { return }
        if handlePictureClick(count: event.clickCount) { return }
        guard !isPlayerFullScreen else { return }
        let p = convert(event.locationInWindow, from: nil)
        let b = Self.resizeBand
        let left = p.x < b, right = p.x > bounds.width - b
        let top = p.y < b, bottom = p.y > bounds.height - b
        if left || right || top || bottom {
            resizeLoop(window: window, start: event, left: left, right: right, top: top, bottom: bottom)
        } else {
            window.performDrag(with: event)
        }
    }

    private func resizeLoop(window: NSWindow, start: NSEvent, left: Bool, right: Bool, top: Bool, bottom: Bool) {
        let startFrame = window.frame
        let startPoint = NSEvent.mouseLocation
        let minW = FrameRules.minSize.width
        while let e = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            if e.type == .leftMouseUp { break }
            let now = NSEvent.mouseLocation
            let dx = now.x - startPoint.x
            let dy = now.y - startPoint.y // AppKit: up is positive
            var wFromX: CGFloat? = nil
            var wFromY: CGFloat? = nil
            if right { wFromX = startFrame.width + dx }
            if left { wFromX = startFrame.width - dx }
            if top { wFromY = (startFrame.height + dy) * 16 / 9 }
            if bottom { wFromY = (startFrame.height - dy) * 16 / 9 }
            var w = max(wFromX ?? 0, wFromY ?? 0)
            if wFromX == nil { w = wFromY ?? startFrame.width }
            if wFromY == nil { w = wFromX ?? startFrame.width }
            w = max(minW, w.rounded())
            let h = FrameRules.height(forWidth: w)
            var f = NSRect(x: startFrame.minX, y: startFrame.maxY - h, width: w, height: h) // keep top-left fixed by default
            if left { f.origin.x = startFrame.maxX - w }
            if bottom == false && top { f.origin.y = startFrame.minY } // dragging the top edge keeps the bottom fixed
            window.setFrame(f, display: true)
        }
    }

    // MARK: Player keys

    /// Shared by real double clicks and the self-test; no synthesized input events.
    @discardableResult func handlePictureClick(count: Int) -> Bool {
        guard !isDocked, count == 2 else { return false }
        onToggleFullScreen()
        return true
    }

    override func cancelOperation(_ sender: Any?) {
        if isPlayerFullScreen { onToggleFullScreen() }
    }

    /// Shortcuts such as Cmd-G pass here before the menu gets them.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        skipStartScreen()
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        skipStartScreen()
        let mods = event.modifierFlags.intersection([.command, .control, .option])
        guard mods.isEmpty else { return }
        switch event.keyCode {
        case 53: cancelOperation(nil)
        case 126: model.nudgeVolume(0.05) // Up
        case 125: model.nudgeVolume(-0.05) // Down
        default:
            if event.charactersIgnoringModifiers?.lowercased() == "m" { model.toggleMute() }
        }
    }
}

/// Shared overlay flags for SwiftUI views.
final class OverlayState: ObservableObject {
    @Published var isFullScreen = false
}

/// Hosting view that takes the first click even when the window is inactive and never drags the window.
final class PassThroughHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
}

// MARK: - Video

/// Shows the current item's frames. It pulls pixel buffers from AVPlayerItemVideoOutput on the display link
/// instead of using AVPlayerLayer, because AVPlayerLayer caps the HLS variant at the layer's pixel size
/// (a 668 x 376 window would never get past 720p); with a video output AVPlayer picks the variant by bandwidth,
/// so the first-launch catalog feed at 2160p plays.
final class VideoView: NSView {
    private weak var controller: PlayerController?
    private let frameLayer = CALayer()
    private var link: CADisplayLink?
    private(set) var offscreenTimer: Timer?
    private var engineObservation: AnyCancellable?
    /// Called when a picture appears or goes away.
    var onPictureChange: () -> Void = {}
    /// The mpv layer keeps its last frame, so it counts as a picture for as long as it is in use.
    var showsPicture: Bool { frameLayer.contents != nil || controller?.engineName == "mpv" }

    init(controller: PlayerController) {
        self.controller = controller
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        frameLayer.contentsGravity = .resizeAspect
        frameLayer.minificationFilter = .trilinear
        frameLayer.magnificationFilter = .linear
        frameLayer.backgroundColor = NSColor.black.cgColor
        layer?.addSublayer(frameLayer)
        engineObservation = controller.$engineName.sink { [weak self] _ in
            DispatchQueue.main.async { self?.synchronizeEngineView() }
        }
    }

    required init?(coder: NSCoder) { fatalError() }
    override var mouseDownCanMoveWindow: Bool { false }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        frameLayer.frame = bounds
        CATransaction.commit()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        link?.invalidate()
        link = nil
        offscreenTimer?.invalidate()
        offscreenTimer = nil
        synchronizeEngineView()
    }

    private func synchronizeEngineView() {
        guard let controller else { return }
        if let engine = controller.mpvEngine {
            let view = engine.view
            if view.superview !== self {
                view.frame = bounds
                view.autoresizingMask = [.width, .height]
                addSubview(view)
            }
            let hidden = controller.engineName != "mpv"
            if view.isHidden != hidden { view.isHidden = hidden }
        }
        if controller.engineName == "mpv" {
            clear()
            link?.invalidate()
            link = nil
            offscreenTimer?.invalidate()
            offscreenTimer = nil
        } else if window != nil, link == nil, offscreenTimer == nil {
            if Offscreen.isOn {
                // --offscreen: a window outside every display gets no display-link ticks; pull frames on a timer.
                offscreenTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated { self?.pullFrame() }
                }
            } else {
                let display = displayLink(target: self, selector: #selector(tick(_:)))
                display.add(to: .main, forMode: .common)
                link = display
            }
        }
    }

    /// Clears the picture (used when playback stops).
    func clear() {
        guard frameLayer.contents != nil else { return }
        frameLayer.contents = nil
        onPictureChange()
    }

    @objc private func tick(_ link: CADisplayLink) { pullFrame() }

    private func pullFrame() {
        guard controller?.engineName != "mpv" else { return }
        guard let output = controller?.videoOutput else {
            if frameLayer.contents != nil { clear() }
            return
        }
        let t = output.itemTime(forHostTime: CACurrentMediaTime())
        guard output.hasNewPixelBuffer(forItemTime: t),
              let pb = output.copyPixelBuffer(forItemTime: t, itemTimeForDisplay: nil),
              let surface = CVPixelBufferGetIOSurface(pb)?.takeUnretainedValue() else { return }
        let first = frameLayer.contents == nil
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        frameLayer.contents = surface
        CATransaction.commit()
        if first { onPictureChange() }
        controller?.lastFrameSize = CGSize(width: CVPixelBufferGetWidth(pb), height: CVPixelBufferGetHeight(pb))
        controller?.lastPixelBuffer = pb
        controller?.recordDecodedFrame()
    }
}

// MARK: - Mute button (same look and geometry as the mpv prototype)

final class MuteButtonView: NSView {
    var muted = false { didSet { if muted != oldValue { needsDisplay = true } } }
    var onToggle: () -> Void = {}

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        // Consume the press so it never starts a window drag; toggle on release inside.
        guard let window else { return }
        while let e = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            if e.type == .leftMouseUp {
                if bounds.contains(convert(e.locationInWindow, from: nil)) { onToggle() }
                return
            }
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let b = bounds.width
        func P(_ u: CGFloat, _ v: CGFloat) -> NSPoint { NSPoint(x: u * b, y: v * b) }

        NSColor(white: 0, alpha: MuteButtonGeometry.backgroundOpacity).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: b * MuteButtonGeometry.cornerFraction, yRadius: b * MuteButtonGeometry.cornerFraction).fill()

        let speaker = NSBezierPath()
        speaker.move(to: P(0.20, 0.40)); speaker.line(to: P(0.33, 0.40)); speaker.line(to: P(0.50, 0.25))
        speaker.line(to: P(0.50, 0.75)); speaker.line(to: P(0.33, 0.60)); speaker.line(to: P(0.20, 0.60))
        speaker.close()
        NSColor.white.setFill()
        speaker.fill()

        let stroke = NSBezierPath()
        stroke.lineWidth = max(1, b * 0.07)
        stroke.lineCapStyle = .round
        if muted {
            stroke.move(to: P(0.60, 0.40)); stroke.line(to: P(0.80, 0.60))
            stroke.move(to: P(0.80, 0.40)); stroke.line(to: P(0.60, 0.60))
            NSColor(srgbRed: 1, green: 0x50 / 255.0, blue: 0x50 / 255.0, alpha: 1).setStroke()
        } else {
            stroke.move(to: P(0.60, 0.40)); stroke.curve(to: P(0.60, 0.60), controlPoint1: P(0.67, 0.45), controlPoint2: P(0.67, 0.55))
            stroke.move(to: P(0.69, 0.30)); stroke.curve(to: P(0.69, 0.70), controlPoint1: P(0.83, 0.40), controlPoint2: P(0.83, 0.60))
            NSColor.white.setStroke()
        }
        stroke.stroke()
    }
}

// MARK: - SwiftUI overlays

struct HoverBarView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var overlay: OverlayState
    var openGuide: () -> Void
    var quickSwitch: () -> Void
    var toggleFullScreen: () -> Void
    var toggleBatman: () -> Void
    private var scale: CGFloat { overlay.isFullScreen ? 1.5 : 1 }

    var body: some View {
        let pins = model.pinnedChannels
        let channels = pins + model.hoverBarChannels
        let labels = AppModel.pillLabels(for: channels.map(\.name))
        HStack(spacing: 8 * scale) {
            Button(action: quickSwitch) {
                Text(model.current?.name ?? "")
                    .font(.system(size: 12 * scale, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .buttonStyle(.plain)
            .help("Quick switch (⌘K)")
            .layoutPriority(2)
            if let tag = model.playerController.routeTag {
                Text(tag).font(.system(size: 10 * scale)).foregroundStyle(.white.opacity(0.75)).lineLimit(1).fixedSize()
            }
            // Recent channels and Now/Next share the middle of the bar:
            // floating window = pills first, Now/Next only in what is left;
            // full screen = Now/Next first (up to 40 % of the bar), then as many pills as fit.
            // Pinned pills come first, so recents are dropped before any pin. The divider belongs to the first
            // recent pill: it shows only when there is a pin on one side and a recent on the other.
            RecentsAndNowNextLayout(nowNextFirst: overlay.isFullScreen, pinCount: pins.count, spacing: 4 * scale, gap: 10 * scale) {
                ForEach(Array(channels.enumerated()), id: \.element.id) { i, ch in
                    HStack(spacing: 4 * scale) {
                        if i == pins.count, !pins.isEmpty {
                            Rectangle().fill(.white.opacity(0.25)).frame(width: 1)
                        }
                        pill(ch, labels[i], pin: i < pins.count ? i : nil)
                    }
                }
                Text(model.nowNextText ?? "")
                    .font(.system(size: 11 * scale))
                    .foregroundStyle(.white.opacity(0.75))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .clipped()
            .layoutPriority(1)
            Button(action: openGuide) {
                Text("Guide")
                    .chrome(.hoverGuide, scale: scale)
            }
            .chromeButton()
            .fixedSize()
            .help("Program guide (⌘G)")
            .layoutPriority(3)
            if let cur = model.current {
                let fav = model.isFavorite(cur.id)
                Button { model.toggleFavorite(cur.id) } label: {
                    Image(systemName: fav ? "star.fill" : "star")
                        .font(.system(size: 11 * scale, weight: .semibold))
                        .foregroundStyle(fav ? ButtonChrome.teal : .white)
                }
                .buttonStyle(.plain)
                .fixedSize()
                .help(fav ? "Remove from Favorites (⌘D)" : "Add to Favorites (⌘D)")
                .layoutPriority(3)
                let pinned = model.isPinned(cur.id)
                Button { model.togglePinned(cur.id) } label: {
                    Image(systemName: pinned ? "pin.fill" : "pin")
                        .font(.system(size: 11 * scale, weight: .semibold))
                        .foregroundStyle(pinned ? ButtonChrome.teal : .white)
                }
                .buttonStyle(.plain)
                .fixedSize()
                .help(pinned ? "Unpin from Bar" : "Pin to Bar")
                .layoutPriority(3)
            }
            BatmanButton(action: toggleBatman, scale: scale)
                .layoutPriority(4)
            CastButton(session: model.casting, isSelfTest: model.isSelfTest, scale: scale)
                .frame(width: 24 * scale, height: 22 * scale)
                .fixedSize()
                .layoutPriority(4)
            FullScreenButton(isFullScreen: overlay.isFullScreen, action: toggleFullScreen, scale: scale)
                .layoutPriority(4)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 10 * scale)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Liquid Glass belongs to the control layer that floats over content (Apple HIG, Materials); the dark tint
        // keeps white text legible over bright video.
        .modifier(HoverBarMaterial())
    }

    /// `pin` is the channel's place among the pins (its Cmd-number shortcut), nil for a recent channel.
    private func pill(_ ch: Channel, _ label: String, pin: Int?) -> some View {
        Button { model.play(ch) } label: {
            HStack(spacing: 3 * scale) {
                if pin != nil {
                    Image(systemName: "pin.fill")
                        .font(.system(size: 8 * scale, weight: .semibold))
                        .foregroundStyle(ButtonChrome.teal)
                        .accessibilityHidden(true)
                }
                Text(label).lineLimit(1).fixedSize()
            }
            .chrome(.hoverPill, scale: scale)
        }
        .chromeButton()
        .help(pin.map { "\(ch.name) (⌘\($0 + 1))" } ?? ch.name)
    }
}

/// The bar's material: Liquid Glass, drawn by the window server. Under `--offscreen` (no window server compositing,
/// so the glass and everything inside it would be missing from a capture) the same dark tint is drawn as a plain fill.
struct HoverBarMaterial: ViewModifier {
    func body(content: Content) -> some View {
        if Offscreen.isOn {
            content.background(Color.black.opacity(0.55))
        } else {
            content.glassEffect(.regular.tint(.black.opacity(0.4)), in: Rectangle())
        }
    }
}

/// Lays out whole channel pills, pinned then recent (all subviews but the last) and the Now/Next text (last subview)
/// in the width it is given. Pills that do not fit are placed outside the bounds (the caller clips).
struct RecentsAndNowNextLayout: Layout {
    var nowNextFirst: Bool
    var pinCount: Int
    var spacing: CGFloat
    var gap: CGFloat

    struct Plan { var shown: [Int]; var textWidth: CGFloat }

    func plan(width: CGFloat, subviews: Subviews) -> Plan {
        guard let text = subviews.last else { return Plan(shown: [], textWidth: 0) }
        let r = HoverBarSpace.plan(width: width, pillWidths: subviews.dropLast().map { $0.sizeThatFits(.unspecified).width },
                                   pinCount: pinCount, textIdeal: text.sizeThatFits(.unspecified).width, nowNextFirst: nowNextFirst,
                                   spacing: spacing, gap: gap)
        return Plan(shown: r.shown, textWidth: r.textWidth)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        let h = subviews.map { $0.sizeThatFits(.unspecified).height }.max() ?? 0
        if width == .infinity {
            let all = subviews.map { $0.sizeThatFits(.unspecified).width }.reduce(0, +)
            return CGSize(width: all + CGFloat(subviews.count) * spacing + gap, height: h)
        }
        return CGSize(width: width, height: h)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let text = subviews.last else { return }
        let p = plan(width: bounds.width, subviews: subviews)
        let pills = Array(subviews.dropLast())
        let hidden = CGPoint(x: bounds.maxX + 10_000, y: bounds.midY)
        func placePills(from startX: CGFloat) -> CGFloat {
            var x = startX
            for (i, v) in pills.enumerated() {
                if p.shown.contains(i) {
                    let size = v.sizeThatFits(.unspecified)
                    v.place(at: CGPoint(x: x, y: bounds.midY), anchor: .leading, proposal: ProposedViewSize(size))
                    x += size.width + spacing
                } else {
                    v.place(at: hidden, anchor: .leading, proposal: .zero)
                }
            }
            return p.shown.isEmpty ? startX : x - spacing
        }
        if p.textWidth == 0 { text.place(at: hidden, anchor: .leading, proposal: .zero) }
        if nowNextFirst {
            if p.textWidth > 0 {
                text.place(at: CGPoint(x: bounds.minX, y: bounds.midY), anchor: .leading,
                           proposal: ProposedViewSize(width: p.textWidth, height: bounds.height))
            }
            _ = placePills(from: bounds.minX + (p.textWidth > 0 ? p.textWidth + gap : 0))
        } else {
            let end = placePills(from: bounds.minX)
            if p.textWidth > 0 {
                text.place(at: CGPoint(x: end + (p.shown.isEmpty ? 0 : gap), y: bounds.midY), anchor: .leading,
                           proposal: ProposedViewSize(width: p.textWidth, height: bounds.height))
            }
        }
    }
}
