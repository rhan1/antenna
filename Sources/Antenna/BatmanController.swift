import AVFoundation
import AntennaCore
import AppKit
import Combine

@MainActor protocol BatmanTranscribing: AnyObject {
    var onText: ((String) -> Void)? { get set }
    var transcript: [String] { get }
    var diagnostics: [String: Any] { get }
    func start(player: AVPlayer, item: AVPlayerItem, silenceOutput: Bool) async throws
    func stop()
}

final class BatmanWindow: NSWindow {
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
    private(set) var proof = BatmanProof()
    private var displayID: NSNumber?
    private var before: BatmanNormalPlayerState?
    private var originalChannel: Channel?
    private var screenObserver: NSObjectProtocol?
    private var governor = BandwidthGovernor(tileCount: 0)
    private var governorTimer: Timer?
    private var playableCache: [String: Bool] = [:]
    private var resolutionTask: Task<Void, Never>?
    private var resolutionGeneration = 0
    private var sessionGeneration = 0
    private var restorationTask: Task<Void, Never>?
    private var skipped: [String] = []
    private weak var replacementSwitcher: QuickSwitchController?
    private var volumeObserver: AnyCancellable?
    private var normalPlaybackObserver: AnyCancellable?
    /// The normal player tried to start while the wall was up (late launch channel, retry); resume it on exit.
    private var resumeChannelOnExit: Channel?
    private var transcriber: BatmanTranscribing?
    private var transcriptionTask: Task<Void, Never>?
    private var transcriptionGeneration = 0
    private var transcriptionKey: ObjectIdentifier?
    private(set) var transcribingIndex: Int?
    private var savedTranscript: [String] = []
    private var savedDiagnostics: [String: Any] = [:]
    var makeTranscriber: (String) async -> BatmanTranscribing? = { _ in nil }
    var onChange: () -> Void = {}
    /// Self-test only: the hover bar button's own action, for the button round trip.
    var pressButtonForProof: (() -> Void)?
    var onLaunchError: (String) -> Void = { _ in }
    var isActive: Bool { window != nil }
    private var outputMuted: Bool { options.muted }
    var screen: NSScreen? {
        NSScreen.screens.first { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber) == displayID }
    }

    init(model: AppModel, window: PlayerWindow, root: PlayerRootView, options: LaunchOptions,
         prepareEntry: @escaping () -> Void, quickSwitch: @escaping () -> QuickSwitchController) {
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
        volumeObserver = model.$volume.dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async { self?.applyAudio() }
        }
    }

    deinit {
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        liveSession.invalidateAndCancel()
    }

    func toggle() { if isActive { exit() } else { enter() } }

    func enter() {
        guard !isActive, restorationTask == nil else { return }
        // First return the docked picture / full-screen player through their existing paths.
        // The snapshot is of the restored normal player, before suspension or wall creation.
        prepareEntry()
        guard let screen = ScreenGeometry.display(containing: normalWindow.frame) else {
            onLaunchError("Batman Mode requires an attached display."); return
        }
        guard !options.isSelfTest || options.allowsPrimaryDisplayForProof || screen.frame.origin != .zero else {
            let error = "Secondary display required for Batman proof"
            proof.recordError(error)
            onLaunchError(error)
            return
        }
        before = BatmanNormalPlayerState(window: normalWindow, model: model)
        originalChannel = model.current
        proof = BatmanProof()
        proof.snapshot["normalPlayerBefore"] = before?.fields ?? [:]
        savedTranscript = []; savedDiagnostics = [:]; skipped = []
        audibleIndex = nil; enlargedIndex = nil
        governor = BandwidthGovernor(tileCount: 0)
        sessionGeneration += 1
        if options.isSelfTest && options.batmanCaptions { model.prefs.batmanCaptions = true }
        if !model.casting.isActive { model.playerController.stop() }
        resumeChannelOnExit = nil
        BatmanProof.event("enter: normal channel=\(before?.channelID ?? "") playing=\(before?.playing ?? false)")
        // Nothing may start the normal player underneath the wall; remember the request and honor it on exit.
        normalPlaybackObserver = model.playerController.$phase.dropFirst().sink { [weak self] phase in
            DispatchQueue.main.async {
                guard let self, self.isActive, !self.model.casting.isActive else { return }
                switch self.model.playerController.phase {
                case .loading, .playing, .stalled:
                    self.resumeChannelOnExit = self.model.current ?? self.resumeChannelOnExit
                    BatmanProof.event("normal player start suppressed: \(self.model.current?.id ?? "")")
                    self.model.playerController.stop()
                default: break
                }
            }
        }
        displayID = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
        let wall = BatmanWindow(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        wall.title = "Antenna — Batman Mode"
        wall.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 1)
        wall.backgroundColor = .black
        wall.isOpaque = true
        wall.hasShadow = false
        wall.isReleasedWhenClosed = false
        wall.handleKey = { [weak self] in self?.handleKey($0) ?? false }
        let content = BatmanGridView(frame: NSRect(origin: .zero, size: screen.frame.size))
        content.wantsLayer = true
        content.layer?.backgroundColor = NSColor.black.cgColor
        wall.contentView = content
        root = content
        window = wall
        layoutGrid()
        if options.isSelfTest { wall.orderFrontRegardless(); wall.makeKey() }
        else { wall.makeKeyAndOrderFront(nil); NSApp.activate() }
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
        governorTimer?.invalidate(); governorTimer = nil
        replacementSwitcher?.close(); replacementSwitcher = nil
        stopTranscription()
        tiles.forEach { $0.stop(); $0.removeFromSuperview() }
        tiles = []
        wall.orderOut(nil)
        wall.close()
        wall.handleKey = nil
        window = nil; root = nil
        audibleIndex = nil; enlargedIndex = nil
        governor.exempt = nil
        if !model.casting.isActive {
            if let before, before.playing, let channel = model.channel(id: before.channelID) ?? originalChannel {
                model.play(channel)
            } else if let channel = resumeChannelOnExit {
                model.play(channel)
            }
        }
        resumeChannelOnExit = nil
        if options.isSelfTest { normalWindow.orderFrontRegardless() }
        else { normalWindow.makeKeyAndOrderFront(nil) }
        normalWindow.makeFirstResponder(normalRoot)
        onChange()
        restorationTask = Task { [weak self] in
            guard let self, let before = self.before else { return }
            let deadline = Date().addingTimeInterval(20) // a 4K (libmpv) restart can take over 10 s
            var after = BatmanNormalPlayerState(window: self.normalWindow, model: self.model)
            while after.playing != before.playing && Date() < deadline {
                try? await Task.sleep(for: .milliseconds(100))
                after = BatmanNormalPlayerState(window: self.normalWindow, model: self.model)
            }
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
            tile.forcedHover = options.isSelfTest && options.batmanHover == index
            tile.onClick = { [weak self] index, count in
                if count == 2 { self?.toggleEnlarge(index) } else { self?.toggleAudible(index) }
            }
            tile.onStall = { [weak self] index in
                guard let self else { return }
                self.applyCaps(self.governor.noteStall(index, at: Date()))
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
        applyAudio()
    }

    private func screenParametersChanged() {
        guard let window else { return }
        BatmanProof.event("screen parameters changed")
        guard let screen else { exit("display removed"); return }
        window.setFrame(screen.frame, display: true, animate: false)
        layoutGrid()
        resolveLineup()
    }

    private func resolveLineup() {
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
            let ids = Set(BatmanLineup.defaultEntries.map(\.id) + Array(model.prefs.batmanOverrides.values))
            var probes: [(String, StreamSource)] = []
            for id in ids.sorted() where playableCache[id] == nil {
                if let channel = model.channel(id: id), !model.isChannelUnavailable(channel),
                   let stream = MPVEnginePolicy.streams(for: channel, mpvAvailable: false).first { probes.append((id, stream)) }
            }
            let session = liveSession
            await withTaskGroup(of: (String, Bool).self) { group in
                var next = 0
                func enqueue() {
                    let (id, stream) = probes[next]
                    next += 1
                    group.addTask { (id, await Self.checkLive(stream, session: session)) }
                }
                for _ in 0..<min(12, probes.count) { enqueue() }
                while let (id, playable) = await group.next() {
                    if Task.isCancelled { group.cancelAll(); break }
                    self.playableCache[id] = playable
                    if next < probes.count { enqueue() }
                }
            }
            guard !Task.isCancelled, isActive, generation == resolutionGeneration else { return }
            let resolved = BatmanLineup.resolve(count: tiles.count, overrides: model.prefs.batmanOverrides,
                isPlayable: { id in
                    guard self.playableCache[id] == true, let channel = self.model.channel(id: id),
                          !self.model.isChannelUnavailable(channel) else { return false }
                    return !MPVEnginePolicy.streams(for: channel, mpvAvailable: false).isEmpty
                }, regionFor: { id in
                    guard let country = self.model.channel(id: id)?.country else { return nil }
                    return self.model.catalog.countries.first { $0.code == country }?.name
                }, languageFor: { _ in nil })
            skipped = resolved.skipped
            BatmanProof.event("lineup resolved: \(resolved.slots.count) slots, skipped \(resolved.skipped)")
            let assigned = Set(resolved.slots.map(\.index))
            for slot in resolved.slots {
                guard tiles.indices.contains(slot.index), let channel = model.channel(id: slot.id) else { continue }
                let tile = tiles[slot.index]
                if tile.channel?.id != channel.id || tile.language != slot.language {
                    let flag = model.catalog.countries.first { $0.code == channel.country }?.flag ?? ""
                    tile.load(channel, language: slot.language, flag: flag, captions: model.prefs.batmanCaptions)
                    tile.peakBitrate = governor.cap(for: slot.index)
                }
            }
            for tile in tiles where !assigned.contains(tile.index) { tile.markUnavailable() }
            applyAudio()
            updateTranscription()
        }
    }

    nonisolated private static func checkLive(_ stream: StreamSource, session: URLSession) async -> Bool {
        var request = URLRequest(url: stream.url, timeoutInterval: 4)
        request.httpMethod = "GET"
        request.allHTTPHeaderFields = stream.httpHeaders
        do {
            let (data, response) = try await session.data(for: request)
            guard let response = response as? HTTPURLResponse, (200..<300).contains(response.statusCode) else { return false }
            return AvailabilityPolicy.isValidPlaylist(data)
        } catch { return false }
    }

    private func applyCaps(_ indices: [Int]) {
        for index in indices where tiles.indices.contains(index) { tiles[index].peakBitrate = governor.cap(for: index) }
    }

    func toggleAudible(_ index: Int) {
        guard tiles.indices.contains(index) else { return }
        governor.noteFocus(index, at: Date())
        setAudible(audibleIndex == index ? nil : index)
    }

    func focus(_ index: Int) {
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
        } else { tile.player.volume = model.volume; tile.player.isMuted = false }
    }

    func toggleEnlarge(_ index: Int) {
        guard tiles.indices.contains(index) else { return }
        focus(index)
        enlargedIndex = enlargedIndex == index ? nil : index
        governor.exempt = enlargedIndex
        layoutGrid()
        applyCaps(Array(tiles.indices))
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return false }
        switch event.keyCode {
        case 53:
            if let index = enlargedIndex { toggleEnlarge(index) } else { exit("Esc") }
        case 126, 125:
            if audibleIndex != nil { model.nudgeVolume(event.keyCode == 126 ? 0.05 : -0.05); applyAudio() }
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

    private func updateTranscription() {
        guard isActive, model.prefs.batmanCaptions, let index = audibleIndex, tiles.indices.contains(index),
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
                tile.showCaption(text)
            }
            applyAudio()
            do {
                try await service.start(player: tile.player, item: item, silenceOutput: outputMuted)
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
        if let transcriber {
            transcriber.onText = nil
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
    @objc private func resetLineup(_ sender: Any?) { model.prefs.batmanOverrides = [:]; resolveLineup() }
    @objc private func replaceChannel(_ sender: NSMenuItem) { showQuickSwitch(for: sender.tag) }

    func showQuickSwitch(for requestedIndex: Int? = nil) {
        let index = requestedIndex ?? audibleIndex ?? 0
        guard isActive, tiles.indices.contains(index) else { return }
        let generation = sessionGeneration
        let switcher = quickSwitch()
        replacementSwitcher = switcher
        switcher.onPick = { [weak self] channel in
            guard let self, self.isActive, self.sessionGeneration == generation else { return }
            var overrides = self.model.prefs.batmanOverrides
            for (other, id) in overrides where other != index && BatmanLineup.sameChannel(id, channel.id) {
                overrides.removeValue(forKey: other)
            }
            overrides[index] = channel.id
            self.model.prefs.batmanOverrides = overrides
            self.resolveLineup()
        }
        switcher.show(on: screen, level: NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 2))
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
    }

    private func captureProof() {
        guard let window, let root else { return }
        var fields = proof.snapshot
        fields["batmanTiles"] = tiles.count
        fields["batmanGrid"] = [grid.columns, grid.rows]
        fields["batmanTileIDs"] = tiles.map { $0.channel?.id ?? "" }
        fields["batmanSkipped"] = skipped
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
        fields["screenFrame"] = BatmanProof.rect(screen.map { ScreenGeometry.topLeftRect(fromAppKit: $0.frame) } ?? .zero)
        fields["batmanWindowLevel"] = window.level.rawValue
        // Playback fallback errors remain inspectable without treating recovered streams as a failed wall.
        fields["batmanPlaybackErrorsPerTile"] = Dictionary(uniqueKeysWithValues: tiles.map { (String($0.index), $0.playbackErrors) })
        proof.snapshot = fields
    }
}

// The speech lane supplies this on-device implementation; keep its source independently owned.
extension BatmanTranscriber: BatmanTranscribing {}
