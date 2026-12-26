import AppKit
import SwiftUI
import ScreenCaptureKit
import AntennaCore

private final class SettingsWindow: NSWindow {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        Offscreen.isOn ? frameRect : super.constrainFrameRect(frameRect, to: screen)
    }
}

/// Retain one controller in AppDelegate. The callback fires only after a successful persisted change.
@MainActor final class SettingsWindowController: NSWindowController {
    let store: RegionSettingsStore
    let model: SettingsRegionsModel

    convenience init(dataDirectory: URL, onChange: @escaping (RegionSettingsStore) -> Void) throws {
        let store = try RegionSettingsStore(dataDirectory: dataDirectory, onChange: onChange)
        self.init(store: store)
    }
    init(store: RegionSettingsStore, fakeProviderTests: Bool = false) {
        self.store = store
        model = SettingsRegionsModel(store: store, fakeProviderTests: fakeProviderTests)
        let window = SettingsWindow(contentRect: NSRect(x: 0, y: 0, width: 980, height: 650),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "Settings"
        window.isReleasedWhenClosed = false
        window.level = .normal
        window.minSize = NSSize(width: 940, height: 600)
        window.contentView = NSHostingView(rootView: SettingsRegionsView(model: model))
        super.init(window: window)
        if Offscreen.isOn { window.setFrameOrigin(Offscreen.virtualScreen.origin) } else { window.center() }
    }
    required init?(coder: NSCoder) { nil }
    override func showWindow(_ sender: Any?) {
        let alreadyOpen = window?.isVisible == true || window?.isMiniaturized == true
        if !model.isTestIsolated && !alreadyOpen { model.reload() }
        if Offscreen.isOn { window?.orderFrontRegardless() } else {
            super.showWindow(sender)
            window?.makeKeyAndOrderFront(sender)
        }
    }
    var routingSettings: RegionRoutingSettings { store.routingSettings }
    func makeProvider() throws -> (any RegionProxyProvider)? { try model.makeProvider() }
    func updateOverride(channelID: String, mode: RoutingMode?) throws {
        try store.updateOverride(channelID: channelID, mode: mode)
    }
    /// Manager's self-test can select this window as --shot target and fill only fixture values.
    func prepareFakeState(_ provider: RegionSettingsStore.Provider) {
        guard model.isTestIsolated else { return }
        model.configuration = .init(provider: provider,
            routing: .init(activeProviderID: provider == .off ? nil : provider.rawValue, defaultMode: .whenBlocked),
            customRows: [.init(country: "US", host: "proxy.example.com", port: 443, scheme: "https", usesCredentials: true)],
            command: .init(connect: "vpn-cli connect {country}", restore: "vpn-cli disconnect"))
        model.nordUsername = "fake-user"; model.nordPassword = "fake-password"
        if let row = model.configuration.customRows.first { model.rowCredentials[row.id] = .init(username: "fake-user", password: "fake-password") }
        model.status = "Preview uses fake values. Nothing has been saved."
    }
    /// App-owned window bitmap only, never a desktop capture. Wire this to --shot for Settings.
    func writeSelfTestShot(to url: URL) async -> Bool {
        // Never request permission from an unattended gate. This captures only this process's Settings window.
        guard CGPreflightScreenCaptureAccess(), let window else { return false }
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
            guard let target = content.windows.first(where: {
                $0.windowID == CGWindowID(window.windowNumber) && $0.owningApplication?.processID == ProcessInfo.processInfo.processIdentifier
            }) else { return false }
            let config = SCStreamConfiguration()
            config.width = Int(window.frame.width * window.backingScaleFactor)
            config.height = Int(window.frame.height * window.backingScaleFactor)
            config.showsCursor = false
            config.ignoreShadowsSingleWindow = true
            let image = try await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: target), configuration: config)
            guard let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { return false }
            try data.write(to: url, options: .atomic)
            return true
        } catch { return false }
    }
    /// Exercises the actual Save action and provider Test with fake discovery/connection checks only.
    func saveAndTestFakeNord() async -> Bool {
        guard model.isTestIsolated else { return false }
        prepareFakeState(.nord)
        model.nordUsername = ""; model.nordPassword = ""
        guard !model.save(), model.status == "Enter service credentials before saving NordVPN." else { return false }
        model.nordUsername = "fake-user"
        guard !model.save(), model.status == "Enter both the service username and password." else { return false }
        model.nordPassword = "fake-password"
        await model.testNord()
        guard model.status == "Save service credentials before testing." else { return false }
        guard model.save() else { return false }
        await model.testNord()
        guard model.status == "Works — United States", model.save() else { return false }
        await model.testNord()
        return model.status == "Works — United States"
    }
    static func isIsolatedTestStore(_ store: RegionSettingsStore) -> Bool {
        let prefix = "antenna-settings-test-"
        let name = store.dataDirectory.lastPathComponent
        return SettingsSelfTest.isTemporaryLocation(store.dataDirectory) && name.hasPrefix(prefix)
            && UUID(uuidString: String(name.dropFirst(prefix.count))) != nil
            && SettingsSelfTest.isTemporaryLocation(store.credentialStore.file)
            && store.credentialStore.file.standardizedFileURL
                == store.dataDirectory.appendingPathComponent("credentials.json").standardizedFileURL
    }
}

