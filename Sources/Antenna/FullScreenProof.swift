import AntennaCore
import AppKit

/// Strict acceptance predicate with literal negative controls in the app proof.
enum FullScreenChecks {
    static func accepts(before: CGRect, after: CGRect, level: Int, restarted: Bool) -> Bool {
        before == after && level == 0 && !restarted
    }

    static var controls: [String: Bool] {
        let before = CGRect(x: 300, y: 200, width: 668, height: 376)
        return [
            "good": accepts(before: before, after: CGRect(x: 300, y: 200, width: 668, height: 376), level: 0, restarted: false),
            "moved": accepts(before: before, after: CGRect(x: 301, y: 200, width: 668, height: 376), level: 0, restarted: false),
            "resized": accepts(before: before, after: CGRect(x: 300, y: 200, width: 669, height: 376), level: 0, restarted: false),
            "raised": accepts(before: before, after: before, level: 3, restarted: false),
            "restarted": accepts(before: before, after: before, level: 0, restarted: true)
        ]
    }
}

@MainActor
final class FullScreenProof {
    private let requested: Int
    private var results = [[String: Any]]()
    private var failure: String?
    private var complete = false
    private var started = false
    private var continuity: PlayerContinuityProbe?

    init(count: Int) { requested = count }

    func run(delegate: AppDelegate, continuity: PlayerContinuityProbe) async {
        guard (1...100).contains(requested) else {
            failure = "Expected --fullscreen-cycle in 1...100"
            return
        }
        guard let window = delegate.playerWindowForProof as? PlayerWindow,
              let root = delegate.playerRootViewForProof as? PlayerRootView,
              let controller = delegate.fullScreenController else {
            failure = "Player window or full-screen controller missing"
            return
        }
        let began = Date()
        let timeout = max(0, (delegate.options.selfTestSeconds ?? 30) - 5)
        while !delegate.model.playerController.isPlaying && Date().timeIntervalSince(began) < timeout {
            try? await Task.sleep(for: .milliseconds(100))
        }
        guard delegate.model.playerController.isPlaying else {
            failure = "Playback never started before the cycle deadline"
            return
        }
        continuity.mark()
        self.continuity = continuity
        started = true
        let initial = ScreenGeometry.topLeftRect(fromAppKit: window.frame)
        guard let expectedDisplay = ScreenGeometry.display(containing: window.frame),
              expectedDisplay.frame.origin != .zero || delegate.options.allowsPrimaryDisplayForProof else {
            failure = "Full-screen proof requires the secondary display"
            return
        }
        let style = window.styleMask
        let initialItem = delegate.model.playerController.player.currentItem
        let initialPlayer = delegate.model.playerController.player
        let initialRoot = root
        let initialSessions = delegate.model.playerController.playSessionCount
        let entryRoutes = ["button", "menu", "double-click"]
        let exitRoutes = ["escape", "button", "menu", "double-click", "guide"]
        for index in 0..<requested {
            let before = ScreenGeometry.topLeftRect(fromAppKit: window.frame)
            let entry = entryRoutes[index % entryRoutes.count]
            switch entry {
            case "button": root.onToggleFullScreen()
            case "menu": delegate.performFullScreenMenuForProof()
            default: root.handlePictureClick(count: 2)
            }
            try? await Task.sleep(for: .milliseconds(150))
            root.layoutSubtreeIfNeeded()
            let safe = FullScreenLayout.safeRect(in: root.bounds, insets: root.fullScreenSafeInsets)
            let picture = root.videoRectForShot
            let fullFrame = ScreenGeometry.topLeftRect(fromAppKit: window.frame)
            let display = ScreenGeometry.topLeftRect(fromAppKit: expectedDisplay.frame)
            let persisted = delegate.model.prefs.savedFrame
            let fullScreenCorrect = controller.isFullScreen && window.isPlayerFullScreen && root.isPlayerFullScreen &&
                window.frame.size == expectedDisplay.frame.size && fullFrame == display &&
                root.layer?.cornerRadius == 0 && !window.hasShadow &&
                window.level == NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 1) &&
                safe.contains(picture) && abs(picture.width / max(1, picture.height) - 16 / 9) < 0.0001 &&
                persisted == initial
            // Leave the first expansion visible for the app's own scheduled --shot.
            if index == 0 {
                let captureAt = delegate.options.shotAt ?? ((delegate.options.selfTestSeconds ?? 30) - 2)
                let hold = delegate.options.shot == nil ? 0.6 : max(0.6, captureAt + 0.4 - Date().timeIntervalSince(began))
                try? await Task.sleep(for: .seconds(hold))
            } else {
                try? await Task.sleep(for: .milliseconds(250))
            }
            let route = exitRoutes[index % exitRoutes.count]
            switch route {
            case "escape": root.cancelOperation(nil)
            case "button": root.onToggleFullScreen()
            case "menu": delegate.performFullScreenMenuForProof()
            case "double-click": root.handlePictureClick(count: 2)
            default:
                delegate.openGuide(nil)
                delegate.popOutPlayer()
            }
            try? await Task.sleep(for: .milliseconds(150))
            let after = ScreenGeometry.topLeftRect(fromAppKit: window.frame)
            let restarted = continuity.restarted || initialPlayer !== delegate.model.playerController.player ||
                initialItem !== delegate.model.playerController.player.currentItem ||
                initialSessions != delegate.model.playerController.playSessionCount
            let restored = !controller.isFullScreen && !window.isPlayerFullScreen && !root.isPlayerFullScreen &&
                root === initialRoot && root.window === window && window.styleMask == style &&
                root.layer?.cornerRadius == PlayerWindow.cornerRadius && window.hasShadow &&
                window.contentAspectRatio == NSSize(width: 16, height: 9) && delegate.model.prefs.savedFrame == initial
            let passed = fullScreenCorrect && restored && before == initial &&
                FullScreenChecks.accepts(before: before, after: after, level: window.level.rawValue, restarted: restarted)
            results.append([
                "cycle": index + 1, "entry": entry, "exit": route,
                "frameBefore": values(before), "frameAfter": values(after),
                "frameDelta": [after.minX - before.minX, after.minY - before.minY, after.width - before.width, after.height - before.height],
                "fullScreenFrame": values(fullFrame), "safeRect": values(safe), "pictureRect": values(picture),
                "windowLevel": window.level.rawValue, "playerRestarted": restarted,
                "fullScreenCorrect": fullScreenCorrect, "floatingRestored": restored,
                "passed": passed
            ])
            guard passed else { failure = "Full-screen cycle \(index + 1) failed"; return }
        }
        complete = true
    }

    func fields() -> [String: Any] {
        let controls = FullScreenChecks.controls
        let notchBounds = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let safe = FullScreenLayout.safeRect(in: notchBounds, insets: NSEdgeInsets(top: 38, left: 0, bottom: 0, right: 0))
        let picture = FullScreenLayout.picture(in: safe)
        let notchPass = safe.minY == 38 && safe.height == 944 && safe.contains(picture) && picture.minY >= 38
        var fields: [String: Any] = [
            "fullScreenCyclesRequested": requested, "fullScreenCyclesCompleted": results.count,
            "fullScreenCycleResults": results,
            "fullScreenGateControls": controls,
            "fullScreenNotchControl": ["bounds": values(notchBounds), "safeRect": values(safe), "pictureRect": values(picture), "passed": notchPass],
            "fullScreenCyclesPassed": complete && notchPass && controls == ["good": true, "moved": false, "resized": false, "raised": false, "restarted": false]
        ]
        if !complete { fields["fullScreenFailure"] = failure ?? "Self-test ended before cycles completed" }
        if started { fields["playerRestarted"] = continuity?.restarted == true || results.contains { $0["playerRestarted"] as? Bool == true } }
        return fields
    }

    private func values(_ rect: CGRect) -> [CGFloat] { [rect.minX, rect.minY, rect.width, rect.height] }
}

extension AppDelegate {
    func scheduleFullScreenProof(continuity: PlayerContinuityProbe) {
        guard let count = options.fullScreenCycles else { return }
        let proof = FullScreenProof(count: count)
        fullScreenProof = proof
        Task { await proof.run(delegate: self, continuity: continuity) }
    }

    func performFullScreenMenuForProof() {
        guard let view = NSApp.mainMenu?.items.first(where: { $0.submenu?.title == "View" })?.submenu,
              let index = view.items.firstIndex(where: { $0.action == #selector(togglePlayerFullScreen(_:)) }) else { return }
        view.performActionForItem(at: index)
    }
}
