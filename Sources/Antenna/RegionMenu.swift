import AntennaCore
import AppKit

/// Shared guide and quick-switch per-channel routing choices.
@MainActor
final class RegionMenu: NSObject {
    private let model: AppModel
    private let channelID: String
    private init(model: AppModel, channelID: String) { self.model = model; self.channelID = channelID }

    static func item(channel: Channel, model: AppModel) -> NSMenuItem {
        let parent = NSMenuItem(title: "Regions", action: nil, keyEquivalent: "")
        let menu = NSMenu(title: "Regions")
        let target = RegionMenu(model: model, channelID: channel.id)
        let choices: [(String, RoutingMode?)] = [
            ("Automatic", nil),
            ("Always play via \(channel.country.map(RegionRoutingPolicy.countryName) ?? "channel’s country")", .always),
            ("Never", .off)
        ]
        for (index, choice) in choices.enumerated() {
            let item = NSMenuItem(title: choice.0, action: #selector(selectMode(_:)), keyEquivalent: "")
            item.target = target
            // NSMenuItem does not retain its target. Its represented object does.
            item.representedObject = target
            item.tag = index
            item.state = model.regionRouter.settings.channelOverrides[channel.id] == choice.1 ? .on : .off
            item.isEnabled = index != 1 || channel.country != nil
            menu.addItem(item)
        }
        menu.autoenablesItems = false
        parent.submenu = menu
        return parent
    }
    @objc private func selectMode(_ sender: NSMenuItem) {
        model.setRoutingOverride(sender.tag == 0 ? nil : sender.tag == 1 ? .always : .off, channelID: channelID)
    }
}
