import AntennaCore
import XCTest
@testable import Antenna

// bar-20
@MainActor
final class SettingsSaveReasonAppTests: XCTestCase {
    func testAFailedSaveSaysWhy() throws {
        let sandbox = try AppSandbox()
        defer { sandbox.close() }
        let controller = SettingsWindowController(store: try RegionSettingsStore(dataDirectory: sandbox.folder))
        let model = controller.model
        model.configuration.provider = .custom
        model.configuration.customRows = [.init(country: "US", host: "east.example.com"),
                                          .init(country: "US", host: "west.example.com")]
        XCTAssertFalse(model.save())
        XCTAssertEqual(model.status, "Use a unique two-letter country for each proxy.")
    }

    func testAnEmptyProxyRowDoesNotBlockAnotherProvider() throws {
        let sandbox = try AppSandbox()
        defer { sandbox.close() }
        let store = try RegionSettingsStore(dataDirectory: sandbox.folder)
        let controller = SettingsWindowController(store: store)
        let model = controller.model
        model.configuration.provider = .nord
        model.configuration.customRows = [.init(country: "", host: "")]
        model.nordUsername = "fake-user"
        model.nordPassword = "fake-password"
        XCTAssertTrue(model.save(), model.status)
        XCTAssertEqual(store.configuration.customRows, [])
    }
}
