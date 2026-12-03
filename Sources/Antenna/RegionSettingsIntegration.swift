import AntennaCore
import AppKit
import Security

/// Keeps provider lifetime, persisted configuration, Settings, and command cleanup together.
@MainActor
final class RegionSettingsIntegration {
    private unowned let model: AppModel
    private let dataDirectory: URL
    private let command: CommandVPNRuntime
    private(set) var store: RegionSettingsStore?
    private(set) var controller: SettingsWindowController?
    private var generation = 0
    private let testService: String?
    private var testKeychain: SecKeychain?

    init(model: AppModel, dataDirectory: URL, testService: String? = nil, testKeychainPath: String? = nil) {
        self.model = model
        self.dataDirectory = dataDirectory
        self.testService = model.isSelfTest && testService.map {
            $0.hasPrefix("antenna-settings-test-") && UUID(uuidString: String($0.dropFirst("antenna-settings-test-".count))) != nil
        } == true ? testService : nil
        if self.testService != nil, let testKeychainPath {
            SecKeychainSetUserInteractionAllowed(false)
            SecKeychainOpen(testKeychainPath, &testKeychain)
        }
        command = CommandVPNRuntime(logDirectory: dataDirectory.appendingPathComponent("Logs", isDirectory: true))
        store = try? RegionSettingsStore(dataDirectory: dataDirectory, onChange: { [weak self] store in
            self?.changed(store)
        })
        if let store { install(store) }
        model.onRoutingOverride = { [weak self] channel, mode in
            try? self?.store?.updateOverride(channelID: channel, mode: mode)
        }
    }

    private func install(_ store: RegionSettingsStore) {
        let router = model.regionRouter
        router.settings = store.routingSettings
        if let testService {
            let keychain = testKeychain
            router.provider = (try? store.makeProvider(credentials: { RegionSettingsKeychain.read(service: $0, keychain: keychain) },
                nordService: testService, customService: { _ in testService })) ?? nil
        } else {
            router.provider = (try? store.makeProvider()) ?? nil
        }
        let runtime = command
        router.leaveSystemRoute = { try? await runtime.restore() }
        if let provider = router.provider as? CommandVPNProvider {
            let timeout = store.configuration.command.timeout
            router.connectSystemRoute = { country in
                _ = try await runtime.connect(provider: provider, country: country, timeout: timeout)
            }
        } else { router.connectSystemRoute = nil }
        model.routingDidChange()
    }

    private func changed(_ store: RegionSettingsStore) {
        generation += 1
        let expected = generation
        model.regionRouter.stop()
        // Prevent new loads from using the old provider while its restore command runs.
        model.regionRouter.provider = nil
        Task {
            try? await command.restore()
            guard generation == expected else { return }
            install(store)
            if let channel = model.current { model.play(channel) }
        }
    }

    func show() {
        guard let store else {
            let alert = NSAlert()
            alert.messageText = "Could not load region settings"
            alert.informativeText = "The saved Regions configuration could not be read. Region routing is off."
            alert.runModal()
            return
        }
        if controller == nil { controller = SettingsWindowController(store: store) }
        controller?.showWindow(nil)
    }

    func preview(_ provider: RegionSettingsStore.Provider) {
        guard model.isSelfTest,
              let preview = try? SettingsSelfTest.fakeWindow(dataDirectory: dataDirectory.appendingPathComponent("SettingsPreview"), provider: provider) else { return }
        controller = preview
        preview.window?.orderFrontRegardless()
    }

    func shutdown() async {
        generation += 1
        model.regionRouter.stop()
        try? await command.restore()
    }
}
