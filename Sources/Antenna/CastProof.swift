import AntennaCore
import AppKit
import Combine
import Foundation
import Network

/// Self-test proof harness for casting. Remains a strict no-op unless launched
/// with `--self-test`, `--muted`, and `--cast-to "Antenna Test TV"`.
@MainActor
final class CastProof {
    static let allowedDeviceName = "Antenna Test TV"

    private enum Phase {
        case idle
        case waitingChannel
        case discovering
        case casting
        case stopped
        case failed
    }

    private struct LoopbackEndpoint: Equatable {
        let host: String
        let port: UInt16
    }

    private struct WindowSnapshot: Equatable {
        let windowNumber: Int
        let frame: [Double]
        let level: Int
        let styleMask: UInt
        let hasShadow: Bool
        let isOpaque: Bool
        let isVisible: Bool
        let cornerRadius: Double
        let collectionBehavior: UInt
        let muteButtonRect: [Double]?

        @MainActor init?(window: NSWindow?) {
            guard let window else { return nil }
            let rect = ScreenGeometry.topLeftRect(fromAppKit: window.frame)
            windowNumber = window.windowNumber
            frame = [Double(rect.minX), Double(rect.minY), Double(rect.width), Double(rect.height)]
            level = window.level.rawValue
            styleMask = window.styleMask.rawValue
            hasShadow = window.hasShadow
            isOpaque = window.isOpaque
            isVisible = window.isVisible
            cornerRadius = Double(window.contentView?.layer?.cornerRadius ?? 0)
            collectionBehavior = window.collectionBehavior.rawValue
            if let root = window.contentView as? PlayerRootView {
                let mute = root.muteButtonRectForProof
                muteButtonRect = [Double(mute.minX), Double(mute.minY), Double(mute.width), Double(mute.height)]
            } else { muteButtonRect = nil }
        }

        var dictionary: [String: Any] {
            [
                "windowNumber": windowNumber,
                "frame": frame,
                "level": level,
                "styleMask": styleMask,
                "hasShadow": hasShadow,
                "isOpaque": isOpaque,
                "isVisible": isVisible,
                "cornerRadius": cornerRadius,
                "collectionBehavior": collectionBehavior,
                "muteButtonRect": muteButtonRect.map { $0 as Any } ?? NSNull(),
            ]
        }
    }

    private let model: AppModel
    private let options: LaunchOptions
    private let windowProvider: () -> NSWindow?

    private var started = false
    private var began = Date()
    private var phase: Phase = .idle
    private var cancellables: Set<AnyCancellable> = []
    private var pollTimer: Timer?
    private var menuScheduleTimer: Timer?
    private var menuDismissTimer: Timer?

    private var validatedEndpoint: LoopbackEndpoint?
    private var validStopAfter: Double?
    private var discoveryStartedAt: Date?
    private var firstPlayingAt: Date?
    private var stoppedAt: Date?

    private var didConnect = false
    private var usedEndpointFallback = false
    private var didSwitch = false
    private var switchFailed = false
    private var switchRefreshRequested = false
    private var switchedChannelID: String?
    private var didStop = false

    private var persistedDeviceName: String?
    private var discoveredDeviceNames: [String] = []
    private var observedLoadedURLs: [String] = []
    private var observedSessionErrors: [String] = []
    private var proofErrors: [String] = []
    private var history: [[String: Any]] = []

    private var everActive = false
    private var activeSamples = 0
    private var pausedSamplesWhileActive = 0
    private var unpausedSamplesWhileActive = 0
    private var localMutedSamplesWhileActive = 0
    private var localUnmutedSamplesWhileActive = 0
    private var modelMutedSamplesWhileActive = 0
    private var observedLocalResumeAfterStop = false

    private var lastObservedState: String?
    private var lastObservedActive: Bool?
    private var lastObservedURLCount = 0
    private var lastObservedErrorCount = 0

