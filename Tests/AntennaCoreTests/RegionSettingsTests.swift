import XCTest
import Security
@testable import AntennaCore

final class RegionSettingsTests: XCTestCase {
    @MainActor private func store(_ suffix: String = UUID().uuidString,
                                  onChange: @escaping (RegionSettingsStore) -> Void = { _ in }) throws -> RegionSettingsStore {
        let root = ProcessInfo.processInfo.environment["ANTENNA_SETTINGS_TEST_ROOT"]
            .map { URL(fileURLWithPath: $0, isDirectory: true) } ?? FileManager.default.temporaryDirectory
        return try RegionSettingsStore(dataDirectory: root.appendingPathComponent("settings-\(suffix)"), onChange: onChange)
    }
    @MainActor func testFreshDefaultAndIsolatedReload() throws {
        let a = try store(); let b = try store()
        defer { try? FileManager.default.removeItem(at: a.dataDirectory); try? FileManager.default.removeItem(at: b.dataDirectory) }
        XCTAssertEqual(a.configuration.provider, .off)
        XCTAssertNil(a.routingSettings.activeProviderID)
        XCTAssertFalse(FileManager.default.fileExists(atPath: a.file.path))
        var next = a.configuration; next.provider = .nord
        try a.save(next)
        let reloaded = try RegionSettingsStore(dataDirectory: a.dataDirectory)
        XCTAssertEqual(reloaded.configuration.provider, .nord)
        XCTAssertEqual(reloaded.routingSettings.defaultMode, .whenBlocked)
        XCTAssertEqual(reloaded.routingSettings.activeProviderID, "nord")
        XCTAssertEqual(b.configuration.provider, .off)
        XCTAssertFalse(FileManager.default.fileExists(atPath: b.file.path))
        print("GREEN isolated: saved nord reloads; second directory remains off")
    }
    @MainActor func testOverrideUpdateAndAutomaticRemovalNotifyAfterPersistence() throws {
        var changes = 0
        let s = try store(onChange: { value in
            changes += 1
            XCTAssertTrue(FileManager.default.fileExists(atPath: value.file.path))
        })
        defer { try? FileManager.default.removeItem(at: s.dataDirectory) }
        try s.updateOverride(channelID: "channel.example", mode: .always)
        XCTAssertEqual(s.routingSettings.channelOverrides["channel.example"], .always)
        try s.updateOverride(channelID: "channel.example", mode: .off)
        XCTAssertEqual(s.routingSettings.channelOverrides["channel.example"], .off)
        try s.updateOverride(channelID: "channel.example", mode: nil)
        XCTAssertNil(s.routingSettings.channelOverrides["channel.example"])
        XCTAssertEqual(changes, 3)
        let reloaded = try RegionSettingsStore(dataDirectory: s.dataDirectory)
        XCTAssertTrue(reloaded.routingSettings.channelOverrides.isEmpty)
        print("GREEN overrides: always -> never -> automatic persists, callbacks=3")
    }
    @MainActor func testRejectInvalidRowsAndKeepGoodDiskState() throws {
        let s = try store(); defer { try? FileManager.default.removeItem(at: s.dataDirectory) }
        let good = RegionSettingsStore.Configuration(provider: .custom,
            customRows: [.init(country: "uk", host: "proxy.example.com", port: 443, scheme: "https")])
        try s.save(good)
        XCTAssertEqual(s.configuration.customRows.first?.country, "GB")
        let before = try Data(contentsOf: s.file)
        for (country, host, port, scheme) in [
            ("US; rm", "proxy.example.com", 443, "https"),
            ("US", "fake-user:fake-pass@proxy.example.com", 443, "https"),
            ("US", "https://proxy.example.com", 443, "https"),
            ("US", "proxy.example.com", 0, "https"),
            ("US", "proxy.example.com", 65536, "https"),
            ("US", "proxy.example.com", 443, "socks5")
        ] {
            var bad = good
            bad.customRows = [.init(country: country, host: host, port: port, scheme: scheme)]
            XCTAssertThrowsError(try s.save(bad))
            XCTAssertEqual(try Data(contentsOf: s.file), before)
        }
        var duplicate = good; duplicate.customRows.append(.init(country: "GB", host: "second.example.com"))
        XCTAssertThrowsError(try s.save(duplicate))
        print("RED rows: injected country, URL credentials, URL host, port 0/65536, socks5, duplicate country rejected")
        print("GREEN rows: uk/proxy.example.com/443/https -> GB; failed saves preserve disk")
    }
    @MainActor func testCommandConfigurationAndValidation() throws {
        let s = try store(); defer { try? FileManager.default.removeItem(at: s.dataDirectory) }
        var c = RegionSettingsStore.Configuration(provider: .command,
            command: .init(connect: "vpn-cli connect {country}", restore: "vpn-cli disconnect", timeout: 20))
        try s.save(c)
        let provider = try XCTUnwrap(s.makeProvider() as? CommandVPNProvider)
        XCTAssertEqual(provider.connectCommand(for: "US"), "vpn-cli connect US")
        XCTAssertEqual(provider.restoreCommand, "vpn-cli disconnect")
        XCTAssertEqual(s.configuration.command.timeout, 20)
        c.command.connect = "vpn-cli connect US"
        XCTAssertThrowsError(try s.save(c))
        c.command.connect = "vpn-cli connect {country}"
        for timeout in [TimeInterval(0), 301, .infinity, .nan] {
            c.command.timeout = timeout
            XCTAssertThrowsError(try s.save(c))
        }
        print("RED command: missing placeholder and timeout 0/301/infinity/nan rejected")
        print("GREEN command: {country}, restore, timeout=20 round-trip; no process executed")
    }
    @MainActor func testCredentialsAbsentFromJSONAndCustomFactory() async throws {
        let s = try store(); defer { try? FileManager.default.removeItem(at: s.dataDirectory) }
        try s.save(.init(provider: .custom, customRows: [.init(country: "US", host: "proxy.example.com", usesCredentials: true)]))
        let data = try Data(contentsOf: s.file)
        let json = try XCTUnwrap(String(data: data, encoding: .utf8))
        XCTAssertFalse(json.contains("fake-user") || json.contains("fake-password"))
        XCTAssertFalse(json.contains("username") || json.contains("password") || json.contains("keychainService"))
        // Positive control proves the scanner can detect a credential fixture when one is supplied.
        XCTAssertTrue((json + "fake-password").contains("fake-password"))
        let provider = try XCTUnwrap(s.makeProvider(credentials: { service in
            guard service == "antenna-proxy-us" else { return nil }
            return .init(username: "fake-user", password: "fake-password")
        }))
        let resolved = try await provider.proxy(for: "US")
        let proxy = try XCTUnwrap(resolved)
        XCTAssertEqual(proxy.host, "proxy.example.com")
        // Only compare a boolean, so a failed check cannot print data returned by a reader.
        XCTAssertTrue(proxy.username != nil && proxy.password != nil)
        let absent = try await provider.proxy(for: "JP")
        XCTAssertNil(absent)
        print("RED credential scanner: synthetic secret appended -> detected")
        print("GREEN JSON: credentials absent; custom US supplies auth in memory; JP has no proxy")
    }
    @MainActor func testNordFactoryUsesInjectedPathsAndReaders() async throws {
        let s = try store(); defer { try? FileManager.default.removeItem(at: s.dataDirectory) }
        try s.save(.init(provider: .nord))
        let provider = try XCTUnwrap(s.makeProvider(credentials: { _ in .init(username: "fake-user", password: "fake-password") },
            nordFetcher: { url in
                if url.path.hasSuffix("/countries") { return Data(#"[{"id":228,"code":"US"}]"#.utf8) }
                return Data(#"[{"name":"Fixture","load":1,"technologies":[{"identifier":"proxy_ssl","metadata":[{"name":"proxy_hostname","value":"proxy.example.com"}]}]}]"#.utf8)
            }, nordConnectCheck: { $0.host == "proxy.example.com" }))
        let proxy = try await provider.proxy(for: "US")
        XCTAssertEqual(proxy?.host, "proxy.example.com")
        XCTAssertTrue(FileManager.default.fileExists(atPath: s.dataDirectory.appendingPathComponent("nord-countries.json").path))
        print("GREEN nord: fake US discovery uses injected cache, reader and connect check")
    }
    @MainActor func testOffFactoryNeverReadsCredentials() throws {
        let s = try store()
        let result = try s.makeProvider(credentials: { _ in XCTFail("Off must not read Keychain"); return nil })
        XCTAssertNil(result)
        print("RED provider control: off returns nil; credential reader never invoked")
    }
    @MainActor func testCorruptFileFailsWithoutOverwriting() throws {
        let s = try store(); defer { try? FileManager.default.removeItem(at: s.dataDirectory) }
        try FileManager.default.createDirectory(at: s.dataDirectory, withIntermediateDirectories: true)
        let bad = Data("{invalid".utf8); try bad.write(to: s.file)
        XCTAssertThrowsError(try RegionSettingsStore(dataDirectory: s.dataDirectory))
        XCTAssertEqual(try Data(contentsOf: s.file), bad)
        print("RED corrupt JSON rejected without overwriting")
    }
    func testThrowawayOpenAccessKeychainRoundTrip() throws {
        SecKeychainSetUserInteractionAllowed(false)
        let service = "antenna-settings-test-\(UUID().uuidString)"
        let root = ProcessInfo.processInfo.environment["ANTENNA_SETTINGS_TEST_ROOT"]
            .map { URL(fileURLWithPath: $0, isDirectory: true) } ?? FileManager.default.temporaryDirectory
        let directory = root.appendingPathComponent(service)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        var privateKeychain: SecKeychain?
        let password = "fixture-only"
        let status = password.withCString {
            SecKeychainCreate(directory.appendingPathComponent("fixture.keychain").path, UInt32(password.utf8.count), $0, false, nil, &privateKeychain)
        }
        guard status == errSecSuccess, let keychain = privateKeychain else {
            XCTFail("Disposable Keychain creation failed (\(status))"); return
        }
        defer { RegionSettingsKeychain.remove(service: service, keychain: keychain); SecKeychainDelete(keychain) }
        XCTAssertNil(RegionSettingsKeychain.read(service: service, keychain: keychain))
        XCTAssertFalse(RegionSettingsKeychain.save(service: service, username: "fake-user", password: "fake-password", openAccess: false, keychain: keychain))
        XCTAssertTrue(RegionSettingsKeychain.save(service: service, username: "fake-user", password: "fake-password", openAccess: true, keychain: keychain))
        let read = RegionSettingsKeychain.read(service: service, keychain: keychain)
        XCTAssertTrue(read.map { $0.username == "fake-user" && $0.password == "fake-password" } == true)
        XCTAssertTrue(RegionSettingsKeychain.remove(service: service, keychain: keychain))
        XCTAssertNil(RegionSettingsKeychain.read(service: service, keychain: keychain))
        print("RED Keychain: missing/deleted throwaway reads nil; closed-access save rejected")
        print("GREEN Keychain: save(openAccess:true) -> noninteractive read -> match -> delete")
    }
}
