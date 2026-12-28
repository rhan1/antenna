import Foundation

public enum CatalogBuilder {
    private struct Lossy<T: Decodable>: Decodable {
        let value: T?
        init(from decoder: Decoder) throws { value = try? T(from: decoder) }
    }
    private struct Station: Decodable {
        let id: String; let name: String?; let alt_names: [String]?; let country: String?
        let categories: [String]?; let is_nsfw: Bool?; let closed: String?; let replaced_by: String?
    }
    private struct Feed: Decodable { let channel: String; let id: String; let name: String?; let is_main: Bool? }
    private struct Stream: Decodable {
        let channel: String?; let feed: String?; let title: String?; let url: String
        let quality: String?; let user_agent: String?; let referrer: String?; let labels: [String]?
    }
    private struct Logo: Decodable { let channel: String; let feed: String?; let in_use: Bool?; let width: Int?; let url: String }
    private struct Category: Decodable { let id: String; let name: String? }
    private struct Country: Decodable { let code: String; let name: String?; let flag: String? }
    private struct Key: Hashable { let channel: String; let feed: String }
    private static func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> [T] {
        try JSONDecoder().decode([Lossy<T>].self, from: data).compactMap(\.value)
    }
    public static func isBareIPHost(_ url: URL) -> Bool {
        guard let host = url.host?.trimmingCharacters(in: CharacterSet(charactersIn: "[]")) else { return false }
        if host.contains(":") { return true }
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 4 && parts.allSatisfy { !$0.isEmpty && $0.allSatisfy(\.isNumber) && (Int($0).map { $0 <= 255 } ?? false) }
    }
    public static func isListableStreamURL(_ url: URL, includeNonHLS: Bool = false) -> Bool {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = components.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = components.host, !host.isEmpty else { return false }
        let path = components.path.lowercased()
        // Neither player opens DASH: libmpv's ffmpeg is built without that reader.
        return (includeNonHLS ? !path.hasSuffix(".mpd") : path.hasSuffix(".m3u8")) && !isBareIPHost(url)
    }
    public static func build(channels: Data, feeds: Data, streams: Data, logos: Data, categories: Data, countries: Data, fetchedAt: Date?, includeNonHLS: Bool = false) throws -> Catalog {
        let stations = try decode(Station.self, channels)
        let feedRows = try decode(Feed.self, feeds)
        let streamRows = try decode(Stream.self, streams)
        let logoRows = try decode(Logo.self, logos)
        let stationMap = Dictionary(stations.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let feedsByStation = Dictionary(grouping: feedRows, by: \.channel)
        let logosByStation = Dictionary(grouping: logoRows, by: \.channel)
        var groups: [Key: [StreamSource]] = [:]
        var loose: [Channel] = []
        for row in streamRows {
            guard let url = URL(string: row.url), isListableStreamURL(url, includeNonHLS: includeNonHLS) else { continue }
            let source = StreamSource(url: url, userAgent: row.user_agent, referrer: row.referrer, quality: row.quality, title: row.title, labels: row.labels)
            guard let channelID = row.channel else {
                var hash: UInt64 = 14695981039346656037
                for byte in row.url.utf8 { hash = (hash ^ UInt64(byte)) &* 1099511628211 }
                loose.append(Channel(id: "stream:" + String(hash, radix: 16), name: row.title ?? url.host ?? row.url, streams: [source]))
                continue
            }
            // Closed channels are hidden; adult (is_nsfw) channels are listed like any other.
            guard let station = stationMap[channelID], station.closed == nil else { continue }
            let main = feedsByStation[channelID]?.first(where: { $0.is_main == true })?.id ?? "main"
            groups[Key(channel: channelID, feed: row.feed ?? main), default: []].append(source)
        }
        let listedCounts = Dictionary(grouping: groups.keys, by: \.channel).mapValues(\.count)
        var result = loose
        for (key, sources) in groups {
            guard let station = stationMap[key.channel] else { continue }
            let feedList = feedsByStation[key.channel] ?? []
            let main = feedList.first(where: { $0.is_main == true })?.id ?? "main"
            let feed = feedList.first { $0.id == key.feed }
            let stationName = station.name ?? station.id
            let titles = sources.compactMap(\.title)
            let name: String
            if key.feed == main || listedCounts[key.channel] == 1 { name = stationName }
            else if titles.count == sources.count, let title = titles.first, titles.allSatisfy({ $0 == title }) { name = title }
            else { name = stationName + " " + (feed?.name ?? key.feed) }
            var seenNames = Set<String>(); var alternatives: [String] = []
            for alternative in (station.alt_names ?? []) + titles where alternative != name && seenNames.insert(alternative).inserted { alternatives.append(alternative) }
            var seenURLs = Set<URL>()
            let ordered = sources.enumerated().filter { seenURLs.insert($0.element.url).inserted }.sorted {
                $0.element.qualityLines == $1.element.qualityLines ? $0.offset < $1.offset : $0.element.qualityLines > $1.element.qualityLines
            }.map(\.element)
            let validLogos = (logosByStation[key.channel] ?? []).compactMap { logo -> (Logo, URL)? in
                guard let url = URL(string: logo.url), let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme), url.host != nil else { return nil }
                return (logo, url)
            }
            let chosen = validLogos.sorted { a, b in
                func rank(_ logo: Logo) -> Int { logo.feed == key.feed ? 0 : (logo.feed == nil ? 1 : 2) }
                if rank(a.0) != rank(b.0) { return rank(a.0) < rank(b.0) }
                if (a.0.in_use == true) != (b.0.in_use == true) { return a.0.in_use == true }
                return (a.0.width ?? 0) > (b.0.width ?? 0)
            }.first?.1
            result.append(Channel(id: key.channel + "@" + key.feed, name: name, altNames: alternatives, country: station.country, categories: station.categories ?? [], logoURL: chosen, streams: ordered, iptvChannelID: key.channel))
        }
        result.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        let listedFeeds = Dictionary(grouping: groups.keys, by: \.channel).mapValues { $0.map(\.feed) }
        var replacedBy: [String: String] = [:]
        for station in stations {
            guard let next = station.replaced_by, !next.isEmpty else { continue }
            if next.contains("@") { replacedBy[station.id] = next; continue }
            // The same feed of the new station when it is listed, else its main feed, else the only one there is.
            let listed = listedFeeds[next] ?? []
            for feed in feedsByStation[station.id] ?? [] where listed.contains(feed.id) { replacedBy[station.id + "@" + feed.id] = next + "@" + feed.id }
            let main = feedsByStation[next]?.first(where: { $0.is_main == true })?.id ?? "main"
            replacedBy[station.id] = next + "@" + (listed.count == 1 ? listed[0] : main)
        }
        let cats = try decode(Category.self, categories).map { CatalogCategory(id: $0.id, name: $0.name ?? $0.id) }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        let nations = try decode(Country.self, countries).map { CatalogCountry(code: $0.code, name: $0.name ?? $0.code, flag: $0.flag ?? "") }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return Catalog(channels: result, categories: cats, countries: nations, fetchedAt: fetchedAt, replacedBy: replacedBy)
    }
}
