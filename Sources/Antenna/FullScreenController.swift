import AntennaCore
import AppKit

/// Expands the existing borderless window, keeping the player and decoded output attached.
/// Deliberately avoids AppKit's separate full-screen Space and its asynchronous frame restoration.
@MainActor
final class FullScreenController {
    private unowned let window: PlayerWindow
    private unowned let root: PlayerRootView
    private let prefs: Preferences
    private let selfTest: Bool
    private let allowPrimaryDisplay: Bool
    private var savedFrame: NSRect?
    private var savedDisplay: NSNumber?
    private var savedAspect = NSSize.zero
    private var savedPresentation: NSApplication.PresentationOptions = []
    private var screenObserver: NSObjectProtocol?

    /// Integration hook: the manager can request the highest variant while true.
    /// Changing presentation itself never loads or replaces a player item.
    var onChange: (Bool) -> Void = { _ in }
    var isFullScreen: Bool { savedFrame != nil }
    var floatingFrame: NSRect { savedFrame ?? window.frame }

    init(window: PlayerWindow, root: PlayerRootView, prefs: Preferences, selfTest: Bool, allowPrimaryDisplay: Bool = false) {
        self.window = window
        self.root = root
        self.prefs = prefs
        self.selfTest = selfTest
        self.allowPrimaryDisplay = selfTest && allowPrimaryDisplay
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.fitDisplay() }
        }
    }

    deinit {
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
    }

    func toggle() {
        if isFullScreen { exit() } else { enter() }
    }

    func enter() {
        let virtual = ScreenGeometry.offscreenDisplay
        // A window outside every display is never "visible" to AppKit; under --offscreen that is expected.
        guard !isFullScreen, !root.isDocked, window.isVisible || virtual != nil else { return }
        let screen = ScreenGeometry.display(containing: window.frame)
        if virtual == nil {
            guard let screen, !selfTest || allowPrimaryDisplay || screen.frame.origin != .zero else { return }
        }
        savedFrame = window.frame
        savedDisplay = screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
        savedAspect = window.contentAspectRatio
        savedPresentation = NSApp.presentationOptions
        // This is the same persisted floating frame used by the guide handoff.
        prefs.savedFrame = ScreenGeometry.topLeftRect(fromAppKit: window.frame)
        window.isPlayerFullScreen = true // suppress frame persistence before any resize notifications
        window.contentAspectRatio = .zero
        window.hasShadow = false
        window.backgroundColor = .black
        root.isPlayerFullScreen = true
        // Cover the menu bar and Dock with the window level instead of NSApp.presentationOptions:
        // changing presentation options makes AppKit re-fit every window mid-frame-change and it traps (crash 2026-12-05).
        window.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 1)
        if let virtual { fit(frame: virtual, insets: .init()) } else if let screen { fit(screen) }
        onChange(true)
    }

    func exit() {
        guard let savedFrame else { return }
        let displayAttached = NSScreen.screens.contains {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber) == savedDisplay
        }
        let frame = displayAttached || selfTest ? savedFrame : ScreenGeometry.appKitRect(fromTopLeft:
            FrameRules.launchFrame(saved: nil, displays: ScreenGeometry.displays))
        // Keep isPlayerFullScreen true until the exact floating geometry is restored.
        root.fullScreenSafeInsets = .init()
        root.isPlayerFullScreen = false
        window.contentAspectRatio = savedAspect
        window.backgroundColor = .clear
        window.hasShadow = true
        window.level = .normal
        window.setFrame(frame, display: true, animate: false)
        window.isPlayerFullScreen = false
        self.savedFrame = nil
        savedDisplay = nil
        prefs.savedFrame = ScreenGeometry.topLeftRect(fromAppKit: frame)
        root.needsLayout = true
        root.layoutSubtreeIfNeeded()
        window.makeFirstResponder(root)
        onChange(false)
    }

    private func fitDisplay() {
        guard isFullScreen, ScreenGeometry.offscreenDisplay == nil,
              let screen = NSScreen.screens.first(where: {
                  ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber) == savedDisplay
              }) ?? ScreenGeometry.display(containing: window.frame),
              !selfTest || allowPrimaryDisplay || screen.frame.origin != .zero else { return }
        fit(screen)
    }

    private func fit(_ screen: NSScreen) { fit(frame: screen.frame, insets: screen.safeAreaInsets) }

    private func fit(frame: NSRect, insets: NSEdgeInsets) {
        root.fullScreenSafeInsets = insets
        window.setFrame(frame, display: true, animate: false)
        root.needsLayout = true
        root.layoutSubtreeIfNeeded()
    }
}

enum FullScreenLayout {
    /// Root coordinates are flipped. Insets keep both controls and video below a camera housing.
    static func safeRect(in bounds: NSRect, insets: NSEdgeInsets) -> NSRect {
        NSRect(x: bounds.minX + insets.left, y: bounds.minY + insets.top,
               width: max(0, bounds.width - insets.left - insets.right),
               height: max(0, bounds.height - insets.top - insets.bottom))
    }

    static func picture(in safeRect: NSRect) -> NSRect {
        let width = min(safeRect.width, safeRect.height * 16 / 9)
        let height = width * 9 / 16
        return NSRect(x: safeRect.midX - width / 2, y: safeRect.midY - height / 2,
                      width: width, height: height)
    }
}
