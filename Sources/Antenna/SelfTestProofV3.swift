import AntennaCore
import AppKit
import AVFoundation
import Foundation

/// Implemented by the active playback controller so self-test JSON reports `engine` ("av" or "mpv")
/// and engine-accurate metrics without coupling self-test code to a specific playback implementation.
@MainActor protocol PlaybackEngineSelfTestProbe: AnyObject {
    var playbackSessionCount: Int { get }
    var activeEngineName: String { get }
    /// Current presentation size reported by the active engine.
    var activePresentationSize: CGSize { get }
    /// Seconds of media playback advanced on the current stream/item.
    var activeSecondsAdvanced: Double { get }
    /// Whether the active engine is currently playing.
    var isActiveEnginePlaying: Bool { get }
    /// Whether the active engine is currently muted.
    var isActiveEngineMuted: Bool { get }
    /// Monotonically increasing count of stream loads on the non-AV engine (e.g. `MPVEngineSnapshot.loadCount`).
    /// Must NOT increment during dock/undock hand-off.
    var alternateEngineLoadCount: Int { get }
}

/// Implemented by the app/guide integration to expose K5 availability metrics and controls to self-tests.
@MainActor protocol AvailabilitySelfTestProbe: AnyObject {
    var availabilityCounts: AvailabilityCounts { get }
    var hiddenUnavailableCount: Int { get }
    var hideUnavailableEnabled: Bool { get }
    var availabilityPeakConcurrency: Int { get }
    var availabilityCheckElapsedSeconds: Double { get }
    /// Optional spot-check map (for example `"BloombergTV.us@Plus": "ok"`, `"CNN Headlines": "blocked"`).
    var availabilityNamedStatus: [String: String] { get }
    func setHideUnavailableForTesting(_ on: Bool)
    func startAvailabilityCheckForTesting()
}

/// Extended V3 guide/player probe implemented via extension on `AppDelegate` in `GuideSelfTestConformance.swift`.
@MainActor protocol SelfTestProofV3Probe: GuideSelfTestProbe {
    var engineProbe: PlaybackEngineSelfTestProbe? { get }
    var availabilityProbe: AvailabilitySelfTestProbe? { get }
    var playerWindowForProof: NSWindow? { get }
    var playerRootViewForProof: NSView? { get }
    var catalogChannelCountForProof: Int { get }
    var currentChannelIDForProof: String? { get }
    var listedIDsForProof: [String] { get }
    var selectedIDForProof: String? { get }
    func closeForTesting(_ route: GuideCloseRoute)
    var filterQualityForProof: Int { get }
    var guideEmptyTextForProof: String { get }
    var guideRowsQualityForProof: [[String: Any]] { get }
    func applyQualityFilterForTesting(_ lines: Int)
    func applyCategoryFilterForTesting(_ category: String)
    func channelInfoForTesting(atRow index: Int) -> (id: String, name: String)?
    func clickRowForTesting(_ index: Int)
}

extension PlayerController: PlaybackEngineSelfTestProbe {
    var playbackSessionCount: Int { playSessionCount }
    var activeEngineName: String { engineName }
    var activePresentationSize: CGSize { presentationSize }
    var activeSecondsAdvanced: Double { secondsAdvanced }
    var isActiveEnginePlaying: Bool { isPlaying }
    var isActiveEngineMuted: Bool { engineName == "mpv" ? (mpvEngine?.snapshot.muted ?? true) : player.isMuted }
    var alternateEngineLoadCount: Int { mpvEngine?.snapshot.loadCount ?? 0 }
}

/// Coordinates V3 self-test actions (`--click-row`, `--filter-category`, `--hide-unavailable`,
/// `--check-availability`) and builds the V3 JSON proof fields merged by `SelfTestGuide.fields`.
@MainActor
enum SelfTestProofV3 {
    struct ClickRecord {
        var row: Int
        var channelID: String
        var channelName: String
    }

    private static var cycles: GuideCycleProof?
    private static var clickRecord: ClickRecord?
    private static var checkAvailabilityRequested = false
    private static var playbackTrace: [[String: Any]] = []
    private static var traceTimer: Timer?

    static func reset() {
        traceTimer?.invalidate()
        traceTimer = nil
        playbackTrace = []
        cycles = nil
        clickRecord = nil
        checkAvailabilityRequested = false
    }

