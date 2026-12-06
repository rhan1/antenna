import Foundation

public enum QualityLabel {
    private static let pattern = try! NSRegularExpression(pattern: #"^(\d+)(?:[pi]\d*)?$"#)
    public static func lines(_ label: String?) -> Int {
        let value = (label ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch value {
        case "4k", "uhd", "4k uhd": return 2160
        case "8k": return 4320
        case "fhd", "full hd": return 1080
        case "hd": return 720
        default: break
        }
        guard let match = pattern.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)),
              let range = Range(match.range(at: 1), in: value) else { return 0 }
        return Int(value[range]) ?? 0
    }
}

public enum PlaylistResolution {
    public static func maxHeight(in body: Data) -> (width: Int, height: Int)? {
        guard let string = String(data: body, encoding: .utf8) else { return nil }
        return maxHeight(in: string)
    }
    public static func maxHeight(in body: String) -> (width: Int, height: Int)? {
        let regex = try! NSRegularExpression(pattern: #"(?:^|,)\s*RESOLUTION\s*=\s*(\d+)\s*[xX]\s*(\d+)\s*(?:,|$)"#, options: .caseInsensitive)
        var best: (width: Int, height: Int)?
        for line in body.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.uppercased().hasPrefix("#EXT-X-STREAM-INF:"), let colon = trimmed.firstIndex(of: ":") else { continue }
            let attrs = String(trimmed[trimmed.index(after: colon)...])
            guard let match = regex.firstMatch(in: attrs, range: NSRange(attrs.startIndex..., in: attrs)),
                  let wr = Range(match.range(at: 1), in: attrs), let hr = Range(match.range(at: 2), in: attrs),
                  let width = Int(attrs[wr]), let height = Int(attrs[hr]), width > 0, height > 0 else { continue }
            if height > (best?.height ?? 0) { best = (width, height) }
        }
        return best
    }
}

public enum QualityTier: CaseIterable {
    case any, uhd, fullHD, hd
    public var minLines: Int? { switch self { case .any: return nil; case .uhd: return 2160; case .fullHD: return 1080; case .hd: return 720 } }
    public var tierWord: String { switch self { case .any: return ""; case .uhd: return "4K"; case .fullHD: return "Full HD"; case .hd: return "HD" } }
    public var menuTitle: String { switch self { case .any: return "Any"; case .uhd: return "4K (2160p)"; case .fullHD: return "Full HD (1080p and up)"; case .hd: return "HD (720p and up)" } }
    public var pillTitle: String { self == .any ? "Quality" : "Quality: \(tierWord)" }
    public init(lines: Int?) { self = Self.allCases.first { $0.minLines == lines } ?? .any }
    public func emptyText(category: Bool) -> String { guard self != .any else { return "" }; return category ? "No \(tierWord) channels in this category yet" : "No \(tierWord) channels match these filters yet" }
}

public func effectiveLines(_ channel: Channel, verified: Int? = nil) -> Int {
    verified ?? channel.streams.map(\.qualityLines).max() ?? 0
}

public struct VerifiedResolution: Codable, Sendable {
    public let height: Int
    public let width: Int
    public let checkedAt: Date
    public init(height: Int, width: Int, checkedAt: Date) { self.height = height; self.width = width; self.checkedAt = checkedAt }
}
