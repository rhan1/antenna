import AntennaCore
import AppKit
import Combine
import Foundation

/// Shared app state: catalog, current channel, mute/volume, favorites, schedule.
@MainActor
final class AppModel: ObservableObject {
    lazy var casting = CastSession(model: self)
    let prefs: Preferences
    let store: CatalogStore
    let schedule: ScheduleService
    let logos: LogoCache
    let playerController = PlayerController()
    let regionRouter = RegionRouter(provider: nil)
    var onRoutingOverride: ((String, RoutingMode?) -> Void)?

    func isChannelUnavailable(_ channel: Channel) -> Bool {
        let status = availability.listStatus(for: channel)
        if status == .blocked, regionRouter.canRoute(channel) { return false }
        return status.isUnavailable
    }
    func visibleChannels(_ channels: [Channel]) -> [Channel] {
        availability.hideUnavailable ? channels.filter { !isChannelUnavailable($0) } : channels
    }
    func routingDidChange() { let value = availability; availability = value }
    func setRoutingOverride(_ mode: RoutingMode?, channelID: String) {
        if let onRoutingOverride { onRoutingOverride(channelID, mode); return }
        var settings = regionRouter.settings
        settings.channelOverrides[channelID] = mode
        applyChannelOverrides(settings)
    }
    /// Starts the current channel again only when its own setting changed.
    func applyChannelOverrides(_ settings: RegionRoutingSettings) {
        let old = regionRouter.settings
        regionRouter.settings = settings
        routingDidChange()
        if let current, settings.mode(forChannel: current.id) != old.mode(forChannel: current.id) { play(current, reload: true) }
    }

    var availabilityCheckStartedAt: Date?
    private(set) var availabilityPeakConcurrency = 0
    let availabilityStore: AvailabilityStore
    let popularityHistory: PopularityHistoryStore
    let popularityCatalog: PopularityCatalog
    @Published private(set) var availability = AvailabilitySnapshot()
    @Published private(set) var popularityRevision = 0
    private var availabilityTask: Task<Void, Never>?
    private var networkMonitor: (any NetworkPathMonitoring)?
    private var networkTask: Task<Void, Never>?
    private(set) var isNetworkOnline = true
    let internetReturned = PassthroughSubject<Void, Never>()
    private var availabilityStarted = false
    nonisolated(unsafe) private var willTerminateObserver: NSObjectProtocol?
    nonisolated(unsafe) private var occlusionObserver: NSObjectProtocol?
    private var watchRecorded = false

    @Published private(set) var catalog: Catalog { didSet { availabilityCatalogRevision += 1; followMovedChannels() } }
    /// The last list with all its rows that was accepted; a row that is not in it is new.
    private var acceptedCatalog: Catalog?
    @Published private(set) var current: Channel?
    /// The id `current` has in the list now, when it got a new one while it plays.
    private var currentMovedTo: String?
    /// The id under which `id` is saved and asked for.
    private func listedID(_ id: String) -> String { id == current?.id ? currentMovedTo ?? id : id }
    @Published var muted: Bool { didSet { applyAudio(); if persistAudio { prefs.muted = muted } } }
    @Published var volume: Float { didSet { applyAudio(); if persistAudio { prefs.volume = volume } } }
    @Published private(set) var favorites: [String]
    @Published private(set) var recents: [String]
    @Published private(set) var pinned: [String]
    @Published private(set) var nowNext: (now: Program?, next: Program?) = (nil, nil)
    @Published var catalogStatus: String = ""
    /// The last try to fetch the channel list failed, so the saved one is shown; it stays set while the next try runs.
    @Published private(set) var showsSavedList = false

    /// Self-test `--muted` must not change the saved mute state.
    private let persistAudio: Bool
    /// True during `--self-test`: nothing may touch the real preferences.
    var isSelfTest = false
    /// True while Batman mode is open: volume and mute changes must not go to a casting TV.
    var isBatmanActive = false
    private var cancellables: Set<AnyCancellable> = []
    private var scheduleTimer: Timer?
    private(set) var catalogTimer: Timer?
    nonisolated(unsafe) private var wakeObserver: NSObjectProtocol?

