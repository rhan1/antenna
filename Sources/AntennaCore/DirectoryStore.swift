import Foundation

public final class DirectoryStore: @unchecked Sendable {
    private let directory: URL
    private let fetcher: any CatalogFetcher
    private let now: @Sendable () -> Date
    private let lock = NSLock()
    /// The saved directory once read, so neither its age nor the guide reads the whole file again.
    private var saved: DirectoryData?
    private var cacheURL: URL { directory.appendingPathComponent("directory.json") }
    public init(cacheDirectory: URL, fetcher: any CatalogFetcher, now: @escaping @Sendable () -> Date = Date.init) {
        self.directory = cacheDirectory; self.fetcher = fetcher; self.now = now
    }
    public func loadCached() -> DirectoryData? {
        lock.withLock {
            if let saved { return saved }
            guard let data = try? Data(contentsOf: cacheURL) else { return nil }
            let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
            saved = try? decoder.decode(DirectoryData.self, from: data)
            return saved
        }
    }
    public func needsRefresh() -> Bool {
        guard let date = loadCached()?.fetchedAt else { return true }
        return now().timeIntervalSince(date) > 24 * 60 * 60
    }
    public func refresh(listed: [Channel], force: Bool = false) async throws -> DirectoryData {
        if !force, !needsRefresh(), let cached = loadCached() { return cached }
        async let channels = fetcher.fetch("channels")
        async let feeds = fetcher.fetch("feeds")
        async let streams = fetcher.fetch("streams")
        async let regions = fetcher.fetch("regions")
        async let subdivisions = fetcher.fetch("subdivisions")
        async let languages = fetcher.fetch("languages")
        async let timezones = fetcher.fetch("timezones")
        let result = try await DirectoryBuilder.build(channels: channels, feeds: feeds, streams: streams, regions: regions, subdivisions: subdivisions, languages: languages, timezones: timezones, listed: listed, fetchedAt: now())
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        let bytes = try encoder.encode(result)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try bytes.write(to: cacheURL, options: .atomic)
        lock.withLock { saved = result }
        return result
    }
}
