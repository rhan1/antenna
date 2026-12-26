import Foundation

/// On-disk cache for XMLTV guide payloads with per-entry timestamps and LRU eviction under a byte cap.
///
/// The byte cap (`maxBytes`, default 200 MB) governs the total payload size (`*.xml.gz`) stored in `directory`.
/// Reading or writing an entry updates its `lastAccessedAt` timestamp; when a write causes total cached bytes
/// to exceed `maxBytes`, the least-recently-used entries are evicted until the total is at or below `maxBytes`.
public final class GuideSourcesDiskCache: @unchecked Sendable {
    public static let defaultMaxBytes: Int64 = 200_000_000

    public struct EntryMeta: Codable, Hashable, Sendable {
        public let code: String
        public let fetchedAt: Date
        public var lastAccessedAt: Date
        public var lastFailedAttempt: Date?
        public var lastFailureWasConnectionError: Bool?
        public var byteSize: Int64

        public init(
            code: String,
            fetchedAt: Date,
            lastAccessedAt: Date,
            lastFailedAttempt: Date? = nil,
            lastFailureWasConnectionError: Bool? = nil,
            byteSize: Int64
        ) {
            self.code = code
            self.fetchedAt = fetchedAt
            self.lastAccessedAt = lastAccessedAt
            self.lastFailedAttempt = lastFailedAttempt
            self.lastFailureWasConnectionError = lastFailureWasConnectionError
            self.byteSize = byteSize
        }
    }

    public struct DiskEntry: Sendable {
        public let data: Data
        public let meta: EntryMeta
    }

    public let directory: URL
    public let maxBytes: Int64
    private let lock = NSLock()

    public init(directory: URL, maxBytes: Int64 = GuideSourcesDiskCache.defaultMaxBytes) {
        self.directory = directory
        self.maxBytes = max(0, min(maxBytes, Self.defaultMaxBytes))
        _ = evictIfNeeded()
    }

    /// Reads a cached payload and updates its `lastAccessedAt` timestamp on disk.
    public func read(code: String, now: Date) -> DiskEntry? {
        lock.withLock {
            let gzURL = payloadURL(for: code)
            let metaURL = metadataURL(for: code)
            guard let data = try? Data(contentsOf: gzURL) else { return nil }
            var meta = readMetaUnlocked(at: metaURL) ?? EntryMeta(
                code: code,
                fetchedAt: .distantPast,
                lastAccessedAt: now,
                lastFailedAttempt: nil,
                byteSize: Int64(data.count)
            )
            meta.lastAccessedAt = now
            meta.byteSize = Int64(data.count)
            writeMetaUnlocked(meta, to: metaURL)
            return DiskEntry(data: data, meta: meta)
        }
    }

    /// Updates `lastAccessedAt` in metadata without reading the payload bytes from disk.
    public func touch(code: String, now: Date) {
        lock.withLock {
            let gzURL = payloadURL(for: code)
            guard FileManager.default.fileExists(atPath: gzURL.path) else { return }
            let metaURL = metadataURL(for: code)
            let size = fileSizeUnlocked(at: gzURL)
            var meta = readMetaUnlocked(at: metaURL) ?? EntryMeta(
                code: code,
                fetchedAt: .distantPast,
                lastAccessedAt: now,
                lastFailedAttempt: nil,
                byteSize: size
            )
            meta.lastAccessedAt = now
            meta.byteSize = size
            writeMetaUnlocked(meta, to: metaURL)
        }
    }

    /// Reads only the metadata sidecar for `code` without touching `lastAccessedAt`.
    public func readMeta(code: String) -> EntryMeta? {
        lock.withLock {
            readMetaUnlocked(at: metadataURL(for: code))
        }
    }

