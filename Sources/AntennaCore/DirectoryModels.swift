import Foundation

/* Live API shape: broadcast_area, languages, timezones and format belong to feeds,
 not channels. Streams have a labels array (not a singular label). Current channel
 rows do not contain city or subdivision. Country and category names are separate
 API files, which DirectoryBuilder does not receive. */
public struct StreamDetails: Codable, Hashable, Sendable {
    public var url: URL
    public var quality: String?
    public var labels: [String]
    public var label: String? { labels.first }
    public var title: String?
    public var userAgent: String?
    public var referrer: String?
    public init(url: URL, quality: String? = nil, labels: [String] = [], title: String? = nil, userAgent: String? = nil, referrer: String? = nil) {
        self.url = url; self.quality = quality; self.labels = labels; self.title = title; self.userAgent = userAgent; self.referrer = referrer
    }
}
public struct DirectoryNamedCode: Codable, Hashable, Sendable {
    public var code: String
    public var name: String
    public init(code: String, name: String) { self.code = code; self.name = name }
}
public struct ChannelDetails: Codable, Hashable, Sendable {
    public var altNames: [String] = []
    public var network: String?
    public var owners: [String] = []
    public var country: String?
    public var subdivision: String?
    public var city: String?
    public var broadcastArea: [DirectoryNamedCode] = []
    public var languages: [DirectoryNamedCode] = []
    public var categories: [String] = []
    public var timezones: [String] = []
    public var format: String?
    public var launched: String?
    public var closed: String?
    public var replacedBy: String?
    public var website: String?
    public var isNSFW: Bool?
    public var feedName: String?
    public var otherFeedNames: [String] = []
    public var streams: [StreamDetails] = []
    public init() {}
}
public struct DirectoryRegion: Codable, Hashable, Sendable {
    public var code: String; public var name: String; public var countries: [String]
    public init(code: String, name: String, countries: [String]) { self.code = code; self.name = name; self.countries = countries }
}
public struct DirectorySubdivision: Codable, Hashable, Sendable {
    public var code: String; public var country: String; public var name: String
    public init(code: String, country: String, name: String) { self.code = code; self.country = country; self.name = name }
}
public struct DirectoryTimeZone: Codable, Hashable, Sendable {
    public var id: String; public var utcOffset: String; public var countries: [String]
    public init(id: String, utcOffset: String, countries: [String]) { self.id = id; self.utcOffset = utcOffset; self.countries = countries }
}
public struct DirectoryData: Codable, Sendable {
    public var details: [String: ChannelDetails]
    public var regions: [DirectoryRegion]
    public var subdivisions: [DirectorySubdivision]
    public var languages: [DirectoryNamedCode]
    public var timezones: [DirectoryTimeZone]
    public var fetchedAt: Date?
    public init(details: [String: ChannelDetails] = [:], regions: [DirectoryRegion] = [], subdivisions: [DirectorySubdivision] = [], languages: [DirectoryNamedCode] = [], timezones: [DirectoryTimeZone] = [], fetchedAt: Date? = nil) {
        self.details = details; self.regions = regions; self.subdivisions = subdivisions; self.languages = languages; self.timezones = timezones; self.fetchedAt = fetchedAt
    }
}
