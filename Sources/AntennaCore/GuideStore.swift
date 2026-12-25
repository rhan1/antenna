import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Fetches remote XMLTV guide payloads.
public protocol GuideFetcher: Sendable {
    func fetch(_ url: URL) async throws -> Data
}

/// Default `URLSession`-backed guide fetcher (60 s timeout, no API keys).
public struct HTTPGuideFetcher: GuideFetcher {
    private let resolver: GuideDirectoryResolver
    public init(resolver: GuideDirectoryResolver = .shared) { self.resolver = resolver }

    public func fetch(_ url: URL) async throws -> Data {
        let resolved = try await resolver.resolve(url)
        let (data, status) = try await download(resolved)
        if (200..<300).contains(status) { return data }
        // The host does not know this address: the saved folder may have moved. A busy host or no answer says nothing about it.
        guard resolved != url, (400..<500).contains(status), status != 429 else { throw URLError(.badServerResponse) }
        let updated = try await resolver.resolve(url, afterFailureOf: resolved)
        guard updated != resolved else { throw URLError(.badServerResponse) }
        let (moved, movedStatus) = try await download(updated)
        guard (200..<300).contains(movedStatus) else { throw URLError(.badServerResponse) }
        return moved
    }

    private func download(_ url: URL) async throws -> (Data, Int) {
        var request = URLRequest(url: url, timeoutInterval: 60)
        request.httpMethod = "GET"
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, http.statusCode)
    }
}

/// Immutable, fast-lookup snapshot of all loaded guide programs.
public struct GuideSnapshot: Sendable {
    private struct SourceKey: Hashable, Sendable {
        let source: String
        let channel: String
    }

    private struct ChannelTimeline: Sendable {
        let programs: [GuideProgram]
        let prefixLatestStop: [Date]

        init(programs: [GuideProgram]) {
            let sorted = programs.sorted {
                if $0.start != $1.start { return $0.start < $1.start }
                return $0.stop < $1.stop
            }
            self.programs = sorted
            var latest = Date.distantPast
            self.prefixLatestStop = sorted.map { item in
                latest = max(latest, item.stop)
                return latest
            }
        }
    }

    public let loadedAt: Date
    private let map: GuideMap
    private let timelines: [SourceKey: ChannelTimeline]

    public init(
        loadedAt: Date = Date(),
        map: GuideMap = GuideMap(),
        programsBySourceChannel: [String: [String: [GuideProgram]]] = [:]
    ) {
        self.loadedAt = loadedAt
        self.map = map
        var built: [SourceKey: ChannelTimeline] = [:]
        for (source, channels) in programsBySourceChannel {
            for (channelID, programs) in channels where !programs.isEmpty {
                built[SourceKey(source: source, channel: channelID)] = ChannelTimeline(programs: programs)
            }
        }
        self.timelines = built
    }

    /// Programs for `channel` overlapping `[from, to)`, sorted by start time.
    /// Uses the first matching map row that has any programs, continued by the later rows once it ends, or returns `[]`.
    public func programs(for channel: Channel, from: Date, to: Date) -> [GuideProgram] {
        guard from < to, let timeline = resolvedTimeline(for: channel) else { return [] }
        let programs = timeline.programs
        let lo = Self.firstStopAfter(in: timeline.prefixLatestStop, date: from)
        let hi = Self.lowerBound(in: programs, startAtOrAfter: to)
        guard lo < hi else { return [] }
        var result: [GuideProgram] = []
        for i in lo..<hi {
            let program = programs[i]
            if program.stop > from {
                result.append(program)
            }
        }
        return result
    }

    /// The program airing on `channel` at `date` (`start <= date < stop`), or `nil`.
    public func current(for channel: Channel, at date: Date) -> GuideProgram? {
        guard let timeline = resolvedTimeline(for: channel) else { return nil }
        let programs = timeline.programs
        let index = Self.firstStopAfter(in: timeline.prefixLatestStop, date: date)
        guard index < programs.count, programs[index].start <= date else { return nil }
        return programs[index]
    }

    /// Up to `count` upcoming programs for `channel` starting strictly after `date`.
    public func upcoming(for channel: Channel, after date: Date, count: Int) -> [GuideProgram] {
        guard count > 0, let timeline = resolvedTimeline(for: channel) else { return [] }
        let programs = timeline.programs
        let startIndex = Self.upperBound(in: programs, startAfter: date)
        guard startIndex < programs.count else { return [] }
        let endIndex = startIndex + min(count, programs.count - startIndex)
        return Array(programs[startIndex..<endIndex])
    }