    private var windowBefore: WindowSnapshot?
    private var windowDuring: WindowSnapshot?
    private var windowAfter: WindowSnapshot?
    private var windowDriftedDuringCast = false

    private var menuController: CastMenuController?
    private weak var activeMenu: NSMenu?
    private var didOpenMenu = false
    private var menuDismissed = false
    private var menuItemsSnapshot: [String] = []
    private var menuCaptureSucceeded = false
    private var menuCaptureWindowID: Int?

    var menuIsOpenForCapture: Bool { activeMenu != nil }

    func recordMenuCapture(succeeded: Bool, windowID: Int?) {
        menuCaptureSucceeded = succeeded
        menuCaptureWindowID = windowID
        if !succeeded { appendProofError("Could not capture Antenna's native Cast menu window") }
    }

    var isMenuOpen: Bool { activeMenu != nil }

    private var hasCastRequest: Bool {
        options.castTo != nil || options.castSwitch != nil || options.castStopAfter != nil ||
            options.castEndpoint != nil || options.castMenuAt != nil
    }

    private var isPermitted: Bool {
        options.isSelfTest && options.muted && options.castTo == Self.allowedDeviceName
    }

    private var totalSeconds: Double {
        let raw = options.selfTestSeconds ?? 30
        return raw.isFinite ? max(5, raw) : 30
    }

    private var channelTimeout: Double { min(10, max(3, totalSeconds * 0.35)) }
    private var discoveryTimeout: Double { min(10, max(3, totalSeconds * 0.4)) }
    private var endpointFallbackDelay: Double { min(3, max(1, totalSeconds * 0.15)) }

    init(model: AppModel, options: LaunchOptions, window: @escaping () -> NSWindow?) {
        self.model = model
        self.options = options
        self.windowProvider = window
    }

    func start() {
        guard !started else { return }
        started = true
        began = Date()
        guard hasCastRequest else { return }
        guard options.isSelfTest else { return }
        guard isPermitted, model.isSelfTest, model.muted else {
            if !options.muted || !model.muted {
                appendProofError("Cast self-test requires --muted")
            }
            if options.castTo != Self.allowedDeviceName {
                appendProofError("Cast self-test refuses any target other than \(Self.allowedDeviceName)")
            }
            phase = .failed
            recordSnapshot("rejected")
            return
        }

        if let rawEndpoint = options.castEndpoint {
            if let parsed = Self.parseLoopbackEndpoint(rawEndpoint) {
                validatedEndpoint = parsed
            } else {
                appendProofError("Invalid or non-loopback --cast-endpoint")
            }
        }
        if let stopAfter = options.castStopAfter {
            if stopAfter.isFinite && stopAfter >= 0 {
                validStopAfter = stopAfter
            } else {
                appendProofError("Invalid --cast-stop-after value")
            }
        }
        if let menuAt = options.castMenuAt {
            if menuAt.isFinite && menuAt >= 0 {
                let timer = Timer(timeInterval: menuAt, repeats: false) { [weak self] _ in
                    MainActor.assumeIsolated { self?.openNativeCastMenu() }
                }
                menuScheduleTimer = timer
                RunLoop.main.add(timer, forMode: .common)
            } else {
                appendProofError("Invalid --cast-menu-at value")
            }
        }

        if let switchID = options.castSwitch,
           model.channel(id: switchID) == nil,
           !options.offlineCatalog,
           options.regionFixtureCatalog == nil {
            switchRefreshRequested = true
            model.refreshCatalogIfNeeded(force: true)
        }

        windowBefore = WindowSnapshot(window: windowProvider())
        phase = .waitingChannel
        recordSnapshot("start")

        model.casting.objectWillChange.sink { [weak self] _ in
            DispatchQueue.main.async { self?.observeSession(trigger: nil) }
        }.store(in: &cancellables)

        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        pollTimer = timer
        RunLoop.main.add(timer, forMode: .common)
        tick()
    }

