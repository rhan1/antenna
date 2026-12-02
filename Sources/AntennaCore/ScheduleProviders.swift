import Foundation

/// The schedule providers the app ships with. The sources and every mapping below were verified with real
/// responses on 2026-12-02 (see docs/schedule-sources.md): free, anonymous HTTPS GETs of hosted XMLTV files.
public enum ScheduleProviders {
    public static func all(cacheDirectory: URL) -> [any ScheduleProvider] {
        [XMLTVProvider(mappings: XMLTVProvider.verifiedMappings, fetcher: XMLTVProvider.httpFetch)]
    }
}

/// Now/next from hosted XMLTV files, for channels with a verified source channel id.
public final class XMLTVProvider: ScheduleProvider, @unchecked Sendable {
    public struct Mapping: Sendable, Equatable {
        public var iptvChannelID: String
        /// iptv-org feed id, or nil for any feed of the channel.
        public var feed: String?
        public var url: URL
        public var sourceID: String
        public init(_ iptvChannelID: String, feed: String?, _ url: String, _ sourceID: String) {
            self.iptvChannelID = iptvChannelID
            self.feed = feed
            self.url = URL(string: url)!
            self.sourceID = sourceID
        }
    }

    static let samsungGB = "https://i.mjh.nz/SamsungTVPlus/gb.xml.gz"
    static let samsungUS = "https://i.mjh.nz/SamsungTVPlus/us.xml.gz"
    static let plutoUS = "https://i.mjh.nz/PlutoTV/us.xml.gz"
    static let plutoGB = "https://i.mjh.nz/PlutoTV/gb.xml.gz"
    static let plexUS = "https://i.mjh.nz/Plex/us.xml.gz"
    static let plexGB = "https://i.mjh.nz/Plex/gb.xml.gz"
    static let openEPGUK = "https://www.open-epg.com/files/unitedkingdom.xml.gz"

    /// The "Recommendation" table of docs/schedule-sources.md, in priority order.
    public static let verifiedMappings: [Mapping] = [
        Mapping("BloombergTV.us", feed: "Plus", samsungGB, "GBBA3300033C2"),
        Mapping("BloombergTV.us", feed: "Plus", plutoUS, "54ff7ba69222cb1c2624c584"),
        Mapping("BloombergTV.us", feed: "Plus", plutoGB, "61559552dd585f0007321eca"),
        // Not used: Plex US "6a1610bebdf296985fd95603-68fafc6e558214386ab7ca3a" for BloombergTV.us feed US returns only
        // generic titles ("Episode 1" for every slot, seen 2026-12-02), which tell the viewer nothing.
        Mapping("BloombergTV.us", feed: "Europe", plexGB, "64305451fc3be5947773c339-61d73ab0a7b7c7f703418516"),
        Mapping("BloombergOriginals.us", feed: nil, samsungUS, "USAJ30000041W"),
        Mapping("CNNInternational.us", feed: nil, openEPGUK, "CNNInternational.uk"),
        Mapping("BBCNews.uk", feed: nil, openEPGUK, "BBCNews.uk"),
        Mapping("AlJazeera.qa", feed: "English", openEPGUK, "AlJazeeraEnglish.uk"),
        Mapping("SkyNews.uk", feed: nil, plutoUS, "55b285cd2665de274553d66f"),
        Mapping("ABCNewsLive.us", feed: nil, plutoUS, "6508be683a0d700008c534e4"),
        Mapping("NBCNewsNOW.us", feed: nil, plutoUS, "5df97894467dfa00091c873c"),
        Mapping("EuronewsEnglish.fr", feed: nil, plutoGB, "5ca1da6c593a5d78f0e7edce"),
        Mapping("NHKWorldJapan.jp", feed: nil, openEPGUK, "NHKWorld.uk"),
        Mapping("TRTWorld.tr", feed: nil, openEPGUK, "TRTWorld.uk"),
        Mapping("NewsmaxTV.us", feed: nil, plexGB, "64305451fc3be5947773c339-6abd4743e1b65dffbc995e44"),
        Mapping("LiveNOWfromFOX.us", feed: nil, plutoUS, "63d025db4e83e700086eaa96"),
        Mapping("ScrippsNews.us", feed: nil, plutoUS, "5459795fc9f133a519bc0bef"),
    ]

    public static let fileRefreshInterval: TimeInterval = 30 * 60

