import AntennaCore
import AppKit
import Combine
import Foundation

/// A program as the grid and header draw it (local-time formatting happens at draw time).
struct GridProgram: Hashable {
    var title: String
    var start: Date
    var stop: Date
    var description: String?
    var episode: String?
    var categories: [String]
}

/// State behind the docked guide: directory data, the program guide snapshot, filters, the filtered rows and the selection.
/// This is the only place the window touches the directory (G1) and guide (G2) APIs.
@MainActor
final class GuideModel: ObservableObject {
    let app: AppModel
    private let directoryStore: DirectoryStore
    let guideStore: GuideSourcesStore?

    @Published private(set) var directory: DirectoryData?
    @Published private(set) var index: DirectoryIndex?
    @Published private(set) var snapshot: GuideSnapshot?
    /// Self-test only: setting it opens the country picker with this text typed.
    @Published var countryPickerTestQuery: String?
    /// What was picked. The rows and the Country button follow `shownFilter`, which adds the default country.
    @Published var filter = DirectoryFilter() {
        didSet {
            if filter.country != oldValue.country || filter.region != oldValue.region { countryChosen = true }
            if filter != oldValue { filterChanged() }
        }
    }
    /// A country, a region or "All" of them was picked: the default country no longer applies, until Clear filters.
    private(set) var countryChosen = false
    var shownFilter: DirectoryFilter { countryChosen ? filter : filter.withDefaultCountry() }
    private func filterChanged() { filterRevision += 1; takeNewOrder(); recompute() }
    /// "All Countries" and "All Regions": also ends the default country, which `filter` does not hold.
    func showAllCountries() { setCountryChosen(true) }
    private func setCountryChosen(_ chosen: Bool) {
        guard countryChosen != chosen else { return }
        let before = shownFilter
        objectWillChange.send()
        countryChosen = chosen
        if shownFilter != before { filterChanged() }
    }
    @Published private(set) var rows: [Channel] = []
    /// Selected row (channel id) and program in the grid; nil = nothing selected (header shows now playing).
    @Published var selectedRowID: String?
    @Published var selectedProgram: GridProgram?

    /// Bumped whenever rows or guide data change, so the grid redraws.
    @Published private(set) var revision = 0

    private var cancellables: Set<AnyCancellable> = []
    /// What has been watched, as of the last opening or filter change: playing a channel must not move it under the pointer.
    private var rankedWatched: [String: PopularityWatchRecord] = [:]
    private var rankedAt = Date()
    private(set) var orderRevision = 0
    private(set) var filterRevision = 0
    private var isClosed = false
    private var lookupsOutdated = false
    /// Check results re-apply the hiding at most this often; his own switches apply at once.
    private static let availabilityInterval: TimeInterval = 15
    private var availabilityWork: DispatchWorkItem?
    private var lastAvailabilityPass: TimeInterval?
    private var appliedSwitches: AvailabilitySwitches?
    private struct AvailabilitySwitches: Equatable {
        var hide: Bool
        var routing: RegionRoutingSettings
        var canRoute: Bool
    }
    /// Replaced by tests with a clock they move themselves.
    var uptime: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    var runLater: (TimeInterval, DispatchWorkItem) -> Void = { DispatchQueue.main.asyncAfter(deadline: .now() + $0, execute: $1) }
    private var refreshTimer: Timer?
    private var programCache: [String: [GridProgram]] = [:]
    private var countryByCode: [String: CatalogCountry] = [:]
    private var categoryNames: [String: String] = [:]
    private var languageNames: [String: String] = [:]
    private var subdivisionNames: [String: String] = [:]
    private var catalogVersion = 0