    /// Program count for a specific `(source, sourceChannel)` pair in this snapshot.
    public func programCount(source: String, sourceChannel: String) -> Int {
        timelines[SourceKey(source: source, channel: sourceChannel)]?.programs.count ?? 0
    }

    private func resolvedTimeline(for channel: Channel) -> ChannelTimeline? {
        var result: ChannelTimeline?
        for row in map.matchingRows(for: channel) {
            guard let timeline = timelines[SourceKey(source: row.source, channel: row.sourceChannel)] else { continue }
            guard let known = result, let end = known.prefixLatestStop.last else { result = timeline; continue }
            let later = timeline.programs.filter { $0.stop > end }
            guard !later.isEmpty else { continue }
            result = ChannelTimeline(programs: known.programs + later.map { program in
                var program = program
                program.start = max(program.start, end) // no overlap where one source hands over to the next
                return program
            })
        }
        return result
    }

    private static func lowerBound(in programs: [GuideProgram], startAtOrAfter target: Date) -> Int {
        var low = 0
        var high = programs.count
        while low < high {
            let mid = low + (high - low) / 2
            if programs[mid].start < target {
                low = mid + 1
            } else {
                high = mid
            }
        }
        return low
    }

    private static func firstStopAfter(in stops: [Date], date: Date) -> Int {
        var low = 0
        var high = stops.count
        while low < high {
            let mid = low + (high - low) / 2
            if stops[mid] <= date { low = mid + 1 } else { high = mid }
        }
        return low
    }

    private static func upperBound(in programs: [GuideProgram], startAfter target: Date) -> Int {
        var low = 0
        var high = programs.count
        while low < high {
            let mid = low + (high - low) / 2
            if programs[mid].start <= target {
                low = mid + 1
            } else {
                high = mid
            }
        }
        return low
    }
}

