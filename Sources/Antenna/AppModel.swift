import AntennaCore
import AppKit
import Combine
import Foundation

/// Shared app state: catalog, current channel, mute/volume, favorites, schedule.
@MainActor
final class AppModel: ObservableObject {
    let prefs: Preferences
    let store: CatalogStore
    let schedule: ScheduleService
    let logos: LogoCache
    let playerController = PlayerController()

    @Published private(set) var catalog: Catalog
    @Published private(set) var current: Channel?
    @Published var muted: Bool { didSet { applyAudio(); if persistAudio { prefs.muted = muted } } }
    @Published var volume: Float { didSet { applyAudio(); if persistAudio { prefs.volume = volume } } }
    @Published private(set) var favorites: [String]
    @Published private(set) var recents: [String]
    @Published private(set) var nowNext: (now: Program?, next: Program?) = (nil, nil)
    @Published var catalogStatus: String = ""

    /// Self-test `--muted` must not change the saved mute state.
    private let persistAudio: Bool
    /// True during `--self-test`: nothing may touch the real preferences.
    var isSelfTest = false
    private var cancellables: Set<AnyCancellable> = []
    private var scheduleTimer: Timer?

    init(prefs: Preferences, store: CatalogStore, schedule: ScheduleService, logos: LogoCache, forceMuted: Bool) {
        self.prefs = prefs
        self.store = store
        self.schedule = schedule
        self.logos = logos
        self.persistAudio = !forceMuted
        self.catalog = store.loadCached()
        self.muted = forceMuted ? true : prefs.muted
        self.volume = prefs.volume
        self.favorites = prefs.favorites
        self.recents = prefs.recents
        playerController.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &cancellables)
        applyAudio()
        scheduleTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refreshNowNext() }
        }
    }

    // MARK: Catalog

    func channel(id: String) -> Channel? { catalog.channel(id: id) }

    var favoriteChannels: [Channel] { favorites.compactMap { channel(id: $0) } }
    var recentChannels: [Channel] { recents.compactMap { channel(id: $0) } }

    /// Background refresh, at most once per 24 h (the store decides).
    func refreshCatalogIfNeeded(force: Bool = false) {
        guard force || store.needsRefresh() else { return }
        catalogStatus = "Updating channel list…"
        Task {
            do {
                let fresh = try await store.refresh(force: force)
                self.catalog = fresh
                self.catalogStatus = ""
            } catch {
                self.catalogStatus = "Offline — showing saved channels"
            }
        }
    }

    func setCatalogForTesting(_ c: Catalog) { catalog = c }

    // MARK: Playback

    func play(_ channel: Channel) {
        current = channel
        prefs.noteWatched(channel.id)
        recents = prefs.recents
        nowNext = (nil, nil)
        playerController.play(channel)
        applyAudio()
        refreshNowNext()
    }

    func play(id: String) {
        if let c = channel(id: id) { play(c) }
    }

    func playFavorite(_ index: Int) {
        let favs = favoriteChannels
        guard favs.indices.contains(index) else { return }
        play(favs[index])
    }

    /// Last channel watched, or Bloomberg TV+ on first launch.
    func playLaunchChannel() {
        if let c = prefs.launchChannel(in: catalog) { play(c) }
    }

    func stopPlayback() { playerController.stop() }

    func resumeIfStopped() {
        guard let c = current else { playLaunchChannel(); return }
        if playerController.player.currentItem == nil { play(c) }
    }

    func toggleMute() { muted.toggle() }

    func nudgeVolume(_ delta: Float) {
        volume = min(1, max(0, (volume + delta) * 100).rounded() / 100)
    }

    private func applyAudio() {
        playerController.player.isMuted = muted
        playerController.player.volume = volume
    }

    // MARK: Favorites

    func isFavorite(_ id: String) -> Bool { favorites.contains(id) }

    func toggleFavorite(_ id: String) {
        prefs.toggleFavorite(id)
        favorites = prefs.favorites
    }

    func moveFavorites(from offsets: IndexSet, to destination: Int) {
        prefs.moveFavorites(from: offsets, to: destination)
        favorites = prefs.favorites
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

    /// Short pill labels: drop the leading words every favorite shares ("Bloomberg TV US" -> "TV US").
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
