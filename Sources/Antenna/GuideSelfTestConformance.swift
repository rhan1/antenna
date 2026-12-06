import AntennaCore
import AppKit
import Combine

/// Self-test probes (G5 protocols) implemented by the guide window and the quick switch panel.
extension AppDelegate: GuideSelfTestProbe {
    var guideWindow: NSWindow? { guideController?.window }

    var isGuideOpen: Bool { guideController?.isOpen == true && guideController?.dockedView != nil }
    var dockedPictureSize: CGSize { guideController?.dockedView?.frame.size ?? .zero }
    var rowsListed: Int { guideController?.guide.rows.count ?? 0 }
    var rowsWithGuide: Int { guideController?.guide.rowsWithGuide ?? 0 }
    var listedCountryCodes: [String?] { guideController?.guide.rows.map(\.country) ?? [] }

    func openGuideForTesting() { openGuide(nil) }
    func applyCountryFilterForTesting(_ code: String) { guideController?.guide.filter.country = code.uppercased() }
    func setFavoritesOnlyForTesting(_ on: Bool) { guideController?.guide.filter.favoritesOnly = on }
    func selectRowForTesting(_ index: Int) { guideController?.grid.selectRow(index) }
    func popOutForTesting() { popOutPlayer() }
    func setContentSizeForTesting(_ size: CGSize) { guideController?.setContentSize(size) }
}

extension AppDelegate: SelfTestProofV3Probe {
    var filterQualityForProof: Int { guideController?.guide.filter.minQualityLines ?? 0 }
    var guideEmptyTextForProof: String { guideController?.guide.emptyText ?? "" }
    var guideRowsQualityForProof: [[String: Any]] {
        guard let guide = guideController?.guide else { return [] }
        return guide.rows.prefix(200).map { ["id": $0.id, "name": $0.name, "lines": guide.qualityLines($0), "verified": model.availability.verifiedLines(for: $0) != nil] }
    }
    func applyQualityFilterForTesting(_ lines: Int) { guideController?.guide.filter.minQualityLines = lines }
    var engineProbe: PlaybackEngineSelfTestProbe? { model.playerController }
    var availabilityProbe: AvailabilitySelfTestProbe? { self }
    var playerWindowForProof: NSWindow? { NSApp.windows.first { $0 is PlayerWindow } }

    var playerRootViewForProof: NSView? {
        if let docked = guideController?.dockedView as? PlayerRootView { return docked }
        return playerWindowForProof?.contentView as? PlayerRootView
    }

    var currentChannelIDForProof: String? { model.current?.id }
    var listedIDsForProof: [String] { guideController?.guide.rows.map(\.id) ?? [] }
    var selectedIDForProof: String? { guideController?.guide.selectedRowID }

    func closeForTesting(_ route: GuideCloseRoute) {
        guard let guideController else { return }
        switch route {
        case .closeButton: guideController.window.standardWindowButton(.closeButton)?.performClick(nil)
        case .escape: guideController.window.cancelOperation(nil)
        case .popOut: guideController.onPopOut()
        case .cmdG: toggleGuide(nil)
        }
    }

    var catalogChannelCountForProof: Int { model.catalog.channels.count }

    func applyCategoryFilterForTesting(_ category: String) {
        guideController?.guide.filter.category = category.lowercased()
    }

    func channelInfoForTesting(atRow index: Int) -> (id: String, name: String)? {
        guard let rows = guideController?.guide.rows, rows.indices.contains(index) else { return nil }
        return (rows[index].id, rows[index].name)
    }

    func clickRowForTesting(_ index: Int) {
        guard let g = guideController, g.guide.rows.indices.contains(index) else { return }
        g.grid.activateRow(index)
    }
}

extension AppDelegate: AvailabilitySelfTestProbe {
    var availabilityCounts: AvailabilityCounts {
        let rows = guideController?.guide.filteredRows ?? model.catalog.channels
        return model.availability.counts(for: rows)
    }
    var hiddenUnavailableCount: Int { guideController?.guide.hiddenCount ?? 0 }
    var hideUnavailableEnabled: Bool { model.availability.hideUnavailable }
    var availabilityPeakConcurrency: Int { model.availabilityPeakConcurrency }
    var availabilityCheckElapsedSeconds: Double { model.availabilityCheckStartedAt.map { Date().timeIntervalSince($0) } ?? 0 }
    var availabilityNamedStatus: [String: String] {
        var result: [String: String] = [:]
        for row in model.catalog.channels where row.id == Seed.firstLaunchChannelID || row.iptvChannelID == "CNNHeadlines.us" {
            result[row.name] = model.availability.status(for: row).rawValue
        }
        return result
    }
    func setHideUnavailableForTesting(_ on: Bool) {
        Task { await model.availabilityStore.setHideUnavailable(on) }
    }
    func startAvailabilityCheckForTesting() {
        guard options.checkAvailability else { return }
        model.availabilityCheckStartedAt = Date()
        Task { await model.availabilityStore.start() }
    }
}

/// Wraps the lazily created quick switch controller for the self-test.
@MainActor
final class QuickSwitchProbe: QuickSwitchSelfTestProbe {
    private let delegate: AppDelegate
    init(delegate: AppDelegate) { self.delegate = delegate }
    var panelWindow: NSWindow? { delegate.quickSwitchController?.panelWindow }
    var isOpen: Bool { delegate.quickSwitchController?.isOpen ?? false }
    var panelLevelRawValue: Int { delegate.quickSwitchController?.panelLevelRawValue ?? 0 }
    var resultNames: [String] { delegate.quickSwitchController?.resultNames ?? [] }
    private var catalogWatch: AnyCancellable?

    func openForTesting(query: String) {
        delegate.openQuickSwitch(nil)
        delegate.quickSwitchController?.setQueryForTesting(query)
        // Re-rank when the catalog arrives (a fresh self-test folder starts with only the seed channels).
        catalogWatch = delegate.model.$catalog.dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async {
                guard let self, self.isOpen else { return }
                self.delegate.quickSwitchController?.setQueryForTesting(query)
            }
        }
    }
    func closeForTesting() { delegate.quickSwitchController?.close() }
}
