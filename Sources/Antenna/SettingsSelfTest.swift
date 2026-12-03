import Foundation
import AntennaCore

@MainActor extension SettingsSelfTest {
    static func fakeWindow(dataDirectory: URL, provider: RegionSettingsStore.Provider) throws -> SettingsWindowController {
        let store = try isolatedStore(dataDirectory: dataDirectory)
        let window = SettingsWindowController(store: store, fakeProviderTests: true)
        window.prepareFakeState(provider)
        return window
    }
    static func saveTestRoundTrip(dataDirectory: URL) async throws -> Bool {
        let store = try isolatedStore(dataDirectory: dataDirectory)
        defer { try? FileManager.default.removeItem(at: store.dataDirectory) }
        let window = SettingsWindowController(store: store, fakeProviderTests: true)
        guard await window.saveAndTestFakeNord() else { return false }
        let reloaded = try RegionSettingsStore(dataDirectory: store.dataDirectory, credentialsFile: store.credentialStore.file)
        guard let credentials = reloaded.credentialStore.read(key: "nord") else { return false }
        return reloaded.configuration.provider == .nord
            && credentials.username == "fake-user" && credentials.password == "fake-password"
    }
    private static func isolatedStore(dataDirectory: URL) throws -> RegionSettingsStore {
        guard isTemporaryLocation(dataDirectory) else {
            throw RegionSettingsError.invalid("Fake tests require a temporary data directory.")
        }
        let directory = dataDirectory.appendingPathComponent("antenna-settings-test-\(UUID().uuidString)", isDirectory: true)
        return try RegionSettingsStore(dataDirectory: directory, credentialsFile: directory.appendingPathComponent("credentials.json"))
    }
}