    /// Writes `data` for `code`, updates metadata, and evicts least-recently-used entries until total cached
    /// payload bytes are at or below `maxBytes`. Returns the evicted source codes in eviction order.
    @discardableResult
    public func write(code: String, data: Data, fetchedAt: Date, now: Date) -> [String] {
        lock.withLock {
            let gzURL = payloadURL(for: code)
            let metaURL = metadataURL(for: code)
            let size = Int64(data.count)

            // Keep a refresh timestamp even when this payload cannot fit on disk.
            if size > maxBytes {
                try? FileManager.default.removeItem(at: gzURL)
                writeMetaUnlocked(EntryMeta(code: code, fetchedAt: fetchedAt, lastAccessedAt: now,
                                            byteSize: 0), to: metaURL)
                return evictIfNeededUnlocked(protecting: nil)
            }

            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try data.write(to: gzURL, options: .atomic)
                let meta = EntryMeta(
                    code: code,
                    fetchedAt: fetchedAt,
                    lastAccessedAt: now,
                    lastFailedAttempt: nil,
                    byteSize: size
                )
                writeMetaUnlocked(meta, to: metaURL)
            } catch {
                return []
            }

            return evictIfNeededUnlocked(protecting: code)
        }
    }

    /// Records a failed fetch timestamp while preserving any existing cached payload and access timestamp.
    public func recordFailure(code: String, failedAt: Date, isConnectionError: Bool = false) {
        lock.withLock {
            let metaURL = metadataURL(for: code)
            let existing = readMetaUnlocked(at: metaURL)
            let gzURL = payloadURL(for: code)
            let existingSize = fileSizeUnlocked(at: gzURL)
            let updated = EntryMeta(
                code: code,
                fetchedAt: existing?.fetchedAt ?? .distantPast,
                lastAccessedAt: existing?.lastAccessedAt ?? failedAt,
                lastFailedAttempt: failedAt,
                lastFailureWasConnectionError: isConnectionError,
                byteSize: existingSize
            )
            writeMetaUnlocked(updated, to: metaURL)
            _ = evictIfNeededUnlocked(protecting: nil)
        }
    }

    /// Total payload bytes (`*.xml.gz`) currently stored in the cache directory.
    public func totalBytes() -> Int64 {
        lock.withLock {
            listEntriesUnlocked().reduce(0) { $0 + $1.byteSize }
        }
    }

    /// Cached source codes currently present on disk, ordered from oldest to newest access time.
    public func cachedCodes() -> [String] {
        lock.withLock {
            listEntriesUnlocked().map(\.code)
        }
    }

    /// Enforces `maxBytes` via LRU eviction. Returns evicted source codes in eviction order.
    @discardableResult
    public func evictIfNeeded(protecting: String? = nil) -> [String] {
        lock.withLock {
            evictIfNeededUnlocked(protecting: protecting)
        }
    }

    // MARK: - Private helpers (caller holds `lock`)

    private func sanitizedFileStem(for code: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        return code.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" }.reduce(into: "") { $0.append($1) }
    }

    private func payloadURL(for code: String) -> URL {
        directory.appendingPathComponent("\(sanitizedFileStem(for: code)).xml.gz")
    }

    private func metadataURL(for code: String) -> URL {
        directory.appendingPathComponent("\(sanitizedFileStem(for: code)).meta.json")
    }

    private func readMetaUnlocked(at url: URL) -> EntryMeta? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        if let current = try? JSONDecoder().decode(EntryMeta.self, from: data) { return current }
        // Round 2 used the same payload paths with a smaller sidecar.
        struct Legacy: Decodable { let fetchedAt: Date; let lastFailedAttempt: Date? }
        guard let legacy = try? JSONDecoder().decode(Legacy.self, from: data) else { return nil }
        let code = String(url.lastPathComponent.dropLast(".meta.json".count))
        return EntryMeta(code: code, fetchedAt: legacy.fetchedAt, lastAccessedAt: legacy.fetchedAt,
                         lastFailedAttempt: legacy.lastFailedAttempt, byteSize: fileSizeUnlocked(at: payloadURL(for: code)))
    }

    private func writeMetaUnlocked(_ meta: EntryMeta, to url: URL) {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try JSONEncoder().encode(meta).write(to: url, options: .atomic)
        } catch {
            // Disk cache writes are best-effort.
        }
    }

    private func fileSizeUnlocked(at url: URL) -> Int64 {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let number = attrs[.size] as? NSNumber else {
            return 0
        }
        return number.int64Value
    }

    private struct DiskRecord {
        let code: String
        let gzURL: URL
        let metaURL: URL
        let lastAccessedAt: Date
        let byteSize: Int64
    }

    private func listEntriesUnlocked() -> [DiskRecord] {
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        var records: [DiskRecord] = []
        for url in urls where url.lastPathComponent.hasSuffix(".xml.gz") {
            let filename = url.lastPathComponent
            let stem = String(filename.dropLast(".xml.gz".count))
            let metaURL = directory.appendingPathComponent("\(stem).meta.json")
            let meta = readMetaUnlocked(at: metaURL)
            let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            let size = Int64(values?.fileSize ?? 0)
            let accessed = meta?.lastAccessedAt ?? values?.contentModificationDate ?? .distantPast
            let code = meta?.code ?? stem
            records.append(DiskRecord(code: code, gzURL: url, metaURL: metaURL, lastAccessedAt: accessed, byteSize: size))
        }

        records.sort {
            if $0.lastAccessedAt != $1.lastAccessedAt { return $0.lastAccessedAt < $1.lastAccessedAt }
            return $0.code < $1.code
        }
        return records
    }

    private func evictIfNeededUnlocked(protecting: String?) -> [String] {
        // Reserve room under the absolute 200 MB limit for metadata, including cooldowns
        // for evicted payloads. Two kilobytes covers both timestamp changes and legacy migration.
        let urls = (try? FileManager.default.contentsOfDirectory(at: directory,
                        includingPropertiesForKeys: [.fileSizeKey])) ?? []
        let metadataBytes = urls.filter { $0.lastPathComponent.hasSuffix(".meta.json") }
            .reduce(Int64(0)) { $0 + max(2048, fileSizeUnlocked(at: $1)) }
        let limit = min(maxBytes, max(0, Self.defaultMaxBytes - metadataBytes))
        let records = listEntriesUnlocked()
        var total = records.reduce(Int64(0)) { $0 + $1.byteSize }
        var evicted: [String] = []
        for victim in records.filter({ $0.code != protecting }) + records.filter({ $0.code == protecting }) {
            guard total > limit else { break }
            do {
                try FileManager.default.removeItem(at: victim.gzURL)
                total -= victim.byteSize
                evicted.append(victim.code)
            } catch { continue }
        }
        return evicted
    }
}