/// Fetches, caches (6 h TTL on disk), decompresses, and parses XMLTV guide sources off the main thread.
public actor GuideStore {
    public static let refreshInterval: TimeInterval = 6 * 60 * 60

    private struct SidecarMeta: Codable, Sendable {
        let fetchedAt: Date
        var lastFailedAttempt: Date? = nil
    }

    private struct CachedSource: Sendable {
        let fetchedAt: Date
        let programs: [String: [GuideProgram]]
    }

    private let guideDirectory: URL
    private let map: GuideMap
    private let wantedBySource: [String: Set<String>]
    private let fetcher: any GuideFetcher
    private let now: @Sendable () -> Date

    private var memoryCache: [String: CachedSource] = [:]
    private var inFlight: [String: Task<CachedSource?, Never>] = [:]

    public init(
        cacheDirectory: URL,
        mapURL: URL,
        fetcher: any GuideFetcher = HTTPGuideFetcher(),
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.guideDirectory = cacheDirectory.appendingPathComponent("Guide", isDirectory: true)
        let loadedMap = (try? GuideMap.load(from: mapURL)) ?? GuideMap()
        self.map = loadedMap
        var wanted: [String: Set<String>] = [:]
        for row in loadedMap.rows {
            wanted[row.source, default: []].insert(row.sourceChannel)
        }
        self.wantedBySource = wanted
        self.fetcher = fetcher
        self.now = now
    }

    /// Synchronously reports whether at least one row in the guide map matches `channel`.
    public nonisolated func hasGuide(_ channel: Channel) -> Bool {
        map.hasMatch(for: channel)
    }

    /// Ensures every source referenced by the map is loaded (downloading stale sources concurrently)
    /// and returns an immutable `GuideSnapshot`.
    public func loadAll() async -> GuideSnapshot {
        let currentTime = now()
        var tasks: [String: Task<CachedSource?, Never>] = [:]
        for code in map.referencedSourceCodes {
            if let mem = memoryCache[code], currentTime.timeIntervalSince(mem.fetchedAt) < Self.refreshInterval {
                continue
            }
            if let existing = inFlight[code] {
                tasks[code] = existing
                continue
            }
            guard let url = GuideSource.url(for: code) else { continue }
            let wanted = wantedBySource[code] ?? []
            let task = Self.makeLoadTask(
                code: code,
                url: url,
                wanted: wanted,
                guideDirectory: guideDirectory,
                fetcher: fetcher,
                currentTime: currentTime,
                memoryFallback: memoryCache[code]
            )
            inFlight[code] = task
            tasks[code] = task
        }

        var loadedBySource: [String: [String: [GuideProgram]]] = [:]
        for code in map.referencedSourceCodes {
            if let mem = memoryCache[code], currentTime.timeIntervalSince(mem.fetchedAt) < Self.refreshInterval {
                loadedBySource[code] = mem.programs
            } else if let task = tasks[code] {
                let result = await task.value
                if inFlight[code] != nil {
                    inFlight[code] = nil
                }
                if let cached = result {
                    memoryCache[code] = cached
                    loadedBySource[code] = cached.programs
                } else if let mem = memoryCache[code] {
                    loadedBySource[code] = mem.programs
                }
            } else if let mem = memoryCache[code] {
                loadedBySource[code] = mem.programs
            }
        }

        return GuideSnapshot(loadedAt: now(), map: map, programsBySourceChannel: loadedBySource)
    }

    /// Convenience wrapper loading the guide snapshot and querying programs for `channel` in `[from, to)`.
    public func programs(for channel: Channel, from: Date, to: Date) async -> [GuideProgram] {
        guard hasGuide(channel) else { return [] }
        return await loadAll().programs(for: channel, from: from, to: to)
    }

    private static func makeLoadTask(
        code: String,
        url: URL,
        wanted: Set<String>,
        guideDirectory: URL,
        fetcher: any GuideFetcher,
        currentTime: Date,
        memoryFallback: CachedSource?
    ) -> Task<CachedSource?, Never> {
        Task.detached(priority: .utility) {
            let gzURL = guideDirectory.appendingPathComponent("\(code).xml.gz")
            let metaURL = guideDirectory.appendingPathComponent("\(code).meta.json")

            let diskMeta = readMeta(at: metaURL)
            if let diskMeta,
               currentTime.timeIntervalSince(diskMeta.fetchedAt) < refreshInterval,
               let parsed = readAndParseDisk(gzURL: gzURL, wanted: wanted) {
                return CachedSource(fetchedAt: diskMeta.fetchedAt, programs: parsed)
            }
            if let failed = diskMeta?.lastFailedAttempt,
               currentTime.timeIntervalSince(failed) < refreshInterval {
                if let memoryFallback { return memoryFallback }
                if let parsed = readAndParseDisk(gzURL: gzURL, wanted: wanted) {
                    return CachedSource(fetchedAt: diskMeta?.fetchedAt ?? .distantPast, programs: parsed)
                }
                return nil
            }

            do {
                let rawData = try await fetcher.fetch(url)
                let xmlData = try GuideGzip.decompress(rawData)
                let parsed = GuideXMLTVParser.parse(xmlData, channels: wanted)
                writeDisk(rawData: rawData, fetchedAt: currentTime, guideDirectory: guideDirectory, gzURL: gzURL, metaURL: metaURL)
                return CachedSource(fetchedAt: currentTime, programs: parsed)
            } catch {
                writeMeta(SidecarMeta(fetchedAt: diskMeta?.fetchedAt ?? .distantPast, lastFailedAttempt: currentTime), directory: guideDirectory, url: metaURL)
                if let memoryFallback {
                    return memoryFallback
                }
                if let parsed = readAndParseDisk(gzURL: gzURL, wanted: wanted) {
                    return CachedSource(fetchedAt: diskMeta?.fetchedAt ?? .distantPast, programs: parsed)
                }
                return nil
            }
        }
    }

    private static func readMeta(at url: URL) -> SidecarMeta? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(SidecarMeta.self, from: data)
    }

    private static func readAndParseDisk(gzURL: URL, wanted: Set<String>) -> [String: [GuideProgram]]? {
        guard let rawData = try? Data(contentsOf: gzURL),
              let xmlData = try? GuideGzip.decompress(rawData) else {
            return nil
        }
        return GuideXMLTVParser.parse(xmlData, channels: wanted)
    }

    private static func writeDisk(rawData: Data, fetchedAt: Date, guideDirectory: URL, gzURL: URL, metaURL: URL) {
        do {
            try FileManager.default.createDirectory(at: guideDirectory, withIntermediateDirectories: true)
            try rawData.write(to: gzURL, options: .atomic)
            let metaData = try JSONEncoder().encode(SidecarMeta(fetchedAt: fetchedAt))
            try metaData.write(to: metaURL, options: .atomic)
        } catch {
            // Disk cache writes are best-effort; parsed data remains available in memory.
        }
    }

    private static func writeMeta(_ meta: SidecarMeta, directory: URL, url: URL) {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try JSONEncoder().encode(meta).write(to: url, options: .atomic)
        } catch {
            // Keep serving any available in-memory copy if the cache is unwritable.
        }
    }
}
