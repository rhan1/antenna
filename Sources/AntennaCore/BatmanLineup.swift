import Foundation

public struct BatmanLineupEntry: Equatable, Hashable, Sendable {
    public let id: String
    public let region: String
    public let language: String
    public init(id: String, region: String, language: String) {
        self.id = id
        self.region = region
        self.language = language
    }
}

public struct BatmanSlot: Equatable, Sendable {
    public let index: Int
    public let id: String
    public let region: String
    public let language: String
    public let isOverride: Bool
    public init(index: Int, id: String, region: String, language: String, isOverride: Bool) {
        self.index = index; self.id = id; self.region = region; self.language = language; self.isOverride = isOverride
    }
}

public enum BatmanLineup {
    public static let regions = ["United States", "United Kingdom", "France", "Middle East", "Africa", "Germany", "Europe", "East Asia", "India", "Southeast Asia", "Canada", "Oceania", "Latin America", "Turkey"]
    public static let defaultEntries: [BatmanLineupEntry] = {
        let groups: [[(String, String)]] = [
            [("CNN.us@SD", "en"), ("ABCNewsLive1.us@SD", "en"), ("CBSNews247.us@SD", "en"), ("NBCNewsNOW.us@SD", "en"), ("FoxNewsChannel.us@SD", "en"), ("BloombergTV.us@US", "en"), ("LiveNOWfromFOX.us@SD", "en"), ("NewsmaxTV.us@SD", "en")],
            [("BBCNews.uk@NorthAmerica", "en"), ("BBCNews.uk@UKHD", "en"), ("SkyNews.ie@SD", "en"), ("GBNews.uk@SD", "en")],
            [("France24.fr@English", "en"), ("France24.fr@French", "fr"), ("Franceinfo.fr@SD", "fr"), ("LCI.fr@SD", "fr"), ("TV5MondeInfo.fr@SD", "fr")],
            [("AlJazeera.qa@English", "en"), ("AlJazeera.qa@Arabic", "ar"), ("Alarabiya.ae@SD", "ar"), ("AlArabiyaEnglish.sa@SD", "en"), ("i24NEWSEnglishWorld.il@SD", "en"), ("SkyNewsArabia.ae@HD", "ar"), ("AlHadath.sa@SD", "ar")],
            [("AfricanewsEnglish.fr@SD", "en"), ("SABCNews.za@SD", "en"), ("ChannelsTV.ng@SD", "en"), ("AfricanewsFrench.fr@SD", "fr"), ("Africa24English.fr@SD", "en")],
            [("DW.de@English", "en"), ("tagesschau24.de@SD", "de")],
            [("EuronewsEnglish.fr@SD", "en"), ("EuronewsEnglish.fr@HD", "en"), ("TVPWorld.pl@SD", "en"), ("RaiNews24.it@HD", "it")],
            [("NHKWorldJapan.jp@HD", "en"), ("NHKWorldJapan.jp@SD", "en"), ("CGTN.cn@SD", "en"), ("ArirangTV.kr@HD", "en"), ("ArirangTV.kr@SD", "en"), ("KBSWorld.kr@SD", "ko"), ("TaiwanPlusTV.tw@SD", "en")],
            [("WION.in@SD", "en"), ("NDTV24x7.in@SD", "en"), ("IndiaToday.in@SD", "en")],
            [("CNA.sg@SD", "en"), ("CNAInternational.sg@SD", "en")],
            [("CBCNewsNetwork.ca@SD", "en")],
            [("ABCNews.au@Sydney", "en"), ("SkyNewsExtra1.au@SD", "en")],
            [("CNNenEspanol.us@SD", "es"), ("Telesur.ve@SD", "es"), ("Telesur.ve@English", "en"), ("MilenioTelevision.mx@SD", "es"), ("CNNBrasil.br@SD", "pt")],
            [("TRTWorld.tr@HD", "en"), ("TRTWorld.tr@SD", "en")]
        ]
        return zip(regions, groups).flatMap { region, entries in
            entries.map { BatmanLineupEntry(id: $0.0, region: region, language: $0.1) }
        }
    }()

    public static func sameChannel(_ a: String, _ b: String) -> Bool {
        a.split(separator: "@", maxSplits: 1, omittingEmptySubsequences: false).first == b.split(separator: "@", maxSplits: 1, omittingEmptySubsequences: false).first
    }

    /// Session replacements prefer the slot's region and never repeat an occupied/exhausted channel variant.
    public static func replacementEntries(region: String, excluding: [String]) -> [BatmanLineupEntry] {
        let ordered = defaultEntries.filter { $0.region == region } + defaultEntries.filter { $0.region != region }
        return ordered.filter { entry in !excluding.contains { sameChannel($0, entry.id) } }
    }

    public static func resolve(count: Int, entries: [BatmanLineupEntry] = defaultEntries, overrides: [Int: String] = [:],
                               isPlayable: (String) -> Bool, regionFor: (String) -> String? = { _ in nil },
                               languageFor: (String) -> String? = { _ in nil }) -> (slots: [BatmanSlot], skipped: [String]) {
        guard count > 0 else { return ([], []) }
        var skipped: [String] = []
        var validOverrides: [Int: String] = [:]
        var used = Set<String>()
        func key(_ id: String) -> String { String(id.split(separator: "@", maxSplits: 1, omittingEmptySubsequences: false)[0]) }
        for index in overrides.keys.sorted() where index >= 0 && index < count {
            guard let id = overrides[index], !used.contains(key(id)) else { continue }
            if isPlayable(id) { validOverrides[index] = id; used.insert(key(id)) }
            else { skipped.append(id) }
        }
        let grouped = regions.map { region in entries.filter { $0.region == region } }
        var positions = Array(repeating: 0, count: regions.count)
        var regionIndex = 0
        var slots: [BatmanSlot] = []
        while slots.count < count {
            let index = slots.count
            if let id = validOverrides[index] {
                let language = entries.first(where: { $0.id == id })?.language ?? languageFor(id) ?? ""
                slots.append(BatmanSlot(index: index, id: id, region: regionFor(id) ?? "Custom", language: language, isOverride: true))
                continue
            }
            var found: BatmanLineupEntry?
            for _ in regions.indices {
                let current = regionIndex
                regionIndex = (regionIndex + 1) % regions.count
                while positions[current] < grouped[current].count {
                    let entry = grouped[current][positions[current]]
                    positions[current] += 1
                    if used.contains(key(entry.id)) { continue }
                    if !isPlayable(entry.id) { skipped.append(entry.id); continue }
                    found = entry
                    used.insert(key(entry.id))
                    break
                }
                if found != nil { break }
            }
            guard let entry = found else { break }
            slots.append(BatmanSlot(index: index, id: entry.id, region: entry.region, language: entry.language, isOverride: false))
        }
        return (slots, skipped)
    }
}
