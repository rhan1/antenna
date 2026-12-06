import AVFoundation
import AntennaCore
import AppKit
import Combine
import SwiftUI

/// Borderless, normal-level window that shows only the video.
final class PlayerWindow: NSWindow {
    static let cornerRadius: CGFloat = 10
    var isPlayerFullScreen = false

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
    /// `--offscreen`: keep the window on the virtual display; AppKit would pull it back onto a real one.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        ScreenGeometry.offscreenDisplay != nil ? frameRect : super.constrainFrameRect(frameRect, to: screen)
    }
    override var canBecomeMain: Bool { true }
}

// MARK: - Coordinate helpers

enum ScreenGeometry {
    /// `--offscreen`: the virtual display (AppKit coordinates, far outside every real display) that every window,
    /// full screen and the guide use instead of an `NSScreen`; nil in normal runs.
    nonisolated(unsafe) static var offscreenDisplay: NSRect?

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
            DisplayInfo(name: $0.localizedName, frame: topLeftRect(fromAppKit: $0.frame), isMain: $0.frame.origin == .zero)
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
            updateOverlays(animated: false)
        }
    }

    static let resizeBand: CGFloat = 6

    init(model: AppModel) {
        self.model = model
        videoView = VideoView(controller: model.playerController)
        muteButton = MuteButtonView()
        barHost = PassThroughHostingView(rootView: HoverBarView(model: model, overlay: overlayState, openGuide: {}, quickSwitch: {}, toggleFullScreen: {}, toggleBatman: {}))
        unavailableHost = PassThroughHostingView(rootView: RegionStatusView(controller: model.playerController, retry: {}))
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
        unavailableHost.rootView = RegionStatusView(controller: model.playerController, retry: { [weak model] in model?.playerController.retry() })
        muteButton.onToggle = { [weak model] in model?.toggleMute() }

        for v in [videoView, barHost, unavailableHost, castHost, muteButton] as [NSView] { addSubview(v) }
        barHost.alphaValue = 0
        unavailableHost.isHidden = true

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
        let u = NSSize(width: min(bounds.width, 360), height: 100)
        unavailableHost.frame = NSRect(x: (bounds.width - u.width) / 2, y: (bounds.height - u.height) / 2, width: u.width, height: u.height)
        castHost.frame = unavailableHost.frame
        updateOverlays(animated: false)
    }

    // MARK: Overlays

    func updateOverlays(animated: Bool) {
        muteButton.muted = model.muted
        muteButton.isHidden = !HoverZone.showsMuteButton(pointerInside: pointerInside, muted: model.muted)
        castHost.isHidden = !model.casting.isActive && model.casting.notice == nil
        videoView.isHidden = model.casting.isActive
        unavailableHost.isHidden = model.casting.isActive || model.casting.notice != nil || (!model.playerController.isUnavailable && model.playerController.connectingCountry == nil)
        let safe = isPlayerFullScreen ? FullScreenLayout.safeRect(in: bounds, insets: fullScreenSafeInsets) : bounds
        let safePointer = pointer.map { CGPoint(x: $0.x - safe.minX, y: $0.y - safe.minY) }
        let wantBar = !isDocked && pointerInside && HoverZone.showsBar(at: safePointer, in: safe.size)
        overlayState.barShown = wantBar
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

    override func keyDown(with event: NSEvent) {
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
    @Published var barShown = false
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
    private var offscreenTimer: Timer?
    private var engineObservation: AnyCancellable?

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
            if ScreenGeometry.offscreenDisplay != nil {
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
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        frameLayer.contents = surface
        CATransaction.commit()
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
        if TerminalTheme.on { terminalBody } else { appleBody }
    }

    /// The terminal look (`--theme terminal`): one status line, `CHANNEL │ NOW: … │ RECENT: …`, then the buttons.
    private var terminalBody: some View {
        let channels = model.hoverBarChannels
        let font = Font.system(size: 11 * scale, weight: .medium, design: .monospaced)
        let rule = Text(" │ ").foregroundStyle(TerminalTheme.dimGreen)
        let now = (model.nowNextText ?? "").uppercased()
        let recent = channels.map { GuideGridView.callSign($0.name) }.joined(separator: " · ")
        return HStack(spacing: 8 * scale) {
            Button(action: quickSwitch) {
                (Text((model.current?.name ?? "").uppercased()).bold()
                    + (now.isEmpty ? Text("") : rule + Text("NOW: ") + Text(now))
                    + (recent.isEmpty ? Text("") : rule + Text("RECENT: ") + Text(recent)))
                    .font(font)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .buttonStyle(.plain)
            .help("Quick switch (⌘K)")
            .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: openGuide) { Text(TerminalTheme.label("Guide")).chrome(.hoverGuide, scale: scale) }
                .chromeButton().fixedSize().help("Program guide (⌘G)")
            if let cur = model.current {
                let fav = model.isFavorite(cur.id)
                Button { model.toggleFavorite(cur.id) } label: {
                    Text(fav ? "[★]" : "[☆]").font(font).foregroundStyle(fav ? TerminalTheme.amber : TerminalTheme.green)
                }
                .buttonStyle(.plain).fixedSize()
                .help(fav ? "Remove from Favorites (⌘D)" : "Add to Favorites (⌘D)")
            }
            BatmanButton(action: toggleBatman, scale: scale)
            CastButton(session: model.casting, isSelfTest: model.isSelfTest, scale: scale)
                .frame(width: 24 * scale, height: 22 * scale).fixedSize()
            FullScreenButton(isFullScreen: overlay.isFullScreen, action: toggleFullScreen, scale: scale)
        }
        .foregroundStyle(TerminalTheme.green)
        .padding(.horizontal, 10 * scale)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black.opacity(0.88))
        .overlay(alignment: .top) { TerminalTheme.green.frame(height: 1) }
        .overlay(alignment: .bottom) { TerminalTheme.green.frame(height: 1) }
    }

    private var appleBody: some View {
        let channels = model.hoverBarChannels
        let labels = AppModel.pillLabels(for: channels.map(\.name))
        return HStack(spacing: 8 * scale) {
            Button(action: quickSwitch) {
                Text(model.current?.name ?? "")
                    .font(.system(size: 12 * scale, weight: .semibold))
                    .lineLimit(1)
                    .fixedSize()
            }
            .buttonStyle(.plain)
            .help("Quick switch (⌘K)")
            .layoutPriority(3)
            if let tag = model.playerController.routeTag {
                Text(tag).font(.system(size: 10 * scale)).foregroundStyle(.white.opacity(0.75)).lineLimit(1).fixedSize()
            }
            // Recent channels and Now/Next share the middle of the bar (owner request 2026-12-06):
            // floating window = pills first, Now/Next only in what is left;
            // full screen = Now/Next first (up to 40 % of the bar), then as many recent pills as fit.
            RecentsAndNowNextLayout(nowNextFirst: overlay.isFullScreen, spacing: 4 * scale, gap: 10 * scale) {
                ForEach(Array(channels.enumerated()), id: \.element.id) { i, ch in
                    pill(ch, labels[i])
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
                        .foregroundStyle(fav ? Color(red: 0x2E / 255.0, green: 0xB8 / 255.0, blue: 0xB0 / 255.0) : .white)
                }
                .buttonStyle(.plain)
                .fixedSize()
                .help(fav ? "Remove from Favorites (⌘D)" : "Add to Favorites (⌘D)")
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

    private func pill(_ ch: Channel, _ label: String) -> some View {
        Button { model.play(ch) } label: {
            Text(label)
                .lineLimit(1)
                .fixedSize()
                .chrome(.hoverPill, scale: scale)
        }
        .chromeButton()
        .help(ch.name)
    }
}

/// The bar's material: Liquid Glass, drawn by the window server. Under `--offscreen` (no window server compositing,
/// so the glass and everything inside it would be missing from a capture) the same dark tint is drawn as a plain fill.
struct HoverBarMaterial: ViewModifier {
    func body(content: Content) -> some View {
        if ScreenGeometry.offscreenDisplay != nil {
            content.background(Color.black.opacity(0.55))
        } else {
            content.glassEffect(.regular.tint(.black.opacity(0.4)), in: Rectangle())
        }
    }
}

/// Lays out whole recent-channel pills (all subviews but the last) and the Now/Next text (last subview)
/// in the width it is given. Pills that do not fit are placed outside the bounds (the caller clips).
struct RecentsAndNowNextLayout: Layout {
    var nowNextFirst: Bool
    var spacing: CGFloat
    var gap: CGFloat

    struct Plan { var pillCount: Int; var textWidth: CGFloat }

    func plan(width: CGFloat, subviews: Subviews) -> Plan {
        guard let text = subviews.last else { return Plan(pillCount: 0, textWidth: 0) }
        let r = HoverBarSpace.plan(width: width, pillWidths: subviews.dropLast().map { $0.sizeThatFits(.unspecified).width },
                                   textIdeal: text.sizeThatFits(.unspecified).width, nowNextFirst: nowNextFirst,
                                   spacing: spacing, gap: gap)
        return Plan(pillCount: r.pillCount, textWidth: r.textWidth)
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
                if i < p.pillCount {
                    let size = v.sizeThatFits(.unspecified)
                    v.place(at: CGPoint(x: x, y: bounds.midY), anchor: .leading, proposal: ProposedViewSize(size))
                    x += size.width + spacing
                } else {
                    v.place(at: hidden, anchor: .leading, proposal: .zero)
                }
            }
            return p.pillCount > 0 ? x - spacing : startX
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
                text.place(at: CGPoint(x: end + (p.pillCount > 0 ? gap : 0), y: bounds.midY), anchor: .leading,
                           proposal: ProposedViewSize(width: p.textWidth, height: bounds.height))
            }
        }
    }
}

struct UnavailableView: View {
    var retry: () -> Void
    var body: some View {
        VStack(spacing: 6) {
            Text("Channel unavailable")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.white.opacity(0.9))
            Button("Retry", action: retry)
                .controlSize(.small)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
