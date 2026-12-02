import Foundation

public struct DirectoryIndex: Sendable {
    public struct SubdivisionNode: Sendable { public let code: String; public let name: String; public let count: Int }
    public struct CountryNode: Sendable { public let code: String; public let name: String; public let flag: String; public let count: Int; public let subdivisions: [SubdivisionNode] }
    public struct RegionNode: Sendable { public let code: String; public let name: String; public let count: Int; public let countries: [CountryNode] }
    public let regions: [RegionNode]
    public let international: CountryNode
    private let countriesByCode: [String: CountryNode]
    public func countryCount(_ code: String) -> Int { countriesByCode[code]?.count ?? 0 }
    public func region(_ code: String) -> RegionNode? { regions.first { $0.code == code } }
    public func countries(inRegion code: String) -> [CountryNode] { region(code)?.countries ?? [] }
    public func regionsContaining(country code: String) -> [RegionNode] { regions.filter { $0.countries.contains { $0.code == code } } }
    public static func build(channels: [Channel], data: DirectoryData, countries: [CatalogCountry]) -> DirectoryIndex {
        var counts: [String: Set<String>] = [:], subs: [String: Set<String>] = [:]
        var internationalIDs = Set<String>()
        for channel in channels {
            let detail = data.details[channel.id]
            let key = Seed.catalogKey(forSeedID: channel.id) ?? channel.id
            let identity = key.hasPrefix("stream:") ? key : String(key.split(separator: "@", maxSplits: 1)[0])
            guard let country = detail?.country ?? channel.country, !country.isEmpty else { internationalIDs.insert(identity); continue }
            counts[country, default: []].insert(identity)
            if let subdivision = detail?.subdivision { subs[subdivision, default: []].insert(identity) }
        }
        let countryInfo = Dictionary(countries.map { ($0.code, $0) }, uniquingKeysWith: { a, _ in a })
        let allCodes = Set(countries.map(\.code)).union(counts.keys).union(data.regions.flatMap(\.countries))
        var nodes: [String: CountryNode] = [:]
        for code in allCodes {
            let children = data.subdivisions.filter { $0.country == code }.map { SubdivisionNode(code: $0.code, name: $0.name, count: subs[$0.code]?.count ?? 0) }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            nodes[code] = CountryNode(code: code, name: countryInfo[code]?.name ?? code, flag: countryInfo[code]?.flag ?? "", count: counts[code]?.count ?? 0, subdivisions: children)
        }
        let regions = data.regions.map { region in
            let children = region.countries.compactMap { nodes[$0] }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            return RegionNode(code: region.code, name: region.name, count: children.reduce(0) { $0 + $1.count }, countries: children)
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return DirectoryIndex(regions: regions, international: CountryNode(code: "", name: "International", flag: "", count: internationalIDs.count, subdivisions: []), countriesByCode: nodes)
    }
}