    func fields() -> [String: Any] {
        guard options.isSelfTest, hasCastRequest else { return [:] }
        activeMenu?.cancelTrackingWithoutAnimation()
        pollTimer?.invalidate()
        pollTimer = nil
        menuScheduleTimer?.invalidate()
        menuScheduleTimer = nil
        menuDismissTimer?.invalidate()
        menuDismissTimer = nil
        cancellables.removeAll()

        observeSession(trigger: "final")
        if didStop, !model.casting.isActive {
            windowAfter = WindowSnapshot(window: windowProvider()) ?? windowAfter
            if model.playerController.isPlaying { observedLocalResumeAfterStop = true }
        }

        let allLoadedURLs = mergedLoadedURLs()
        let allErrors = mergedErrors()
        let castDevice = persistedDeviceName ?? model.casting.deviceName ?? ""
        let castState: String = {
            if model.casting.isActive { return model.casting.state }
            if didStop { return "stopped" }
            if didConnect && !allErrors.isEmpty { return "failed" }
            return model.casting.state
        }()
        let pausedWhileActive = everActive && pausedSamplesWhileActive > 0 && unpausedSamplesWhileActive == 0
        let mutedWhileActive = everActive && localMutedSamplesWhileActive > 0 && localUnmutedSamplesWhileActive == 0
        let windowIdentical: Bool = {
            guard !windowDriftedDuringCast, let before = windowBefore, let during = windowDuring else { return false }
            if didStop || options.castStopAfter != nil {
                guard let after = windowAfter else { return false }
                return before == during && during == after
            }
            return before == during && (windowAfter == nil || during == windowAfter)
        }()

        var out: [String: Any] = [
            "castTargetRequested": options.castTo ?? "",
            "castDevice": castDevice,
            "castState": castState,
            "castSessionState": model.casting.state,
            "castActive": model.casting.isActive,
            "castStopped": didStop && !model.casting.isActive,
            "localPlaybackPaused": pausedWhileActive,
            "castLocalPlaybackPausedWhileActive": pausedWhileActive,
            "castLocalPlaybackPausedCurrent": model.casting.localPlaybackPaused,
            "castLocalMutedWhileActive": mutedWhileActive,
            "castModelMutedWhileActive": everActive && modelMutedSamplesWhileActive > 0,
            "castLocalPlaybackResumedAfterStop": observedLocalResumeAfterStop,
            "castActiveSamples": activeSamples,
            "castPausedSamplesWhileActive": pausedSamplesWhileActive,
            "castDiscoveredDevices": discoveredDeviceNames,
            "castUsedEndpointFallback": usedEndpointFallback,
            "castCompatibleStreamAvailable": model.current.map { CastSession.compatibleStream(for: $0) != nil } ?? false,
            "castLoadedURLs": allLoadedURLs,
            "castErrors": allErrors,
            "castWindowBefore": windowBefore?.dictionary ?? NSNull(),
            "castWindowDuring": windowDuring?.dictionary ?? NSNull(),
            "castWindowAfter": windowAfter?.dictionary ?? NSNull(),
            "castWindowPropertiesIdentical": windowIdentical,
            "castHistory": history,
        ]
        if let switchID = options.castSwitch {
            out["castSwitchRequested"] = switchID
            out["castSwitched"] = didSwitch && !switchFailed
            out["castSwitchChannel"] = switchedChannelID ?? ""
        }
        if options.castMenuAt != nil {
            out["castMenuOpened"] = didOpenMenu
            out["castMenuDismissed"] = menuDismissed
            out["castMenuItems"] = menuItemsSnapshot
            out["castMenuCaptureSucceeded"] = menuCaptureSucceeded
            out["castMenuCaptureWindowID"] = menuCaptureWindowID.map { $0 as Any } ?? NSNull()
        }
        return out
    }

    // MARK: - State machine

