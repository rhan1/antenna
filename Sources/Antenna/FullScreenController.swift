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
    private var screenObserver: NSObjectProtocol?
    private var appObserver: NSObjectProtocol?
    private static let raisedLevel = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 1)

    /// Integration hook: the manager can request the highest variant while true.
    /// Changing presentation itself never loads or replaces a player item.
    var onChange: (Bool) -> Void = { _ in }
    /// Where another app's windows are; tests answer with their own.
    var windowsOfApp: (pid_t) -> [CGRect] = RaisedWindowRule.windows(ofProcess:)
    var runLater: (TimeInterval, DispatchWorkItem) -> Void = { DispatchQueue.main.asyncAfter(deadline: .now() + $0, execute: $1) }
    /// Whether a screen is still plugged in (nil: the window was on no screen), and the screens there are now.
    var isAttached: (NSNumber?) -> Bool = { id in
        id == nil || NSScreen.screens.contains { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber) == id }
    }
    var displays: () -> [DisplayInfo] = { ScreenGeometry.displays }
    /// Off-screen places are never remembered.
    var savesFrame: () -> Bool = { !Offscreen.isOn }
    /// Where the player stands in for a place on a screen that is gone; it is not remembered until it is moved.
    private var standIn: NSRect?
    var isFullScreen: Bool { savedFrame != nil }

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
        appObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let pid = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier else { return }
            MainActor.assumeIsolated { self?.appActivated(pid) }
        }
    }

    deinit {
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        if let appObserver { NSWorkspace.shared.notificationCenter.removeObserver(appObserver) }
    }

    /// The next look for a window that the app in front opens after the switch.
    private var windowLook: DispatchWorkItem?

    private func appActivated(_ pid: pid_t) {
        windowLook?.cancel(); windowLook = nil
        guard isFullScreen else { return }
        let own = pid == ProcessInfo.processInfo.processIdentifier
        setRaised(pid, own: own, frontWindows: own ? [] : windowsOfApp(pid))
    }

    private func setRaised(_ pid: pid_t, own: Bool, frontWindows: [CGRect]) {
        let was = window.level == Self.raisedLevel
        let raised = RaisedWindowRule.isRaised(was, screen: ScreenGeometry.topLeftRect(fromAppKit: window.frame),
                                               frontIsThisApp: own, frontWindows: frontWindows)
        if raised != was {
            window.level = raised ? Self.raisedLevel : .normal
            // Lowering alone can leave the picture in front of the app that was switched to.
            if raised { window.orderFront(nil) } else { window.orderBack(nil) }
        }
        guard raised, !own else { return }
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.lookAgain(pid) } }
        windowLook = work
        runLater(1, work)
    }

    /// The window list can take several frames to arrive, so it is not read on the main thread.
    private func lookAgain(_ pid: pid_t) {
        let work = windowLook, look = windowsOfApp
        Task {
            let windows = await Task.detached { look(pid) }.value
            guard let work, work === windowLook else { return }
            setRaised(pid, own: false, frontWindows: windows)
        }
    }

    func toggle() {
        if isFullScreen { exit() } else { enter() }
    }

    func enter() {
        // A window outside every display is never "visible" to AppKit; under --offscreen that is expected.
        guard !isFullScreen, !root.isDocked, window.isVisible || Offscreen.isOn,
              let screen = ScreenGeometry.display(containing: window.frame) ?? (Offscreen.isOn ? NSScreen.screens.first : nil),
              Offscreen.isOn || !selfTest || allowPrimaryDisplay || screen.frame.origin != .zero else { return }
        savedFrame = window.frame
        savedDisplay = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
        savedAspect = window.contentAspectRatio
        // This is the same persisted floating frame used by the guide handoff.
        if savesFrame(), window.frame != standIn { prefs.savedFrame = ScreenGeometry.topLeftRect(fromAppKit: window.frame) }
        window.isPlayerFullScreen = true // suppress frame persistence before any resize notifications
        window.contentAspectRatio = .zero
        window.hasShadow = false
        window.backgroundColor = .black
        root.isPlayerFullScreen = true
        // Cover the menu bar and Dock with the window level instead of NSApp.presentationOptions:
        // changing presentation options makes AppKit re-fit every window mid-frame-change and it traps (crash 2026-12-05).
        window.level = Self.raisedLevel
        fit(screen)
        onChange(true)
    }

    func exit() {
        guard let savedFrame else { return }
        windowLook?.cancel(); windowLook = nil
        let frame = restoredFrame(savedFrame, on: savedDisplay)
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
        if savesFrame(), frame != standIn { prefs.savedFrame = ScreenGeometry.topLeftRect(fromAppKit: frame) }
        root.needsLayout = true
        root.layoutSubtreeIfNeeded()
        window.makeFirstResponder(root)
        onChange(false)
    }

    /// Where the small player goes back to.
    func restoredFrame(_ frame: NSRect, on display: NSNumber?) -> NSRect {
        let screens = displays()
        guard !isAttached(display), let main = screens.first(where: \.isMain) ?? screens.first else { return frame }
        let moved = ScreenGeometry.appKitRect(fromTopLeft:
            FrameRules.fitted(ScreenGeometry.topLeftRect(fromAppKit: frame), on: main))
        standIn = moved
        return moved
    }

    private func fitDisplay() {
        guard isFullScreen, !Offscreen.isOn,
              let screen = NSScreen.screens.first(where: {
                  ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber) == savedDisplay
              }) ?? ScreenGeometry.display(containing: window.frame),
              !selfTest || allowPrimaryDisplay || screen.frame.origin != .zero else { return }
        fit(screen)
    }

    private func fit(_ screen: NSScreen) {
        root.fullScreenSafeInsets = Offscreen.isOn ? .init() : screen.safeAreaInsets
        window.setFrame(Offscreen.isOn ? Offscreen.virtualScreen : screen.frame, display: true, animate: false)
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