    static func schedule(options: LaunchOptions, guide: GuideSelfTestProbe?, continuity: PlayerContinuityProbe) {
        reset()
        let v3 = guide as? SelfTestProofV3Probe
        continuity.attachEngineProbe(v3?.engineProbe)
        checkAvailabilityRequested = options.checkAvailability
        let began = Date()
        traceTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { _ in
            MainActor.assumeIsolated {
                guard let controller = v3?.engineProbe as? PlayerController else { return }
                var sample: [String: Any] = [
                    "elapsed": Date().timeIntervalSince(began),
                    "engine": controller.engineName,
                    "advanced": controller.secondsAdvanced,
                    "playing": controller.isPlaying,
                ]
                if let value = controller.mpvEngine?.snapshot {
                    sample["state"] = value.state.rawValue
                    sample["mediaTime"] = value.mediaTime
                    sample["firstMediaTime"] = value.firstPlayingMediaTime ?? -1
                }
                playbackTrace.append(sample)
            }
        }

        if let category = options.filterCategory {
            DispatchQueue.main.asyncAfter(deadline: .now() + max(4, (options.guideOpenAt ?? 2) + 2)) {
                v3?.applyCategoryFilterForTesting(category)
            }
        }
        if let quality = options.filterQuality {
            DispatchQueue.main.asyncAfter(deadline: .now() + max(4, (options.guideOpenAt ?? 2) + 2)) {
                v3?.applyQualityFilterForTesting(quality)
            }
        }
        if let hide = options.hideUnavailable {
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
                v3?.availabilityProbe?.setHideUnavailableForTesting(hide)
            }
        }
        if options.checkAvailability {
            // Never starts automatically during self-tests unless `--check-availability` is passed.
            DispatchQueue.main.asyncAfter(deadline: .now() + 4.5) {
                v3?.availabilityProbe?.startAvailabilityCheckForTesting()
            }
        }
        if options.runsGuideCycles {
            let proof = GuideCycleProof(options: options)
            cycles = proof
            Task { await proof.run(guide: v3, continuity: continuity) }
        } else if let row = options.clickRow, row >= 0 {
            let total = options.selfTestSeconds ?? 30
            let deadline = Date().addingTimeInterval(min(12, max(6, total - 14)))
            let needsCatalog = !options.offlineCatalog && (options.filterCountry != nil || options.filterCategory != nil)

            func attemptClick() {
                guard clickRecord == nil else { return }
                let rows = guide?.rowsListed ?? 0
                let catalogReady = !needsCatalog || (v3?.catalogChannelCountForProof ?? 0) > Seed.channels.count
                if guide?.isGuideOpen == true, rows > row, (catalogReady || Date() >= deadline) {
                    guard let info = v3?.channelInfoForTesting(atRow: row) else { return }
                    clickRecord = ClickRecord(
                        row: row,
                        channelID: info.id,
                        channelName: info.name
                    )
                    v3?.clickRowForTesting(row)
                    return
                }
                if Date() < deadline {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { attemptClick() }
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 4.5) { attemptClick() }
        }
    }

    static func fields(guide: GuideSelfTestProbe?, continuity: PlayerContinuityProbe) -> [String: Any] {
        let v3 = guide as? SelfTestProofV3Probe
        let engine = v3?.engineProbe
        let availability = v3?.availabilityProbe
        let engineName = engine?.activeEngineName ?? "av"

        var out: [String: Any] = [
            "filterQuality": v3?.filterQualityForProof ?? 0,
            "guideEmptyText": v3?.guideEmptyTextForProof ?? "",
            "guideRowsQuality": v3?.guideRowsQualityForProof ?? [],
            "engine": engineName,
            "playbackTrace": playbackTrace,
            "playerSwitchCount": continuity.switchCount,
            "checkAvailabilityEnabled": checkAvailabilityRequested,
        ]

        // When the alternate engine (mpv) is active, override AVPlayer-derived playback metrics
        // so AppDelegate's self-test JSON reflects the active engine accurately.
        if let engine, engineName != "av" {
            let size = engine.activePresentationSize
            out["playing"] = engine.isActiveEnginePlaying
            out["presentationWidth"] = Int(size.width)
            out["presentationHeight"] = Int(size.height)
            out["secondsAdvanced"] = (engine.activeSecondsAdvanced * 10).rounded() / 10
            out["muted"] = engine.isActiveEngineMuted
        }

        if let availability {
            let counts = availability.availabilityCounts
            out["availabilityCounts"] = ["ok": counts.ok, "offline": counts.offline, "blocked": counts.blocked, "unknown": counts.unknown]
            out["rowsHidden"] = availability.hiddenUnavailableCount
            out["hideUnavailable"] = availability.hideUnavailableEnabled
            out["availabilityPeakConcurrency"] = availability.availabilityPeakConcurrency
            out["availabilityCheckSeconds"] = (availability.availabilityCheckElapsedSeconds * 10).rounded() / 10
            if !availability.availabilityNamedStatus.isEmpty {
                out["availabilityNamedStatus"] = availability.availabilityNamedStatus
            }
        }

        if let engine { out["playSessionCount"] = engine.playbackSessionCount }
        if let window = v3?.playerWindowForProof {
            out["windowStyleMask"] = window.styleMask.rawValue
        }
        if let button = v3?.playerRootViewForProof?.subviews.first(where: { $0 is MuteButtonView }) {
            let rect = button.frame
            out["muteButtonRect"] = [rect.minX, rect.minY, rect.width, rect.height]
        } else {
            out["muteButtonRect"] = NSNull()
        }
        if let cycles { out.merge(cycles.fields(guide: v3)) { _, new in new } }

        if let click = clickRecord {
            out["clickedRow"] = click.row
            out["clickedChannelID"] = click.channelID
            out["clickedChannelName"] = click.channelName
            if let engine {
                out["secondsAdvancedAfterClick"] = (engine.activeSecondsAdvanced * 10).rounded() / 10
            }
        }

        return out
    }
}