    public static let httpFetch: @Sendable (URL) async throws -> Data = { url in
        var req = URLRequest(url: url)
        req.timeoutInterval = 60
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        return data
    }

    private let mappings: [Mapping]
    private let fetcher: @Sendable (URL) async throws -> Data
    private let files: FileCache

    public init(mappings: [Mapping], fetcher: @escaping @Sendable (URL) async throws -> Data, now: @escaping @Sendable () -> Date = Date.init) {
        self.mappings = mappings
        self.fetcher = fetcher
        self.files = FileCache(now: now)
    }

    /// iptv-org feed id of a row: "BloombergTV.us@Plus" -> "Plus"; seed rows use their catalog key.
    public static func feed(of channel: Channel) -> String? {
        let key = channel.isSeed ? (Seed.catalogKey(forSeedID: channel.id) ?? channel.id) : channel.id
        guard let at = key.lastIndex(of: "@") else { return nil }
        return String(key[key.index(after: at)...])
    }

    public func mappings(for channel: Channel) -> [Mapping] {
        guard let id = channel.iptvChannelID else { return [] }
        let feed = Self.feed(of: channel)
        return mappings.filter { $0.iptvChannelID == id && ($0.feed == nil || $0.feed == feed) }
    }

    public func covers(_ channel: Channel) -> Bool { !mappings(for: channel).isEmpty }

    public func programs(for channel: Channel) async throws -> [Program] {
        for m in mappings(for: channel) {
            let wanted = Set(mappings.filter { $0.url == m.url }.map(\.sourceID))
            let byID = try? await files.programs(url: m.url, wanted: wanted, fetcher: fetcher)
            if let list = byID?[m.sourceID], !list.isEmpty { return list }
        }
        return []
    }

    /// One download + parse per file per 30 minutes, shared by every channel that uses the file.
    actor FileCache {
        private var entries: [URL: (fetched: Date, programs: [String: [Program]])] = [:]
        private var inFlight: [URL: Task<[String: [Program]], Error>] = [:]
        private let now: @Sendable () -> Date
        init(now: @escaping @Sendable () -> Date) { self.now = now }

        func programs(url: URL, wanted: Set<String>, fetcher: @escaping @Sendable (URL) async throws -> Data) async throws -> [String: [Program]] {
            if let e = entries[url], now().timeIntervalSince(e.fetched) < XMLTVProvider.fileRefreshInterval { return e.programs }
            if let t = inFlight[url] { return try await t.value }
            let task = Task<[String: [Program]], Error>.detached {
                let raw = try await fetcher(url)
                let xml = try Gzip.decompressIfNeeded(raw)
                return XMLTVParser.parse(xml, channels: wanted)
            }
            inFlight[url] = task
            defer { inFlight[url] = nil }
            let result = try await task.value
            entries[url] = (now(), result)
            return result
        }
    }
}

/// Minimal gzip reader (RFC 1952) on top of Foundation's raw DEFLATE decoder.
public enum Gzip {
    public struct BadData: Error {}

    public static func decompressIfNeeded(_ data: Data) throws -> Data {
        let b = [UInt8](data.prefix(2))
        guard b == [0x1f, 0x8b] else { return data } // already plain (or transparently decoded by URLSession)
        return try decompress(data)
    }

    public static func decompress(_ data: Data) throws -> Data {
        let bytes = [UInt8](data)
        guard bytes.count >= 18, bytes[0] == 0x1f, bytes[1] == 0x8b, bytes[2] == 8 else { throw BadData() }
        let flags = bytes[3]
        var i = 10
        if flags & 0x04 != 0 { // FEXTRA
            guard i + 2 <= bytes.count else { throw BadData() }
            i += 2 + Int(bytes[i]) + Int(bytes[i + 1]) << 8
        }
        if flags & 0x08 != 0 { while i < bytes.count, bytes[i] != 0 { i += 1 }; i += 1 } // FNAME
        if flags & 0x10 != 0 { while i < bytes.count, bytes[i] != 0 { i += 1 }; i += 1 } // FCOMMENT
        if flags & 0x02 != 0 { i += 2 } // FHCRC
        guard i < bytes.count - 8 else { throw BadData() }
        let deflate = Data(bytes[i..<(bytes.count - 8)])
        return try (deflate as NSData).decompressed(using: .zlib) as Data
    }
}
