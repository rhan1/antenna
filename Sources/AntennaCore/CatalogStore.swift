import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public protocol CatalogFetcher: Sendable { func fetch(_ name: String) async throws -> Data }
public struct HTTPCatalogFetcher: CatalogFetcher {
    public init() {}
    public func fetch(_ name: String) async throws -> Data {
        let url = URL(string: "https://iptv-org.github.io/api/\(name).json")!
        var request = URLRequest(url: url, timeoutInterval: 60)
        request.httpMethod = "GET"
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let response = response as? HTTPURLResponse, (200..<300).contains(response.statusCode) else { throw URLError(.badServerResponse) }
        return data
    }
}
public final class CatalogStore: @unchecked Sendable {
    private let includeNonHLS: Bool
    private let directory: URL
    private let fetcher: any CatalogFetcher
    private let now: @Sendable () -> Date
    private let lock = NSLock()
    /// Date of the saved list, so asking for its age never reads the whole file again.
    private var savedAt: Date?
    private var cacheURL: URL { directory.appendingPathComponent(includeNonHLS ? "catalog-mpv.json" : "catalog.json") }
    public init(cacheDirectory: URL, fetcher: any CatalogFetcher, now: @escaping @Sendable () -> Date = Date.init, includeNonHLS: Bool = false) {
        self.includeNonHLS = includeNonHLS
        self.directory = cacheDirectory; self.fetcher = fetcher; self.now = now
    }
    private func readCache() -> Catalog? {
        guard let data = try? Data(contentsOf: cacheURL) else { return nil }
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        guard let catalog = try? decoder.decode(Catalog.self, from: data) else { return nil }
        lock.withLock { savedAt = catalog.fetchedAt }
        return catalog
    }
    public func loadCached() -> Catalog { Seed.merge(seed: Seed.channels, into: readCache() ?? Catalog(channels: [])) }
    public func needsRefresh() -> Bool {
        guard let date = lock.withLock({ savedAt }) ?? readCache()?.fetchedAt else { return true }
        return now().timeIntervalSince(date) > 24 * 60 * 60
    }
    public func refresh(force: Bool = false) async throws -> Catalog {
        if !force && !needsRefresh() { return loadCached() }
        async let channels = fetcher.fetch("channels")
        async let feeds = fetcher.fetch("feeds")
        async let streams = fetcher.fetch("streams")
        async let logos = fetcher.fetch("logos")
        async let categories = fetcher.fetch("categories")
        async let countries = fetcher.fetch("countries")
        let catalog = try await CatalogBuilder.build(channels: channels, feeds: feeds, streams: streams, logos: logos, categories: categories, countries: countries, fetchedAt: now(), includeNonHLS: includeNonHLS)
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(catalog)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: cacheURL, options: .atomic)
        lock.withLock { savedAt = catalog.fetchedAt }
        return Seed.merge(seed: Seed.channels, into: catalog)
    }
}
