import Foundation
import Security
import AntennaCore

/// Safe entry points for the main self-test parser. Requires a randomly generated throwaway service.
/// The save/read phases deliberately permit a rebuild between processes; the owner must always delete in defer.
@MainActor enum SettingsSelfTest {
    static func keychain(phase: String, service: String, keychain: SecKeychain? = nil) -> Bool {
        guard service.hasPrefix("antenna-settings-test-"),
              UUID(uuidString: String(service.dropFirst("antenna-settings-test-".count))) != nil else { return false }
        switch phase {
        case "save": return RegionSettingsKeychain.save(service: service, username: "fake-user", password: "fake-password", openAccess: true, keychain: keychain)
        case "read":
            guard let item = RegionSettingsKeychain.read(service: service, keychain: keychain) else { return false }
            // No assertion interpolates these values. Only the boolean result may be printed.
            return item.username == "fake-user" && item.password == "fake-password"
        case "delete": return RegionSettingsKeychain.remove(service: service, keychain: keychain)
        default: return false
        }
    }
}
