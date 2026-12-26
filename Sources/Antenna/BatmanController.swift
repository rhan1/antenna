import AVFoundation
import AntennaCore
import AppKit
import Combine

@MainActor protocol BatmanTranscribing: AnyObject {
    var onText: ((String) -> Void)? { get set }
    var onStopped: ((String?) -> Void)? { get set }
    var transcript: [String] { get }
    var diagnostics: [String: Any] { get }
    func start(item: AVPlayerItem) async throws
    func stop()
}

final class BatmanWindow: NSWindow {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        Offscreen.isOn ? frameRect : super.constrainFrameRect(frameRect, to: screen)
    }

    var handleKey: ((NSEvent) -> Bool)?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, handleKey?(event) == true { return }
        super.sendEvent(event)
    }
}

private final class BatmanGridView: NSView {
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
}

/// A separate wall window. Only playback is suspended on the original player;
/// its window's frame, style, level and visibility are never changed by this controller.
@MainActor
final class BatmanController: NSObject {
    private let model: AppModel
    private unowned let normalWindow: PlayerWindow
    private unowned let normalRoot: PlayerRootView
    private let options: LaunchOptions
    private let prepareEntry: () -> Void
    private let quickSwitch: () -> QuickSwitchController
    private let liveSession: URLSession
    private var root: BatmanGridView?
    private(set) var window: BatmanWindow?
    private(set) var tiles: [BatmanTileView] = []
    private(set) var grid = BatmanLayout.grid(for: .zero)
    private(set) var audibleIndex: Int?
    private(set) var enlargedIndex: Int?
    private(set) var volume: Float = 1
    private(set) var proof = BatmanProof()
    private var displayID: NSNumber?
    private var before: BatmanNormalPlayerState?
    private var screenObserver: NSObjectProtocol?
    private var appObserver: NSObjectProtocol?
    private static let raisedLevel = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 1)
    private var governor = BandwidthGovernor(tileCount: 0)
    private var governorTimer: Timer?
    private enum LiveStatus: Sendable, Equatable { case ok, blocked(Int), dead }
    private var lastPlayed: [String: StreamSource] = [:]
    private var playableCache: [String: (status: LiveStatus, stream: StreamSource)] = [:]
    private var routePool: RegionRoutePool?
    private var slots: [Int: BatmanSlot] = [:]
    private var failedIDs = Set<String>()
    private var sessionOverrides: [Int: String] = [:]
    private var replacementTasks: [Int: Task<Void, Never>] = [:]
    private struct Replacement {
        let index: Int
        let from: String
        let to: String
        let failedAt: Date
        var seconds: Double = -1
        var fields: [String: Any] { ["index": index, "from": from, "to": to, "seconds": seconds] }
    }
    private var replacements: [Replacement] = []
    private var deadTileHookApplied = false
    private var resolutionTask: Task<Void, Never>?
    private var resolutionGeneration = 0
    /// False from Reset Lineup until the next lineup is on the wall, also when another pass overtakes that one.
    private var keepsShownChannels = true
    private var sessionGeneration = 0
    private var restorationTask: Task<Void, Never>?
    private var skipped: [String] = []
    private weak var replacementSwitcher: QuickSwitchController?
    private var volumeObserver: AnyCancellable?
    private var normalPlaybackObserver: AnyCancellable?
    private var transcriber: BatmanTranscribing?
    private var transcriptionTask: Task<Void, Never>?
    private var captionClearWork: DispatchWorkItem?
    private var transcriptionGeneration = 0
    private var transcriptionKey: ObjectIdentifier?
    private(set) var transcribingIndex: Int?
    /// Main language of the directory's channels, for tiles outside the built-in list; nil until it was read.
    private var directoryLanguages: [String: String]?
    private var languageTask: Task<Void, Never>?
    private var savedTranscript: [String] = []
    private var savedDiagnostics: [String: Any] = [:]
    private var networkMonitor: NetworkPathMonitoring?
    private var lastNetworkSnapshot: NetworkPathSnapshot?
    private var networkAvailable = true
    private var isSleeping = false
    var isNetworkAvailable: Bool { networkAvailable && !isSleeping }
    private var networkReloadWork: DispatchWorkItem?
    private var emptyTileRetryWork: DispatchWorkItem?
    private var pendingClick: DispatchWorkItem?
    private var lastNetworkReloadAt: TimeInterval?
    static let emptyTileRetryDelay: TimeInterval = 5
    /// One limit for all addresses of a channel together; whatever is silent until then is not known yet.
    static let channelCheckLimit: TimeInterval = 5
    nonisolated private static let earlierAddressGrace: Duration = .seconds(1)
    private var sleepObserver: NSObjectProtocol?
    private var wakeObserver: NSObjectProtocol?
    var makeTranscriber: (String) async -> BatmanTranscribing? = { _ in nil }
    var makeRoutePool: (RegionProxyProvider, RegionRoutingSettings) -> RegionRoutePool = {
        RegionRoutePool(provider: $0, settings: $1, country: CurrentCountryProvider())
    }
    var uptime: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    var runLater: (TimeInterval, DispatchWorkItem) -> Void = { DispatchQueue.main.asyncAfter(deadline: .now() + $0, execute: $1) }
    var onChange: () -> Void = {}
    /// Where another app's windows are; tests answer with their own.
    var windowsOfApp: (pid_t) -> [CGRect] = RaisedWindowRule.windows(ofProcess:)
    /// Self-test only: the hover bar button's own action, for the button round trip.
    var pressButtonForProof: (() -> Void)?
    var onLaunchError: (String) -> Void = { _ in }
    var isActive: Bool { window != nil }
    private var outputMuted: Bool { options.muted }
    var screen: NSScreen? {
        NSScreen.screens.first { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber) == displayID }
    }

    init(model: AppModel, window: PlayerWindow, root: PlayerRootView, options: LaunchOptions,
         prepareEntry: @escaping () -> Void, quickSwitch: @escaping () -> QuickSwitchController,
         networkMonitor: NetworkPathMonitoring? = nil) {
        self.model = model
        normalWindow = window
        normalRoot = root
        self.options = options
        self.prepareEntry = prepareEntry
        self.quickSwitch = quickSwitch
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 4
        configuration.timeoutIntervalForResource = 4
        configuration.httpMaximumConnectionsPerHost = 12
        liveSession = URLSession(configuration: configuration)
        super.init()
        screenObserver = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                                               object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.screenParametersChanged() }
        }
        appObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let pid = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier else { return }
            MainActor.assumeIsolated { self?.appActivated(pid) }
        }
        volume = model.volume
        volumeObserver = model.$volume.dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async {
                guard let self else { return }
                if !self.model.casting.isActive { self.volume = self.model.volume }
                self.applyAudio()
            }
        }
        let monitor = networkMonitor ?? (options.isSelfTest ? nil : SystemNetworkPathMonitor())
        self.networkMonitor = monitor
        monitor?.start { [weak self] snapshot in
            Task { @MainActor in self?.pathChanged(snapshot) }
        }
        if !options.isSelfTest {
            let workspace = NSWorkspace.shared.notificationCenter
            sleepObserver = workspace.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.handleSleep() }
            }
            wakeObserver = workspace.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.handleWake() }
            }
        }
    }

    deinit {
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        if let appObserver { NSWorkspace.shared.notificationCenter.removeObserver(appObserver) }
        if let sleepObserver { NSWorkspace.shared.notificationCenter.removeObserver(sleepObserver) }
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
        networkMonitor?.stop()
        liveSession.invalidateAndCancel()
    }

    func pathChanged(_ snapshot: NetworkPathSnapshot) {
        let previous = lastNetworkSnapshot
        lastNetworkSnapshot = snapshot
        networkAvailable = snapshot.satisfied
        guard snapshot.satisfied else {
            networkReloadWork?.cancel(); networkReloadWork = nil
            replacementTasks.values.forEach { $0.cancel() }; replacementTasks = [:]
            return
        }
        guard isActive, !isSleeping, let previous, previous != snapshot else { return }
        routePool?.networkChanged()
        scheduleNetworkRecovery(returnedFromOffline: !previous.satisfied)
    }

    func handleSleep() {
        isSleeping = true
        networkReloadWork?.cancel(); networkReloadWork = nil
        replacementTasks.values.forEach { $0.cancel() }; replacementTasks = [:]
    }

    func handleWake() {
        isSleeping = false
        guard isActive, networkAvailable else { return }
        scheduleNetworkRecovery(returnedFromOffline: true)
    }

    private func scheduleNetworkRecovery(returnedFromOffline: Bool) {
        let now = uptime()
        if !returnedFromOffline, let last = lastNetworkReloadAt, now - last < FeedRecoveryPolicy.debounce { return }
        networkReloadWork?.cancel()
        let session = sessionGeneration
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.isActive, self.sessionGeneration == session, self.isNetworkAvailable else { return }
                self.networkReloadWork = nil
                self.recoverWallAfterNetworkReturn()
            }
        }
        networkReloadWork = work
        runLater(FeedRecoveryPolicy.settleDelay, work)
    }

    private func recoverWallAfterNetworkReturn() {
        lastNetworkReloadAt = uptime()
        replacementTasks.values.forEach { $0.cancel() }; replacementTasks = [:]
        for tile in tiles where tile.channel != nil {
            tile.reload()
            tile.peakBitrate = cap(for: tile.index)
        }
        if tiles.contains(where: { $0.channel == nil }) {
            resolveLineup()
        }
        applyAudio()
        updateTranscription()
    }

    func toggle() { if isActive { exit() } else { enter() } }

    func enter() {
        guard !isActive else { return }
        restorationTask?.cancel(); restorationTask = nil
        // First return the docked picture / full-screen player through their existing paths.
        // The snapshot is of the restored normal player, before suspension or wall creation.
        prepareEntry()
        guard let screen = ScreenGeometry.display(containing: normalWindow.frame) ?? (Offscreen.isOn ? NSScreen.screens.first : nil) else {
            onLaunchError("Batman Mode requires an attached display."); return
        }
        guard Offscreen.isOn || !options.isSelfTest || options.allowsPrimaryDisplayForProof || screen.frame.origin != .zero else {
            let error = "Secondary display required for Batman proof"
            proof.recordError(error)
            onLaunchError(error)
            return
        }
        before = BatmanNormalPlayerState(window: normalWindow, model: model)
        proof = BatmanProof()
        proof.snapshot["normalPlayerBefore"] = before?.fields ?? [:]
        savedTranscript = []; savedDiagnostics = [:]; skipped = []
        audibleIndex = nil; enlargedIndex = nil
        governor = BandwidthGovernor(tileCount: 0)
        sessionGeneration += 1
        deadTileHookApplied = false
        if options.isSelfTest, let ids = options.batmanLineup {
            model.prefs.batmanOverrides = Dictionary(uniqueKeysWithValues: ids.enumerated().map { ($0.offset, $0.element) })
        }
        playableCache = [:]; slots = [:]; failedIDs = []; replacements = []; sessionOverrides = [:]
        if let provider = model.regionRouter.provider {
            routePool = makeRoutePool(provider, model.regionRouter.settings)
        }
        if options.isSelfTest && options.batmanCaptions { model.prefs.batmanCaptions = true }
        if !model.casting.isActive { model.playerController.stop() }
        BatmanProof.event("enter: normal channel=\(before?.channelID ?? "") playing=\(before?.playing ?? false)")
        // Nothing may start the normal player underneath the wall; exit starts the current channel again.
        normalPlaybackObserver = model.playerController.$phase.dropFirst().sink { [weak self] phase in
            DispatchQueue.main.async {
                guard let self, self.isActive, !self.model.casting.isActive else { return }
                switch self.model.playerController.phase {
                case .loading, .playing, .stalled:
                    BatmanProof.event("normal player start suppressed: \(self.model.current?.id ?? "")")
                    self.model.playerController.stop()
                default: break
                }
            }
        }
        displayID = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
        let wallFrame = Offscreen.isOn ? Offscreen.virtualScreen : screen.frame
        let wall = BatmanWindow(contentRect: wallFrame, styleMask: [.borderless], backing: .buffered, defer: false)
        wall.title = "Antenna — Batman Mode"
        wall.level = Self.raisedLevel
        wall.backgroundColor = .black
        wall.isOpaque = true
        wall.hasShadow = false
        wall.isReleasedWhenClosed = false
        wall.handleKey = { [weak self] in self?.handleKey($0) ?? false }
        let content = BatmanGridView(frame: NSRect(origin: .zero, size: wallFrame.size))
        content.wantsLayer = true
        content.layer?.backgroundColor = NSColor.black.cgColor
        wall.contentView = content
        root = content
        window = wall
        model.isBatmanActive = true
        volume = model.volume
        layoutGrid()
        if options.isSelfTest { wall.orderFrontRegardless(); wall.makeKey() }
        else if !Offscreen.isOn { wall.makeKeyAndOrderFront(nil); NSApp.activate() }
        wall.makeFirstResponder(content)
        let timer = Timer(timeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.applyCaps(self.governor.tick(now: Date()))
            }
        }
        governorTimer = timer
        RunLoop.main.add(timer, forMode: .common)
        resolveLineup()
        onChange()
        scheduleProofActions()
    }

    /// Capture live fields before releasing any AVPlayer. Restoration is independently awaited at finish.
    func exit(_ reason: String = "toggle") {
        guard let wall = window else { return }
        BatmanProof.event("exit: \(reason)")
        normalPlaybackObserver = nil
        captureProof()
        sessionGeneration += 1
        resolutionGeneration += 1
        resolutionTask?.cancel(); resolutionTask = nil
        emptyTileRetryWork?.cancel(); emptyTileRetryWork = nil
        networkReloadWork?.cancel(); networkReloadWork = nil
        cancelPendingClick()
        replacementTasks.values.forEach { $0.cancel() }; replacementTasks = [:]
        governorTimer?.invalidate(); governorTimer = nil
        replacementSwitcher?.close(); replacementSwitcher = nil
        stopTranscription()
        tiles.forEach { $0.stop(); $0.removeFromSuperview() }
        tiles = []
        routePool?.releaseAll(); routePool = nil
        wall.orderOut(nil)
        wall.close()
        wall.handleKey = nil
        window = nil; root = nil
        model.isBatmanActive = false
        audibleIndex = nil; enlargedIndex = nil
        governor.exempt = nil
        // Whatever the player did before the wall; a channel chosen on the wall may already be starting.
        if !model.casting.isActive, !model.playerController.hasActivePlayback, let channel = model.current {
            model.play(model.channel(id: channel.id) ?? channel)
        }
        if options.isSelfTest { normalWindow.orderFrontRegardless() }
        else { normalWindow.makeKeyAndOrderFront(nil) }
        normalWindow.makeFirstResponder(normalRoot)
        onChange()
        guard options.isSelfTest else { return }
        restorationTask = Task { [weak self] in
            guard let self, let before = self.before else { return }
            let deadline = Date().addingTimeInterval(20) // a 4K (libmpv) restart can take over 10 s
            var after = BatmanNormalPlayerState(window: self.normalWindow, model: self.model)
            while after.playing != before.playing && Date() < deadline && !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                after = BatmanNormalPlayerState(window: self.normalWindow, model: self.model)
            }
            guard !Task.isCancelled else { return }
            self.proof.snapshot["normalPlayerAfter"] = after.fields
            self.proof.snapshot["normalPlayerRestored"] = before.matches(after)
            self.restorationTask = nil
        }
    }

    func finishProof() async -> [String: Any] {
        if isActive { exit("self-test finish") }
        await restorationTask?.value
        return proof.fields()
    }

    private func layoutGrid() {
        guard let root else { return }
        grid = BatmanLayout.grid(for: root.bounds.size)
        while tiles.count > grid.tiles.count {
            let tile = tiles.removeLast()
            tile.stop(); tile.removeFromSuperview()
        }
        if let index = enlargedIndex, !tiles.indices.contains(index) { enlargedIndex = nil; governor.exempt = nil }
        if let index = audibleIndex, index >= grid.tiles.count { audibleIndex = nil; stopTranscription() }
        for index in tiles.count..<grid.tiles.count {
            let tile = BatmanTileView(index: index, frame: grid.tiles[index])
            tile.uptime = { [weak self] in self?.uptime() ?? ProcessInfo.processInfo.systemUptime }
            tile.runLater = { [weak self] delay, work in
                if let self { self.runLater(delay, work) }
                else { DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work) }
            }
            tile.isNetworkAvailable = { [weak self] in self?.isNetworkAvailable ?? true }
            tile.forcedHover = options.isSelfTest && options.batmanHover == index
            tile.onClick = { [weak self] index, count in
                self?.handleTileClick(index, count: count)
            }
            tile.onMuteToggle = { [weak self] index in
                self?.toggleAudible(index)
            }
            tile.onSecondClickDown = { [weak self] _ in
                self?.cancelPendingClick()
            }
            tile.onStall = { [weak self] index in
                guard let self else { return }
                self.applyCaps(self.governor.noteStall(index, at: Date()))
            }
            tile.onExhausted = { [weak self] in self?.replaceExhausted($0) }
            tile.onPlaying = { [weak self, weak tile] index, stream in
                if let id = tile?.channel?.id { self?.lastPlayed[id] = stream }
                self?.replacementPlaying(index)
            }
            tile.onRecoverRoute = { [weak self] error in
                self?.routePool?.recoverPlayback("tile-\(index)", after: error as NSError) ?? false
            }
            tile.onRouteFailed = { [weak self] in self?.routePool?.serverFailed("tile-\(index)") }
            tile.onReleaseRoute = { [weak self] in self?.routePool?.release("tile-\(index)") }
            tile.resolveURL = { [weak self] channel, stream, status in
                guard let self, self.isActive else { return (stream.url, nil, "Route canceled") }
                return await self.resolveURL(index: index, channel: channel, stream: stream, directFailureStatus: status)
            }
            tile.onCaptionAvailabilityChanged = { [weak self] _ in self?.updateTranscription() }
            tile.contextMenu = { [weak self] in self?.menu(for: index) ?? NSMenu() }
            root.addSubview(tile)
            tiles.append(tile)
        }
        governor.resize(tileCount: tiles.count)
        for tile in tiles {
            tile.enlarged = tile.index == enlargedIndex
            tile.frame = tile.enlarged ? root.bounds : grid.tiles[tile.index]
            tile.needsLayout = true
            tile.layoutSubtreeIfNeeded()
        }
        if let index = enlargedIndex { root.addSubview(tiles[index], positioned: .above, relativeTo: nil) }
        applyCaps(Array(tiles.indices))
        applyAudio()
    }

    /// The next look for a window that the app in front opens after the switch.
    private var windowLook: DispatchWorkItem?

    private func appActivated(_ pid: pid_t) {
        windowLook?.cancel(); windowLook = nil
        guard window != nil else { return }
        let own = pid == ProcessInfo.processInfo.processIdentifier
        setRaised(pid, own: own, frontWindows: own ? [] : windowsOfApp(pid))
    }

    private func setRaised(_ pid: pid_t, own: Bool, frontWindows: [CGRect]) {
        guard let window else { return }
        let was = window.level == Self.raisedLevel
        let raised = RaisedWindowRule.isRaised(was, screen: ScreenGeometry.topLeftRect(fromAppKit: window.frame),
                                               frontIsThisApp: own, frontWindows: frontWindows)
        if raised != was {
            window.level = raised ? Self.raisedLevel : .normal
            // Lowering alone can leave the wall in front of the app that was switched to.
            if raised { window.orderFront(nil) } else { window.orderBack(nil) }
        }
        guard raised, !own else { return }
        let work = DispatchWorkItem { [weak self, weak window] in
            MainActor.assumeIsolated { if let window, window === self?.window { self?.lookAgain(pid, at: window) } }
        }
        windowLook = work
        runLater(1, work)
    }

    /// The window list can take several frames to arrive, so it is not read on the main thread.
    private func lookAgain(_ pid: pid_t, at wall: BatmanWindow) {
        let work = windowLook, look = windowsOfApp
        Task {
            let windows = await Task.detached { look(pid) }.value
            guard work === windowLook, wall === window else { return }
            setRaised(pid, own: false, frontWindows: windows)
        }
    }

    private func screenParametersChanged() {
        guard let window else { return }
        BatmanProof.event("screen parameters changed")
        if Offscreen.isOn { window.setFrame(Offscreen.virtualScreen, display: true); layoutGrid(); return }
        guard let screen else { exit("display removed"); return }
        window.setFrame(screen.frame, display: true, animate: false)
        layoutGrid()
        resolveLineup()
    }

    private func resolveLineup() {
        replacementTasks.values.forEach { $0.cancel() }; replacementTasks = [:]
        emptyTileRetryWork?.cancel(); emptyTileRetryWork = nil
        resolutionTask?.cancel()
        resolutionGeneration += 1
        let generation = resolutionGeneration
        resolutionTask = Task { [weak self] in
            guard let self else { return }
            if model.catalog.channels.count < 1000 {
                model.refreshCatalogIfNeeded()
                // Wait for the actual refresh task, with a 20-second upper bound. Cancelling this
                // waiter never cancels the shared catalog refresh used by the guide or player.
                if let refresh = model.catalogRefreshTask {
                    var completed = false
                    let waiter = Task { await refresh.value; completed = true }
                    let deadline = Date().addingTimeInterval(20)
                    while !completed && Date() < deadline && !Task.isCancelled {
                        try? await Task.sleep(for: .milliseconds(100))
                    }
                    waiter.cancel()
                }
            }
            guard !Task.isCancelled, isActive, generation == resolutionGeneration else { return }
            let ids = Set(BatmanLineup.defaultEntries.map(\.id))
            if isNetworkAvailable {
                let probes = ids.sorted().filter { self.playableCache[$0] == nil }.compactMap { self.model.channel(id: $0) }
                await withTaskGroup(of: (String, (LiveStatus, StreamSource)?).self) { group in
                    var next = 0
                    func enqueue() {
                        let channel = probes[next]
                        next += 1
                        group.addTask { (channel.id, await self.checkLive(channel)) }
                    }
                    for _ in 0..<min(12, probes.count) { enqueue() }
                    while let (id, playable) = await group.next() {
                        if Task.isCancelled { group.cancelAll(); break }
                        if let playable { self.playableCache[id] = playable }
                        if next < probes.count { enqueue() }
                    }
                }
            }
            guard !Task.isCancelled, isActive, generation == resolutionGeneration else { return }
            let userOverrides = model.prefs.batmanOverrides.filter { self.model.channel(id: $0.value) != nil }
            let validSessionOverrides = sessionOverrides.filter { _, id in
                !self.failedIDs.contains(id)
                    && self.model.channel(id: id).map { self.isPlayable($0) } == true
            }
            let overrides = userOverrides.merging(validSessionOverrides) { _, session in session }
            // Tiles keep their channel while it plays or its answer is still missing; only a failure or his own pick moves it.
            var shown: [Int: String] = [:]
            if keepsShownChannels {
                for tile in tiles {
                    if let id = tile.channel?.id, overrides[tile.index] != id, !failedIDs.contains(id), let channel = model.channel(id: id),
                       playableCache[id] == nil || isPlayable(channel) { shown[tile.index] = id }
                }
            }
            keepsShownChannels = true
            let playable: (String) -> Bool = { id in
                guard !self.failedIDs.contains(id),
                      let channel = self.model.channel(id: id), self.isPlayable(channel) else { return false }
                return !MPVEnginePolicy.streams(for: channel, mpvAvailable: false).isEmpty
            }
            let resolved = shown.isEmpty
                ? BatmanLineup.resolve(count: tiles.count, overrides: overrides, isPlayable: playable,
                    regionFor: { self.region(for: $0) }, languageFor: { self.directoryLanguages?[$0] })
                : BatmanLineup.refill(count: tiles.count, shown: shown, overrides: overrides, isPlayable: playable,
                    regionFor: { self.region(for: $0) }, languageFor: { self.directoryLanguages?[$0] })
            slots = Dictionary(uniqueKeysWithValues: resolved.slots.map { ($0.index, $0) })
            skipped = resolved.skipped
            BatmanProof.event("lineup resolved: \(resolved.slots.count) slots, skipped \(resolved.skipped)")
            scheduleDeadTileHook()
            let assigned = Set(resolved.slots.map(\.index))
            for slot in resolved.slots {
                guard tiles.indices.contains(slot.index), let channel = model.channel(id: slot.id) else { continue }
                let tile = tiles[slot.index]
                if tile.channel?.id != channel.id || tile.language != slot.language {
                    let flag = model.catalog.countries.first { $0.code == channel.country }?.flag ?? ""
                    tile.load(channel, language: slot.language, flag: flag, captions: model.prefs.batmanCaptions,
                              preferred: playableCache[channel.id]?.stream ?? lastPlayed[channel.id],
                              userPick: userOverrides[slot.index] == channel.id)
                    tile.peakBitrate = cap(for: slot.index)
                }
            }
            for tile in tiles where !assigned.contains(tile.index) { tile.markUnavailable() }
            // This lineup canceled the search for a spare of a tile that gave up; a tile that kept its channel searches again.
            for tile in tiles where tile.exhausted && !tile.unavailable { replaceExhausted(tile.index) }
            if assigned.count < tiles.count,
               ids.contains(where: { self.playableCache[$0] == nil || self.model.channel(id: $0) == nil }) {
                let work = DispatchWorkItem { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self, self.isActive, generation == self.resolutionGeneration else { return }
                        self.emptyTileRetryWork = nil
                        self.resolveLineup()
                    }
                }
                emptyTileRetryWork = work
                runLater(Self.emptyTileRetryDelay, work)
            }
            applyAudio()
            updateTranscription()
        }
    }

    /// Asks a channel's addresses within one total time limit; nil when that gave no proof either way.
    private func checkLive(_ channel: Channel) async -> (status: LiveStatus, stream: StreamSource)? {
        let streams = BatmanTileView.orderedStreams(for: channel, preferred: lastPlayed[channel.id])
        let session = liveSession
        let check = Task { await Self.checkLive(streams, session: session) }
        let limit = DispatchWorkItem { check.cancel() }
        runLater(Self.channelCheckLimit, limit)
        defer { limit.cancel() }
        return await withTaskCancellationHandler { await check.value } onCancel: { check.cancel() }
    }

    /// Side by side, at most three at once and never two at once to the same host. The first address in the
    /// channel's order that works wins; once one works, earlier ones still being asked get `earlierAddressGrace`.
    /// Canceled: decides with the answers so far.
    nonisolated private static func checkLive(_ streams: [StreamSource], session: URLSession) async -> (status: LiveStatus, stream: StreamSource)? {
        await withTaskGroup(of: (Int, LiveStatus?)?.self) { group in
            var waiting = Array(streams.indices), asking = Set<Int>()
            var answers: [Int: LiveStatus] = [:]
            var working: Int?
            func askMore() {
                while working == nil, !Task.isCancelled, asking.count < 3,
                      let next = waiting.firstIndex(where: { i in !asking.contains { streams[$0].url.host == streams[i].url.host } }) {
                    let index = waiting.remove(at: next)
                    asking.insert(index)
                    group.addTask { (index, await checkLive(streams[index], session: session)) }
                }
            }
            askMore()
            while !asking.isEmpty, let answer = await group.next() {
                guard let (index, status) = answer else { break } // the grace is over
                asking.remove(index)
                answers[index] = status
                if status == .ok {
                    if working == nil { group.addTask { try? await Task.sleep(for: earlierAddressGrace); return nil } }
                    working = min(index, working ?? index)
                }
                if let working, !asking.contains(where: { $0 < working }) { break }
                askMore()
            }
            group.cancelAll()
            if let working { return (.ok, streams[working]) }
            for index in streams.indices { if case .blocked(let code)? = answers[index] { return (.blocked(code), streams[index]) } }
            guard let last = streams.last, answers.count == streams.count else { return nil }
            return (.dead, last)
        }
    }

    nonisolated private static func checkLive(_ stream: StreamSource, session: URLSession) async -> LiveStatus? {
        var request = URLRequest(url: stream.url, timeoutInterval: 4)
        request.httpMethod = "GET"
        request.allHTTPHeaderFields = stream.httpHeaders
        do {
            let (data, response) = try await session.data(for: request)
            guard let response = response as? HTTPURLResponse else { return nil }
            if [401, 403, 451].contains(response.statusCode) { return .blocked(response.statusCode) }
            return (200..<300).contains(response.statusCode) && AvailabilityPolicy.isValidPlaylist(data) ? .ok : .dead
        } catch { return nil }
    }

    private func canRoute(_ channel: Channel) -> Bool {
        routePool != nil && model.regionRouter.canRoute(channel) && !(model.regionRouter.provider is SystemVPNProvider)
    }

    private func availabilityBlocked(_ channel: Channel) -> Bool {
        model.availability.status(for: channel) == .blocked || channel.streams.contains { stream in
            model.streamAvailability(channel, stream: stream).contains {
                $0.status == .blocked || $0.labels.contains { $0.lowercased().contains("geo-blocked") || $0.lowercased().contains("geo blocked") }
            }
        }
    }

    private func isPlayable(_ channel: Channel) -> Bool {
        guard let status = playableCache[channel.id]?.status else { return false }
        if status == .ok { return true }
        if case .blocked = status { return canRoute(channel) }
        return availabilityBlocked(channel) && canRoute(channel)
    }

    private func resolveURL(index: Int, channel: Channel, stream: StreamSource,
                            directFailureStatus: Int?) async -> (url: URL, country: String?, failure: String?) {
        var blocked = directFailureStatus
        if case .blocked(let code) = playableCache[channel.id]?.status { blocked = code }
        // A successful live probe wins over stale availability labels, as in RegionRoutingPolicy.
        let availabilityNeedsRoute = playableCache[channel.id]?.status != .ok && availabilityBlocked(channel)
        let needsRoute = blocked != nil || availabilityNeedsRoute
            || model.regionRouter.settings.mode(forChannel: channel.id) == .always
        guard needsRoute else { return (stream.url, nil, nil) }
        guard let routePool else {
            return (stream.url, nil, playableCache[channel.id]?.status == .ok ? nil : "Not available in your region")
        }
        let result = await routePool.playableURL(key: "tile-\(index)", for: stream, channel: channel,
            streams: model.streamAvailability(channel, stream: stream),
            directFailureStatus: blocked ?? (availabilityNeedsRoute ? 403 : nil))
        switch result.route.route {
        case .direct: return (stream.url, nil, result.route.failure)
        case .viaProxy(let cc): return (result.url, cc, result.route.failure)
        default: return (stream.url, nil, "Not available in your region")
        }
    }

    private func region(for id: String) -> String? {
        if let entry = BatmanLineup.defaultEntries.first(where: { $0.id == id }) { return entry.region }
        guard let country = model.channel(id: id)?.country else { return nil }
        return model.catalog.countries.first { $0.code == country }?.name
    }

    /// Reload Channel on the wall: the tile you hear and every dead tile. A tile already getting another channel is left alone.
    func reloadTiles() {
        guard isActive, isNetworkAvailable else { return }
        for tile in tiles where tile.channel != nil && replacementTasks[tile.index] == nil
            && (tile.index == audibleIndex || tile.unavailable) { tile.reload() }
        if tiles.contains(where: { $0.unavailable && $0.channel == nil }) {
            playableCache = playableCache.filter { $0.value.status != .dead }
            resolveLineup()
        }
    }

    private func replaceExhausted(_ index: Int) {
        guard isActive, isNetworkAvailable, tiles.indices.contains(index), replacementTasks[index] == nil,
              let old = tiles[index].channel else { return }
        let isUserPick = model.prefs.batmanOverrides[index] == old.id
            && !(options.isSelfTest && options.batmanDeadTile == index)
        if isUserPick {
            tiles[index].markUnavailable(channelName: old.name)
            return
        }
        let failedAt = Date(), generation = sessionGeneration, resolution = resolutionGeneration
        routePool?.release("tile-\(index)")
        let region = slots[index]?.region ?? "Custom"
        let entries = BatmanLineup.replacementEntries(region: region,
            excluding: tiles.compactMap { $0.index == index ? nil : $0.channel?.id }, failed: failedIDs.union([old.id]))
        replacementTasks[index] = Task { [weak self] in
            guard let self else { return }
            defer { if sessionGeneration == generation, resolutionGeneration == resolution { replacementTasks[index] = nil } }
            var sawServerAnswer = false
            for entry in entries {
                guard !Task.isCancelled, isActive, isNetworkAvailable, sessionGeneration == generation,
                      resolutionGeneration == resolution, tiles.indices.contains(index), tiles[index].channel?.id == old.id else { return }
                guard !failedIDs.contains(entry.id),
                      !tiles.contains(where: { $0.index != index && BatmanLineup.sameChannel($0.channel?.id ?? "", entry.id) }),
                      let channel = model.channel(id: entry.id) else { continue }
                if playableCache[entry.id]?.status == .dead { continue }
                let live = await checkLive(channel)
                // Another slot, a manual lineup change, or a network drop may have happened while probing.
                guard !Task.isCancelled, isActive, isNetworkAvailable, sessionGeneration == generation,
                      resolutionGeneration == resolution, tiles.indices.contains(index), tiles[index].channel?.id == old.id else { return }
                guard let live else { continue }
                sawServerAnswer = true
                playableCache[entry.id] = live
                guard isPlayable(channel), !failedIDs.contains(entry.id),
                      !tiles.contains(where: { $0.index != index && BatmanLineup.sameChannel($0.channel?.id ?? "", entry.id) }) else { continue }
                failedIDs.insert(old.id)
                sessionOverrides[index] = channel.id
                slots[index] = BatmanSlot(index: index, id: entry.id, region: entry.region, language: entry.language, isOverride: false)
                replacements.append(Replacement(index: index, from: old.id, to: channel.id, failedAt: failedAt))
                BatmanProof.event("tile \(index) replaced \(old.id) -> \(channel.id) (\(entry.region))")
                let flag = model.catalog.countries.first { $0.code == channel.country }?.flag ?? ""
                tiles[index].load(channel, language: entry.language, flag: flag, captions: model.prefs.batmanCaptions,
                                  preferred: live.stream)
                tiles[index].peakBitrate = cap(for: index)
                applyAudio(); updateTranscription()
                return
            }
            guard !Task.isCancelled, isActive, isNetworkAvailable, tiles.indices.contains(index),
                  tiles[index].channel?.id == old.id else { return }
            if sawServerAnswer || entries.isEmpty {
                failedIDs.insert(old.id)
                sessionOverrides.removeValue(forKey: index)
            }
            tiles[index].markUnavailable()
        }
    }

    private func replacementPlaying(_ index: Int) {
        guard tiles.indices.contains(index), let row = replacements.lastIndex(where: {
            $0.index == index && $0.to == tiles[index].channel?.id && $0.seconds < 0
        }) else { return }
        replacements[row].seconds = Date().timeIntervalSince(replacements[row].failedAt)
    }

    /// Tiles hidden behind a large one load at the lowest quality; their own limit counts again on the way back.
    private func cap(for index: Int) -> Double {
        if let enlargedIndex, enlargedIndex != index { return BandwidthGovernor.ladder.last ?? 0 }
        return governor.cap(for: index)
    }

    private func applyCaps(_ indices: [Int]) {
        for index in indices where tiles.indices.contains(index) { tiles[index].peakBitrate = cap(for: index) }
    }

    private func cancelPendingClick() {
        pendingClick?.cancel()
        pendingClick = nil
    }

    private func handleTileClick(_ index: Int, count: Int) {
        cancelPendingClick()
        guard tiles.indices.contains(index) else { return }
        if count == 2 {
            toggleEnlarge(index)
            return
        }
        if audibleIndex == index || enlargedIndex == index {
            let session = sessionGeneration
            let work = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.isActive, self.sessionGeneration == session else { return }
                    self.pendingClick = nil
                    self.toggleAudible(index)
                }
            }
            pendingClick = work
            runLater(NSEvent.doubleClickInterval, work)
        } else {
            toggleAudible(index)
        }
    }

    func toggleAudible(_ index: Int) {
        cancelPendingClick()
        guard tiles.indices.contains(index) else { return }
        governor.noteFocus(index, at: Date())
        setAudible(audibleIndex == index ? nil : index)
    }

    func focus(_ index: Int) {
        cancelPendingClick()
        guard tiles.indices.contains(index) else { return }
        governor.noteFocus(index, at: Date())
        setAudible(index)
    }

    private func setAudible(_ index: Int?) {
        if audibleIndex != index { stopTranscription() }
        audibleIndex = index
        applyAudio()
        updateTranscription()
    }

    private func applyAudio() {
        // Silence the preceding focus before opening the new tile's audio path.
        for tile in tiles {
            let audible = tile.index == audibleIndex
            tile.audible = audible
            if !audible { tile.player.isMuted = true; tile.player.volume = 0 }
        }
        guard let index = audibleIndex, tiles.indices.contains(index) else { return }
        let tile = tiles[index]
        if outputMuted {
            // Forced-muted launches never open an output path; live captions read their own silent segment feed.
            tile.player.volume = 0
            tile.player.isMuted = true
        } else { tile.player.volume = volume; tile.player.isMuted = false }
    }

    func toggleEnlarge(_ index: Int) {
        cancelPendingClick()
        guard tiles.indices.contains(index) else { return }
        if enlargedIndex == index { enlargedIndex = nil }
        else { focus(index); enlargedIndex = index }
        governor.exempt = enlargedIndex
        layoutGrid()
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return false }
        switch event.keyCode {
        case 53:
            if let index = enlargedIndex { toggleEnlarge(index) } else { exit("Esc") }
        case 126, 125:
            if audibleIndex != nil {
                let delta: Float = event.keyCode == 126 ? 0.05 : -0.05
                if model.casting.isActive {
                    volume = min(1, max(0, (volume + delta) * 100).rounded() / 100)
                } else {
                    model.nudgeVolume(delta)
                    volume = model.volume
                }
                applyAudio()
            }
        default:
            guard event.charactersIgnoringModifiers?.lowercased() == "c" else { return false }
            toggleCaptions()
        }
        return true
    }

    func toggleCaptions() {
        model.prefs.batmanCaptions.toggle()
        if !model.prefs.batmanCaptions { stopTranscription() }
        tiles.forEach { $0.setCaptions(model.prefs.batmanCaptions) }
        updateTranscription()
        onChange()
    }

    /// Seconds an audible tile may take to show broadcast captions before live transcription takes over.
    static let broadcastCaptionGrace: TimeInterval = 8
    /// Seconds before live caption text clears when nothing new arrives.
    static let captionClearDelay: TimeInterval = 6

    /// Reads the channel directory once a tile outside the built-in list needs captions.
    private func loadLanguagesIfNeeded() {
        guard isActive, model.prefs.batmanCaptions, directoryLanguages == nil, languageTask == nil,
              tiles.contains(where: { $0.channel != nil && $0.language.isEmpty }) else { return }
        languageTask = Task { [weak self] in
            guard let self else { return }
            let languages = await model.directoryLanguages()
            languageTask = nil
            guard let languages else { return } // no directory yet: the next caption update asks again
            directoryLanguages = languages
            for tile in tiles where tile.language.isEmpty {
                if let id = tile.channel?.id, let language = languages[id] { tile.learnLanguage(language) }
            }
            updateTranscription()
        }
    }

    private func updateTranscription() {
        loadLanguagesIfNeeded()
        guard isActive, model.prefs.batmanCaptions, let index = audibleIndex, tiles.indices.contains(index),
              !tiles[index].language.isEmpty || directoryLanguages != nil,
              tiles[index].legibleResolved, !tiles[index].receivedBroadcastCaption,
              let item = tiles[index].player.currentItem else {
            stopTranscription(); return
        }
        // A legible group may exist but stay empty; give broadcast captions a short grace period first.
        if tiles[index].hasLegibleGroup, let since = tiles[index].captionsEnabledAt {
            let wait = Self.broadcastCaptionGrace - Date().timeIntervalSince(since)
            if wait > 0 {
                let generation = sessionGeneration
                DispatchQueue.main.asyncAfter(deadline: .now() + wait + 0.1) { [weak self] in
                    guard let self, self.sessionGeneration == generation else { return }
                    self.updateTranscription()
                }
                return
            }
        }
        let key = ObjectIdentifier(item)
        guard transcriptionKey != key else { return }
        stopTranscription()
        transcriptionKey = key
        let generation = transcriptionGeneration
        let tile = tiles[index]
        let language = tile.language
        transcriptionTask = Task { [weak self, weak tile] in
            guard let self else { return }
            let service = await makeTranscriber(language)
            guard !Task.isCancelled, transcriptionGeneration == generation, let tile, tile.player.currentItem === item else {
                service?.stop(); return
            }
            guard let service else {
                proof.recordError("transcription unsupported for \(language)")
                return
            }
            transcriber = service
            transcribingIndex = index
            BatmanProof.event("transcription started on tile \(index) (\(language))")
            service.onText = { [weak self, weak tile] text in
                guard let self, self.transcriptionGeneration == generation, self.model.prefs.batmanCaptions,
                      self.audibleIndex == index, let tile, tile.player.currentItem === item else { return }
                self.captionClearWork?.cancel()
                self.captionClearWork = nil
                tile.showCaption(text)
                if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    let work = DispatchWorkItem { [weak self, weak tile] in
                        MainActor.assumeIsolated {
                            guard let self, self.isActive, self.transcriptionGeneration == generation,
                                  self.audibleIndex == index, let tile, tile.player.currentItem === item else { return }
                            self.captionClearWork = nil
                            tile.showCaption("")
                        }
                    }
                    self.captionClearWork = work
                    self.runLater(Self.captionClearDelay, work)
                }
            }
            service.onStopped = { [weak self] reason in
                guard let self, self.transcriptionGeneration == generation else { return }
                if let reason { self.proof.recordError("transcription \(language): \(reason)") }
                self.stopTranscription()
            }
            applyAudio()
            do {
                try await service.start(item: item)
                if Task.isCancelled || transcriptionGeneration != generation { service.stop() }
            } catch {
                guard transcriptionGeneration == generation else { return }
                proof.recordError("transcription \(language): \(error.localizedDescription)")
                stopTranscription()
            }
        }
    }

    private func stopTranscription() {
        transcriptionGeneration += 1
        transcriptionTask?.cancel(); transcriptionTask = nil
        captionClearWork?.cancel(); captionClearWork = nil
        if let transcriber {
            transcriber.onText = nil
            transcriber.onStopped = nil
            transcriber.stop()
            savedTranscript += transcriber.transcript
            savedDiagnostics = transcriber.diagnostics
        }
        if let index = transcribingIndex, tiles.indices.contains(index) { tiles[index].showCaption("") }
        transcriber = nil; transcribingIndex = nil; transcriptionKey = nil
        applyAudio()
    }

    private func menu(for index: Int) -> NSMenu {
        let menu = NSMenu()
        let replace = menu.addItem(withTitle: "Replace Channel…", action: #selector(replaceChannel(_:)), keyEquivalent: "")
        replace.target = self; replace.tag = index
        let captions = menu.addItem(withTitle: "Show Captions", action: #selector(captionsItem(_:)), keyEquivalent: "")
        captions.target = self; captions.state = model.prefs.batmanCaptions ? .on : .off
        menu.addItem(.separator())
        let reset = menu.addItem(withTitle: "Reset Lineup", action: #selector(resetLineup(_:)), keyEquivalent: "")
        reset.target = self
        return menu
    }

    @objc private func captionsItem(_ sender: Any?) { toggleCaptions() }
    @objc private func resetLineup(_ sender: Any?) {
        sessionOverrides = [:]; failedIDs = []; playableCache = [:]
        model.prefs.batmanOverrides = [:]; keepsShownChannels = false; resolveLineup()
    }
    @objc private func replaceChannel(_ sender: NSMenuItem) { showQuickSwitch(for: sender.tag) }

    func showQuickSwitch(for requestedIndex: Int? = nil) {
        let index = requestedIndex ?? audibleIndex ?? 0
        guard isActive, tiles.indices.contains(index) else { return }
        let generation = sessionGeneration
        let switcher = quickSwitch()
        replacementSwitcher = switcher
        switcher.onPick = { [weak self] channel in
            guard let self, self.isActive, self.sessionGeneration == generation else { return }
            self.sessionOverrides = self.sessionOverrides.filter { $0.key != index && !BatmanLineup.sameChannel($0.value, channel.id) }
            self.failedIDs.remove(channel.id)
            self.playableCache.removeValue(forKey: channel.id)
            var overrides = self.model.prefs.batmanOverrides
            for (other, id) in overrides where other != index && BatmanLineup.sameChannel(id, channel.id) {
                overrides.removeValue(forKey: other)
            }
            overrides[index] = channel.id
            self.model.prefs.batmanOverrides = overrides
            let language = BatmanLineup.defaultEntries.first(where: { $0.id == channel.id })?.language
                ?? self.directoryLanguages?[channel.id] ?? ""
            let region = self.region(for: channel.id) ?? "Custom"
            self.slots[index] = BatmanSlot(index: index, id: channel.id, region: region, language: language, isOverride: true)
            let flag = self.model.catalog.countries.first { $0.code == channel.country }?.flag ?? ""
            self.tiles[index].load(channel, language: language, flag: flag, captions: self.model.prefs.batmanCaptions,
                                   preferred: self.lastPlayed[channel.id], userPick: true)
            self.tiles[index].peakBitrate = self.cap(for: index)
            self.applyAudio()
            self.updateTranscription()
            self.resolveLineup()
        }
        switcher.show(on: screen, level: NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 2))
    }

    private func scheduleDeadTileHook() {
        guard options.isSelfTest, !deadTileHookApplied, let index = options.batmanDeadTile else { return }
        let session = sessionGeneration, resolution = resolutionGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in
            guard let self, self.isActive, self.sessionGeneration == session,
                  self.resolutionGeneration == resolution, !self.deadTileHookApplied,
                  self.tiles.indices.contains(index), var channel = self.tiles[index].channel else { return }
            self.deadTileHookApplied = true
            channel.streams = [StreamSource(url: URL(string: "http://127.0.0.1:9/batman-dead.m3u8")!)]
            BatmanProof.event("dead-tile hook on \(index)")
            let tile = self.tiles[index]
            let flag = self.model.catalog.countries.first { $0.code == channel.country }?.flag ?? ""
            tile.load(channel, language: tile.language, flag: flag, captions: self.model.prefs.batmanCaptions)
            self.applyAudio(); self.updateTranscription()
        }
    }

    private func scheduleProofActions() {
        guard options.isSelfTest else { return }
        let generation = sessionGeneration
        func schedule(_ seconds: Double, _ action: @escaping (BatmanController) -> Void) {
            guard seconds.isFinite, seconds >= 0 else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
                guard let self, self.isActive, self.sessionGeneration == generation else { return }
                action(self)
            }
        }
        if let seconds = options.batmanSeconds {
            schedule(seconds) { controller in
                if controller.options.batmanViaButton, let press = controller.pressButtonForProof {
                    BatmanProof.event("exit requested through the hover bar button action")
                    press()
                } else { controller.exit("--batman-seconds") }
            }
        }
        if let index = options.batmanFocus { schedule(8) { $0.focus(index) } }
        if let index = options.batmanEnlarge { schedule(10) { $0.toggleEnlarge(index) } }
        if let index = options.batmanMenu, let path = options.batmanMenuShot { scheduleMenuShot(index, to: path) }
    }

    /// Self-test: opens a tile's menu and writes the wall with the open menu (the menu is its own window).
    /// Menu tracking runs its own run loop, so both steps use common-mode timers.
    private func scheduleMenuShot(_ index: Int, to path: String) {
        let generation = sessionGeneration
        let open = Timer(timeInterval: max(1, options.batmanMenuAt ?? 30), repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isActive, self.sessionGeneration == generation,
                      self.tiles.indices.contains(index), let wall = self.window else { return }
                let tile = self.tiles[index]
                let menu = self.menu(for: index)
                if Offscreen.isOn {
                    _ = WindowShot.writeMenu(wall, titles: menu.items.filter { !$0.isSeparatorItem }.map(\.title), to: path)
                    return
                }
                let capture = Timer(timeInterval: 1.5, repeats: false) { _ in
                    MainActor.assumeIsolated {
                        Self.writeMenuShot(wall: wall, to: path)
                        menu.cancelTracking()
                    }
                }
                RunLoop.main.add(capture, forMode: .common)
                menu.popUp(positioning: nil, at: NSPoint(x: tile.bounds.midX, y: tile.bounds.midY), in: tile)
            }
        }
        RunLoop.main.add(open, forMode: .common)
    }

    private static func writeMenuShot(wall: NSWindow, to path: String) {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        let wallRect = ScreenGeometry.topLeftRect(fromAppKit: wall.frame)
        // Only this process's pop-up menu over the wall (the smallest of its other windows there); never another app's window.
        func area(_ info: [String: Any]) -> CGFloat {
            guard let bounds = info[kCGWindowBounds as String] as? [String: Any],
                  let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary) else { return .infinity }
            return rect.width * rect.height
        }
        guard let info = windows.filter({ info in
            guard info[kCGWindowOwnerPID as String] as? Int == Int(getpid()),
                  info[kCGWindowNumber as String] as? Int != wall.windowNumber,
                  let level = info[kCGWindowLayer as String] as? Int, level >= NSWindow.Level.popUpMenu.rawValue,
                  let bounds = info[kCGWindowBounds as String] as? [String: Any],
                  let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary) else { return false }
            return rect.intersects(wallRect) && rect.width < wallRect.width / 2
        }).min(by: { area($0) < area($1) }), let number = info[kCGWindowNumber as String] as? Int,
              let bounds = info[kCGWindowBounds as String] as? [String: Any],
              let menuRect = CGRect(dictionaryRepresentation: bounds as CFDictionary) else {
            BatmanProof.event("tile menu shot: no menu window found")
            return
        }
        try? FileManager.default.removeItem(atPath: path)
        AppDelegate.captureWindow(wall.windowNumber, to: path)
        let tmp = NSTemporaryDirectory() + "antenna-menu-\(getpid()).png"
        // A menu window does not capture on its own (the window server returns its owner), so capture the menu's
        // screen rectangle; the wall covers the whole screen beneath it, so nothing but Antenna is in that rectangle.
        _ = number
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        p.arguments = ["-x", "-R", "\(Int(menuRect.minX)),\(Int(menuRect.minY)),\(Int(menuRect.width)),\(Int(menuRect.height))", tmp]
        try? p.run()
        p.waitUntilExit()
        defer { try? FileManager.default.removeItem(atPath: tmp) }
        let ok = WindowShot.overlay(tmp, frame: menuRect, onto: path, frame: wallRect)
        BatmanProof.event("tile menu shot \(ok ? "written" : "failed")")
    }

    private func captureProof() {
        guard let window, let root else { return }
        var fields = proof.snapshot
        fields["batmanReplacements"] = replacements.map(\.fields)
        fields["batmanTiles"] = tiles.count
        fields["batmanGrid"] = [grid.columns, grid.rows]
        fields["batmanTileIDs"] = tiles.map { $0.channel?.id ?? "" }
        fields["batmanSkipped"] = skipped
        fields["batmanRoutesPerTile"] = Dictionary(uniqueKeysWithValues: tiles.compactMap { tile in
            tile.routeCountry.map { (String(tile.index), $0) }
        })
        fields["batmanRoutedRelayKeys"] = routePool?.runningKeys ?? []
        fields["batmanRelayPorts"] = Dictionary<String, Int>(uniqueKeysWithValues: tiles.compactMap { tile in
            guard tile.routeCountry != nil, let port = (tile.player.currentItem?.asset as? AVURLAsset)?.url.port else { return nil }
            return (String(tile.index), port)
        })
        fields["batmanTilesPlaying"] = tiles.filter(\.isPlaying).count
        fields["batmanAdvancedPerTile"] = Dictionary(uniqueKeysWithValues: tiles.map { (String($0.index), ($0.secondsAdvanced * 10).rounded()/10) })
        fields["batmanTilesUnavailable"] = tiles.filter(\.unavailable).map(\.index)
        fields["batmanAudibleIndex"] = audibleIndex ?? -1
        fields["batmanEnlargedIndex"] = enlargedIndex ?? -1
        fields["batmanCaptionTiles"] = tiles.filter(\.receivedBroadcastCaption).map(\.index)
        fields["batmanCaptionChannels"] = tiles.filter(\.receivedBroadcastCaption).map { $0.channel?.id ?? "" }
        fields["batmanLegibleTiles"] = tiles.filter(\.hasLegibleGroup).map(\.index)
        fields["batmanTranscribingIndex"] = transcribingIndex ?? -1
        fields["batmanTranscript"] = savedTranscript + (transcriber?.transcript ?? [])
        fields["batmanTranscriberDiagnostics"] = transcriber?.diagnostics ?? savedDiagnostics
        fields["batmanStallsPerTile"] = Dictionary(uniqueKeysWithValues: tiles.map { (String($0.index), $0.stallCount) })
        fields["batmanBitratesPerTile"] = Dictionary(uniqueKeysWithValues: tiles.map {
            (String($0.index), ["observed": $0.observedBitrate, "indicated": $0.indicatedBitrate,
                                "cap": BatmanProof.bitrate($0.player.currentItem?.preferredPeakBitRate ?? 0)])
        })
        fields["batmanAggregateObservedBitrate"] = tiles.reduce(0) { $0 + $1.observedBitrate }
        fields["batmanUnionCoversScreen"] = BatmanLayout.coversExactly(tiles.map(\.frame), size: root.bounds.size)
        fields["batmanAudibleMutedAtOutput"] = !outputMuted || tiles.allSatisfy { $0.player.isMuted || $0.player.volume == 0 }
        fields["windowFrame"] = BatmanProof.rect(ScreenGeometry.topLeftRect(fromAppKit: window.frame))
        fields["screenFrame"] = BatmanProof.rect(Offscreen.isOn ? ScreenGeometry.topLeftRect(fromAppKit: Offscreen.virtualScreen) : (screen.map { ScreenGeometry.topLeftRect(fromAppKit: $0.frame) } ?? .zero))
        fields["batmanWindowLevel"] = window.level.rawValue
        // Playback fallback errors remain inspectable without treating recovered streams as a failed wall.
        fields["batmanPlaybackErrorsPerTile"] = Dictionary(uniqueKeysWithValues: tiles.map { (String($0.index), $0.playbackErrors) })
        proof.snapshot = fields
    }
}

// The speech lane supplies this on-device implementation; keep its source independently owned.
extension BatmanTranscriber: BatmanTranscribing {}
