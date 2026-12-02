import Foundation

public enum Seed {
    public static let defaultChannelID = "bloomberg-plus"
    public static let favoriteIDs = ["bloomberg-plus", "bloomberg-us", "bloomberg-asia", "bloomberg-eu", "bloomberg-aus", "bloomberg-originals"]
    private static let keys = ["bloomberg-plus": "BloombergTV.us@Plus", "bloomberg-us": "BloombergTV.us@US", "bloomberg-asia": "BloombergTV.us@Asia", "bloomberg-eu": "BloombergTV.us@Europe", "bloomberg-aus": "BloombergTV.us@Australia", "bloomberg-originals": "BloombergOriginals.us@US"]
    public static func catalogKey(forSeedID id: String) -> String? { keys[id] }
    /// The 2160p HEVC Bloomberg TV+ stream from the spec (Samsung TV Plus feed via Wurl).
    public static let plus4K = "https://d8975dc3.wurl.com/master/f36d25e7e52f1ba8d7e56eb859c636563214f541/U2Ftc3VuZy1nYl9CbG9vbWJlcmdUVlBsdXNfSExT/playlist.m3u8"
    /// Bloomberg's own 1080p H.264 TV+ stream (listed by iptv-org for BloombergTV.us feed Plus).
    public static let plusH264 = "https://www.bloomberg.com/media-manifest/streams/phoenix-us.m3u8"
    public static let channels: [Channel] = {
        let entries: [(String, String, String, String?, [String])] = [
            ("bloomberg-plus", "Bloomberg TV+", plus4K, "2160p", ["Bloomberg TV +", "Bloomberg TV Plus"]),
            ("bloomberg-us", "Bloomberg TV US", "https://www.bloomberg.com/media-manifest/streams/us.m3u8", "720p", []),
            ("bloomberg-asia", "Bloomberg TV Asia", "https://www.bloomberg.com/media-manifest/streams/asia.m3u8", nil, []),
            ("bloomberg-eu", "Bloomberg TV Europe", "https://www.bloomberg.com/media-manifest/streams/eu.m3u8", nil, []),
            ("bloomberg-aus", "Bloomberg TV Australia", "https://www.bloomberg.com/media-manifest/streams/aus.m3u8", nil, []),
            ("bloomberg-originals", "Bloomberg Originals", "https://www.bloomberg.com/media-manifest/streams/qt.m3u8", "1080p", [])
        ]
        return entries.map { id, name, url, quality, alt in
            var streams = [StreamSource(url: URL(string: url)!, quality: quality)]
            if id == "bloomberg-plus" {
                // AVFoundation cannot decode the 2160p seed stream's video (HEVC "hev1" inside MPEG-TS segments: AVPlayer
                // exposes only its audio track). Bloomberg's own 1080p H.264 TV+ stream goes first so the channel has a
                // picture; the 2160p seed URL stays as a fallback and is skipped automatically when it has no video.
                streams.insert(StreamSource(url: URL(string: plusH264)!, quality: "1080p"), at: 0)
            }
            return Channel(id: id, name: name, altNames: alt, country: "US", categories: ["business"], streams: streams, iptvChannelID: id == "bloomberg-originals" ? "BloombergOriginals.us" : "BloombergTV.us", isSeed: true)
        }
    }()
    private static func normalized(_ url: URL) -> String {
        guard var c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url.absoluteString }
        if var host = c.host?.lowercased() { if host.hasPrefix("www.") { host.removeFirst(4) }; c.host = host }
        return c.string ?? url.absoluteString
    }
    public static func merge(seed: [Channel], into catalog: Catalog) -> Catalog {
        let seedURLs = Set(seed.flatMap(\.streams).map { normalized($0.url) })
        let byID = Dictionary(catalog.channels.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let absorbed = Set(seed.compactMap { catalogKey(forSeedID: $0.id) })
        let merged = seed.map { original -> Channel in
            var row = original
            if let key = catalogKey(forSeedID: row.id), let match = byID[key] {
                var seen = seedURLs
                row.streams += match.streams.filter { seen.insert(normalized($0.url)).inserted }
                if row.logoURL == nil { row.logoURL = match.logoURL }
            }
            return row
        }
        let remaining = catalog.channels.compactMap { original -> Channel? in
            guard !absorbed.contains(original.id) else { return nil }
            var row = original
            row.streams.removeAll { seedURLs.contains(normalized($0.url)) }
            return row.streams.isEmpty ? nil : row
        }
        return Catalog(channels: merged + remaining, categories: catalog.categories, countries: catalog.countries, fetchedAt: catalog.fetchedAt)
    }
}
