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

/// The Batman wall: one main news channel per country, laid out as a global macro view.
///
/// How the countries are chosen: the world is split into regions, and each region contributes
/// (1) its economically dominant countries — the largest economies, dominant currencies or financial
/// hubs of that region — plus (2) politically volatile countries whose news moves markets.
/// The first `coreCount` countries are always on the wall, in this order; screens that fit more
/// tiles (up to `BatmanLayout.maxTiles`) add the big-screen extras in rank order.
///
/// How the channel is chosen: each country's main domestic news channel when its live feed shows a
/// full picture (not boxed in by text panels, not a placeholder card) and starts reliably; otherwise
/// the country's English-language international channel. Every listed feed was checked by playing it
/// three times, looking at frames from each, and playing it on the wall itself. The channels after the first are that country's
/// fallbacks, used in order when the first one does not answer.
public enum BatmanLineup {
    /// Countries always on the wall (a 1800 x 1169 pt screen fits exactly these 20 tiles).
    public static let coreCount = 20
    public static let countries: [(name: String, channels: [(id: String, language: String)])] = [
        // Americas
        ("United States", [("CNNInternational.us@NorthAmerica", "en"), ("CNNInternational.us@Europe", "en"), ("NBCNewsNOW.us@SD", "en"), ("CBSNews247.us@SD", "en")]),        // largest economy, the dollar
        ("Mexico", [("MilenioTelevision.mx@SD", "es"), ("Canal44.mx@SD", "es")]),                                 // second-largest economy in Latin America
        ("Brazil", [("RecordNews.br@SD", "pt")]),                                      // largest economy in Latin America
        // Europe
        ("United Kingdom", [("BBCNews.uk@NorthAmerica", "en"), ("SkyNews.ie@SD", "en")]), // London, global financial center
        ("France", [("France24.fr@English", "en"), ("France24.fr@French", "fr"), ("Franceinfo.fr@SD", "fr"), ("BFMTV.fr@SD", "fr")]), // euro-area core
        ("Germany", [("tagesschau24.de@SD", "de"), ("DW.de@English", "en")]),               // largest economy in Europe
        ("Russia", [("RT.ru@HD", "en"), ("RT.ru@SD", "en"), ("360News.ru@SD", "ru")]),                                                                        // war, energy and sanctions
        ("Ukraine", [("Channel24.ua@SD", "uk")]),            // active war, market-moving
        // Middle East
        ("Qatar", [("AlJazeera.qa@Arabic", "ar"), ("AlJazeera.qa@English", "en"), ("AlJazeeraMubasher.qa@SD", "ar")]), // gas exporter, regional mediator
        ("Saudi Arabia", [("AlEkhbariya.sa@SD", "ar"), ("AlHadath.sa@SD", "ar"), ("Alarabiya.ae@SD", "ar")]),   // largest Gulf economy, oil
        ("Israel", [("i24NEWSEnglishWorld.il@SD", "en"), ("Kan11.il@SD", "he")]),     // tech hub, active conflict
        ("Turkey", [("TRTHaber.tr@SD", "tr"), ("NTV.tr@SD", "tr")]),                   // bridge between Europe and Asia
        ("Iran", [("PressTV.ir@SD", "en")]),                                              // oil, sanctions, regional conflict
        // Africa
        ("South Africa", [("LN24SA.za@SD", "en"), ("SABCNews.za@SD", "en")]),                                    // most developed economy in Africa
        ("Egypt", [("AlGhadTV.eg@SD", "ar"), ("MBCMasr.eg@SD", "ar")]),                                          // Suez Canal, largest Arab population
        // Asia and Oceania
        ("China", [("CGTN.cn@SD", "en")]),                                                                       // second-largest economy
        ("Japan", [("NHKWorldJapan.jp@HD", "en"), ("NHKWorldJapan.jp@SD", "en")]),                               // the yen, third-largest economy
        ("India", [("IndiaToday.in@SD", "en"), ("NDTV24x7.in@SD", "en"), ("AajTak.in@HD", "hi")]), // fastest-growing large economy
        ("Singapore", [("CNAInternational.sg@SD", "en"), ("CNA.sg@SD", "en")]),                                  // Southeast Asia's financial hub
        ("Australia", [("ABCNews.au@Sydney", "en")]),                                                            // largest economy in Oceania
        // Big-screen extras, in rank order
        ("South Korea", [("ArirangTV.kr@HD", "en")]),
        ("Nigeria", [("NewsCentral.ng@SD", "en"), ("LN247.ng@SD", "en")]),               // none plays reliably today; skipped when it does not answer
        ("Indonesia", [("CNNIndonesia.id@SD", "id")]),
        ("Spain", [("24Horas.es@SD", "es")]),
        ("Kenya", [("K24.ke@SD", "en")]),
        ("Italy", [("RaiNews24.it@HD", "it"), ("TGCom24.it@SD", "it")])
    ]
    /// Wall order: one slot per country (the `region` of an entry is its country).
    public static let regions: [String] = countries.map(\.name)
    public static let coreCountries: [String] = Array(regions.prefix(coreCount))
    public static let extraCountries: [String] = Array(regions.dropFirst(coreCount))
    public static let defaultEntries: [BatmanLineupEntry] = countries.flatMap { country in
        country.channels.map { BatmanLineupEntry(id: $0.id, region: country.name, language: $0.language) }
    }

