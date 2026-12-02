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