    private func tick() {
        observeSession(trigger: nil)
        let now = Date()

        switch phase {
        case .idle, .failed:
            return

        case .waitingChannel:
            if isCurrentChannelResolved() {
                phase = .discovering
                discoveryStartedAt = now
                recordSnapshot("channel-resolved")
                model.casting.discover()
                recordSnapshot("discovery-started")
            } else if now.timeIntervalSince(began) >= channelTimeout {
                appendProofError("Timed out waiting for current channel to resolve before casting")
                phase = .failed
                recordSnapshot("channel-timeout")
            }

        case .discovering:
            if let device = model.casting.devices.first(where: { $0.name == Self.allowedDeviceName }) {
                connect(to: device, viaFallback: false)
                return
            }
            let elapsed = now.timeIntervalSince(discoveryStartedAt ?? began)
            if let endpoint = validatedEndpoint, elapsed >= endpointFallbackDelay {
                let device = Self.loopbackDevice(host: endpoint.host, port: endpoint.port)
                connect(to: device, viaFallback: true)
            } else if validatedEndpoint == nil, elapsed >= discoveryTimeout {
                appendProofError("Timed out discovering \(Self.allowedDeviceName)")
                phase = .failed
                recordSnapshot("discovery-timeout")
            }

        case .casting:
            if didConnect, !didStop, !model.casting.isActive {
                if observedSessionErrors.isEmpty && model.casting.errors.isEmpty && proofErrors.isEmpty {
                    appendProofError("Cast session ended before completion")
                }
                windowAfter = WindowSnapshot(window: windowProvider()) ?? windowAfter
                phase = .failed
                recordSnapshot("unexpected-stop")
                return
            }

            if let switchID = options.castSwitch,
               !didSwitch,
               !didStop,
               let playingAt = firstPlayingAt,
               now.timeIntervalSince(playingAt) >= 4.0 {
                attemptSwitch(to: switchID, playingAt: playingAt, now: now)
            }

            if let stopAfter = validStopAfter,
               !didStop,
               let playingAt = firstPlayingAt,
               now.timeIntervalSince(playingAt) >= stopAfter {
                stopCasting()
            }

        case .stopped:
            if !model.casting.isActive {
                if let stoppedAt, now.timeIntervalSince(stoppedAt) >= 0.25 {
                    windowAfter = WindowSnapshot(window: windowProvider()) ?? windowAfter
                }
                if model.playerController.isPlaying {
                    observedLocalResumeAfterStop = true
                }
            }
        }
    }

    private func connect(to device: CastDevice, viaFallback: Bool) {
        guard isPermitted, device.name == Self.allowedDeviceName else {
            appendProofError("Refused cast connection to unexpected receiver")
            phase = .failed
            return
        }
        windowBefore = WindowSnapshot(window: windowProvider()) ?? windowBefore
        usedEndpointFallback = viaFallback
        didConnect = true
        persistedDeviceName = device.name
        phase = .casting
        recordSnapshot(viaFallback ? "endpoint-fallback" : "device-found")
        model.casting.cast(to: device)
        recordSnapshot("cast-requested")
        observeSession(trigger: nil)
    }

    private func attemptSwitch(to switchID: String, playingAt: Date, now: Date) {
        if let channel = model.channel(id: switchID) {
            didSwitch = true
            switchedChannelID = channel.id
            recordSnapshot("switch-requested")
            model.play(channel)
            observeSession(trigger: nil)
            return
        }
        if !switchRefreshRequested, !options.offlineCatalog, options.regionFixtureCatalog == nil {
            switchRefreshRequested = true
            model.refreshCatalogIfNeeded(force: true)
            return
        }
        let refreshFinished = options.offlineCatalog || options.regionFixtureCatalog != nil ||
            (switchRefreshRequested && model.catalogRefreshTask == nil)
        let deadlineReached = now.timeIntervalSince(playingAt) >= max(4.0, (validStopAfter ?? (totalSeconds - 2)) - 0.5)
        if refreshFinished || deadlineReached {
            didSwitch = true
            switchFailed = true
            appendProofError("Cast switch channel \(switchID) was not found in the catalog")
            recordSnapshot("switch-missing")
        }
    }

