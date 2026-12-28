import AVFoundation
import CoreImage
import AntennaCore
import Combine
import Foundation

/// Drives AVPlayer for the current channel through `PlaybackStateMachine` (retries, fallback streams, "Channel unavailable").
@MainActor
final class PlayerController: ObservableObject {
    private(set) var playSessionCount = 0
    private(set) var engineSetupSeconds: Double = 0
    private(set) var codecProbeSeconds: Double = 0
    let player = AVPlayer()
    @Published private(set) var engineName = "av"
    private(set) var mpvEngine: MPVEngine?
    var selfTest = false
    var onPlaybackObservation: ((StreamSource, Bool, Bool, Int?) -> Void)?
    var regionRouter: RegionRouter?
    var routingAvailability: ((Channel, StreamSource) -> [StreamAvailability])?
    @Published private(set) var route = "direct"
    @Published private(set) var routeCountry = ""
    @Published private(set) var connectingCountry: String?
    @Published private(set) var unavailableReason: String?
    private(set) var routeSetupSeconds: Double = 0
    private var routeTask: Task<Void, Never>?
    private var routeGeneration = 0
    private var routingInProgress = false
    private var routedAttempts = Set<URL>()
    private var routedRecovery = Set<URL>()
    /// Links that showed a picture without the region server since the channel started.
    private var shownHere = Set<URL>()
    private var recoveryErrors: [String] = []
    private var playableURL: URL?
    private var lastHTTPStatus: Int?
    var routeTag: String? {
        route != "direct" && isPlaying ? "via \(RegionRoutingPolicy.countryName(routeCountry))" : nil
    }

    private var audioMuted = true
    private var audioVolume: Float = 1
    private var currentStreamIndex = 0
    private var mpvOnlyStreams = Set<Int>()
    /// The player each link turned out to need, and the 4K rendition the check chose; kept until the app quits.
    private var knownEngines: [URL: MPVEnginePolicy.Engine] = [:]
    private var resolvedFormatVariants: [URL: URL] = [:]
    private var formatProbe: Task<Void, Never>?
    private var mpvLoadRequests = 0
    private var observedSuccess = false
    private var observedMPVFailure = false
    var hasActivePlayback: Bool {
        if case .loading = phase { return true }
        return player.currentItem != nil || (engineName == "mpv" && mpvEngine != nil)
    }
    var presentationSize: CGSize { engineName == "mpv" ? (mpvEngine?.snapshot.presentationSize ?? .zero) : (player.currentItem?.presentationSize ?? .zero) }
    var secondsAdvanced: Double {
        if engineName == "mpv" { return mpvEngine?.snapshot.secondsAdvanced ?? 0 }
        let now = player.currentTime().seconds
        return firstPlayingMediaTime.map { now.isFinite ? max(0, now - $0) : 0 } ?? 0
    }
    var isPlaying: Bool {
        if engineName == "mpv" { return mpvEngine?.snapshot.state == .playing }
        return player.timeControlStatus == .playing
    }
    func setAudio(muted: Bool, volume: Float) {
        audioMuted = muted; audioVolume = volume
        player.isMuted = muted || holdsSound; player.volume = volume
        mpvEngine?.setAudio(muted: muted || holdsSound, volume: volume)
    }
    /// No sound while the start screen covers the picture; the owner's own mute setting is not touched.
    var holdsSound = false { didSet { if holdsSound != oldValue { setAudio(muted: audioMuted, volume: audioVolume) } } }
    /// How far the app's first start has come, for the start screen; it only ever goes up.
    @Published private(set) var startStep = StartScreenProgress.Step.opening
    private func reached(_ step: StartScreenProgress.Step) { if step > startStep { startStep = step } }
    func recordDecodedFrame() {
        guard !observedSuccess, let stream = currentStream else { return }
        observedSuccess = true
        reached(.picture)
        unavailableReason = nil
        if route == "direct" { shownHere.insert(stream.url) }
        rememberSecondPlayer(for: stream)
        onPlaybackObservation?(stream, true, route != "direct", lastHTTPStatus)
    }
    private func rememberSecondPlayer(for stream: StreamSource) {
        if engineName == "mpv", mpvOnlyStreams.contains(currentStreamIndex) { knownEngines[stream.url] = .mpv }
    }
    /// The version whose picture was last seen here; stopping for a cast keeps it.
    var shownStream: StreamSource? { observedSuccess ? currentStream : nil }
    private var currentStream: StreamSource? {
        guard let channel, channel.streams.indices.contains(currentStreamIndex) else { return nil }
        return channel.streams[currentStreamIndex]
    }
    @Published private(set) var phase: PlaybackStateMachine.Phase = .idle {
        didSet {
            if phase != oldValue {
                if case .playing = phase {
                    if case .playing = oldValue {} else { playingSince = uptime() }
                } else {
                    playingSince = nil
                }
                recoveryObserve()
            }
        }
    }
    /// True while the feed is dead (stalled 3 s or more, unavailable, or an automatic reload failed): the one Reload overlay.
    @Published private(set) var showsReloadButton = false
    /// True once a channel has been loading for 3 s without a picture: "Loading…" with the Reload button.
    @Published private(set) var showsLoading = false
    private var recovery = FeedRecoveryPolicy()
    private var recoveryTimer: Timer?
    private var pathMonitor: NetworkPathMonitoring?
    private var pendingReload: DispatchWorkItem?
    private var requestedChannel: Channel?
    private var sampledTime: Double = -1
    private var playingSince: TimeInterval?
    /// Clock and delayed work (retries, reloads); a test replaces both to drive time by hand.
    var uptime: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    var runLater: (TimeInterval, DispatchWorkItem) -> Void = { DispatchQueue.main.asyncAfter(deadline: .now() + $0, execute: $1) }
    /// The one start or stall timeout; a test replaces it to fire timeouts by hand.
    var makeTimer: (TimeInterval, @escaping @Sendable (Timer) -> Void) -> Timer = {
        Timer.scheduledTimer(withTimeInterval: $0, repeats: false, block: $1)
    }
    @Published private(set) var channel: Channel?
    /// Frames of the current item, pulled by VideoView.
    private(set) var videoOutput: AVPlayerItemVideoOutput?
    /// Pixel size of the last frame shown.
    var lastFrameSize: CGSize = .zero
    /// The last frame shown (for window captures, which cannot read the IOSurface-backed layer).
    var lastPixelBuffer: CVPixelBuffer?

