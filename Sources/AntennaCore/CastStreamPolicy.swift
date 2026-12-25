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

    /// Every stream a TV can play: the one `playing` now, then by the last check (passed, unchecked, blocked,
    /// offline), then the sharpest.
    public static func ordered(for channel: Channel, playing: StreamSource? = nil,
                               status: (StreamSource) -> [StreamStatus] = { _ in [] }) -> [StreamSource] {
        func rank(_ stream: StreamSource) -> Int {
            if stream == playing { return 0 }
            let known = status(stream)
            if known.contains(.ok) { return 1 }
            if known.isEmpty || known.contains(.unknown) { return 2 }
            return known.contains(.blocked) ? 3 : 4
        }
        return channel.streams.filter(isCompatible).enumerated()
            .map { (rank: rank($0.element), offset: $0.offset, stream: $0.element) }
            .sorted { ($0.rank, $1.stream.qualityLines, $0.offset) < ($1.rank, $0.stream.qualityLines, $1.offset) }
            .map(\.stream)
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