@MainActor final class SettingsRegionsModel: ObservableObject {
    struct Draft { var username = ""; var password = "" }
    let store: RegionSettingsStore
    private let fakeProviderTests: Bool
    @Published var configuration: RegionSettingsStore.Configuration
    @Published var nordUsername = ""
    @Published var nordPassword = ""
    @Published var rowCredentials: [UUID: Draft] = [:]
    @Published var status = ""
    @Published var busy = false
    var isTestIsolated: Bool { fakeProviderTests && SettingsWindowController.isIsolatedTestStore(store) }
    init(store: RegionSettingsStore, fakeProviderTests: Bool) {
        precondition(!fakeProviderTests || SettingsWindowController.isIsolatedTestStore(store), "Fake tests require an isolated store.")
        self.store = store; self.fakeProviderTests = fakeProviderTests
        configuration = store.configuration
        if configuration.routing.defaultMode == .off { configuration.routing.defaultMode = .whenBlocked }
    }
    func reload() {
        configuration = store.configuration; nordUsername = ""; nordPassword = ""
        if configuration.routing.defaultMode == .off { configuration.routing.defaultMode = .whenBlocked }
        rowCredentials = [:]; status = ""
    }
    @discardableResult func save() -> Bool {
        do {
            var checked = configuration
            checked.routing.channelOverrides = store.routingSettings.channelOverrides
            if checked.provider != .custom {
                checked.customRows.removeAll { row in
                    let draft = rowCredentials[row.id] ?? Draft()
                    return !row.usesCredentials && draft.username.isEmpty && draft.password.isEmpty
                        && (row.country + row.host).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                }
            }
            if checked.provider == .nord && (!nordUsername.isEmpty || !nordPassword.isEmpty) {
                guard !nordUsername.isEmpty, !nordPassword.isEmpty else {
                    status = "Enter both the service username and password."; return false
                }
            }
            for row in checked.customRows {
                if let previous = store.configuration.customRows.first(where: { $0.id == row.id }),
                   previous.usesCredentials, normalizedCountryCode(previous.country) != normalizedCountryCode(row.country),
                   row.usesCredentials {
                    status = "Remove the saved login before changing its proxy country."; return false
                }
                let draft = rowCredentials[row.id] ?? Draft()
                guard draft.username.isEmpty == draft.password.isEmpty else {
                    status = "Enter both username and password for a proxy, or leave both blank."; return false
                }
                if !draft.username.isEmpty, let index = checked.customRows.firstIndex(where: { $0.id == row.id }) {
                    checked.customRows[index].usesCredentials = true
                }
            }
            checked = try RegionSettingsStore.validated(checked)
            if checked.provider == .nord && nordUsername.isEmpty && store.credentialStore.read(key: "nord") == nil {
                status = "Enter service credentials before saving NordVPN."; return false
            }
            if checked.provider == .nord && !nordUsername.isEmpty {
                try store.credentialStore.save(key: "nord", username: nordUsername, password: nordPassword)
            }
            for row in checked.customRows {
                if let draft = rowCredentials[row.id], !draft.username.isEmpty {
                    try store.credentialStore.save(key: normalizedCountryCode(row.country), username: draft.username, password: draft.password)
                }
            }
            try store.save(checked)
            configuration = store.configuration; nordUsername = ""; nordPassword = ""; rowCredentials = [:]
            status = "Saved."
            return true
        } catch RegionSettingsError.invalid(let reason) {
            status = reason
            return false
        } catch {
            status = "Could not save settings. Check the values and try again."
            return false
        }
    }
    func removeNord() {
        do {
            try store.credentialStore.remove(key: "nord")
            nordUsername = ""; nordPassword = ""
            status = "Service credentials removed."
        } catch { status = "Could not remove service credentials. Try again." }
    }
    @discardableResult func removeLogin(_ row: RegionSettingsStore.CustomRow) -> Bool {
        let savedCountry = store.configuration.customRows.first(where: { $0.id == row.id })?.country ?? row.country
        guard RegionSettingsStore.validCountry(normalizedCountryCode(savedCountry)) else {
            status = "Enter a valid country first."; return false
        }
        do {
            try store.credentialStore.remove(key: normalizedCountryCode(savedCountry))
            if let index = configuration.customRows.firstIndex(where: { $0.id == row.id }) { configuration.customRows[index].usesCredentials = false }
            rowCredentials[row.id] = nil
            status = "Proxy login removed. Save to apply the settings."
            return true
        } catch {
            status = "Could not remove the proxy login. Try again."
            return false
        }
    }
    func testNord() async {
        guard !busy else { return }
        busy = true; status = "Testing United States…"; defer { busy = false }
        guard let credentials = store.credentialStore.read(key: "nord") else { status = "Save service credentials before testing."; return }
        let directory = NordProxyDirectory(cacheFile: store.dataDirectory.appendingPathComponent("nord-countries.json"),
            fetcher: nordFetcher, credentials: { credentials }, connectCheck: nordConnectCheck)
        do { _ = try await directory.proxy(for: "US"); status = "Works — United States" }
        catch NordProxyError.noCredentials { status = "Save service credentials before testing." }
        catch { status = "United States test failed. Check service credentials and server availability." }
    }
    private var nordFetcher: NordProxyDirectory.Fetcher {
        fakeProviderTests ? { @Sendable url in
            if url.path.hasSuffix("/countries") { return Data(#"[{"id":228,"code":"US"}]"#.utf8) }
            return Data(#"[{"name":"Fixture","load":1,"technologies":[{"identifier":"proxy_ssl","metadata":[{"name":"proxy_hostname","value":"proxy.example.com"}]}]}]"#.utf8)
        } : NordProxyDirectory.liveFetcher
    }
    private var nordConnectCheck: NordProxyDirectory.ConnectCheck {
        fakeProviderTests ? { @Sendable config in
            // Booleans only; no credential values leave this closure.
            config.username != nil && config.password != nil && config.host == "proxy.example.com"
        } : NordProxyDirectory.tlsConnectCheck
    }
    func makeProvider() throws -> (any RegionProxyProvider)? {
        try store.makeProvider(nordFetcher: nordFetcher, nordConnectCheck: nordConnectCheck)
    }
    func testRow(_ row: RegionSettingsStore.CustomRow) async {
        guard !busy else { return }
        do { _ = try RegionSettingsStore.validated(.init(customRows: [row])) }
        catch { status = "Check the proxy country, hostname, port, and scheme."; return }
        busy = true; status = "Testing proxy…"; defer { busy = false }
        var config = ProxyConfig(host: row.host, port: row.port, scheme: ProxyConfig.Scheme(rawValue: row.scheme) ?? .http)
        if row.usesCredentials {
            guard let credentials = store.credentialStore.read(key: normalizedCountryCode(row.country)) else { status = "Save this proxy's credentials before testing."; return }
            config.username = credentials.username; config.password = credentials.password
        }
        let works: Bool
        if fakeProviderTests { works = config.host == "proxy.example.com" }
        else if config.scheme == .socks5 { works = await config.acceptsSOCKS5Client() }
        else { works = await NordProxyDirectory.tlsConnectCheck(config) }
        status = works ? "Works — \(RegionRoutingPolicy.countryName(row.country))" : "Proxy connection failed. Check the hostname, port, and scheme."
    }
}

private struct SettingsRegionsView: View {
    @ObservedObject var model: SettingsRegionsModel
    private let credentialNotice = "Stored in a private file on this Mac that only your user account can read."
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack { Image(systemName: "globe"); Text("Regions").font(.title2).bold(); Spacer() }.padding(20)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 12) {
                        GridRow {
                            Text("Provider")
                            Picker("Provider", selection: $model.configuration.provider) {
                                ForEach(RegionSettingsStore.Provider.allCases, id: \.self) { Text($0.title).tag($0) }
                            }.labelsHidden().frame(width: 240, alignment: .leading)
                        }
                        GridRow {
                            Text("Mode")
                            Picker("Mode", selection: $model.configuration.routing.defaultMode) {
                                Text("When a channel is blocked").tag(RoutingMode.whenBlocked)
                                Text("Always").tag(RoutingMode.always)
                            }.labelsHidden().frame(width: 240, alignment: .leading).disabled(model.configuration.provider == .off)
                        }
                    }
                    .onChange(of: model.configuration.provider) { _, provider in
                        if provider != .off && model.configuration.routing.defaultMode == .off { model.configuration.routing.defaultMode = .whenBlocked }
                        model.status = ""
                    }
                    Divider()
                    switch model.configuration.provider {
                    case .off:
                        Text("Region routing is off. Channels play through your current connection.").foregroundStyle(.secondary)
                    case .nord: nord
                    case .custom: custom
                    case .command: command
                    }
                }.padding(20).frame(maxWidth: .infinity, alignment: .leading)
            }
            // The line above Save is the sea.
            PirateSea().frame(height: PirateSeaView.height).frame(maxWidth: .infinity).allowsHitTesting(false).accessibilityHidden(true)
            HStack {
                Text(model.status).font(.callout).textSelection(.enabled).accessibilityIdentifier("regions-status")
                Spacer()
                if model.busy { ProgressView().controlSize(.small) }
                Button("Save") { model.save() }.keyboardShortcut("s", modifiers: .command).disabled(model.busy)
            }.padding(20)
        }.frame(minWidth: 940, minHeight: 600)
    }
    private var nord: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Use the service credentials from your NordVPN account page under manual setup.").foregroundStyle(.secondary)
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 12) {
                GridRow { Text("Service username"); TextField("Leave blank to keep saved login", text: $model.nordUsername).frame(width: 330) }
                GridRow { Text("Service password"); SecureField("Leave blank to keep saved password", text: $model.nordPassword).frame(width: 330) }
            }
            Text(credentialNotice).font(.callout).foregroundStyle(.secondary)
            HStack {
                Button("Remove") { model.removeNord() }.disabled(model.busy)
                Button("Test") { Task { await model.testNord() } }.disabled(model.busy)
            }
            Text("Test resolves a United States proxy and checks its connection. Authentication is checked when a channel plays.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }
    private var custom: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("One HTTP, HTTPS or SOCKS5 proxy per country.").foregroundStyle(.secondary)
            HStack {
                Text("Country").frame(width: 64, alignment: .leading)
                Text("Host").frame(width: 170, alignment: .leading)
                Text("Port").frame(width: 60, alignment: .leading)
                Text("Scheme").frame(width: 80, alignment: .leading)
                Text("Username").frame(width: 105, alignment: .leading)
                Text("Password").frame(width: 105, alignment: .leading)
                Spacer()
            }.font(.caption).foregroundStyle(.secondary)
            ForEach($model.configuration.customRows) { $row in
                HStack {
                    TextField("US", text: $row.country).frame(width: 64).accessibilityLabel("Country")
                    TextField("proxy.example.com", text: $row.host).frame(width: 170).accessibilityLabel("Proxy host")
                    TextField("443", value: $row.port, format: .number.grouping(.never)).frame(width: 60).accessibilityLabel("Proxy port")
                    Picker("Scheme", selection: $row.scheme) { Text("http").tag("http"); Text("https").tag("https"); Text("socks5").tag("socks5") }
                        .labelsHidden().frame(width: 80)
                    TextField(row.usesCredentials ? "Saved" : "Optional", text: draftBinding(row.id, password: false))
                        .frame(width: 105).accessibilityLabel("Proxy username")
                    SecureField(row.usesCredentials ? "Saved" : "Optional", text: draftBinding(row.id, password: true))
                        .frame(width: 105).accessibilityLabel("Proxy password")
                    Button("Test") { Task { await model.testRow(row) } }.disabled(model.busy)
                    Menu {
                        Button("Remove login") { model.removeLogin(row) }
                        Button("Remove row") {
                            if row.usesCredentials && !model.removeLogin(row) { return }
                            model.configuration.customRows.removeAll { $0.id == row.id }
                            model.rowCredentials[row.id] = nil
                        }
                    } label: { Image(systemName: "minus.circle") }.menuStyle(.borderlessButton).frame(width: 24)
                        .accessibilityLabel("Remove proxy or login")
                }
            }
            Button("Add proxy") {
                model.configuration.customRows.append(.init(country: "", host: ""))
            }
            Text(credentialNotice).font(.callout).foregroundStyle(.secondary)
            Text("Leave login fields blank to keep saved credentials. Test checks the server connection; authentication is checked during playback.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }
    private var command: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("This changes the whole Mac's connection, not just the TV stream.", systemImage: "exclamationmark.triangle").font(.headline)
            Text("The connect command must include {country}, replaced with the channel's two-letter country code.")
                .foregroundStyle(.secondary)
            TextField("Connect command", text: $model.configuration.command.connect).accessibilityLabel("Connect command")
            TextField("Restore command (optional)", text: $model.configuration.command.restore).accessibilityLabel("Restore command")
            HStack {
                Text("Timeout")
                TextField("20", value: $model.configuration.command.timeout, format: .number).frame(width: 70)
                Text("seconds (1–300)").foregroundStyle(.secondary)
            }
            Text("Commands run only after you choose this provider and save. Antenna supplies no credentials to commands.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }
    private func draftBinding(_ id: UUID, password: Bool) -> Binding<String> {
        Binding(get: { let draft = model.rowCredentials[id] ?? .init(); return password ? draft.password : draft.username },
                set: { text in var draft = model.rowCredentials[id] ?? .init()
                    if password { draft.password = text } else { draft.username = text }
                    model.rowCredentials[id] = draft
                })
    }
}
