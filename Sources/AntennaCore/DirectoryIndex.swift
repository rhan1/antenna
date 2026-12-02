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
        var countryInfo: [String: CatalogCountry] = [:]
        var allCodes = Set<String>()
        for country in countries {
            if countryInfo[country.code] == nil { countryInfo[country.code] = country }
            allCodes.insert(country.code)
        }
        for code in counts.keys { allCodes.insert(code) }
        for region in data.regions { for code in region.countries { allCodes.insert(code) } }
        var nodes: [String: CountryNode] = [:]
        for code in allCodes {
            var children: [SubdivisionNode] = []
            for subdivision in data.subdivisions where subdivision.country == code {
                children.append(SubdivisionNode(code: subdivision.code, name: subdivision.name, count: subs[subdivision.code]?.count ?? 0))
            }
            children.sort { (a: SubdivisionNode, b: SubdivisionNode) -> Bool in a.name.localizedStandardCompare(b.name) == .orderedAscending }
            nodes[code] = CountryNode(code: code, name: countryInfo[code]?.name ?? code, flag: countryInfo[code]?.flag ?? "", count: counts[code]?.count ?? 0, subdivisions: children)
        }
        var regions: [RegionNode] = []
        for region in data.regions {
            var children: [CountryNode] = []
            var total = 0
            for code in region.countries {
                if let node = nodes[code] { children.append(node); total += node.count }
            }
            children.sort { (a: CountryNode, b: CountryNode) -> Bool in a.name.localizedStandardCompare(b.name) == .orderedAscending }
            regions.append(RegionNode(code: region.code, name: region.name, count: total, countries: children))
        }
        regions.sort { (a: RegionNode, b: RegionNode) -> Bool in a.name.localizedStandardCompare(b.name) == .orderedAscending }
        return DirectoryIndex(regions: regions, international: CountryNode(code: "", name: "International", flag: "", count: internationalIDs.count, subdivisions: []), countriesByCode: nodes)
    }
}
