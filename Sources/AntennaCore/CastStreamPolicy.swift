import Foundation

/// Pure stream-selection policy for AVPlayer-backed casting (AirPlay / Chromecast).
public enum CastStreamPolicy {
    private static let incompatibleMarkers = [
        "hevc",
        "h265",
        "h.265",
        "hev1",
        "hvc1",
        "2160",
        "4k",
        "uhd",
    ]

    /// Returns the highest-quality AV-compatible HLS stream provided by `channel`,
    /// preserving the original `StreamSource` and breaking ties stably by input order.
    public static func preferred(for channel: Channel) -> StreamSource? {
        var best: StreamSource?
        for stream in channel.streams where isCompatible(stream) {
            guard let current = best else {
                best = stream
                continue
            }
            if stream.qualityLines > current.qualityLines {
                best = stream
            }
        }
        return best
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
        return fields.contains { field in
            let lowered = field.lowercased()
            return incompatibleMarkers.contains { lowered.contains($0) }
        }
    }
}
