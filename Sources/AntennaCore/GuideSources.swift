import Foundation

/// Metadata for one public XMLTV guide feed enumerated by `scripts/build-guide-map.py`.
public struct GuideSourceDescriptor: Codable, Hashable, Sendable {
    public let code: String
    public let host: String
    public let provider: String
    public let country: String?
    public let url: URL

    public init(code: String, host: String, provider: String, country: String?, url: URL) {
        self.code = code
        self.host = host
        self.provider = provider
        self.country = country
        self.url = url
    }
}

/// Complete registry of verified public XMLTV sources across `i.mjh.nz` and `open-epg.com`.
///
/// Preserves the six legacy source codes (`SU`, `SG`, `PU`, `PG`, `XG`, `O`) alongside every
/// provider and country file enumerated by `scripts/build-guide-map.py`.
public enum GuideSources {
    public static let all: [GuideSourceDescriptor] = [
        GuideSourceDescriptor(code: "SG", host: "i.mjh.nz", provider: "Catalog directory", country: "UK", url: URL(string: "https://iptv-org.github.io/api/guides.json#directory-gb")!),
        GuideSourceDescriptor(code: "SU", host: "i.mjh.nz", provider: "Catalog directory", country: "US", url: URL(string: "https://iptv-org.github.io/api/guides.json#directory-us")!),
        GuideSourceDescriptor(code: "imjh-samsungtv\u{0070}lus-at", host: "i.mjh.nz", provider: "Catalog directory", country: "AT", url: URL(string: "https://iptv-org.github.io/api/guides.json#directory-at")!),
        GuideSourceDescriptor(code: "imjh-samsungtv\u{0070}lus-ca", host: "i.mjh.nz", provider: "Catalog directory", country: "CA", url: URL(string: "https://iptv-org.github.io/api/guides.json#directory-ca")!),
        GuideSourceDescriptor(code: "imjh-samsungtv\u{0070}lus-ch", host: "i.mjh.nz", provider: "Catalog directory", country: "CH", url: URL(string: "https://iptv-org.github.io/api/guides.json#directory-ch")!),
        GuideSourceDescriptor(code: "imjh-samsungtv\u{0070}lus-de", host: "i.mjh.nz", provider: "Catalog directory", country: "DE", url: URL(string: "https://iptv-org.github.io/api/guides.json#directory-de")!),
        GuideSourceDescriptor(code: "imjh-samsungtv\u{0070}lus-es", host: "i.mjh.nz", provider: "Catalog directory", country: "ES", url: URL(string: "https://iptv-org.github.io/api/guides.json#directory-es")!),
        GuideSourceDescriptor(code: "imjh-samsungtv\u{0070}lus-fr", host: "i.mjh.nz", provider: "Catalog directory", country: "FR", url: URL(string: "https://iptv-org.github.io/api/guides.json#directory-fr")!),
        GuideSourceDescriptor(code: "imjh-samsungtv\u{0070}lus-in", host: "i.mjh.nz", provider: "Catalog directory", country: "IN", url: URL(string: "https://iptv-org.github.io/api/guides.json#directory-in")!),
        GuideSourceDescriptor(code: "imjh-samsungtv\u{0070}lus-it", host: "i.mjh.nz", provider: "Catalog directory", country: "IT", url: URL(string: "https://iptv-org.github.io/api/guides.json#directory-it")!),
        GuideSourceDescriptor(code: "imjh-samsungtv\u{0070}lus-kr", host: "i.mjh.nz", provider: "Catalog directory", country: "KR", url: URL(string: "https://iptv-org.github.io/api/guides.json#directory-kr")!),
        GuideSourceDescriptor(code: "PG", host: "i.mjh.nz", provider: "PlutoTV", country: "UK", url: URL(string: "https://i.mjh.nz/PlutoTV/gb.xml.gz")!),
        GuideSourceDescriptor(code: "PU", host: "i.mjh.nz", provider: "PlutoTV", country: "US", url: URL(string: "https://i.mjh.nz/PlutoTV/us.xml.gz")!),
        GuideSourceDescriptor(code: "imjh-plutotv-ar", host: "i.mjh.nz", provider: "PlutoTV", country: "AR", url: URL(string: "https://i.mjh.nz/PlutoTV/ar.xml.gz")!),
        GuideSourceDescriptor(code: "imjh-plutotv-br", host: "i.mjh.nz", provider: "PlutoTV", country: "BR", url: URL(string: "https://i.mjh.nz/PlutoTV/br.xml.gz")!),
        GuideSourceDescriptor(code: "imjh-plutotv-ca", host: "i.mjh.nz", provider: "PlutoTV", country: "CA", url: URL(string: "https://i.mjh.nz/PlutoTV/ca.xml.gz")!),
        GuideSourceDescriptor(code: "imjh-plutotv-cl", host: "i.mjh.nz", provider: "PlutoTV", country: "CL", url: URL(string: "https://i.mjh.nz/PlutoTV/cl.xml.gz")!),
        GuideSourceDescriptor(code: "imjh-plutotv-de", host: "i.mjh.nz", provider: "PlutoTV", country: "DE", url: URL(string: "https://i.mjh.nz/PlutoTV/de.xml.gz")!),
        GuideSourceDescriptor(code: "imjh-plutotv-dk", host: "i.mjh.nz", provider: "PlutoTV", country: "DK", url: URL(string: "https://i.mjh.nz/PlutoTV/dk.xml.gz")!),
        GuideSourceDescriptor(code: "imjh-plutotv-es", host: "i.mjh.nz", provider: "PlutoTV", country: "ES", url: URL(string: "https://i.mjh.nz/PlutoTV/es.xml.gz")!),
        GuideSourceDescriptor(code: "imjh-plutotv-fr", host: "i.mjh.nz", provider: "PlutoTV", country: "FR", url: URL(string: "https://i.mjh.nz/PlutoTV/fr.xml.gz")!),
        GuideSourceDescriptor(code: "imjh-plutotv-it", host: "i.mjh.nz", provider: "PlutoTV", country: "IT", url: URL(string: "https://i.mjh.nz/PlutoTV/it.xml.gz")!),
        GuideSourceDescriptor(code: "imjh-plutotv-mx", host: "i.mjh.nz", provider: "PlutoTV", country: "MX", url: URL(string: "https://i.mjh.nz/PlutoTV/mx.xml.gz")!),
        GuideSourceDescriptor(code: "imjh-plutotv-no", host: "i.mjh.nz", provider: "PlutoTV", country: "NO", url: URL(string: "https://i.mjh.nz/PlutoTV/no.xml.gz")!),
        GuideSourceDescriptor(code: "imjh-plutotv-se", host: "i.mjh.nz", provider: "PlutoTV", country: "SE", url: URL(string: "https://i.mjh.nz/PlutoTV/se.xml.gz")!),
        GuideSourceDescriptor(code: "imjh-roku", host: "i.mjh.nz", provider: "Roku", country: "US", url: URL(string: "https://i.mjh.nz/Roku/all.xml.gz")!),
        GuideSourceDescriptor(code: "imjh-pbs", host: "i.mjh.nz", provider: "PBS", country: "US", url: URL(string: "https://i.mjh.nz/PBS/all.xml.gz")!),
        GuideSourceDescriptor(code: "imjh-au-adelaide", host: "i.mjh.nz", provider: "au", country: "AU", url: URL(string: "https://i.mjh.nz/au/Adelaide/epg.xml.gz")!),
        GuideSourceDescriptor(code: "imjh-au-all", host: "i.mjh.nz", provider: "au", country: "AU", url: URL(string: "https://i.mjh.nz/au/all/epg.xml.gz")!),
        GuideSourceDescriptor(code: "imjh-au-brisbane", host: "i.mjh.nz", provider: "au", country: "AU", url: URL(string: "https://i.mjh.nz/au/Brisbane/epg.xml.gz")!),
        GuideSourceDescriptor(code: "imjh-au-canberra", host: "i.mjh.nz", provider: "au", country: "AU", url: URL(string: "https://i.mjh.nz/au/Canberra/epg.xml.gz")!),
        GuideSourceDescriptor(code: "imjh-au-darwin", host: "i.mjh.nz", provider: "au", country: "AU", url: URL(string: "https://i.mjh.nz/au/Darwin/epg.xml.gz")!),
        GuideSourceDescriptor(code: "imjh-au-hobart", host: "i.mjh.nz", provider: "au", country: "AU", url: URL(string: "https://i.mjh.nz/au/Hobart/epg.xml.gz")!),
        GuideSourceDescriptor(code: "imjh-au-melbourne", host: "i.mjh.nz", provider: "au", country: "AU", url: URL(string: "https://i.mjh.nz/au/Melbourne/epg.xml.gz")!),
        GuideSourceDescriptor(code: "imjh-au-perth", host: "i.mjh.nz", provider: "au", country: "AU", url: URL(string: "https://i.mjh.nz/au/Perth/epg.xml.gz")!),
        GuideSourceDescriptor(code: "imjh-au-sydney", host: "i.mjh.nz", provider: "au", country: "AU", url: URL(string: "https://i.mjh.nz/au/Sydney/epg.xml.gz")!),
        GuideSourceDescriptor(code: "imjh-dstv-za", host: "i.mjh.nz", provider: "DStv", country: "ZA", url: URL(string: "https://i.mjh.nz/DStv/za.xml.gz")!),
        GuideSourceDescriptor(code: "imjh-nz", host: "i.mjh.nz", provider: "nz", country: "NZ", url: URL(string: "https://i.mjh.nz/nz/epg.xml.gz")!),
        GuideSourceDescriptor(code: "imjh-hgtv-go", host: "i.mjh.nz", provider: "hgtv_go", country: "US", url: URL(string: "https://i.mjh.nz/hgtv_go/epg.xml.gz")!),
        GuideSourceDescriptor(code: "imjh-metv", host: "i.mjh.nz", provider: "MeTV", country: "US", url: URL(string: "https://i.mjh.nz/MeTV/epg.xml.gz")!),
        GuideSourceDescriptor(code: "imjh-skysportnow", host: "i.mjh.nz", provider: "SkySportNow", country: "NZ", url: URL(string: "https://i.mjh.nz/SkySportNow/epg.xml.gz")!),
        GuideSourceDescriptor(code: "imjh-skygo", host: "i.mjh.nz", provider: "SkyGo", country: "NZ", url: URL(string: "https://i.mjh.nz/SkyGo/epg.xml.gz")!),
        GuideSourceDescriptor(code: "imjh-kayo", host: "i.mjh.nz", provider: "Kayo", country: "AU", url: URL(string: "https://i.mjh.nz/Kayo/epg.xml.gz")!),
        GuideSourceDescriptor(code: "imjh-binge", host: "i.mjh.nz", provider: "Binge", country: "AU", url: URL(string: "https://i.mjh.nz/Binge/epg.xml.gz")!),
        GuideSourceDescriptor(code: "imjh-foxtel", host: "i.mjh.nz", provider: "Foxtel", country: "AU", url: URL(string: "https://i.mjh.nz/Foxtel/epg.xml.gz")!),
        GuideSourceDescriptor(code: "imjh-singtel", host: "i.mjh.nz", provider: "Singtel", country: "SG", url: URL(string: "https://i.mjh.nz/Singtel/epg.xml.gz")!),
        GuideSourceDescriptor(code: "XG", host: "i.mjh.nz", provider: "Plex", country: "UK", url: URL(string: "https://i.mjh.nz/Plex/gb.xml.gz")!),
        GuideSourceDescriptor(code: "imjh-plex-au", host: "i.mjh.nz", provider: "Plex", country: "AU", url: URL(string: "https://i.mjh.nz/Plex/au.xml.gz")!),
        GuideSourceDescriptor(code: "imjh-plex-ca", host: "i.mjh.nz", provider: "Plex", country: "CA", url: URL(string: "https://i.mjh.nz/Plex/ca.xml.gz")!),
        GuideSourceDescriptor(code: "imjh-plex-es", host: "i.mjh.nz", provider: "Plex", country: "ES", url: URL(string: "https://i.mjh.nz/Plex/es.xml.gz")!),
        GuideSourceDescriptor(code: "imjh-plex-fr", host: "i.mjh.nz", provider: "Plex", country: "FR", url: URL(string: "https://i.mjh.nz/Plex/fr.xml.gz")!),
        GuideSourceDescriptor(code: "imjh-plex-mx", host: "i.mjh.nz", provider: "Plex", country: "MX", url: URL(string: "https://i.mjh.nz/Plex/mx.xml.gz")!),
        GuideSourceDescriptor(code: "imjh-plex-nz", host: "i.mjh.nz", provider: "Plex", country: "NZ", url: URL(string: "https://i.mjh.nz/Plex/nz.xml.gz")!),
        GuideSourceDescriptor(code: "imjh-plex-us", host: "i.mjh.nz", provider: "Plex", country: "US", url: URL(string: "https://i.mjh.nz/Plex/us.xml.gz")!),
        GuideSourceDescriptor(code: "O", host: "open-epg.com", provider: "Open-EPG", country: "UK", url: URL(string: "https://www.open-epg.com/files/unitedkingdom.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-albania", host: "open-epg.com", provider: "Open-EPG", country: "AL", url: URL(string: "https://www.open-epg.com/files/albania.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-argentina", host: "open-epg.com", provider: "Open-EPG", country: "AR", url: URL(string: "https://www.open-epg.com/files/argentina.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-australia", host: "open-epg.com", provider: "Open-EPG", country: "AU", url: URL(string: "https://www.open-epg.com/files/australia.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-austria", host: "open-epg.com", provider: "Open-EPG", country: "AT", url: URL(string: "https://www.open-epg.com/files/austria.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-barbados", host: "open-epg.com", provider: "Open-EPG", country: "BB", url: URL(string: "https://www.open-epg.com/files/barbados.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-belgium", host: "open-epg.com", provider: "Open-EPG", country: "BE", url: URL(string: "https://www.open-epg.com/files/belgium.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-bolivia", host: "open-epg.com", provider: "Open-EPG", country: "BO", url: URL(string: "https://www.open-epg.com/files/bolivia.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-bosnia", host: "open-epg.com", provider: "Open-EPG", country: "BA", url: URL(string: "https://www.open-epg.com/files/bosnia.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-brazil", host: "open-epg.com", provider: "Open-EPG", country: "BR", url: URL(string: "https://www.open-epg.com/files/brazil.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-bulgaria", host: "open-epg.com", provider: "Open-EPG", country: "BG", url: URL(string: "https://www.open-epg.com/files/bulgaria.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-canada", host: "open-epg.com", provider: "Open-EPG", country: "CA", url: URL(string: "https://www.open-epg.com/files/canada.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-chile", host: "open-epg.com", provider: "Open-EPG", country: "CL", url: URL(string: "https://www.open-epg.com/files/chile.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-china", host: "open-epg.com", provider: "Open-EPG", country: "CN", url: URL(string: "https://www.open-epg.com/files/china.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-colombia", host: "open-epg.com", provider: "Open-EPG", country: "CO", url: URL(string: "https://www.open-epg.com/files/colombia.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-costarica", host: "open-epg.com", provider: "Open-EPG", country: "CR", url: URL(string: "https://www.open-epg.com/files/costarica.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-croatia", host: "open-epg.com", provider: "Open-EPG", country: "HR", url: URL(string: "https://www.open-epg.com/files/croatia.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-cyprus", host: "open-epg.com", provider: "Open-EPG", country: "CY", url: URL(string: "https://www.open-epg.com/files/cyprus.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-czech", host: "open-epg.com", provider: "Open-EPG", country: "CZ", url: URL(string: "https://www.open-epg.com/files/czech.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-denmark", host: "open-epg.com", provider: "Open-EPG", country: "DK", url: URL(string: "https://www.open-epg.com/files/denmark.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-dominican", host: "open-epg.com", provider: "Open-EPG", country: "DO", url: URL(string: "https://www.open-epg.com/files/dominican.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-ecuador", host: "open-epg.com", provider: "Open-EPG", country: "EC", url: URL(string: "https://www.open-epg.com/files/ecuador.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-egypt", host: "open-epg.com", provider: "Open-EPG", country: "EG", url: URL(string: "https://www.open-epg.com/files/egypt.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-elsalvador", host: "open-epg.com", provider: "Open-EPG", country: "SV", url: URL(string: "https://www.open-epg.com/files/elsalvador.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-estonia", host: "open-epg.com", provider: "Open-EPG", country: "EE", url: URL(string: "https://www.open-epg.com/files/estonia.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-finland", host: "open-epg.com", provider: "Open-EPG", country: "FI", url: URL(string: "https://www.open-epg.com/files/finland.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-france", host: "open-epg.com", provider: "Open-EPG", country: "FR", url: URL(string: "https://www.open-epg.com/files/france.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-georgia", host: "open-epg.com", provider: "Open-EPG", country: "GE", url: URL(string: "https://www.open-epg.com/files/georgia.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-germany", host: "open-epg.com", provider: "Open-EPG", country: "DE", url: URL(string: "https://www.open-epg.com/files/germany.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-ghana", host: "open-epg.com", provider: "Open-EPG", country: "GH", url: URL(string: "https://www.open-epg.com/files/ghana.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-greece", host: "open-epg.com", provider: "Open-EPG", country: "GR", url: URL(string: "https://www.open-epg.com/files/greece.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-guatemala", host: "open-epg.com", provider: "Open-EPG", country: "GT", url: URL(string: "https://www.open-epg.com/files/guatemala.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-honduras", host: "open-epg.com", provider: "Open-EPG", country: "HN", url: URL(string: "https://www.open-epg.com/files/honduras.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-hongkong", host: "open-epg.com", provider: "Open-EPG", country: "HK", url: URL(string: "https://www.open-epg.com/files/hongkong.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-hungary", host: "open-epg.com", provider: "Open-EPG", country: "HU", url: URL(string: "https://www.open-epg.com/files/hungary.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-iceland", host: "open-epg.com", provider: "Open-EPG", country: "IS", url: URL(string: "https://www.open-epg.com/files/iceland.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-india", host: "open-epg.com", provider: "Open-EPG", country: "IN", url: URL(string: "https://www.open-epg.com/files/india.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-indonesia", host: "open-epg.com", provider: "Open-EPG", country: "ID", url: URL(string: "https://www.open-epg.com/files/indonesia.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-ireland", host: "open-epg.com", provider: "Open-EPG", country: "IE", url: URL(string: "https://www.open-epg.com/files/ireland.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-israel", host: "open-epg.com", provider: "Open-EPG", country: "IL", url: URL(string: "https://www.open-epg.com/files/israel.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-italy", host: "open-epg.com", provider: "Open-EPG", country: "IT", url: URL(string: "https://www.open-epg.com/files/italy.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-ivorycoast", host: "open-epg.com", provider: "Open-EPG", country: "CI", url: URL(string: "https://www.open-epg.com/files/ivorycoast.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-jamaica", host: "open-epg.com", provider: "Open-EPG", country: "JM", url: URL(string: "https://www.open-epg.com/files/jamaica.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-japan", host: "open-epg.com", provider: "Open-EPG", country: "JP", url: URL(string: "https://www.open-epg.com/files/japan.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-kenya", host: "open-epg.com", provider: "Open-EPG", country: "KE", url: URL(string: "https://www.open-epg.com/files/kenya.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-korea", host: "open-epg.com", provider: "Open-EPG", country: "KR", url: URL(string: "https://www.open-epg.com/files/korea.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-latvia", host: "open-epg.com", provider: "Open-EPG", country: "LV", url: URL(string: "https://www.open-epg.com/files/latvia.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-lithuania", host: "open-epg.com", provider: "Open-EPG", country: "LT", url: URL(string: "https://www.open-epg.com/files/lithuania.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-luxembourg", host: "open-epg.com", provider: "Open-EPG", country: "LU", url: URL(string: "https://www.open-epg.com/files/luxembourg.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-macau", host: "open-epg.com", provider: "Open-EPG", country: "MO", url: URL(string: "https://www.open-epg.com/files/macau.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-macedonia", host: "open-epg.com", provider: "Open-EPG", country: "MK", url: URL(string: "https://www.open-epg.com/files/macedonia.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-madagascar", host: "open-epg.com", provider: "Open-EPG", country: "MG", url: URL(string: "https://www.open-epg.com/files/madagascar.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-malawi", host: "open-epg.com", provider: "Open-EPG", country: "MW", url: URL(string: "https://www.open-epg.com/files/malawi.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-malaysia", host: "open-epg.com", provider: "Open-EPG", country: "MY", url: URL(string: "https://www.open-epg.com/files/malaysia.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-malta", host: "open-epg.com", provider: "Open-EPG", country: "MT", url: URL(string: "https://www.open-epg.com/files/malta.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-mauritius", host: "open-epg.com", provider: "Open-EPG", country: "MU", url: URL(string: "https://www.open-epg.com/files/mauritius.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-mexico", host: "open-epg.com", provider: "Open-EPG", country: "MX", url: URL(string: "https://www.open-epg.com/files/mexico.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-moldova", host: "open-epg.com", provider: "Open-EPG", country: "MD", url: URL(string: "https://www.open-epg.com/files/moldova.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-mongolia", host: "open-epg.com", provider: "Open-EPG", country: "MN", url: URL(string: "https://www.open-epg.com/files/mongolia.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-montenegro", host: "open-epg.com", provider: "Open-EPG", country: "ME", url: URL(string: "https://www.open-epg.com/files/montenegro.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-morocco", host: "open-epg.com", provider: "Open-EPG", country: "MA", url: URL(string: "https://www.open-epg.com/files/morocco.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-mozambique", host: "open-epg.com", provider: "Open-EPG", country: "MZ", url: URL(string: "https://www.open-epg.com/files/mozambique.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-namibia", host: "open-epg.com", provider: "Open-EPG", country: "NA", url: URL(string: "https://www.open-epg.com/files/namibia.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-netherlands", host: "open-epg.com", provider: "Open-EPG", country: "NL", url: URL(string: "https://www.open-epg.com/files/netherlands.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-newcaledonia", host: "open-epg.com", provider: "Open-EPG", country: "NC", url: URL(string: "https://www.open-epg.com/files/newcaledonia.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-newzealand", host: "open-epg.com", provider: "Open-EPG", country: "NZ", url: URL(string: "https://www.open-epg.com/files/newzealand.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-nigeria", host: "open-epg.com", provider: "Open-EPG", country: "NG", url: URL(string: "https://www.open-epg.com/files/nigeria.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-norway", host: "open-epg.com", provider: "Open-EPG", country: "NO", url: URL(string: "https://www.open-epg.com/files/norway.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-pakistan", host: "open-epg.com", provider: "Open-EPG", country: "PK", url: URL(string: "https://www.open-epg.com/files/pakistan.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-palestine", host: "open-epg.com", provider: "Open-EPG", country: "PS", url: URL(string: "https://www.open-epg.com/files/palestine.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-panama", host: "open-epg.com", provider: "Open-EPG", country: "PA", url: URL(string: "https://www.open-epg.com/files/panama.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-paraguay", host: "open-epg.com", provider: "Open-EPG", country: "PY", url: URL(string: "https://www.open-epg.com/files/paraguay.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-peru", host: "open-epg.com", provider: "Open-EPG", country: "PE", url: URL(string: "https://www.open-epg.com/files/peru.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-philippines", host: "open-epg.com", provider: "Open-EPG", country: "PH", url: URL(string: "https://www.open-epg.com/files/philippines.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-poland", host: "open-epg.com", provider: "Open-EPG", country: "PL", url: URL(string: "https://www.open-epg.com/files/poland.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-portugal", host: "open-epg.com", provider: "Open-EPG", country: "PT", url: URL(string: "https://www.open-epg.com/files/portugal.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-puertorico", host: "open-epg.com", provider: "Open-EPG", country: "PR", url: URL(string: "https://www.open-epg.com/files/puertorico.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-qatar", host: "open-epg.com", provider: "Open-EPG", country: "QA", url: URL(string: "https://www.open-epg.com/files/qatar.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-reunion", host: "open-epg.com", provider: "Open-EPG", country: "RE", url: URL(string: "https://www.open-epg.com/files/reunion.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-romania", host: "open-epg.com", provider: "Open-EPG", country: "RO", url: URL(string: "https://www.open-epg.com/files/romania.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-russia", host: "open-epg.com", provider: "Open-EPG", country: "RU", url: URL(string: "https://www.open-epg.com/files/russia.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-saudiarabia", host: "open-epg.com", provider: "Open-EPG", country: "SA", url: URL(string: "https://www.open-epg.com/files/saudiarabia.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-senegal", host: "open-epg.com", provider: "Open-EPG", country: "SN", url: URL(string: "https://www.open-epg.com/files/senegal.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-serbia", host: "open-epg.com", provider: "Open-EPG", country: "RS", url: URL(string: "https://www.open-epg.com/files/serbia.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-singapore", host: "open-epg.com", provider: "Open-EPG", country: "SG", url: URL(string: "https://www.open-epg.com/files/singapore.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-slovakia", host: "open-epg.com", provider: "Open-EPG", country: "SK", url: URL(string: "https://www.open-epg.com/files/slovakia.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-slovenia", host: "open-epg.com", provider: "Open-EPG", country: "SI", url: URL(string: "https://www.open-epg.com/files/slovenia.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-southafrica", host: "open-epg.com", provider: "Open-EPG", country: "ZA", url: URL(string: "https://www.open-epg.com/files/southafrica.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-spain", host: "open-epg.com", provider: "Open-EPG", country: "ES", url: URL(string: "https://www.open-epg.com/files/spain.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-sports1", host: "open-epg.com", provider: "Open-EPG", country: nil, url: URL(string: "https://www.open-epg.com/files/sports1.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-sports4", host: "open-epg.com", provider: "Open-EPG", country: nil, url: URL(string: "https://www.open-epg.com/files/sports4.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-sports5", host: "open-epg.com", provider: "Open-EPG", country: nil, url: URL(string: "https://www.open-epg.com/files/sports5.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-sweden", host: "open-epg.com", provider: "Open-EPG", country: "SE", url: URL(string: "https://www.open-epg.com/files/sweden.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-switzerland", host: "open-epg.com", provider: "Open-EPG", country: "CH", url: URL(string: "https://www.open-epg.com/files/switzerland.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-taiwan", host: "open-epg.com", provider: "Open-EPG", country: "TW", url: URL(string: "https://www.open-epg.com/files/taiwan.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-tanzania", host: "open-epg.com", provider: "Open-EPG", country: "TZ", url: URL(string: "https://www.open-epg.com/files/tanzania.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-thailand", host: "open-epg.com", provider: "Open-EPG", country: "TH", url: URL(string: "https://www.open-epg.com/files/thailand.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-trinidad", host: "open-epg.com", provider: "Open-EPG", country: "TT", url: URL(string: "https://www.open-epg.com/files/trinidad.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-turkey", host: "open-epg.com", provider: "Open-EPG", country: "TR", url: URL(string: "https://www.open-epg.com/files/turkey.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-uae", host: "open-epg.com", provider: "Open-EPG", country: "AE", url: URL(string: "https://www.open-epg.com/files/uae.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-uganda", host: "open-epg.com", provider: "Open-EPG", country: "UG", url: URL(string: "https://www.open-epg.com/files/uganda.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-ukraine", host: "open-epg.com", provider: "Open-EPG", country: "UA", url: URL(string: "https://www.open-epg.com/files/ukraine.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-unitedstates1", host: "open-epg.com", provider: "Open-EPG", country: "US", url: URL(string: "https://www.open-epg.com/files/unitedstates1.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-unitedstates10", host: "open-epg.com", provider: "Open-EPG", country: "US", url: URL(string: "https://www.open-epg.com/files/unitedstates10.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-unitedstates11", host: "open-epg.com", provider: "Open-EPG", country: "US", url: URL(string: "https://www.open-epg.com/files/unitedstates11.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-unitedstates2", host: "open-epg.com", provider: "Open-EPG", country: "US", url: URL(string: "https://www.open-epg.com/files/unitedstates2.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-unitedstates3", host: "open-epg.com", provider: "Open-EPG", country: "US", url: URL(string: "https://www.open-epg.com/files/unitedstates3.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-unitedstates4", host: "open-epg.com", provider: "Open-EPG", country: "US", url: URL(string: "https://www.open-epg.com/files/unitedstates4.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-unitedstates5", host: "open-epg.com", provider: "Open-EPG", country: "US", url: URL(string: "https://www.open-epg.com/files/unitedstates5.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-unitedstates6", host: "open-epg.com", provider: "Open-EPG", country: "US", url: URL(string: "https://www.open-epg.com/files/unitedstates6.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-unitedstates7", host: "open-epg.com", provider: "Open-EPG", country: "US", url: URL(string: "https://www.open-epg.com/files/unitedstates7.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-unitedstates8", host: "open-epg.com", provider: "Open-EPG", country: "US", url: URL(string: "https://www.open-epg.com/files/unitedstates8.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-unitedstates9", host: "open-epg.com", provider: "Open-EPG", country: "US", url: URL(string: "https://www.open-epg.com/files/unitedstates9.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-uruguay", host: "open-epg.com", provider: "Open-EPG", country: "UY", url: URL(string: "https://www.open-epg.com/files/uruguay.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-uzbekistan", host: "open-epg.com", provider: "Open-EPG", country: "UZ", url: URL(string: "https://www.open-epg.com/files/uzbekistan.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-venezuela", host: "open-epg.com", provider: "Open-EPG", country: "VE", url: URL(string: "https://www.open-epg.com/files/venezuela.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-vietnam", host: "open-epg.com", provider: "Open-EPG", country: "VN", url: URL(string: "https://www.open-epg.com/files/vietnam.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-zambia", host: "open-epg.com", provider: "Open-EPG", country: "ZM", url: URL(string: "https://www.open-epg.com/files/zambia.xml.gz")!),
        GuideSourceDescriptor(code: "oepg-zimbabwe", host: "open-epg.com", provider: "Open-EPG", country: "ZW", url: URL(string: "https://www.open-epg.com/files/zimbabwe.xml.gz")!),
        GuideSourceDescriptor(code: "imjh-samsungtv\u{0070}lus-all", host: "i.mjh.nz", provider: "Catalog directory", country: nil, url: URL(string: "https://iptv-org.github.io/api/guides.json#directory-all")!),
        GuideSourceDescriptor(code: "imjh-plutotv-all", host: "i.mjh.nz", provider: "PlutoTV", country: nil, url: URL(string: "https://i.mjh.nz/PlutoTV/all.xml.gz")!),
        GuideSourceDescriptor(code: "imjh-world", host: "i.mjh.nz", provider: "world", country: nil, url: URL(string: "https://i.mjh.nz/world/epg.xml.gz")!),
        GuideSourceDescriptor(code: "imjh-all", host: "i.mjh.nz", provider: "all", country: nil, url: URL(string: "https://i.mjh.nz/all/epg.xml.gz")!),
        GuideSourceDescriptor(code: "imjh-nzau", host: "i.mjh.nz", provider: "nzau", country: nil, url: URL(string: "https://i.mjh.nz/nzau/epg.xml.gz")!),
        GuideSourceDescriptor(code: "imjh-plex-all", host: "i.mjh.nz", provider: "Plex", country: nil, url: URL(string: "https://i.mjh.nz/Plex/all.xml.gz")!),
    ]

    public static let descriptorsByCode: [String: GuideSourceDescriptor] = Dictionary(
        uniqueKeysWithValues: all.map { ($0.code, $0) }
    )

    public static let urls: [String: URL] = Dictionary(
        uniqueKeysWithValues: all.map { ($0.code, $0.url) }
    )

    private static let codesByURL: [URL: String] = Dictionary(
        all.map { ($0.url, $0.code) },
        uniquingKeysWith: { first, _ in first }
    )

    /// Returns the feed URL for `code`, falling back to legacy `GuideSource.url(for:)` if present.
    public static func url(for code: String) -> URL? {
        urls[code] ?? GuideSource.url(for: code)
    }

    /// Returns the full descriptor for `code`, or `nil` if unknown.
    public static func descriptor(for code: String) -> GuideSourceDescriptor? {
        descriptorsByCode[code]
    }

    /// Reverse-looks up the source code for a feed URL, or `nil` if unknown.
    public static func code(for url: URL) -> String? {
        codesByURL[url]
    }
}
