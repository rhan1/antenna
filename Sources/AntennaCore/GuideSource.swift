import Foundation

/// Lookup table from guide source code (matching `guide-map.json`) to its XMLTV feed URL.
public enum GuideSource {
    public static let urls: [String: URL] = [
        "SU": URL(string: "https://iptv-org.github.io/api/guides.json#directory-us")!,
        "SG": URL(string: "https://iptv-org.github.io/api/guides.json#directory-gb")!,
        "PU": URL(string: "https://i.mjh.nz/PlutoTV/us.xml.gz")!,
        "PG": URL(string: "https://i.mjh.nz/PlutoTV/gb.xml.gz")!,
        "XG": URL(string: "https://i.mjh.nz/Plex/gb.xml.gz")!,
        "O": URL(string: "https://www.open-epg.com/files/unitedkingdom.xml.gz")!,
    ]

    /// Returns the feed URL for a source code, or `nil` if unknown.
    public static func url(for code: String) -> URL? {
        urls[code]
    }
}
