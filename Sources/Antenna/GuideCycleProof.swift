import AppKit

enum GuideCloseRoute: String {
    case closeButton = "close-button"
    case escape
    case popOut = "pop-out"
    case cmdG = "cmd-g"

    init?(argument: String) {
        switch argument {
        case "close", "button": self = .closeButton
        case "esc": self = .escape
        case "toggle", "cmdg": self = .cmdG
        default: self.init(rawValue: argument)
        }
    }
}

/// Exercises native actions on the app's own windows. Frame arrays use the same
/// global top-left coordinates as --frame, in points.
@MainActor
final class GuideCycleProof {
    private let count: Int
    private let routeArgument: String
    private var original: CGRect?
    private var records = [[String: Any]]()
    private var lastChosen: String?
    private var failure: String?
    private var stage = "waiting to open"

    init(options: LaunchOptions) {
        count = options.guideCycles ?? 5
        routeArgument = options.guideCloseRoute ?? GuideCloseRoute.closeButton.rawValue
    }

    func run(guide: SelfTestProofV3Probe?, continuity: PlayerContinuityProbe) async {
        guard let guide, let engine = guide.engineProbe else {
            failure = "Missing guide or playback probe"
            return
        }
        guard let route = GuideCloseRoute(argument: routeArgument), count > 0 else {
            failure = "Expected a positive cycle count and close-button, escape, pop-out or cmd-g"
            return
        }
        try? await Task.sleep(for: .seconds(2))
        guard let player = guide.playerWindowForProof, player.isVisible else {
            failure = "Floating player was unavailable before opening the guide"
            return
        }
        original = frame(player)
        continuity.mark()
        for number in 1...count {
            let before = frame(player)
            let startSessions = engine.playbackSessionCount
            let opening = continuity.checkpoint()
            stage = "opening cycle \(number)"
            guide.openGuideForTesting()
            guard guide.isGuideOpen, !player.isVisible, let window = guide.guideWindow else {
                failure = "Opening did not dock the picture"
                return
            }
            let openRestart = opening.restarted
            // Let the ordinary filter and sizing hooks apply on the first open.
            if number == 1 { try? await Task.sleep(for: .seconds(2.75)) }
            let guideBefore = frame(window)
            var clicks = [[String: Any]]()
            for preferred in ["bloomberg-eu", "bloomberg-us"] {
                stage = "choosing row \(clicks.count + 1) in cycle \(number)"
                let ids = guide.listedIDsForProof
                let current = guide.currentChannelIDForProof
                let row = ids.firstIndex { $0 == preferred && $0 != current }
                    ?? ids.firstIndex { $0 != current && $0 != "bloomberg-us" }
                    ?? ids.firstIndex { $0 != current }
                guard let row else {
                    failure = "No distinct channel available for activation"
                    return
                }
                let sessions = engine.playbackSessionCount
                let id = ids[row]
                guide.clickRowForTesting(row)
                let delta = engine.playbackSessionCount - sessions
                clicks.append(["row": row, "channel": id, "playSessionDelta": delta])
                guard guide.currentChannelIDForProof == id, guide.selectedIDForProof == id, delta == 1 else {
                    failure = "Activating row \(row) did not select and start \(id) exactly once"
                    return
                }
                lastChosen = id
                await Task.yield()
            }

            // Use two different sizes and positions, including when the guide
            // reopens with the frame saved by the preceding cycle.
            let narrow = guideBefore.width > 1010
            guide.setContentSizeForTesting(narrow ? CGSize(width: 980, height: 620) : CGSize(width: 1040, height: 665))
            let origin = window.frame.origin
            let direction: CGFloat = narrow ? 1 : -1
            window.setFrameOrigin(NSPoint(x: origin.x + direction * 21, y: origin.y + direction * 13))
            let guideAfter = frame(window)
            stage = "waiting for \(lastChosen ?? "channel") to play before closing cycle \(number)"
            while !engine.isActiveEnginePlaying {
                try? await Task.sleep(for: .milliseconds(100))
            }

            let closing = continuity.checkpoint()
            let sessionsBeforeClose = engine.playbackSessionCount
            stage = "closing cycle \(number)"
            guide.closeForTesting(route)
            // AppKit may finish dispatching a standard close button action on a later run loop.
            for _ in 0..<20 where guide.isGuideOpen {
                try? await Task.sleep(for: .milliseconds(50))
            }
            let after = frame(player)
            let restored = player.isVisible && !guide.isGuideOpen && guide.playerRootViewForProof?.window === player
            let sessionDelta = engine.playbackSessionCount - startSessions
            let sameChannel = guide.currentChannelIDForProof == lastChosen
            let passed = restored && after == before && after == original &&
                guideBefore.origin != guideAfter.origin && guideBefore.size != guideAfter.size &&
                sameChannel && sessionDelta == 2 && !openRestart && !closing.restarted

            records.append([
                "cycle": number, "route": route.rawValue, "activations": clicks,
                "originalFrame": values(before), "finalFrame": values(after), "frameDelta": delta(after, before),
                "guideOriginalFrame": values(guideBefore), "guideFinalFrame": values(guideAfter),
                "lastChosenChannel": lastChosen ?? "", "lastChannel": guide.currentChannelIDForProof ?? "",
                "playSessionCount": engine.playbackSessionCount, "playSessionDelta": sessionDelta,
                "closePlaySessionDelta": engine.playbackSessionCount - sessionsBeforeClose,
                "restartedOnOpen": openRestart, "restartedOnClose": closing.restarted,
                "floatingPictureRestored": restored, "playingAfterClose": engine.isActiveEnginePlaying, "passed": passed
            ])
            guard passed else {
                failure = "Cycle \(number) failed its handoff checks"
                return
            }
            // Allow queued window notifications to settle before reopening.
            try? await Task.sleep(for: .milliseconds(150))
        }
        stage = "complete"
    }

    func fields(guide: SelfTestProofV3Probe?) -> [String: Any] {
        let final = guide?.playerWindowForProof.map(frame)
        var out: [String: Any] = [
            "guideCloseRoute": routeArgument, "guideCyclesRequested": count, "guideCyclesCompleted": records.count,
            "guideCycleResults": records, "guideCycleStage": stage, "lastChosenChannel": lastChosen ?? "",
            "lastChannel": guide?.currentChannelIDForProof ?? "",
            "guideCyclesPassed": stage == "complete" && failure == nil && original == final
                && lastChosen == guide?.currentChannelIDForProof && guide?.engineProbe?.isActiveEnginePlaying == true
        ]
        if let original { out["originalFrame"] = values(original) }
        if let final { out["finalFrame"] = values(final) }
        if let original, let final { out["frameDelta"] = delta(final, original) }
        if stage != "complete" { out["guideCycleFailure"] = failure ?? "Self-test ended while \(stage)" }
        return out
    }

    private func frame(_ window: NSWindow) -> CGRect { ScreenGeometry.topLeftRect(fromAppKit: window.frame) }
    private func values(_ r: CGRect) -> [CGFloat] { [r.minX, r.minY, r.width, r.height] }
    private func delta(_ end: CGRect, _ start: CGRect) -> [CGFloat] {
        [end.minX - start.minX, end.minY - start.minY, end.width - start.width, end.height - start.height]
    }
}