    private func stopCasting() {
        updateWindowDuring()
        recordSnapshot("stop-requested")
        didStop = true
        stoppedAt = Date()
        model.casting.stop()
        phase = .stopped
        recordSnapshot("post-stop")
        observeSession(trigger: nil)
    }

    // MARK: - Observation and snapshots

    private func observeSession(trigger: String?) {
        let session = model.casting
        for device in session.devices where !discoveredDeviceNames.contains(device.name) {
            discoveredDeviceNames.append(device.name)
        }
        if session.loadedURLs.count >= observedLoadedURLs.count {
            observedLoadedURLs = session.loadedURLs
        }
        for err in session.errors where !observedSessionErrors.contains(err) {
            observedSessionErrors.append(err)
        }
        if let notice = session.notice, !notice.isEmpty, session.errors.isEmpty, observedSessionErrors.isEmpty {
            observedSessionErrors.append(notice)
        }
        if let name = session.deviceName, !name.isEmpty {
            persistedDeviceName = name
        }

        if session.isActive {
            everActive = true
            activeSamples += 1
            let paused = session.localPlaybackPaused
            let localPlaying = model.playerController.isPlaying
            let localMuted = model.playerController.isActiveEngineMuted
            if paused && !localPlaying {
                pausedSamplesWhileActive += 1
            } else {
                unpausedSamplesWhileActive += 1
            }
            if localMuted {
                localMutedSamplesWhileActive += 1
            } else {
                localUnmutedSamplesWhileActive += 1
            }
            if model.muted {
                modelMutedSamplesWhileActive += 1
            }
            if session.state == "playing" {
                if firstPlayingAt == nil {
                    firstPlayingAt = Date()
                    updateWindowDuring()
                    recordSnapshot("first-playing")
                } else {
                    updateWindowDuring()
                }
            } else if windowDuring == nil {
                windowDuring = WindowSnapshot(window: windowProvider())
            }
        }

        let changed = session.state != lastObservedState ||
            session.isActive != lastObservedActive ||
            session.loadedURLs.count != lastObservedURLCount ||
            session.errors.count != lastObservedErrorCount
        if changed {
            lastObservedState = session.state
            lastObservedActive = session.isActive
            lastObservedURLCount = session.loadedURLs.count
            lastObservedErrorCount = session.errors.count
            recordSnapshot(trigger ?? "state-change")
        } else if let trigger {
            recordSnapshot(trigger)
        }
    }

    private func updateWindowDuring() {
        guard let current = WindowSnapshot(window: windowProvider()) else { return }
        if let existing = windowDuring {
            if existing != current {
                windowDriftedDuringCast = true
                windowDuring = current
            }
        } else {
            windowDuring = current
        }
    }

    private func recordSnapshot(_ event: String) {
        let elapsed = Self.round(Date().timeIntervalSince(began))
        let session = model.casting
        history.append([
            "event": event,
            "elapsed": elapsed,
            "state": session.state,
            "isActive": session.isActive,
            "deviceName": session.deviceName ?? persistedDeviceName ?? "",
            "channel": model.current?.id ?? "",
            "localPlaybackPaused": session.localPlaybackPaused,
            "localPlayerPlaying": model.playerController.isPlaying,
            "localPlayerMuted": model.playerController.isActiveEngineMuted,
            "modelMuted": model.muted,
            "loadedURLCount": session.loadedURLs.count,
            "errorCount": session.errors.count + proofErrors.count,
        ])
    }

    // MARK: - Native Cast menu proof

