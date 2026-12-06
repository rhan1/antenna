import AntennaCore
import AppKit

/// A value snapshot: retaining this never retains a player, item or window.
@MainActor
struct BatmanNormalPlayerState {
    let frame: CGRect
    let channelID: String
    let playing: Bool
    let styleMask: UInt
    let level: Int
    let hasShadow: Bool
    let alpha: CGFloat
    let aspect: NSSize
    let visible: Bool

    init(window: NSWindow, model: AppModel) {
        frame = ScreenGeometry.topLeftRect(fromAppKit: window.frame)
        channelID = model.current?.id ?? ""
        if case .playing = model.playerController.phase { playing = model.playerController.isPlaying }
        else { playing = false }
        styleMask = window.styleMask.rawValue
        level = window.level.rawValue
        hasShadow = window.hasShadow
        alpha = window.alphaValue
        aspect = window.contentAspectRatio
        visible = window.isVisible
    }

    var fields: [String: Any] {
        ["frame": BatmanProof.rect(frame), "channel": channelID, "playing": playing,
         "styleMask": styleMask, "level": level, "hasShadow": hasShadow,
         "alphaValue": alpha, "contentAspectRatio": [aspect.width, aspect.height], "isVisible": visible]
    }

    func matches(_ other: Self) -> Bool {
        zip(BatmanProof.rect(frame), BatmanProof.rect(other.frame)).allSatisfy { abs($0 - $1) <= 0.5 }
            && channelID == other.channelID && playing == other.playing && styleMask == other.styleMask
            && level == other.level && hasShadow == other.hasShadow && alpha == other.alpha
            && aspect == other.aspect && visible == other.visible
    }
}

/// Keeps the wall's last live snapshot while the normal player is being restored.
/// Fields are captured BEFORE tearing down the wall, then restoration is added asynchronously.
@MainActor
final class BatmanProof {
    var errors: [String] = []
    var snapshot: [String: Any] = [
        "batmanTiles": 0, "batmanGrid": [0, 0], "batmanTileIDs": [String](),
        "batmanRoutesPerTile": [String: String](), "batmanRoutedRelayKeys": [String](),
        "batmanRelayPorts": [String: Int](), "batmanReplacements": [[String: Any]](),
        "batmanSkipped": [String](), "batmanTilesPlaying": 0,
        "batmanAdvancedPerTile": [String: Double](), "batmanTilesUnavailable": [Int](),
        "batmanAudibleIndex": -1, "batmanEnlargedIndex": -1,
        "batmanCaptionTiles": [Int](), "batmanLegibleTiles": [Int](),
        "batmanTranscribingIndex": -1, "batmanTranscript": [String](),
        "batmanTranscriberDiagnostics": [String: Any](), "batmanStallsPerTile": [String: Int](),
        "batmanBitratesPerTile": [String: [String: Int]](), "batmanAggregateObservedBitrate": 0,
        "batmanUnionCoversScreen": false, "batmanAudibleMutedAtOutput": true,
        "windowFrame": [Double](), "screenFrame": [Double](), "batmanWindowLevel": 0,
        "normalPlayerBefore": [String: Any](), "normalPlayerAfter": [String: Any](),
        "normalPlayerRestored": false
    ]

    /// Launch-relative event log kept across sessions (self-test diagnostics only; bounded).
    static let launch = Date()
    static var timeline: [String] = []
    static func event(_ text: String) {
        guard timeline.count < 400 else { return }
        timeline.append(String(format: "%.1f ", Date().timeIntervalSince(launch)) + text)
    }

    func recordError(_ message: String) {
        if !errors.contains(message) { errors.append(message) }
    }

    func fields() -> [String: Any] {
        var result = snapshot
        result["batmanErrors"] = errors
        result["batmanTimeline"] = Self.timeline
        return result
    }

    static func rect(_ r: CGRect) -> [Double] { [r.minX, r.minY, r.width, r.height].map(Double.init) }

    /// Access logs can contain NaN, infinity, or sentinel negatives. Keep proof JSON serializable.
    static func bitrate(_ value: Double) -> Int {
        guard value.isFinite, value > 0 else { return 0 }
        return Int(min(value, Double(Int.max / 2)))
    }
}