    init(prefs: Preferences, store: CatalogStore, schedule: ScheduleService, logos: LogoCache, forceMuted: Bool, availabilityStore: AvailabilityStore) {
        self.availabilityStore = availabilityStore
        self.popularityHistory = PopularityHistoryStore(defaults: prefs.defaults)
        var resource = Bundle.main.url(forResource: "popular", withExtension: "json")
        #if DEBUG
        resource = resource ?? URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Resources/popular.json")
        #endif
        self.popularityCatalog = resource.flatMap { try? PopularityCatalog.load(from: $0) } ?? (try! PopularityCatalog())
        self.prefs = prefs
        self.store = store
        self.schedule = schedule
        self.logos = logos
        self.persistAudio = !forceMuted
        let saved = Self.playbackCatalog(store.loadCached())
        self.catalog = saved
        if prefs.followMovedChannels(in: saved) != nil { acceptedCatalog = saved }
        self.muted = forceMuted ? true : prefs.muted
        self.volume = prefs.volume
        self.favorites = prefs.favorites
        self.recents = prefs.recents
        self.pinned = prefs.pinned
        playerController.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &cancellables)
        playerController.$phase.sink { [weak self] phase in
            // Checking waits for the picture; a start channel that gives up must not hold it back for good.
            switch phase {
            case .playing, .unavailable: self?.startAvailabilityCheckingIfNeeded()
            default: break
            }
        }.store(in: &cancellables)
        casting.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &cancellables)
        playerController.regionRouter = regionRouter
        playerController.routingAvailability = { [weak self] channel, stream in self?.streamAvailability(channel, stream: stream) ?? [] }
        applyAudio()
        availabilityTask = Task { [weak self, availabilityStore] in
            for await snapshot in await availabilityStore.updates() {
                guard let self else { return }
                self.availability = snapshot
                self.availabilityPeakConcurrency = await availabilityStore.peakConcurrentRequests
            }
        }
        playerController.onPlaybackObservation = { [weak self] stream, succeeded, routed, httpStatus in
            guard let self else { return }
            if succeeded { self.startAvailabilityCheckingIfNeeded() }
            if succeeded, let id = self.current?.id { self.noteWatched(id) }
            // Play through the region server says nothing about the link from here.
            guard !routed, succeeded || self.isNetworkOnline else { return }
            let detail = self.availabilityDetails?.details[self.current?.id ?? ""]
            let request = AvailabilityStream.streams(for: self.current ?? Channel(id: "", name: "", streams: []), details: detail)
                .first { $0.source.url == stream.url } ?? AvailabilityStream(source: stream)
            Task { await availabilityStore.recordPlayback(request, succeeded: succeeded, httpStatus: httpStatus) }
        }
        if !availabilityStore.isSelfTest {
            startNetworkMonitor(SystemNetworkPathMonitor())
            startCatalogRefreshes()
        }
        willTerminateObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: nil
        ) { [availabilityStore] _ in
            availabilityStore.flushSync()
        }
        occlusionObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeOcclusionStateNotification, object: nil, queue: .main
        ) { [availabilityStore] _ in
            let visible = MainActor.assumeIsolated { NSApplication.shared.occlusionState.contains(.visible) }
            Task { await availabilityStore.setAppVisible(visible) }
        }
        updateAvailabilityPriorities()
        Task {
            await availabilityStore.setGuideOpen(false)
        }
        scheduleTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refreshNowNext() }
        }
    }

    deinit {
        if let willTerminateObserver { NotificationCenter.default.removeObserver(willTerminateObserver) }
        if let occlusionObserver { NotificationCenter.default.removeObserver(occlusionObserver) }
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
    }

    private func startAvailabilityCheckingIfNeeded() {
        guard !availabilityStarted, availabilityStore.checksEnabled else { return }
        availabilityStarted = true
        Task { await availabilityStore.start() }
    }

    // MARK: Catalog

    func channel(id: String) -> Channel? {
        catalog.channel(id: id == "bloomberg-plus" ? Seed.firstLaunchChannelID : id)
    }

    var favoriteChannels: [Channel] { favorites.compactMap { channel(id: $0) } }
    var recentChannels: [Channel] { recents.compactMap { channel(id: $0) } }
    var pinnedChannels: [Channel] { pinned.compactMap { channel(id: $0) } }
    /// The hover bar's recent channels; the pinned ones sit before them in their own pills.
    var hoverBarChannels: [Channel] {
        RecentChannels.barItems(recents: recentChannels.map(\.id), favorites: favoriteChannels.map(\.id),
                                pinned: pinnedChannels.map(\.id), current: current.map { listedID($0.id) }, limit: RecentChannels.capacity)
            .compactMap { channel(id: $0) }
    }

    private(set) var catalogRefreshTask: Task<Void, Never>?
    private var launchTask: Task<Void, Never>?

    /// Asks for a due channel list every 30 minutes and after the Mac wakes.
    func startCatalogRefreshes() {
        let timer = Timer.scheduledTimer(withTimeInterval: 30 * 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refreshCatalogIfNeeded() }
        }
        timer.tolerance = 60
        catalogTimer = timer
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.refreshCatalogIfNeeded() }
        }
    }

    /// Background refresh, at most once per 24 h (the store decides).
    func refreshCatalogIfNeeded(force: Bool = false) {
        guard catalogRefreshTask == nil, force || store.needsRefresh() else { return }
        catalogStatus = "Updating channel list…"
        catalogRefreshTask = Task {
            defer { self.catalogRefreshTask = nil }
            do {
                let fresh = try await store.refresh(force: force)
                self.catalog = Self.playbackCatalog(fresh)
                let channels = self.catalog.channels, details = self.availabilityDetails
                await self.availabilityStore.pruneResolutions(channels: channels, directory: details)
                self.catalogStatus = ""
                self.showsSavedList = false
                self.updateAvailabilityPriorities()
            } catch {
                self.catalogStatus = "Offline — showing saved channels"
                self.showsSavedList = true
            }
        }
    }

    /// Also remembers the names of the channels that are saved now, for the day one of them gets a new id.
    private func followMovedChannels() {
        let playing = current.map { listedID($0.id) }
        if let moved = prefs.followMovedChannels(in: catalog, after: acceptedCatalog, playing: playing) {
            acceptedCatalog = catalog
            if let playing, let new = moved[playing] { currentMovedTo = new }
            if currentMovedTo != nil, let current, catalog.channel(id: current.id) != nil { currentMovedTo = nil }
        }
        if favorites != prefs.favorites { favorites = prefs.favorites }
        if recents != prefs.recents { recents = prefs.recents }
        if pinned != prefs.pinned { pinned = prefs.pinned }
    }

    private static func playbackCatalog(_ value: Catalog) -> Catalog {
        var catalog = value
        catalog.channels = value.channels.map { original in
            var channel = original
            channel.streams = MPVEnginePolicy.streams(for: channel, mpvAvailable: MPVEngine.isAvailable)
            return channel
        }
        return catalog
    }

    func setCatalogForTesting(_ c: Catalog) { catalog = Self.playbackCatalog(c) }

    // MARK: Playback

    /// Choosing the channel that is already running changes nothing; `reload` starts it over, for a new route.
    func play(_ original: Channel, reload: Bool = false) {
        launchTask?.cancel()
        launchTask = nil
        if !reload && isRunning(original.id) { return }
        var channel = original
        channel.streams = MPVEnginePolicy.streams(for: original, mpvAvailable: MPVEngine.isAvailable) {
            self.streamAvailability(original, stream: $0)
        }
        if channel.id != current?.id { currentMovedTo = nil }
        current = channel
        watchRecorded = false
        nowNext = (nil, nil)
        if casting.isActive { casting.load(channel) }
        else { playerController.play(original) }
        applyAudio()
        refreshNowNext()
    }

    /// The current channel really played, here or on the TV: counted once per choice.
    func noteWatched(_ id: String) {
        guard !watchRecorded else { return }
        watchRecorded = true
        let id = listedID(id)
        prefs.noteWatched(id)
        followMovedChannels()
        try? popularityHistory.noteWatched(id)
        popularityRevision += 1
    }

    private func isRunning(_ id: String) -> Bool {
        guard let current, id == current.id || id == currentMovedTo else { return false }
        if casting.isActive { return casting.state != "idle" && casting.state != "stopped" }
        guard playerController.channel?.id == current.id, !playerController.showsReloadButton else { return false }
        switch playerController.phase {
        case .loading, .playing, .stalled: return true
        case .idle, .unavailable: return false
        }
    }

    func play(id: String) {
        if let c = channel(id: id) { play(c) }
    }

    func playFavorite(_ index: Int) {
        let favs = favoriteChannels
        guard favs.indices.contains(index) else { return }
        play(favs[index])
    }

    func playPinned(_ index: Int) {
        let pins = pinnedChannels
        guard pins.indices.contains(index) else { return }
        play(pins[index])
    }

    /// Resolve the launch reference from the cached or refreshed catalog before falling back offline.
    func playLaunchChannel() {
        launchTask?.cancel()
        launchTask = nil
        if let saved = prefs.lastChannelID.flatMap({ catalog.channel(id: $0) }) {
            play(saved)
        } else if let first = catalog.channel(id: Seed.firstLaunchChannelID) {
            play(first)
        } else {
            refreshCatalogIfNeeded()
            launchTask = Task { [weak self] in
                guard let self else { return }
                await self.catalogRefreshTask?.value
                guard !Task.isCancelled, self.current == nil else { return }
                self.launchTask = nil
                if let channel = self.prefs.launchChannel(in: self.catalog) { self.play(channel) }
            }
        }
    }

    func stopPlayback() {
        launchTask?.cancel()
        launchTask = nil
        casting.shutdown()
        playerController.stop()
        availabilityStore.flushSync()
    }

    func startNetworkMonitor(_ monitor: (any NetworkPathMonitoring)?) {
        networkMonitor?.stop()
        networkMonitor = monitor
        networkTask?.cancel()
        // One reader, so that off and on reach the store in the order they happened.
        let (reports, report) = AsyncStream<Bool>.makeStream()
        monitor?.start { report.yield($0.satisfied) }
        networkTask = Task { [weak self, store = availabilityStore] in
            for await online in reports {
                self?.networkReported(online)
                await store.setOnline(online)
            }
        }
    }

    private func networkReported(_ online: Bool) {
        let returned = online && !isNetworkOnline
        isNetworkOnline = online
        if returned {
            logos.retryFailed()
            refreshCatalogIfNeeded()
            refreshNowNext()
            internetReturned.send()
        }
    }

    func resumeIfStopped() {
        guard !casting.isActive, !casting.stoppedOnTV else { return }
        guard let c = current else { playLaunchChannel(); return }
        if !playerController.hasActivePlayback { play(c) }
    }

    /// Muted, or turned all the way down; the TV's own state while a Chromecast plays.
    var isSilent: Bool {
        if !isBatmanActive, let tv = casting.tvVolume { return tv.muted || tv.level == 0 }
        return muted || volume == 0
    }

    func toggleMute() {
        if keysGoToTV { casting.toggleMute(); return }
        guard volume == 0 else { muted.toggle(); return }
        volume = 1
        muted = false
    }

    /// The wall's sound comes from this Mac, even during a cast.
    private var keysGoToTV: Bool { casting.controlsTVVolume && !isBatmanActive }

    func nudgeVolume(_ delta: Float) {
        if keysGoToTV { casting.nudgeVolume(delta); return }
        volume = min(1, max(0, (volume + delta) * 100).rounded() / 100)
    }

    private func applyAudio() {
        playerController.setAudio(muted: casting.isActive || muted, volume: volume)
        if !isBatmanActive { casting.setAudio(muted: muted, volume: volume) }
    }

    private struct AvailabilityPriorityKey: Equatable {
        var catalogRevision: Int
        var directoryDate: Date?
        var favorites: [String]
        var visible: [String]
        var hidden: [String]
        var active: [String]
    }
    private var availabilityCatalogRevision = 0
    private var lastAvailabilityPriorities: AvailabilityPriorityKey?
    func streamAvailability(_ channel: Channel, stream: StreamSource) -> [StreamAvailability] {
        let entries = AvailabilityStream.streams(for: channel, details: availabilityDetails?.details[channel.id])
        let exact = entries.filter {
            $0.source.url == stream.url &&
            (stream.userAgent == nil || $0.source.userAgent == stream.userAgent) &&
            (stream.referrer == nil || $0.source.referrer == stream.referrer)
        }
        let matches = exact.isEmpty ? entries.filter { $0.source.url == stream.url } : exact
        return matches.map {
            StreamAvailability(status: StreamStatus(rawValue: availability.status(forStreamID: $0.id).rawValue) ?? .unknown,
                               labels: $0.isGeoBlocked ? ["Geo-blocked"] : [])
        }
    }

    var availabilityDetails: DirectoryData?
    var directoryStore: DirectoryStore?

    /// The main language (listed first) of each channel in the directory, as "en". Loads the directory itself
    /// when the guide was not open yet, off the main thread; nil when there is none.
    func directoryLanguages() async -> [String: String]? {
        let listed = catalog.channels, known = availabilityDetails, store = directoryStore
        return await Task.detached(priority: .utility) {
            var data = known
            // The saved directory covers the channels listed when it was fetched, so it waits for the full list.
            if data == nil, listed.count > Seed.channels.count { data = try? await store?.refresh(listed: listed) }
            guard let data = data ?? store?.loadCached() else { return nil }
            var codes: [String: String] = [:]
            return data.details.compactMapValues { details in
                guard let code = details.languages.first?.code else { return nil }
                if codes[code] == nil { codes[code] = Locale(identifier: code).language.languageCode?.identifier ?? code }
                return codes[code]
            }
        }.value
    }
    private(set) var visibleAvailabilityRows: [String] = []
    private var hiddenAvailabilityRows: [String] = []
    private var activeAvailabilityRows: [String] = []

    func updateAvailabilityPriorities(directory: DirectoryData? = nil, onScreen: [String]? = nil, hidden: [String]? = nil, activeFilter: [String]? = nil) {
        if let directory { availabilityDetails = directory }
        if let onScreen { visibleAvailabilityRows = onScreen }
        if let hidden { hiddenAvailabilityRows = hidden }
        if let activeFilter { activeAvailabilityRows = activeFilter }
        let channels = catalog.channels, details = availabilityDetails, favorites = favorites
        let visible = visibleAvailabilityRows, hiddenRows = hiddenAvailabilityRows, active = activeAvailabilityRows
        let key = AvailabilityPriorityKey(catalogRevision: availabilityCatalogRevision,
            directoryDate: details?.fetchedAt, favorites: favorites, visible: visible, hidden: hiddenRows, active: active)
        guard key != lastAvailabilityPriorities else { return }
        lastAvailabilityPriorities = key
        Task { await availabilityStore.updateChannels(channels, directory: details, favorites: favorites, onScreen: visible, hidden: hiddenRows, activeFilter: active) }
    }

    func popularityContext(includeUnavailable: Bool = true) -> PopularityContext {
        PopularityContext(favorites: favorites, watched: popularityHistory.snapshot(), popular: popularityCatalog,
                          guideChannelIDs: Set(catalog.channels.filter { schedule.isCovered($0) }.map(\.id)),
                          unavailableChannelIDs: includeUnavailable ? Set(catalog.channels.filter { isChannelUnavailable($0) }.map(\.id)) : [], now: Date())
    }

    // MARK: Favorites

    func isFavorite(_ id: String) -> Bool { favorites.contains(listedID(id)) }

    func toggleFavorite(_ id: String) {
        prefs.toggleFavorite(listedID(id))
        followMovedChannels()
        updateAvailabilityPriorities()
    }

    func moveFavorites(from offsets: IndexSet, to destination: Int) {
        prefs.moveFavorites(from: offsets, to: destination)
        favorites = prefs.favorites
        updateAvailabilityPriorities()
    }

    // MARK: Pinned channels

    func isPinned(_ id: String) -> Bool { pinned.contains(listedID(id)) }

    func togglePinned(_ id: String) {
        // Until the full list is there, a channel that is not found has not vanished.
        let listLoaded = catalog.channels.contains { channel in !Seed.channels.contains { $0.id == channel.id } }
        prefs.pinned = PinnedChannels.toggled(listedID(id), in: prefs.pinned) { !listLoaded || channel(id: $0) != nil }
        followMovedChannels()
    }

    // MARK: Schedule

    func refreshNowNext() {
        guard let c = current, schedule.isCovered(c) else { nowNext = (nil, nil); return }
        Task {
            let nn = await schedule.nowNext(for: c)
            if self.current?.id == c.id { self.nowNext = nn }
        }
    }

    /// Text for the hover bar: "Now: X · Next: Y 7:00 PM", or nil when there is no schedule data.
    var nowNextText: String? {
        guard let now = nowNext.now else { return nil }
        var s = "Now: \(now.title)"
        if let next = nowNext.next {
            s += " · Next: \(next.title) \(Self.timeFormatter.string(from: next.start))"
        }
        return s
    }

    static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US")
        f.dateStyle = .none
        f.timeStyle = .short
        return f
    }()

    /// Short pill labels: drop the leading words every channel shares ("Bloomberg TV US" -> "TV US").
    static func pillLabels(for names: [String]) -> [String] {
        let words = names.map { $0.split(separator: " ").map(String.init) }
        guard names.count > 1, let first = words.first else { return names }
        var common = 0
        while common < first.count, words.allSatisfy({ $0.count > common && $0[common] == first[common] }) {
            common += 1
        }
        return words.enumerated().map { i, w in
            let rest = w.dropFirst(common).joined(separator: " ")
            return rest.isEmpty ? names[i] : rest
        }
    }
}