    private func openNativeCastMenu() {
        guard isPermitted, model.isSelfTest, model.muted, !didOpenMenu else { return }
        guard let win = windowProvider(), let view = win.contentView else {
            appendProofError("No existing player window view available for --cast-menu-at")
            return
        }
        didOpenMenu = true
        model.casting.discover()
        let controller = CastMenuController(session: model.casting, anchor: view)
        controller.sessionIsSelfTest = model.isSelfTest
        menuController = controller
        let menu = controller.menu()
        activeMenu = menu
        menuItemsSnapshot = menu.items.map { $0.isSeparatorItem ? "----" : $0.title }
        recordSnapshot("menu-opening")

        if Offscreen.isOn {
            menuDismissed = true
            activeMenu = nil
            return
        }
        let dismiss = Timer(timeInterval: 2.0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.activeMenu?.cancelTrackingWithoutAnimation()
                self?.menuDismissed = true
            }
        }
        menuDismissTimer = dismiss
        RunLoop.main.add(dismiss, forMode: .common)

        let anchorX = max(16, min(view.bounds.width - 16, view.bounds.width - 140))
        let anchorY = view.isFlipped ? min(view.bounds.height - 16, 34) : max(16, view.bounds.height - 34)
        _ = menu.popUp(positioning: nil, at: NSPoint(x: anchorX, y: anchorY), in: view)

        dismiss.invalidate()
        menuDismissTimer = nil
        activeMenu = nil
        menuDismissed = true
        menuItemsSnapshot = menu.items.map { $0.isSeparatorItem ? "----" : $0.title }
        recordSnapshot("menu-closed")
    }

    // MARK: - Helpers

    private func isCurrentChannelResolved() -> Bool {
        guard let current = model.current else { return false }
        if let requestedID = options.channel {
            return current.id == requestedID || current.id == "custom:\(requestedID)"
        }
        if let requestedName = options.channelName {
            if current.name.localizedCaseInsensitiveCompare(requestedName) == .orderedSame {
                return true
            }
            return model.catalogRefreshTask == nil
        }
        return true
    }

    private func appendProofError(_ message: String) {
        if !proofErrors.contains(message) { proofErrors.append(message) }
    }

    private func mergedLoadedURLs() -> [String] {
        model.casting.loadedURLs.count >= observedLoadedURLs.count ? model.casting.loadedURLs : observedLoadedURLs
    }

    private func mergedErrors() -> [String] {
        var result: [String] = []
        for err in model.casting.errors + observedSessionErrors + proofErrors {
            if !result.contains(err) { result.append(err) }
        }
        return result
    }

    private static func parseLoopbackEndpoint(_ raw: String) -> LoopbackEndpoint? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("://"), !trimmed.contains("/"), !trimmed.contains("@") else {
            return nil
        }
        let host: String
        let portString: String
        if trimmed.hasPrefix("[") {
            guard let close = trimmed.range(of: "]:") else { return nil }
            host = String(trimmed[trimmed.index(after: trimmed.startIndex)..<close.lowerBound])
            portString = String(trimmed[close.upperBound...])
            guard host == "::1" else { return nil }
        } else {
            let parts = trimmed.split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count == 2 else { return nil }
            host = String(parts[0]).lowercased()
            portString = String(parts[1])
            guard host == "127.0.0.1" || host == "localhost" else { return nil }
        }
        guard let port = UInt16(portString), port > 0 else { return nil }
        return LoopbackEndpoint(host: host, port: port)
    }

    /// Explicit loopback fallback device constructor (C3 `CastDevice` API).
    private static func loopbackDevice(host: String, port: UInt16) -> CastDevice {
        CastDevice(id: "selftest-\(host):\(port)", name: allowedDeviceName, model: "Local fake receiver",
                   endpoint: .hostPort(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port)!))
    }

    private static func round(_ value: Double) -> Double {
        guard value.isFinite else { return 0 }
        return (value * 100).rounded() / 100
    }
}
