import Foundation

/// One playable HLS source for a channel.
public struct StreamSource: Codable, Hashable, Sendable {
    public var url: URL
    public var userAgent: String?
    public var referrer: String?
    /// e.g. "2160p", "720p"; nil when the catalog does not say.
    public var quality: String?
    public var title: String?
    public var labels: [String]?

    public init(url: URL, userAgent: String? = nil, referrer: String? = nil, quality: String? = nil, title: String? = nil, labels: [String]? = nil) {
        self.url = url
        self.userAgent = userAgent
        self.referrer = referrer
        self.quality = quality
        self.title = title
        self.labels = labels
    }

    /// Vertical resolution parsed from `quality` ("1080p" -> 1080), 0 when unknown.
    public var qualityLines: Int {
        guard let q = quality?.lowercased() else { return 0 }
        return Int(q.prefix { $0.isNumber }) ?? 0
    }

    /// HTTP header fields AVURLAsset should send for this stream.
    public var httpHeaders: [String: String] {
        var h: [String: String] = [:]
        if let ua = userAgent, !ua.isEmpty { h["User-Agent"] = ua }
        if let r = referrer, !r.isEmpty { h["Referer"] = r }
        return h
    }
}

/// A row in the channel list: an iptv-org channel feed, a titled stream without a channel, or a seed channel.
public struct Channel: Codable, Hashable, Identifiable, Sendable {
    /// Seed ids look like "bloomberg-plus"; catalog ids look like "BloombergTV.us@Plus"; channel-less streams "stream:<hash>".
    public var id: String
    public var name: String
    public var altNames: [String]
    /// ISO 3166-1 alpha-2 code, e.g. "US".
    public var country: String?
    /// Category ids, e.g. ["business", "news"].
    public var categories: [String]
    public var logoURL: URL?
    /// Ordered: the first stream is tried first, then the rest as fallbacks.
    public var streams: [StreamSource]
    /// iptv-org channel id (e.g. "BloombergTV.us") when known; used for schedule lookup.
    public var iptvChannelID: String?
    public var isSeed: Bool

    public init(id: String, name: String, altNames: [String] = [], country: String? = nil, categories: [String] = [],
                logoURL: URL? = nil, streams: [StreamSource], iptvChannelID: String? = nil, isSeed: Bool = false) {
        self.id = id
        self.name = name
        self.altNames = altNames
        self.country = country
        self.categories = categories
        self.logoURL = logoURL
        self.streams = streams
        self.iptvChannelID = iptvChannelID
        self.isSeed = isSeed
    }

    /// Quality of the stream tried first (the one that normally plays), else the best known; nil when unknown.
    public var qualityLabel: String? {
        if let first = streams.first, first.qualityLines > 0 { return first.quality }
        return streams.max(by: { $0.qualityLines < $1.qualityLines }).flatMap { $0.qualityLines > 0 ? $0.quality : nil }
    }
}

public struct CatalogCategory: Codable, Hashable, Sendable {
    public var id: String
    public var name: String
    public init(id: String, name: String) { self.id = id; self.name = name }
}

public struct CatalogCountry: Codable, Hashable, Sendable {
    public var code: String
    public var name: String
    public var flag: String
    public init(code: String, name: String, flag: String) { self.code = code; self.name = name; self.flag = flag }
}

public struct Catalog: Codable, Sendable {
    public var channels: [Channel]
    public var categories: [CatalogCategory]
    public var countries: [CatalogCountry]
    public var fetchedAt: Date?

    public init(channels: [Channel], categories: [CatalogCategory] = [], countries: [CatalogCountry] = [], fetchedAt: Date? = nil) {
        self.channels = channels
        self.categories = categories
        self.countries = countries
        self.fetchedAt = fetchedAt
    }

    public func channel(id: String) -> Channel? { channels.first { $0.id == id } }
}