    public static func sameChannel(_ a: String, _ b: String) -> Bool {
        a.split(separator: "@", maxSplits: 1, omittingEmptySubsequences: false).first == b.split(separator: "@", maxSplits: 1, omittingEmptySubsequences: false).first
    }

    /// Session replacements: the slot's own country first, then countries not yet on the wall (in wall order,
    /// so spare big-screen countries come next), then second channels of countries already shown.
    /// Exclude every variant of occupied channels, but only the failed listings.
    public static func replacementEntries(region: String, excluding: [String], failed: Set<String> = []) -> [BatmanLineupEntry] {
        func isExcluded(_ entry: BatmanLineupEntry) -> Bool { excluding.contains { sameChannel($0, entry.id) } }
        let shown = Set(defaultEntries.filter(isExcluded).map(\.region))
        let others = defaultEntries.filter { $0.region != region }
        let ordered = defaultEntries.filter { $0.region == region }
            + others.filter { !shown.contains($0.region) } + others.filter { shown.contains($0.region) }
        return ordered.filter { !failed.contains($0.id) && !isExcluded($0) }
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
            validOverrides[index] = id
            used.insert(key(id))
        }
        let picked = used
        let grouped = regions.map { region in entries.filter { $0.region == region } }
        var positions = Array(repeating: 0, count: regions.count)
        var regionIndex = 0
        var slots: [BatmanSlot] = []
        while slots.count < count {
            let index = slots.count
            if let id = validOverrides[index] {
                let language = entries.first(where: { $0.id == id })?.language ?? languageFor(id) ?? ""
                slots.append(BatmanSlot(index: index, id: id, region: regionFor(id) ?? "Custom", language: language, isOverride: true))
                regionIndex = (regionIndex + 1) % regions.count
                continue
            }
            var found: BatmanLineupEntry?
            func take(from current: Int) {
                while found == nil, positions[current] < grouped[current].count {
                    let entry = grouped[current][positions[current]]
                    positions[current] += 1
                    if used.contains(key(entry.id)) { continue }
                    if !isPlayable(entry.id) { skipped.append(entry.id); continue }
                    found = entry
                    used.insert(key(entry.id))
                }
            }
            for _ in regions.indices where found == nil {
                let current = regionIndex
                regionIndex = (regionIndex + 1) % regions.count
                take(from: current)
                // The country's only channel was picked for another tile: a spare country fills this one, so nobody moves up.
                if found == nil, grouped[current].contains(where: { picked.contains(key($0.id)) }) {
                    for spare in regions.indices.dropFirst(count) { take(from: spare) }
                }
            }
            guard let entry = found else { break }
            slots.append(BatmanSlot(index: index, id: entry.id, region: entry.region, language: entry.language, isOverride: false))
        }
        return (slots, skipped)
    }

    /// A later pass on a running wall: tiles keep what they show (`shown`), `overrides` win over that, and only the
    /// tiles left empty get a channel: their own country first, then countries not yet on the wall.
    public static func refill(count: Int, shown: [Int: String], overrides: [Int: String] = [:],
                              isPlayable: (String) -> Bool, regionFor: (String) -> String? = { _ in nil },
                              languageFor: (String) -> String? = { _ in nil }) -> (slots: [BatmanSlot], skipped: [String]) {
        var ids: [Int: String] = [:]
        for source in [overrides, shown] {
            for (index, id) in source.sorted(by: { $0.key < $1.key }) where (0..<max(0, count)).contains(index) && ids[index] == nil
                && !ids.values.contains(where: { sameChannel($0, id) }) { ids[index] = id }
        }
        var skipped: [String] = []
        for index in 0..<max(0, count) where ids[index] == nil {
            // On a wall that moved up at the opening, a tile's own country may already be on another tile (his picks do not count).
            let home = regions[index % regions.count]
            let homeShown = ids.contains { overrides[$0.key] != $0.value && regionFor($0.value) == home }
            for entry in replacementEntries(region: homeShown ? "" : home, excluding: Array(ids.values)) {
                if isPlayable(entry.id) { ids[index] = entry.id; break }
                if !skipped.contains(entry.id) { skipped.append(entry.id) }
            }
        }
        let slots = ids.sorted { $0.key < $1.key }.map { index, id in
            let entry = defaultEntries.first { $0.id == id }
            return BatmanSlot(index: index, id: id, region: regionFor(id) ?? entry?.region ?? "Custom",
                              language: entry?.language ?? languageFor(id) ?? "", isOverride: overrides[index] == id)
        }
        return (slots, skipped)
    }
}
