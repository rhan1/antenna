import Foundation
import Security
import AntennaCore

@MainActor extension SettingsSelfTest {
    static func fakeWindow(dataDirectory: URL, provider: RegionSettingsStore.Provider) throws -> SettingsWindowController {
        let store = try RegionSettingsStore(dataDirectory: dataDirectory)
        let window = SettingsWindowController(store: store, testServicePrefix: "antenna-settings-test-\(UUID().uuidString)", fakeProviderTests: true)
        window.prepareFakeState(provider)
        return window
    }
    static func saveTestRoundTrip(dataDirectory: URL, keychain: SecKeychain? = nil) async throws -> Bool {
        let prefix = "antenna-settings-test-\(UUID().uuidString)"
        defer { RegionSettingsKeychain.remove(service: prefix + "-nord", keychain: keychain) }
        let store = try RegionSettingsStore(dataDirectory: dataDirectory)
        let window = SettingsWindowController(store: store, testServicePrefix: prefix, fakeProviderTests: true, testKeychain: keychain)
        return await window.saveAndTestFakeNord()
    }
}