/// On-demand XMLTV guide store that downloads a source file ONLY when a channel needing it is
/// on screen or playing (never all files at launch), enforcing a 6-hour per-file refresh TTL
/// and a 200 MB LRU disk cache cap.
public actor GuideSourcesStore {
    public static let refreshInterval: TimeInterval = 6 * 60 * 60
    public static let connectionFailureRetryInterval: TimeInterval = 60
    public static let defaultMaxCacheBytes: Int64 = GuideSourcesDiskCache.defaultMaxBytes

    private struct CachedSource: Sendable {
        let fetchedAt: Date
        let programs: [String: [GuideProgram]]
    }

    public let map: GuideSourceMap
    public let diskCache: GuideSourcesDiskCache
    private let legacyMap: GuideMap
    private let wantedBySource: [String: Set<String>]
    private let fetcher: any GuideFetcher
    private let urlResolver: @Sendable (String) -> URL?
    private let now: @Sendable () -> Date

    private var memoryCache: [String: CachedSource] = [:]
    private var inFlight: [String: Task<Void, Never>] = [:]
    private var snapshot: GuideSnapshot?

    public init(
        cacheDirectory: URL,
        mapURL: URL,
        fallbackURL: URL? = nil,
        fetcher: any GuideFetcher = HTTPGuideFetcher(),
        maxCacheBytes: Int64 = GuideSourcesStore.defaultMaxCacheBytes,
        urlResolver: @escaping @Sendable (String) -> URL? = GuideSources.url(for:),
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        let loaded = [mapURL, fallbackURL].lazy.compactMap { $0 }.compactMap { try? GuideSourceMap.load(from: $0) }.first ?? GuideSourceMap()
        self.init(
            cacheDirectory: cacheDirectory,
            map: loaded,
            fetcher: fetcher,
            maxCacheBytes: maxCacheBytes,
            urlResolver: { [addresses = loaded.addresses] in addresses[$0] ?? urlResolver($0) },
            now: now
        )
    }

    public init(
        cacheDirectory: URL,
        map: GuideSourceMap,
        fetcher: any GuideFetcher = HTTPGuideFetcher(),
        maxCacheBytes: Int64 = GuideSourcesStore.defaultMaxCacheBytes,
        urlResolver: @escaping @Sendable (String) -> URL? = GuideSources.url(for:),
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.map = map
        self.legacyMap = map.toGuideMap()
        self.diskCache = GuideSourcesDiskCache(
            directory: cacheDirectory.appendingPathComponent("Guide", isDirectory: true),
            maxBytes: maxCacheBytes
        )
        var wanted: [String: Set<String>] = [:]
        for row in map.rows {
            wanted[row.source, default: []].insert(row.sourceChannel)
        }
        self.wantedBySource = wanted
        self.fetcher = fetcher
        self.urlResolver = urlResolver
        self.now = now
    }

    /// Synchronously reports whether at least one mapping row matches `channel`.
    public nonisolated func hasGuide(_ channel: Channel) -> Bool {
        map.hasMatch(for: channel)
    }

    /// Synchronously returns the distinct source codes required by `channels`.
    public nonisolated func sourceCodes(for channels: [Channel]) -> [String] {
        map.sourceCodes(for: channels)
    }

    /// Returns a snapshot of whatever sources are already loaded in memory without triggering any downloads.
    public func currentSnapshot() -> GuideSnapshot {
        buildSnapshot()
    }

    /// Source codes currently loaded in memory.
    public func loadedSourceCodes() -> Set<String> {
        Set(memoryCache.keys)
    }

    /// Current total cached payload bytes on disk.
    public func diskCacheBytes() -> Int64 {
        diskCache.totalBytes()
    }

    /// Cached source codes currently present on disk (oldest-accessed first).
    public func cachedDiskSourceCodes() -> [String] {
        diskCache.cachedCodes()
    }

    /// Loads ONLY the source file(s) required by `channel` (playing or selected) and returns an updated snapshot.
    public func ensureLoaded(for channel: Channel) async -> GuideSnapshot {
        await ensureLoaded(sourceCodes: map.sourceCodes(for: [channel]))
    }

    /// Loads ONLY the source file(s) required by `channels` (e.g. visible on-screen rows) and returns an updated snapshot.
    public func ensureLoaded(for channels: [Channel]) async -> GuideSnapshot {
        await ensureLoaded(sourceCodes: map.sourceCodes(for: channels))
    }

    /// Loads the specified source codes concurrently (reusing fresh memory/disk caches under the 6-hour rule).
    public func ensureLoaded(sourceCodes codes: [String]) async -> GuideSnapshot {
        guard !codes.isEmpty else { return buildSnapshot() }
        let currentTime = now()
        var tasks: [Task<Void, Never>] = []
        for code in codes {
            guard let wanted = wantedBySource[code], let url = urlResolver(code) else { continue }
            if let mem = memoryCache[code], currentTime.timeIntervalSince(mem.fetchedAt) < Self.refreshInterval {
                diskCache.touch(code: code, now: currentTime)
                continue
            }
            if let task = inFlight[code] {
                tasks.append(task)
                continue
            }
            let load = Self.makeLoadTask(
                code: code, url: url, wanted: wanted, diskCache: diskCache, fetcher: fetcher,
                currentTime: currentTime, memoryFallback: memoryCache[code]
            )
            // All callers await the same publication. A late waiter cannot clear a newer flight.
            let task = Task {
                if let result = await load.value {
                    memoryCache[code] = result
                    snapshot = nil
                }
                inFlight[code] = nil
            }
            inFlight[code] = task
            tasks.append(task)
        }
        for task in tasks { await task.value }

        return buildSnapshot()
    }

    /// Seconds until every source of `channels` whose download just lost its connection may be asked again; nil when none waits.
    public func connectionRetryWait(for channels: [Channel]) -> TimeInterval? {
        let currentTime = now()
        return map.sourceCodes(for: channels).compactMap { diskCache.readMeta(code: $0) }
            .filter { $0.lastFailureWasConnectionError == true }
            .compactMap { $0.lastFailedAttempt?.addingTimeInterval(Self.connectionFailureRetryInterval).timeIntervalSince(currentTime) }
            .filter { $0 > 0 }.max()
    }

    /// Convenience wrapper loading ONLY the source(s) needed by `channel` and returning programs in `[from, to)`.
    public func programs(for channel: Channel, from: Date, to: Date) async -> [GuideProgram] {
        guard hasGuide(channel) else { return [] }
        let snapshot = await ensureLoaded(for: channel)
        return snapshot.programs(for: channel, from: from, to: to)
    }

    private func buildSnapshot() -> GuideSnapshot {
        if let snapshot { return snapshot }
        var programsBySource: [String: [String: [GuideProgram]]] = [:]
        for (code, cached) in memoryCache {
            programsBySource[code] = cached.programs
        }
        let result = GuideSnapshot(loadedAt: now(), map: legacyMap, programsBySourceChannel: programsBySource)
        snapshot = result
        return result
    }

    private static func makeLoadTask(
        code: String,
        url: URL,
        wanted: Set<String>,
        diskCache: GuideSourcesDiskCache,
        fetcher: any GuideFetcher,
        currentTime: Date,
        memoryFallback: CachedSource?
    ) -> Task<CachedSource?, Never> {
        Task.detached(priority: .utility) {
            let diskMeta = diskCache.readMeta(code: code)
            func fromDisk() -> CachedSource? {
                guard let entry = diskCache.read(code: code, now: currentTime),
                      let xml = try? GuideGzip.decompress(entry.data) else { return nil }
                let programs = GuideXMLTVParser.parse(xml, channels: wanted)
                guard !programs.isEmpty else { return nil }
                return CachedSource(fetchedAt: entry.meta.fetchedAt, programs: programs)
            }
            if let meta = diskMeta {
                let freshUntil = meta.fetchedAt.addingTimeInterval(refreshInterval)
                let failureWait = (meta.lastFailureWasConnectionError == true) ? connectionFailureRetryInterval : refreshInterval
                let retryUntil = meta.lastFailedAttempt?.addingTimeInterval(failureWait) ?? .distantPast
                if currentTime < max(freshUntil, retryUntil) {
                    return memoryFallback ?? fromDisk()
                }
            }
            do {
                let raw = try await fetcher.fetch(url)
                let xml = try GuideGzip.decompress(raw)
                let programs = GuideXMLTVParser.parse(xml, channels: wanted)
                // Some hosts return an HTTP 200 error page when a file reaches its daily quota.
                guard !programs.isEmpty else { throw URLError(.cannotDecodeContentData) }
                diskCache.write(code: code, data: raw, fetchedAt: currentTime, now: currentTime)
                return CachedSource(fetchedAt: currentTime, programs: programs)
            } catch {
                if !(error is CancellationError) && (error as? URLError)?.code != .cancelled {
                    diskCache.recordFailure(code: code, failedAt: currentTime, isConnectionError: isConnectionError(error))
                }
                return memoryFallback ?? fromDisk()
            }
        }
    }

    public static func isConnectionError(_ error: Error) -> Bool {
        if let urlError = error as? URLError {
            switch urlError.code {
            case .notConnectedToInternet, .networkConnectionLost, .timedOut,
                 .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed,
                 .internationalRoamingOff, .callIsActive, .dataNotAllowed,
                 .secureConnectionFailed, .cannotLoadFromNetwork:
                return true
            default:
                return false
            }
        }
        let nsError = error as NSError
        if nsError.domain == NSPOSIXErrorDomain {
            switch Int32(nsError.code) {
            case ENETDOWN, ENETUNREACH, ENETRESET, ECONNABORTED, ECONNRESET, ETIMEDOUT, ECONNREFUSED, EHOSTDOWN, EHOSTUNREACH:
                return true
            default:
                return false
            }
        }
        if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? Error {
            return isConnectionError(underlying)
        }
        return false
    }
}

/// Adapts `GuideSourcesStore` to `ScheduleProvider` so hover-bar Now/Next loads only the playing channel's source.
public struct GuideSourcesScheduleProvider: ScheduleProvider {
    private let store: GuideSourcesStore

    public init(store: GuideSourcesStore) {
        self.store = store
    }

    public func covers(_ channel: Channel) -> Bool {
        store.hasGuide(channel)
    }

    public func programs(for channel: Channel) async throws -> [Program] {
        guard covers(channel) else { return [] }
        let items = await store.programs(for: channel, from: .distantPast, to: .distantFuture)
        return items.map { Program(title: $0.title, start: $0.start, stop: $0.stop) }
    }
}
