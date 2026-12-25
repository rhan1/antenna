import AntennaCore
import AppKit
import XCTest
@testable import Antenna

/// The real Quick Switch panel: what it does with live updates, and what its search finds.
@MainActor
final class QuickSwitchAppTests: XCTestCase {
    private var sandbox: AppSandbox!
    private var switcher: QuickSwitchController!
    private let clock = FakeClock()

    override func setUp() async throws { sandbox = try AppSandbox() }

    override func tearDown() async throws {
        switcher?.close()
        switcher = nil
        sandbox?.close()
        sandbox = nil
    }

    private let channels = ["Alpha", "Bravo"].map { Channel(id: $0, name: $0, streams: [StreamSource(url: deadURL)]) }

    private func makeSwitcher(_ model: AppModel) {
        switcher = QuickSwitchController(model: model, nowTitle: { _ in nil }, flag: { _ in "" }, openGuide: {})
        switcher.uptime = { [clock] in clock.now }
        switcher.runLater = { [clock] in clock.schedule(after: $0, $1) }
    }

    private func settle() async { try? await Task.sleep(nanoseconds: 150_000_000) }

    private func list(_ names: [String]) -> Catalog {
        Catalog(channels: names.map { Channel(id: $0, name: $0, streams: [StreamSource(url: deadURL)]) })
    }

    func testAClosedPanelDoesNotSearch() async {
        let model = sandbox.makeModel(channels: channels)
        makeSwitcher(model)
        switcher.show(on: nil)
        await settle()
        switcher.close()
        let before = switcher.resultNames
        model.setCatalogForTesting(list(["Charlie"]))
        model.toggleFavorite("Charlie")
        clock.advance(by: 5)
        await settle()
        XCTAssertEqual(switcher.resultNames, before, "the closed panel searched")
        switcher.show(on: nil)
        XCTAssertEqual(switcher.resultNames, ["Charlie"], "opening did not take the new list")
    }

    func testAnOpenPanelUpdatesAtMostOnceASecond() async {
        let model = sandbox.makeModel(channels: channels)
        makeSwitcher(model)
        switcher.show(on: nil)
        await settle()
        clock.advance(by: 2)
        model.setCatalogForTesting(list(["Charlie"]))
        await settle()
        XCTAssertEqual(switcher.resultNames, ["Charlie"], "the first change did not show at once")
        model.setCatalogForTesting(list(["Delta"]))
        await settle()
        model.setCatalogForTesting(list(["Echo"]))
        await settle()
        XCTAssertEqual(switcher.resultNames, ["Charlie"], "searched again within the same second")
        XCTAssertEqual(clock.pending, 1)
        clock.advance(by: 1)
        XCTAssertEqual(switcher.resultNames, ["Echo"], "the last change was lost")
        model.setCatalogForTesting(list(["Foxtrot"]))
        await settle()
        switcher.close()
        XCTAssertEqual(clock.pending, 0, "closing left a search waiting")
    }
}
