import Foundation

/// Pure stream-selection policy for AVPlayer-backed casting (AirPlay / Chromecast).
public enum CastStreamPolicy {
    /// 4K and HEVC marks as whole words: "4k" in a random token or "uhd" in "TeluguHD" says nothing.
    private static let incompatibleMark =
        #"(?<![a-z0-9])((hevc|uhd|4k|(\d+x)?2160p)\d*|(\d+x)?2160|h\.?265|hev1|hvc1)(?![a-z0-9])"#

    /// Returns the highest-quality AV-compatible HLS stream provided by `channel`,
    /// preserving the original `StreamSource` and breaking ties stably by input order.
    public static func preferred(for channel: Channel) -> StreamSource? {
        ordered(for: channel).first
    }

    /// Every stream a TV can play, best first.
    public static func ordered(for channel: Channel) -> [StreamSource] {
        channel.streams.filter(isCompatible).enumerated()
            .sorted { ($1.element.qualityLines, $0.offset) < ($0.element.qualityLines, $1.offset) }
            .map(\.element)
    }

    private static func isCompatible(_ stream: StreamSource) -> Bool {
        guard MPVEnginePolicy.isHLS(stream.url) else { return false }
        guard stream.qualityLines <= 1080 else { return false }
        return !hasIncompatibleMarker(stream)
    }

    private static func hasIncompatibleMarker(_ stream: StreamSource) -> Bool {
        var fields = [stream.url.path]
        if let quality = stream.quality { fields.append(quality) }
        if let title = stream.title { fields.append(title) }
        if let labels = stream.labels { fields.append(contentsOf: labels) }
        return fields.contains { $0.range(of: incompatibleMark, options: [.regularExpression, .caseInsensitive]) != nil }
    }
}