    func latestFrameImage() -> CGImage? {
        if engineName == "mpv" { return mpvEngine?.latestFrameImage() }
        guard let pb = lastPixelBuffer else { return nil }
        let ci = CIImage(cvPixelBuffer: pb)
        return CIContext(options: nil).createCGImage(ci, from: ci.extent)
    }

    private var machine = PlaybackStateMachine()
    private var timer: Timer?
    private var pendingLoad: DispatchWorkItem?
    private var itemObservers: [NSKeyValueObservation] = []
    private var playerObserver: NSKeyValueObservation?
    private var notificationTokens: [NSObjectProtocol] = []
    private var hasPlayedCurrentItem = false

    /// Media time when playback first started on the current item, for the self-test's `secondsAdvanced`.
    private(set) var firstPlayingMediaTime: Double?
    /// Every error message seen since the last `play(channel:)`, in order.
    var errors: [String] { recoveryErrors + machine.errors }
    var everUnavailable = false
    private var loadStartedAt: Date?
    /// Seconds from the last load to the first frame playing.
    private(set) var startupSeconds: Double?

    /// Starts the once-a-second recovery check and, outside self-tests, the network-path watch.
    /// `monitor` is injectable so a test can feed fake path events.
    func startRecovery(monitor: NetworkPathMonitoring?) {
        recoveryTimer?.invalidate()
        recoveryTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.recoveryObserve() }
        }
        pathMonitor?.stop()
        pathMonitor = monitor
        monitor?.start { [weak self] snapshot in
            Task { @MainActor in self?.pathChanged(snapshot) }
        }
    }

    func pathChanged(_ snapshot: NetworkPathSnapshot) {
        regionRouter?.networkChanged()
        let actions = recovery.pathChanged(snapshot, at: uptime())
        if !commandOwnsTheNetwork { perform(actions, restartChannel: true) }
    }

    /// The VPN command is at work or its tunnel carries the channel: a network change is its own doing, and a reload
    /// would run it again. A channel that gave up on a lost line still comes back with the internet.
    private var commandOwnsTheNetwork: Bool {
        if routingInProgress { return regionRouter?.provider is SystemVPNProvider }
        return route == "command" && !(phase == .unavailable && unavailableReason == nil)
    }

    private func recoveryObserve() {
        let time = playbackClock
        let advancing = time != sampledTime && time >= 0
        sampledTime = time
        let now = uptime()
        perform(recovery.observe(phase: phase, advancing: advancing, at: now), restartChannel: false)
        let shows = recovery.showsButton(at: now)
        if case .playing = phase {
            if shows { recordHealthyPlayIfEarned(); playingSince = nil }
            else if advancing, playingSince == nil { playingSince = now }
        }
        if shows != showsReloadButton { showsReloadButton = shows }
        let loading = recovery.showsLoading(at: now)
        if loading != showsLoading { showsLoading = loading }
    }

    /// Media position of the engine in use; -1 when there is none.
    private var playbackClock: Double {
        if engineName == "mpv" { return mpvEngine?.snapshot.secondsAdvanced ?? -1 }
        guard player.currentItem != nil else { return -1 }
        let t = player.currentTime().seconds
        return t.isFinite ? t : -1
    }

    private func perform(_ actions: [FeedRecoveryPolicy.Action], restartChannel: Bool) {
        for action in actions {
            guard case .reload(let delay) = action else { continue }
            pendingReload?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.requestedChannel != nil, self.recovery.isNetworkSatisfied else { return }
                if restartChannel {
                    guard !self.commandOwnsTheNetwork else { self.pendingReload = nil; return }
                    self.reload(manual: false)
                } else {
                    self.recoverFromStall()
                }
            }
            pendingReload = work
            runLater(delay, work)
        }
    }

    private func recoverFromStall() {
        switch phase {
        case .playing, .stalled:
            pendingReload = nil
            recordHealthyPlayIfEarned()
            recovery.automaticReloadRan()
            if route == "proxy" { regionRouter?.serverFailed() }
            apply(machine.handle(.failed("stream stalled")))
            recoveryObserve()
        default: break
        }
    }

    private func recordHealthyPlayIfEarned() {
        guard case .playing = phase, let since = playingSince,
              uptime() - since >= PlaybackStateMachine.healthyPlayDuration else { return }
        _ = machine.handle(.playedWell)
        if let stream = currentStream, routedRecovery.remove(stream.url) != nil { regionRouter?.playedWell() }
    }

    /// Reloads the current channel as a fresh start (same stream choice and region routing logic, same window).
    /// `manual` (the button, View > Reload Channel) also earns the automatic reload budget back.
    func reload(manual: Bool = true) {
        guard let channel = requestedChannel else { return }
        pendingReload?.cancel(); pendingReload = nil
        if manual { recovery.channelStarted() } else { recovery.automaticReloadRan() }
        if manual, route == "proxy" { regionRouter?.serverFailed() }
        for stream in channel.streams { resolvedFormatVariants[stream.url] = nil }
        begin(channel)
        recoveryObserve()
    }

    init() {
        player.automaticallyWaitsToMinimizeStalling = true
        player.preventsDisplaySleepDuringVideoPlayback = true
        playerObserver = player.observe(\.timeControlStatus, options: [.new]) { [weak self] p, _ in
            let status = p.timeControlStatus
            Task { @MainActor in self?.timeControlChanged(status) }
        }
    }

    var isUnavailable: Bool { phase == .unavailable }

    func play(_ channel: Channel) {
        requestedChannel = channel
        pendingReload?.cancel(); pendingReload = nil
        recovery.channelStarted()
        begin(channel)
        recoveryObserve()
    }

    private func begin(_ original: Channel) {
        playSessionCount += 1
        var channel = original
        channel.streams = MPVEnginePolicy.streams(for: original, mpvAvailable: MPVEngine.isAvailable,
            availability: routingAvailability.map { lookup in { lookup(original, $0) } })
        self.channel = channel
        routedAttempts.removeAll(); routedRecovery.removeAll(); shownHere.removeAll()
        recoveryErrors.removeAll()
        route = "direct"; routeCountry = ""; routeSetupSeconds = 0
        unavailableReason = nil; lastHTTPStatus = nil
        mpvOnlyStreams.removeAll()
        everUnavailable = false
        firstPlayingMediaTime = nil
        startupSeconds = nil
        apply(machine.handle(.start(streamCount: channel.streams.count)))
    }

    /// Stops playback completely (no audio from a closed window).
    func stop() {
        pendingReload?.cancel(); pendingReload = nil
        apply(machine.handle(.stop))
        regionRouter?.stop()
    }

    /// Cancel all retries and frame production without discarding the current channel or region provider.
    func suspendForCasting() {
        pendingReload?.cancel(); pendingReload = nil
        apply(machine.handle(.stop))
        setAudio(muted: true, volume: audioVolume)
    }

    // MARK: - State machine plumbing

    /// Replaces the running timeout. One that already fired but was replaced since no longer counts.
    private func armTimer(_ seconds: TimeInterval) {
        timer?.invalidate()
        timer = makeTimer(seconds) { [weak self] fired in
            Task { @MainActor in
                guard let self, self.timer === fired else { return }
                self.send(.timerFired)
            }
        }
    }

    private func apply(_ actions: [PlaybackStateMachine.Action]) {
        phase = machine.phase
        for action in actions {
            switch action {
            case .load(let index, let delay):
                pendingLoad?.cancel()
                if delay <= 0 {
                    load(streamIndex: index)
                } else {
                    // Clear the failed item right away so nothing plays or retries underneath.
                    detachItem()
                    let work = DispatchWorkItem { [weak self] in self?.load(streamIndex: index) }
                    pendingLoad = work
                    runLater(delay, work)
                }
            case .armTimer(let seconds):
                armTimer(seconds)
            case .cancelTimer:
                timer?.invalidate()
                timer = nil
            case .stopPlayer:
                pendingLoad?.cancel()
                pendingLoad = nil
                detachItem()
            case .showUnavailable:
                everUnavailable = true
            case .hideUnavailable:
                break
            }
        }
        phase = machine.phase
    }

    private func send(_ event: PlaybackStateMachine.Event) {
        switch event {
        case .stallBegan, .failed, .timerFired:
            recordHealthyPlayIfEarned()
        default: break
        }
        if case .timerFired = event {
            if handleRegionFailure(status: nil, message: "Stream did not advance") { return }
            // Still "playing" here means a repair of a routed channel that never started.
            if case .playing = phase { apply(machine.handle(.failed("Stream did not advance"))); return }
        }
        if case .unplayable = event, tryMPVFallback(.noDecodableVideo) { return }
        if recovery.isNetworkSatisfied, let stream = currentStream {
            switch event {
            case .unplayable:
                onPlaybackObservation?(stream, false, route != "direct", lastHTTPStatus)
            case .failed where lastHTTPStatus != nil:
                onPlaybackObservation?(stream, false, route != "direct", lastHTTPStatus)
            default: break
            }
        }
        apply(machine.handle(event))
    }

    private func tryMPVFallback(_ failure: MPVEnginePolicy.AVFailure) -> Bool {
        guard MPVEnginePolicy.fallbackEngine(current: engineName == "mpv" ? .mpv : .av,
              failure: failure, mpvAvailable: MPVEngine.isAvailable,
              mpvAlreadyTried: mpvOnlyStreams.contains(currentStreamIndex)) != nil,
              let stream = currentStream else { return false }
        mpvOnlyStreams.insert(currentStreamIndex)
        detachItem()
        apply(machine.handle(.playerChanged))
        startMPV(stream)
        return true
    }

    private func handleAVFailure(_ error: Error?, message: String) {
        let status = Self.httpErrorStatus(error) ?? (Self.isConnectionError(error) ? nil : lastLoggedStatus())
        if let status { lastHTTPStatus = status }
        if handleRegionFailure(status: status, message: message, error: error) { return }
        if let error, MPVEngine.isAVFormatError(error), tryMPVFallback(.unsupportedFormat) { return }
        send(.failed(message))
    }

    /// The answer in the newest log entry, unless it is too old to be the reason for a failure now.
    private func lastLoggedStatus() -> Int? {
        guard let event = player.currentItem?.errorLog()?.events.last,
              event.date.map({ -$0.timeIntervalSinceNow < 60 }) ?? true else { return nil }
        return (400..<600).contains(event.errorStatusCode) ? event.errorStatusCode : Self.httpStatus(in: event.errorComment ?? "")
    }

    private func handleRegionFailure(status: Int?, message: String, error: Error? = nil) -> Bool {
        guard recovery.isNetworkSatisfied, let channel, let stream = currentStream else { return false }
        let refused = status.map(RegionRoutingPolicy.refusals.contains) == true
        if route != "direct" {
            // A picture this Mac cannot decode is not the server's fault.
            if route == "proxy", error.map(MPVEngine.isAVFormatError) != true { regionRouter?.serverFailed() }
            let loginRefused = regionRouter?.relayStats?.authenticationFailed == true
            if refused || loginRefused {
                unavailableReason = loginRefused ? "Region server refused the saved login" : "Not available in your region"
                onPlaybackObservation?(stream, false, true, 403)
                apply(machine.handle(.unplayable(message)))
                return true
            }
            unavailableReason = nil
            recordHealthyPlayIfEarned()
            // Keep the same local URL and route; the relay owns the one-session recovery budget.
            let failure = (error as NSError?) ?? URLError(.timedOut) as NSError
            guard route == "proxy", !routedRecovery.contains(stream.url), regionRouter?.recoverPlayback(after: failure) == true else { return false }
            recoveryErrors.append(message)
            routedRecovery.insert(stream.url)
            let url = playableURL
            detachItem()
            playableURL = url
            loadResolved(stream)
            armTimer(PlaybackStateMachine.startTimeout)
            return true
        }
        let known = routingAvailability?(channel, stream) ?? []
        let worksHere = shownHere.contains(stream.url) || known.contains { $0.status == .ok }
        let blocked = refused || !worksHere && known.contains {
            $0.status == .blocked || $0.labels.contains {
                ["geo-blocked", "geo blocked"].contains($0.lowercased())
            }
        }
        guard blocked else { return false }
        lastHTTPStatus = status
        unavailableReason = "Not available in your region"
        onPlaybackObservation?(stream, false, false, lastHTTPStatus)
        if let router = regionRouter, router.canRoute(channel),
           routedAttempts.insert(stream.url).inserted {
            load(streamIndex: currentStreamIndex, directFailureStatus: lastHTTPStatus)
        } else { apply(machine.handle(.unplayable(message))) }
        return true
    }

    private static func httpStatus(in message: String) -> Int? {
        guard let expression = try? NSRegularExpression(pattern: #"(?i)HTTP(?:/\d(?:\.\d)?)?[^0-9]{0,16}([45]\d\d)\b"#),
              let match = expression.firstMatch(in: message, range: NSRange(message.startIndex..., in: message)),
              let range = Range(match.range(at: 1), in: message) else { return nil }
        return Int(message[range])
    }

    /// The line failed, so no server answered.
    private static func isConnectionError(_ error: Error?) -> Bool {
        guard let error = error as NSError? else { return false }
        if error.domain == NSURLErrorDomain,
           [NSURLErrorTimedOut, NSURLErrorNetworkConnectionLost, NSURLErrorCannotConnectToHost, NSURLErrorCannotFindHost,
            NSURLErrorDNSLookupFailed, NSURLErrorNotConnectedToInternet].contains(error.code) { return true }
        return isConnectionError(error.userInfo[NSUnderlyingErrorKey] as? Error)
    }

    private static func httpErrorStatus(_ error: Error?) -> Int? {
        guard let error = error as NSError? else { return nil }
        if error.domain != NSURLErrorDomain, (400..<600).contains(error.code) { return error.code }
        if let status = error.userInfo["HTTPStatusCode"] as? Int, (400..<600).contains(status) { return status }
        if let nested = error.userInfo[NSUnderlyingErrorKey] as? Error, let status = httpErrorStatus(nested) { return status }
        return httpStatus(in: error.localizedDescription)
    }

    private func startMPV(_ stream: StreamSource) {
        do {
            if mpvEngine == nil {
                let setup = Date()
                mpvEngine = try MPVEngine(muted: audioMuted || holdsSound, volume: audioVolume, selfTest: selfTest)
                engineSetupSeconds = Date().timeIntervalSince(setup)
            }
            guard let engine = mpvEngine else { return }
            engineName = "mpv"
            observedSuccess = false; observedMPVFailure = false
            hasPlayedCurrentItem = false
            engine.setAudio(muted: audioMuted || holdsSound, volume: audioVolume)
            mpvLoadRequests += 1
            engine.onUpdate = { [weak self] value in
                guard let self, self.engineName == "mpv", value.loadCount == self.mpvLoadRequests else { return }
                self.lastFrameSize = value.presentationSize
                self.startupSeconds = value.startupSeconds
                if value.presentationSize.width > 0 || value.state == .playing { self.reached(.dataArrived) }
                switch value.state {
                case .playing:
                    if !self.hasPlayedCurrentItem { self.hasPlayedCurrentItem = true; self.send(.didStartPlaying) }
                    else if case .stalled = self.phase { self.send(.stallEnded) }
                    if value.presentationSize.width > 0 { self.recordDecodedFrame() }
                case .stalled: self.send(.stallBegan)
                case .failed:
                    guard !self.observedMPVFailure else { return }
                    self.observedMPVFailure = true
                    if value.undecodable { self.rememberSecondPlayer(for: stream) }
                    let message = value.errors.last ?? "libmpv playback failed"
                    let status = self.route == "proxy" ? self.regionRouter?.relayStats?.lastStatus : nil
                    if !self.handleRegionFailure(status: status, message: message) {
                        self.send(value.undecodable ? .unplayable(message) : .failed(message))
                    }
                default: break
                }
            }
            engine.load(stream, resolvedURL: playableURL ?? resolvedFormatVariants[stream.url])
        } catch { send(.unplayable(error.localizedDescription)) }
    }

    private func detachItem() {
        playingSince = nil
        routeGeneration += 1
        routeTask?.cancel(); routeTask = nil
        connectingCountry = nil; routingInProgress = false
        formatProbe?.cancel()
        formatProbe = nil
        engineName = "av"
        mpvEngine?.stop()
        mpvEngine?.view.isHidden = true
        lastFrameSize = .zero
        lastPixelBuffer = nil
        itemObservers.removeAll()
        for t in notificationTokens { NotificationCenter.default.removeObserver(t) }
        notificationTokens.removeAll()
        player.pause()
        videoOutput = nil
        player.replaceCurrentItem(with: nil)
    }

    private func load(streamIndex: Int, directFailureStatus: Int? = nil) {
        guard let channel, channel.streams.indices.contains(streamIndex) else { return }
        detachItem()
        currentStreamIndex = streamIndex
        observedSuccess = false
        lastHTTPStatus = nil
        let stream = channel.streams[streamIndex]
        // A rendition's address may expire: after a failure mpv reads the playlist again.
        var isRetry = false
        if case .loading(_, let attempt) = machine.phase, attempt > 0 { isRetry = true; resolvedFormatVariants[stream.url] = nil }
        playableURL = nil
        // The VPN command already switched the tunnel; a retry must not switch it again.
        if isRetry, route == "command" {
            armTimer(PlaybackStateMachine.startTimeout)
            loadResolved(stream)
            return
        }
        // A link that needed the region server once keeps it for its retries.
        let refusal = directFailureStatus ?? (routedAttempts.contains(stream.url) ? 403 : nil)
        let generation = routeGeneration
        routeTask = Task { [weak self] in
            guard let self else { return }
            let began = Date()
            self.timer?.invalidate(); self.timer = nil
            self.routingInProgress = true
            if let router = self.regionRouter {
                router.onRouteSetup = { [weak self] code in
                    Task { @MainActor in
                        guard let self, self.routeGeneration == generation, self.routingInProgress else { return }
                        self.connectingCountry = RegionRoutingPolicy.countryName(code)
                    }
                }
                let known = self.shownHere.contains(stream.url) ? [StreamAvailability(status: .ok)] : self.routingAvailability?(channel, stream) ?? []
                let result = await router.playableURL(for: stream, channel: channel,
                    streams: known, directFailureStatus: refusal)
                guard !Task.isCancelled, self.routeGeneration == generation else { return }
                self.routingInProgress = false
                self.routeSetupSeconds = Date().timeIntervalSince(began)
                self.connectingCountry = nil
                switch result.route.route {
                case .direct: self.route = "direct"; self.routeCountry = ""
                case .viaProxy(let cc): self.route = "proxy"; self.routeCountry = cc
                case .viaSystemVPN(let cc): self.route = "command"; self.routeCountry = cc
                }
                if let failure = result.route.failure {
                    self.unavailableReason = failure
                    if result.route.failureMayPass { self.apply(self.machine.handle(.failed(failure))); return }
                    if self.recovery.isNetworkSatisfied { self.onPlaybackObservation?(stream, false, true, 403) }
                    self.apply(self.machine.handle(.unplayable(failure)))
                    return
                }
                if self.route != "direct" { self.routedAttempts.insert(stream.url) }
                self.playableURL = result.url == stream.url ? nil : result.url
            }
            guard !Task.isCancelled, self.routeGeneration == generation else { return }
            // Route setup has its own timeout; media startup gets the full existing allowance.
            self.armTimer(PlaybackStateMachine.startTimeout)
            self.loadResolved(stream)
        }
    }

    private func loadResolved(_ stream: StreamSource) {
        reached(.addressFound)
        let known = knownEngines[stream.url]
        if known == .mpv { mpvOnlyStreams.insert(currentStreamIndex) }
        if mpvOnlyStreams.contains(currentStreamIndex) || MPVEnginePolicy.initialEngine(for: stream.url, mpvAvailable: MPVEngine.isAvailable) == .mpv {
            startMPV(stream)
            return
        }
        // Check a 4K candidate before AVPlayer opens its media connections.
        // Other HLS streams retain the existing immediate AVPlayer path.
        let is4KCandidate = stream.qualityLines >= 2160
        if MPVEngine.isAvailable, is4KCandidate, known == nil {
            loadStartedAt = Date()
            formatProbe = Task { [weak self] in
                let began = Date()
                var requestStream = stream
                if let routedURL = self?.playableURL { requestStream.url = routedURL; requestStream.userAgent = nil; requestStream.referrer = nil }
                let result = await Self.probeDeclaredVideoFormats(requestStream)
                self?.codecProbeSeconds = Date().timeIntervalSince(began)
                guard !Task.isCancelled, let self, self.currentStream?.url == stream.url else { return }
                if self.playableURL == nil { self.resolvedFormatVariants[stream.url] = result.variant }
                if result.unsupported == true {
                    self.send(.unplayable("AVFoundation cannot decode any declared video codec"))
                } else {
                    if result.unsupported == false { self.knownEngines[stream.url] = .av }
                    self.loadAV(stream)
                }
            }
        } else { loadAV(stream) }
    }

    private func loadAV(_ stream: StreamSource) {
        var options: [String: Any] = [:]
        if let ua = stream.userAgent, !ua.isEmpty { options[AVURLAssetHTTPUserAgentKey] = ua }
        let headers = stream.httpHeaders
        if !headers.isEmpty { options["AVURLAssetHTTPHeaderFieldsKey"] = headers }
        let asset = AVURLAsset(url: playableURL ?? stream.url, options: playableURL == nil ? options : [:])
        let item = AVPlayerItem(asset: asset)
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
            kCVPixelBufferMetalCompatibilityKey as String: true,
        ])
        item.add(output)
        videoOutput = output
        loadStartedAt = Date()
        hasPlayedCurrentItem = false
        firstPlayingMediaTime = nil

        itemObservers.append(item.observe(\.status, options: [.new]) { [weak self] it, _ in
            if it.status == .readyToPlay {
                Task { @MainActor in if let self, self.player.currentItem === it { self.reached(.dataArrived) } }
            }
            guard it.status == .failed else { return }
            let message = it.error.map { Self.describe($0) } ?? "player item failed"
            Task { @MainActor in
                guard let self, self.player.currentItem === it else { return }
                self.handleAVFailure(it.error, message: message)
            }
        })
        let nc = NotificationCenter.default
        notificationTokens.append(nc.addObserver(forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: item, queue: .main) { [weak self] n in
            let err = n.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
            let message = err.map { Self.describe($0) } ?? "failed to play"
            Task { @MainActor in
                guard let self, self.player.currentItem === item else { return }
                self.handleAVFailure(err, message: message)
            }
        })
        notificationTokens.append(nc.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.send(.failed("stream ended")) }
        })
        player.replaceCurrentItem(with: item)
        player.play()
    }

    /// `unsupported` is nil when the server gave no usable answer.
    private static func probeDeclaredVideoFormats(_ stream: StreamSource) async -> (unsupported: Bool?, variant: URL?) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 4
        configuration.timeoutIntervalForResource = 5
        configuration.urlCache = nil
        configuration.httpShouldSetCookies = false
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: stream.url, timeoutInterval: 4)
        for (key, value) in stream.httpHeaders { request.setValue(value, forHTTPHeaderField: key) }
        do {
            let (data, response) = try await session.data(for: request)
            guard !Task.isCancelled, data.count <= 512 * 1024,
                  let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  let text = String(data: data, encoding: .utf8), text.contains("#EXTM3U") else { return (nil, nil) }
            let unsupported = MPVEnginePolicy.hasNoPlayableVideoVariant(in: text, supportsCodecs: {
                AVURLAsset.isPlayableExtendedMIMEType("video/mp4; codecs=\"\($0)\"")
            })
            return (unsupported, unsupported ? MPVEnginePolicy.selectHighestBandwidthVariant(
                from: text, baseURL: response.url ?? stream.url) : nil)
        } catch { return (nil, nil) } // Network errors are not format evidence.
    }

    private func timeControlChanged(_ status: AVPlayer.TimeControlStatus) {
        guard player.currentItem != nil else { return }
        switch status {
        case .playing:
            hasPlayedCurrentItem = true
            if startupSeconds == nil, let t0 = loadStartedAt { startupSeconds = Date().timeIntervalSince(t0) }
            if firstPlayingMediaTime == nil {
                let t = player.currentTime().seconds
                if t.isFinite { firstPlayingMediaTime = t }
            }
            send(.didStartPlaying)
            scheduleVideoCheck()
        case .waitingToPlayAtSpecifiedRate:
            if hasPlayedCurrentItem { send(.stallBegan) }
        case .paused:
            break
        @unknown default:
            break
        }
    }

    /// A stream whose video AVFoundation cannot decode (e.g. HEVC in MPEG-TS) plays audio only and exposes no video
    /// track. Shortly after it starts, treat that as unplayable so the channel moves on to its next stream.
    private func scheduleVideoCheck() {
        guard let item = player.currentItem, checkedItem !== item else { return }
        checkedItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.videoCheckDelay) { [weak self] in
            guard let self, self.player.currentItem === item else { return }
            let kinds = item.tracks.compactMap { $0.assetTrack?.mediaType }
            if !kinds.contains(.video) {
                let list = kinds.map(\.rawValue).joined(separator: ",")
                self.send(.unplayable("no decodable video track (AVPlayer tracks: \(list.isEmpty ? "none" : list))"))
            }
        }
    }

    static let videoCheckDelay: TimeInterval = 3
    private weak var checkedItem: AVPlayerItem?

    nonisolated private static func describe(_ error: Error) -> String {
        let ns = error as NSError
        var s = "\(ns.domain) \(ns.code): \(ns.localizedDescription)"
        if let u = ns.userInfo[NSUnderlyingErrorKey] as? NSError { s += " (\(u.domain) \(u.code))" }
        return s
    }
}
