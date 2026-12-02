import Foundation

public enum DirectoryBuilder {
    private struct Lossy<T: Decodable>: Decodable {
        let value: T?
        init(from decoder: Decoder) throws { value = try? T(from: decoder) }
    }
    private static func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> [T] {
        try JSONDecoder().decode([Lossy<T>].self, from: data).compactMap(\.value)
    }
    private struct Station: Decodable {
        let id: String; let alt_names: [String]?; let network: String?; let owners: [String]?
        let country: String?; let subdivision: String?; let city: String?; let categories: [String]?
        let launched: String?; let closed: String?; let replaced_by: String?; let website: String?; let is_nsfw: Bool?
    }
    private struct Feed: Decodable {
        let channel: String; let id: String; let name: String?; let is_main: Bool?
        let broadcast_area: [String]?; let languages: [String]?; let timezones: [String]?; let format: String?
    }
    private struct Stream: Decodable {
        let channel: String?; let feed: String?; let url: String; let quality: String?; let labels: [String]?
        let title: String?; let user_agent: String?; let referrer: String?
    }
    private struct Zone: Decodable { let id: String; let utc_offset: String; let countries: [String] }
    public static func build(channels: Data, feeds: Data, streams: Data, regions: Data, subdivisions: Data, languages: Data, timezones: Data, listed: [Channel], fetchedAt: Date?) throws -> DirectoryData {
        let stations = Dictionary(try decode(Station.self, channels).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let feedRows = try decode(Feed.self, feeds)
        let feedsByChannel = Dictionary(grouping: feedRows, by: \.channel)
        let regionRows = try decode(DirectoryRegion.self, regions)
        let subRows = try decode(DirectorySubdivision.self, subdivisions)
        let languageRows = try decode(DirectoryNamedCode.self, languages)
        let zones = try decode(Zone.self, timezones).map { DirectoryTimeZone(id: $0.id, utcOffset: $0.utc_offset, countries: $0.countries) }
        let regionNames = Dictionary(regionRows.map { ($0.code, $0.name) }, uniquingKeysWith: { a, _ in a })
        let subNames = Dictionary(subRows.map { ($0.code, $0.name) }, uniquingKeysWith: { a, _ in a })
        let langNames = Dictionary(languageRows.map { ($0.code, $0.name) }, uniquingKeysWith: { a, _ in a })
        var grouped: [String: [StreamDetails]] = [:]
        var loose: [String: [StreamDetails]] = [:]
        for row in try decode(Stream.self, streams) {
            guard let url = URL(string: row.url), CatalogBuilder.isListableStreamURL(url) else { continue }
            let detail = StreamDetails(url: url, quality: row.quality, labels: row.labels ?? [], title: row.title, userAgent: row.user_agent, referrer: row.referrer)
            if let id = row.channel {
                let main = feedsByChannel[id]?.first(where: { $0.is_main == true })?.id ?? "main"
                grouped[id + "@" + (row.feed ?? main), default: []].append(detail)
            } else {
                var hash: UInt64 = 14695981039346656037
                for byte in row.url.utf8 { hash = (hash ^ UInt64(byte)) &* 1099511628211 }
                loose["stream:" + String(hash, radix: 16), default: []].append(detail)
            }
        }
        var result: [String: ChannelDetails] = [:]
        for row in listed {
            let key = Seed.catalogKey(forSeedID: row.id) ?? row.id
            var detail = ChannelDetails()
            if key.hasPrefix("stream:") { detail.streams = loose[key] ?? []; result[row.id] = detail; continue }
            let parts = key.split(separator: "@", maxSplits: 1).map(String.init)
            let id = parts[0], feedID = parts.count > 1 ? parts[1] : "main"
            if let station = stations[id] {
                detail.altNames = station.alt_names ?? []; detail.network = station.network; detail.owners = station.owners ?? []
                detail.country = station.country; detail.subdivision = station.subdivision; detail.city = station.city
                detail.categories = station.categories ?? []; detail.launched = station.launched; detail.closed = station.closed
                detail.replacedBy = station.replaced_by; detail.website = station.website; detail.isNSFW = station.is_nsfw
            }
            let fs = feedsByChannel[id] ?? []
            if let feed = fs.first(where: { $0.id == feedID }) {
                detail.feedName = feed.name; detail.timezones = feed.timezones ?? []; detail.format = feed.format
                detail.languages = (feed.languages ?? []).map { DirectoryNamedCode(code: $0, name: langNames[$0] ?? $0) }
                detail.broadcastArea = (feed.broadcast_area ?? []).map { code in
                    let pieces = code.split(separator: "/", maxSplits: 1).map(String.init)
                    let value = pieces.last ?? code
                    let name: String? = pieces.first == "r" ? regionNames[value] : (pieces.first == "s" ? subNames[value] : Locale(identifier: "en_US").localizedString(forRegionCode: value))
                    return DirectoryNamedCode(code: code, name: name ?? value)
                }
            }
            detail.otherFeedNames = fs.filter { $0.id != feedID }.compactMap(\.name)
            detail.streams = grouped[key] ?? []
            result[row.id] = detail
        }
        return DirectoryData(details: result, regions: regionRows, subdivisions: subRows, languages: languageRows, timezones: zones, fetchedAt: fetchedAt)
    }
}