    init(app: AppModel, directoryStore: DirectoryStore, guideStore: GuideSourcesStore?) {
        self.app = app
        self.directoryStore = directoryStore
        self.guideStore = guideStore
        directory = directoryStore.loadCached()
        rebuildLookups()
        takeNewOrder()
        recompute()
        app.$catalog.dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async { self?.catalogChanged() }
        }.store(in: &cancellables)
        app.$favorites.dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async { self?.recompute() }
        }.store(in: &cancellables)
        app.$availability.dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async { self?.availabilityChanged() }
        }.store(in: &cancellables)
        app.$current.map { $0?.id }.removeDuplicates().sink { [weak self] id in
            self?.releaseRow(playing: id)
        }.store(in: &cancellables)
        app.internetReturned.sink { [weak self] in self?.askAgainForVisibleGuide() }.store(in: &cancellables)
        // Picture first: the large directory and guide downloads wait until the stream is playing (at most 8 s),
        // and the directory is fetched once, after the full catalog is in.
        GuideModel.whenPlaying(app.playerController, maxWait: 8) { [weak self] in
            guard let self else { return }
            self.networkReady = true
            if self.app.catalog.channels.count > Seed.channels.count { self.refreshDirectoryIfNeeded() }
            self.reloadGuide()
        }
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 30 * 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.reloadGuide() }
        }
    }

    /// What a search finds a channel by besides its own record; the guide and Quick Switch use the same words.
    static func searchWords(country: String, detail: ChannelDetails?) -> [String] {
        [country, detail?.network ?? "", detail?.city ?? ""] + (detail?.languages.map(\.name) ?? [])
    }

    /// `guide-map.json` ships in the app's Resources; `swift run` builds fall back to the repo copy.
    static func guideMapURL() -> URL? {
        if let u = Bundle.main.url(forResource: "guide-map", withExtension: "json") { return u }
        #if DEBUG
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources/guide-map.json")
        return FileManager.default.fileExists(atPath: repo.path) ? repo : nil
        #else
        return nil
        #endif
    }

    // MARK: Order

    private func takeNewOrder() {
        rankedWatched = app.popularityHistory.snapshot()
        rankedAt = Date()
        orderRevision += 1
    }

    private var rankingContext: PopularityContext {
        var context = app.popularityContext(includeUnavailable: false)
        context.watched = rankedWatched
        context.now = rankedAt
        return context
    }

    func open() {
        guard isClosed else { return }
        isClosed = false
        lastAvailabilityPass = nil
        takeNewOrder()
        recompute()
        askAgainForVisibleGuide()
    }

    func close() {
        isClosed = true
        availabilityWork?.cancel()
        availabilityWork = nil
    }

    // MARK: Check results

    private var switches: AvailabilitySwitches {
        AvailabilitySwitches(hide: app.availability.hideUnavailable, routing: app.regionRouter.settings,
                             canRoute: app.regionRouter.provider != nil)
    }

    private func availabilityChanged() {
        guard !isClosed else { return }
        let wait = lastAvailabilityPass.map { $0 + Self.availabilityInterval - uptime() } ?? 0
        if wait <= 0 || switches != appliedSwitches { applyAvailability(); return }
        guard availabilityWork == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.applyAvailability() }
        }
        availabilityWork = work
        runLater(wait, work)
    }

    /// The order stays: only the hiding is applied again. A quality filter also depends on what the checks found.
    private func applyAvailability() {
        availabilityWork?.cancel()
        availabilityWork = nil
        lastAvailabilityPass = uptime()
        appliedSwitches = switches
        if filter.minQualityLines != nil { recompute(updateAvailability: false); return }
        let visible = shown(filteredRows)
        app.updateAvailabilityPriorities(hidden: hiddenIDs(shown: visible))
        guard visible.map(\.id) != rows.map(\.id) else { objectWillChange.send(); return }
        rows = visible
        deselectMissingRow()
        revision += 1
    }

    /// Favorites keeps its unavailable channels, dimmed; every other list hides them when asked to.
    private func shown(_ channels: [Channel]) -> [Channel] {
        filter.favoritesOnly ? channels : app.visibleChannels(channels)
    }

    /// The first rows of this list that are hidden as unavailable, to be asked again. `shown` is `filteredRows` without them.
    private func hiddenIDs(shown: [Channel]) -> [String] {
        var ids: [String] = [], next = 0
        for row in filteredRows {
            if next < shown.count, shown[next].id == row.id { next += 1; continue }
            ids.append(row.id)
            if ids.count == AvailabilityPolicy.maximumHiddenRechecks { break }
        }
        return ids
    }

    private func deselectMissingRow() {
        if let sel = selectedRowID, !rows.contains(where: { $0.id == sel }) { selectedRowID = nil; selectedProgram = nil }
    }

    /// The clicked row is let go of when another channel starts playing.
    private func releaseRow(playing id: String?) {
        if let id, let sel = selectedRowID, sel != id { selectedRowID = nil; selectedProgram = nil }
    }

    // MARK: Loading

    private func catalogChanged() {
        rebuildLookups()
        recompute()
        if networkReady { refreshDirectoryIfNeeded() }
    }

    private var networkReady = false
    private var directoryInFlight = false
    private static var playingWaits: [AnyCancellable] = []

    /// Runs `body` once the player reports playing, or after `maxWait` seconds, whichever comes first.
    static func whenPlaying(_ pc: PlayerController, maxWait: TimeInterval, _ body: @escaping () -> Void) {
        var done = false
        let fire = { if !done { done = true; body() } }
        if case .playing = pc.phase { fire(); return }
        let c = pc.$phase.sink { phase in
            if case .playing = phase { DispatchQueue.main.async { fire() } }
        }
        playingWaits.append(c)
        DispatchQueue.main.asyncAfter(deadline: .now() + maxWait) { fire() }
    }

    private func refreshDirectoryIfNeeded(force: Bool = false) {
        guard !directoryInFlight, force || directory == nil || directoryStore.needsRefresh() else { return }
        directoryInFlight = true
        let listed = app.catalog.channels
        let store = directoryStore
        Task {
            defer { self.directoryInFlight = false }
            if let d = try? await store.refresh(listed: listed, force: force) {
                self.directory = d
                self.rebuildLookups()
                self.recompute()
            }
        }
    }

    func reloadGuide() {
        guard let store = guideStore else { return }
        visibleGuideIDs = []
        Task {
            let s = await store.ensureLoaded(for: self.app.current.map { [$0] } ?? [])
            self.snapshot = s
            self.programCache.removeAll()
            let now = Date()
            self.extendDataEnd(self.app.catalog.channels.filter { store.hasGuide($0) }
                .compactMap { s.programs(for: $0, from: now, to: now.addingTimeInterval(8 * 86400)).last?.stop })
            self.revision += 1
        }
    }

    private var visibleGuideIDs: [String] = []
    private var visibleGuide: [Channel] = []
    private var guideLoadTask: Task<Void, Never>?
    private var asksAfterFailure = false
    private var guideRetry: DispatchWorkItem?
    func loadVisibleGuide(_ channels: [Channel]) {
        let ids = channels.map(\.id)
        guard ids != visibleGuideIDs, guideStore != nil else { return }
        visibleGuideIDs = ids
        visibleGuide = channels
        fetchVisibleGuide()
    }

    /// The internet is back or the guide opens: rows whose download failed are asked for again, a fresh failure once its wait is over.
    private func askAgainForVisibleGuide() {
        guard !isClosed, !visibleGuide.isEmpty else { return }
        guideRetry?.cancel()
        guideRetry = nil
        asksAfterFailure = true
        fetchVisibleGuide()
    }

    private func retryVisibleGuide(after wait: TimeInterval) {
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.isClosed else { return }
                self.fetchVisibleGuide()
            }
        }
        guideRetry = work
        runLater(wait, work)
    }

    private func fetchVisibleGuide() {
        guard let store = guideStore else { return }
        guideLoadTask?.cancel()
        let requested = visibleGuide + (app.current.map { [$0] } ?? [])
        guideLoadTask = Task {
            let fresh = await store.ensureLoaded(for: requested)
            guard !Task.isCancelled else { return }
            self.snapshot = fresh
            self.programCache.removeAll()
            let now = Date()
            self.extendDataEnd(requested.compactMap { fresh.programs(for: $0, from: now, to: now.addingTimeInterval(8 * 86400)).last?.stop })
            self.revision += 1
            guard self.asksAfterFailure else { return }
            let wait = await store.connectionRetryWait(for: requested)
            guard !Task.isCancelled else { return }
            self.asksAfterFailure = false
            if let wait { self.retryVisibleGuide(after: wait) }
        }
    }

    private func rebuildLookups() {
        lookupsOutdated = isClosed
        guard !isClosed else { return }
        countryByCode = Dictionary(app.catalog.countries.map { ($0.code, $0) }, uniquingKeysWith: { a, _ in a })
        categoryNames = Dictionary(app.catalog.categories.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        languageNames = Dictionary((directory?.languages ?? []).map { ($0.code, $0.name) }, uniquingKeysWith: { a, _ in a })
        languageOptions = Self.usedLanguages(directory)
        subdivisionNames = Dictionary((directory?.subdivisions ?? []).map { ($0.code, $0.name) }, uniquingKeysWith: { a, _ in a })
        if let d = directory {
            index = DirectoryIndex.build(channels: app.catalog.channels, data: d, countries: app.catalog.countries)
        } else {
            index = DirectoryIndex.build(channels: app.catalog.channels, data: DirectoryData(), countries: app.catalog.countries)
        }
    }

    /// A closed guide does nothing here; open() catches up. Only the checks hear of a new directory at once.
    func recompute(updateAvailability: Bool = true) {
        guard !isClosed else { app.updateAvailabilityPriorities(directory: directory); return }
        if lookupsOutdated { rebuildLookups() }
        let t0 = CACurrentMediaTime()
        let data = directory ?? DirectoryData()
        guard let index else { rows = []; return }
        let filter = shownFilter
        rows = filter.apply(to: app.catalog.channels, data: data, index: index, favorites: app.favorites,
                            hasGuide: { [guideStore] in guideStore?.hasGuide($0) ?? false }, sort: .name, verifiedLines: { [app] in app.availability.verifiedLines(for: $0) })
        if !filter.searchText.isEmpty {
            var extra: [String: [String]] = [:]
            for row in rows {
                let detail = data.details[row.id]
                extra[row.id] = Self.searchWords(country: countryName(row.country ?? ""), detail: detail)
            }
            rows = PopularityRanking.rank(rows, query: filter.searchText, context: rankingContext, additionalSearchFields: extra)
        } else {
            rows = PopularityRanking.rank(rows, context: rankingContext)
        }
        if filter.minQualityLines != nil && app.availabilityStore.checksEnabled {
            var other = filter
            other.minQualityLines = nil
            let candidates = other.apply(to: app.catalog.channels, data: data, index: index, favorites: app.favorites,
                hasGuide: { [guideStore] in guideStore?.hasGuide($0) ?? false }, sort: .name)
            qualityPending = app.visibleChannels(candidates).filter { app.availability.verifiedLines(for: $0) == nil }.map(\.id)
            prioritizeVisibleQuality(app.visibleAvailabilityRows)
        }
        else {
            qualityWork?.cancel()
            Task { await app.availabilityStore.prioritize(channelIDs: []) }
        }
        filteredRows = rows
        rows = shown(rows)
        let hidden = hiddenIDs(shown: rows)
        if updateAvailability { app.updateAvailabilityPriorities(directory: directory, hidden: hidden, activeFilter: filteredRows.map(\.id)) }
        else { app.updateAvailabilityPriorities(hidden: hidden) }
        lastFilterMs = (CACurrentMediaTime() - t0) * 1000
        deselectMissingRow()
        revision += 1
    }

    private var qualityPending: [String] = []
    func prioritizeVisibleQuality(_ ids: [String]) {
        guard filter.minQualityLines != nil, app.availabilityStore.checksEnabled else { return }
        let visible = Set(ids)
        scheduleQualityPriority(qualityPending.filter { visible.contains($0) } + qualityPending.filter { !visible.contains($0) })
    }
    private var qualityWork: DispatchWorkItem?
    private var lastQualityPriority = Date.distantPast
    private func scheduleQualityPriority(_ ids: [String]) {
        qualityWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.lastQualityPriority = Date()
            Task { await self.app.availabilityStore.prioritize(channelIDs: ids) }
        }
        qualityWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, 1 - Date().timeIntervalSince(lastQualityPriority)), execute: work)
    }
    var isEmptyResult: Bool { rows.isEmpty && !app.catalog.channels.isEmpty }
    var isEmptyFavorites: Bool { filter == DirectoryFilter(favoritesOnly: true) && filteredRows.isEmpty }
    var emptyText: String {
        guard isEmptyResult else { return "" }
        return isEmptyFavorites ? "No favorites yet" : "No channels match"
    }
    func clearFilters() {
        let hadFilter = filter != DirectoryFilter() || countryChosen
        filter = DirectoryFilter()
        setCountryChosen(false)
        if (!hadFilter || rows.isEmpty) && hideUnavailable { setHideUnavailable(false) }
    }
    func qualityLines(_ c: Channel) -> Int { effectiveLines(c, verified: app.availability.verifiedLines(for: c)) }
    func qualityText(_ c: Channel) -> String? { let lines = qualityLines(c); return lines > 0 ? "\(lines)p" : nil }

    private(set) var filteredRows: [Channel] = []
    var hiddenCount: Int { app.availability.hideUnavailable && !filter.favoritesOnly ? filteredRows.filter { app.isChannelUnavailable($0) }.count : 0 }
    var hideUnavailable: Bool { app.availability.hideUnavailable }
    func setHideUnavailable(_ hide: Bool) { Task { await app.availabilityStore.setHideUnavailable(hide) } }
    private(set) var lastFilterMs: Double = 0

    // MARK: Queries used by the grid and header

    func hasGuide(_ c: Channel) -> Bool { guideStore?.hasGuide(c) ?? false }

    var rowsWithGuide: Int { rows.reduce(0) { $0 + (hasGuide($1) ? 1 : 0) } }

    /// Programs overlapping [from, to) — cached per channel for the loaded snapshot.
    func programs(for c: Channel, from: Date, to: Date) -> [GridProgram] {
        guard let snapshot, hasGuide(c) else { return [] }
        let all: [GridProgram]
        if let cached = programCache[c.id] {
            all = cached
        } else {
            let far = Date().addingTimeInterval(-86400)
            all = snapshot.programs(for: c, from: far, to: far.addingTimeInterval(9 * 86400)).map(Self.grid)
            programCache[c.id] = all
        }
        return all.filter { $0.stop > from && $0.start < to }
    }

    func current(for c: Channel, at t: Date = Date()) -> GridProgram? {
        programs(for: c, from: t, to: t.addingTimeInterval(1)).first { $0.start <= t && t < $0.stop }
    }

    func upcoming(for c: Channel, count: Int, after t: Date = Date()) -> [GridProgram] {
        Array(programs(for: c, from: t, to: t.addingTimeInterval(7 * 86400)).filter { $0.start > t }.prefix(count))
    }

    /// Latest program end seen so far (for the time axis extent). It never moves back: that would pull a scrolled view with it.
    private(set) var dataEnd: Date?

    private func extendDataEnd(_ ends: [Date]) {
        if let end = ends.max() { dataEnd = max(end, dataEnd ?? end) }
    }

    private static func grid(_ p: GuideProgram) -> GridProgram {
        GridProgram(title: p.title, start: p.start, stop: p.stop, description: p.description, episode: p.episode, categories: p.categories)
    }

    // MARK: Facts

    func country(_ code: String?) -> CatalogCountry? { code.flatMap { countryByCode[$0] } }
    func flag(_ code: String?) -> String { country(code)?.flag ?? "" }
    func categoryName(_ id: String) -> String { categoryNames[id] ?? id.capitalized }

    func details(_ c: Channel) -> ChannelDetails? { directory?.details[c.id] }

    /// Short line under the channel name in a grid row: "Business · 1080p" (flag drawn separately).
    func rowSubtitle(_ c: Channel) -> String {
        var parts: [String] = []
        if let cat = c.categories.first { parts.append(categoryName(cat)) }
        if let q = qualityText(c) { parts.append(q) }
        return parts.joined(separator: " · ")
    }

    /// The channel whose fact sheet the header shows; nil = the now-playing text.
    var detailsChannel: Channel? {
        guard let id = selectedRowID, selectedProgram != nil || id != app.current?.id else { return nil }
        return rows.first { $0.id == id } ?? app.channel(id: id)
    }

    /// Second line of a grid row. Why it cannot play is said only when nothing, the region server included, can help.
    func rowLine(_ c: Channel) -> String {
        let why = app.isChannelUnavailable(c) ? app.availability.status(for: c).label : nil
        return [flag(c.country), why ?? rowSubtitle(c)].filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// Facts line in the header: flag, country, category, languages, quality. Missing fields are omitted.
    func factsLine(_ c: Channel) -> String {
        var parts: [String] = []
        if let co = country(c.country) { parts.append("\(co.flag) \(co.name)".trimmingCharacters(in: .whitespaces)) }
        else if let code = c.country { parts.append(code) }
        if let cat = c.categories.first { parts.append(categoryName(cat)) }
        if let langs = details(c)?.languages.map(\.name), !langs.isEmpty { parts.append(langs.prefix(2).joined(separator: ", ")) }
        if let q = qualityText(c) { parts.append(q) }
        return parts.joined(separator: " · ")
    }

    /// Every channel fact the directory has, as label/value pairs; empty fields are never listed.
    func allFacts(_ c: Channel) -> [(String, String)] {
        var out: [(String, String)] = []
        func add(_ label: String, _ value: String?) {
            if let v = value?.trimmingCharacters(in: .whitespacesAndNewlines), !v.isEmpty { out.append((label, v)) }
        }
        let d = details(c)
        add("Country", country(c.country).map { "\($0.flag) \($0.name)" } ?? c.country)
        if let d {
            add("Subdivision", d.subdivision.map { subdivisionNames[$0] ?? $0 })
            add("City", d.city)
            add("Broadcast area", d.broadcastArea.map(\.name).joined(separator: ", "))
            add("Network", d.network)
            add("Owners", d.owners.joined(separator: ", "))
            add("Languages", d.languages.map(\.name).joined(separator: ", "))
        }
        add("Categories", c.categories.map(categoryName).joined(separator: ", "))
        if let d {
            add("Time zones", d.timezones.joined(separator: ", "))
            add("Format", d.format)
            add("Feed", d.feedName)
            add("Other feeds", d.otherFeedNames.joined(separator: ", "))
            add("Launched", d.launched)
            add("Closed", d.closed)
            add("Adult content", d.isNSFW == true ? "Yes" : nil)
            add("Website", d.website)
            add("Also known as", d.altNames.joined(separator: ", "))
        } else {
            add("Also known as", c.altNames.joined(separator: ", "))
        }
        let streams = d?.streams ?? []
        if !streams.isEmpty {
            let s = streams.map { s -> String in
                var bits: [String] = []
                if let q = s.quality { bits.append(q) }
                bits.append(contentsOf: s.labels)
                return bits.isEmpty ? (s.url.host ?? "stream") : bits.joined(separator: " ")
            }
            add("Streams", "\(streams.count): " + s.joined(separator: ", "))
        } else {
            add("Streams", "\(c.streams.count)" + (c.qualityLabel.map { ", best \($0)" } ?? ""))
        }
        add("Program guide", hasGuide(c) ? "Yes" : "No program guide for this channel")
        add("iptv-org id", c.iptvChannelID.map { id in c.id.contains("@") ? c.id : id })
        return out
    }

    // MARK: Filter menus

    var regionOptions: [(code: String, name: String, count: Int)] {
        (index?.regions ?? []).map { ($0.code, $0.name, $0.count) }
    }

    var countryOptions: [(code: String, name: String, flag: String, count: Int)] {
        guard let index else { return [] }
        if let r = filter.region {
            return index.countries(inRegion: r).filter { $0.count > 0 }.map { ($0.code, $0.name, $0.flag, $0.count) }
        }
        return app.catalog.countries.map { ($0.code, $0.name, $0.flag, index.countryCount($0.code)) }.filter { $0.3 > 0 }
    }

    var categoryOptions: [(id: String, name: String)] {
        app.catalog.categories.map { ($0.id, $0.name) }
    }

    /// Only languages some listed channel uses, sorted by name (computed once per directory load, not per render).
    private(set) var languageOptions: [(code: String, name: String)] = []

    private static func usedLanguages(_ d: DirectoryData?) -> [(code: String, name: String)] {
        guard let d else { return [] }
        var used = Set<String>()
        for det in d.details.values { used.formUnion(det.languages.map(\.code)) }
        return d.languages.filter { used.contains($0.code) }.map { ($0.code, $0.name) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func regionName(_ code: String) -> String { index?.region(code)?.name ?? code }
    func countryName(_ code: String) -> String { country(code)?.name ?? code }
    func languageName(_ code: String) -> String { languageNames[code] ?? code }
}
