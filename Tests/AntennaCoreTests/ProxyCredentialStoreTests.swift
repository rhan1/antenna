import XCTest
@testable import AntennaCore

final class ProxyCredentialStoreTests: XCTestCase {
    private func fixture(_ body: (URL, ProxyCredentialStore) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("antenna-credentials-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        try body(directory, ProxyCredentialStore(file: directory.appendingPathComponent("credentials.json")))
    }
    func testPrivateAtomicRoundTripPreservesProvidersAndRemovesOnlyRequestedLogin() throws {
        try fixture { directory, store in
            XCTAssertNil(store.read(key: "nord"))
            try store.save(key: "nord", username: "fake-user", password: "fake-password")
            try store.save(key: "US", username: "fake-custom", password: "fake-custom-password")
            try store.save(key: "uk", username: "fake-gb", password: "fake-gb-password")
            let data = try Data(contentsOf: store.file)
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            XCTAssertNotNil(json["nord"] as? [String: String])
            XCTAssertEqual(Set((json["custom"] as? [String: Any] ?? [:]).keys), Set(["US", "GB"]))
            for (url, mode) in [(directory, 0o700), (store.file, 0o600)] {
                let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
                XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, mode)
            }
            let rebuilt = ProxyCredentialStore(file: store.file)
            XCTAssertTrue(rebuilt.read(key: "nord")?.username == "fake-user")
            try rebuilt.remove(key: "nord")
            XCTAssertNil(store.read(key: "nord"))
            XCTAssertTrue(store.read(key: "US")?.password == "fake-custom-password")
            try store.remove(key: "US"); try store.remove(key: "GB")
            XCTAssertNil(rebuilt.read(key: "GB"))
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), ["credentials.json"])
        }
    }
    func testInsecurePermissionsFailClosedAndSaveDoesNotEraseExistingCredentials() throws {
        try fixture { directory, store in
            try store.save(key: "nord", username: "fake-user", password: "fake-password")
            try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: store.file.path)
            XCTAssertNil(store.read(key: "nord"))
            XCTAssertThrowsError(try store.save(key: "US", username: "fake", password: "fake"))
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: store.file.path)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: directory.path)
            // A folder left open by an earlier build is tightened on read, not refused.
            XCTAssertTrue(store.read(key: "nord")?.username == "fake-user")
            XCTAssertEqual((try FileManager.default.attributesOfItem(atPath: directory.path)[.posixPermissions] as? NSNumber)?.intValue, 0o700)
            try store.save(key: "US", username: "fake", password: "fake")
            XCTAssertTrue(store.read(key: "nord")?.username == "fake-user")
        }
    }
    func testMalformedFileIsNotOverwritten() throws {
        try fixture { _, store in
            try store.save(key: "nord", username: "fake", password: "fake")
            let malformed = Data("invalid fixture".utf8)
            try malformed.write(to: store.file)
            XCTAssertNil(store.read(key: "nord"))
            XCTAssertThrowsError(try store.save(key: "US", username: "fake", password: "fake"))
            XCTAssertThrowsError(try store.remove(key: "nord"))
            XCTAssertEqual(try Data(contentsOf: store.file), malformed)
        }
    }
    func testSymlinkFileIsNotReadOrWritten() throws {
        try fixture { directory, store in
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let target = directory.appendingPathComponent("unchanged.json")
            let bytes = Data(#"{"nord":{"username":"fake","password":"fake"}}"#.utf8)
            try bytes.write(to: target)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
            try FileManager.default.createSymbolicLink(at: store.file, withDestinationURL: target)
            XCTAssertNil(store.read(key: "nord"))
            XCTAssertThrowsError(try store.save(key: "nord", username: "fake-new", password: "fake-new"))
            XCTAssertEqual(try Data(contentsOf: target), bytes)
        }
    }
    func testInvalidKeyCannotCreateFileAndPrintingStaysRedacted() throws {
        try fixture { _, store in
            XCTAssertThrowsError(try store.save(key: "US; rm -rf x", username: "fake-user", password: "fake-password"))
            XCTAssertFalse(FileManager.default.fileExists(atPath: store.file.path))
            let credential = ProxyCredentials(username: "fake-user", password: "fake-password")
            var dump = ""; Swift.dump(credential, to: &dump)
            for value in [String(describing: credential), String(reflecting: credential), dump] {
                XCTAssertFalse(value.contains("fake-user") || value.contains("fake-password"))
            }
        }
    }
    func testNameLookupPrefersCountryMetadataRegardlessOfOrder() {
        let title = Channel(id: "stream:fixture", name: "CNN Headlines", streams: [])
        let catalog = Channel(id: "CNNHeadlines.us@SD", name: "CNN Headlines", country: "US", streams: [])
        for channels in [[title, catalog], [catalog, title]] {
            XCTAssertEqual(ChannelSearch.preferred(named: "cnn headlines", in: channels)?.id, catalog.id)
        }
        XCTAssertNil(ChannelSearch.preferred(named: "missing", in: [title, catalog]))
        XCTAssertEqual(ChannelSearch.preferred(named: "CNN Headlines", in: [title])?.id, title.id)
    }
}
