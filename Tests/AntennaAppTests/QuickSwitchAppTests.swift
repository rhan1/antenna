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

    private func makeSwitcher(_ model: AppModel, dataDir: URL? = nil) {
        switcher = QuickSwitchController(model: model, nowTitle: { _ in nil }, flag: { _ in "" }, openGuide: {}, dataDir: dataDir)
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

    private var korean: Catalog {
        Catalog(channels: [Channel(id: "k1", name: "Arirang", country: "KR", streams: [StreamSource(url: deadURL)]),
                           Channel(id: "other", name: "Bravo", streams: [StreamSource(url: deadURL)])],
                countries: [CatalogCountry(code: "KR", name: "South Korea", flag: "")])
    }

    private var koreanDirectory: DirectoryData {
        var details = ChannelDetails()
        details.network = "Kbroad"
        details.city = "Seoul"
        details.languages = [DirectoryNamedCode(code: "kor", name: "Korean")]
        return DirectoryData(details: ["k1": details], fetchedAt: Date())
    }

    func testSearchUsesTheSavedDirectoryBeforeTheGuideWasOpened() async throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(koreanDirectory).write(to: sandbox.folder.appendingPathComponent("directory.json"))
        let model = sandbox.makeModel()
        model.setCatalogForTesting(korean)
        makeSwitcher(model, dataDir: sandbox.folder)
        switcher.show(on: nil)
        switcher.setQueryForTesting("korean")
        clock.advance(by: 2)
        let found = await waitUntil(5) {
            clock.advance(by: 1)
            return switcher.resultNames == ["Arirang"]
        }
        XCTAssertTrue(found, "\(switcher.resultNames)")
    }

    func testSearchFindsCountryNetworkCityAndLanguageAsTheGuideDoes() {
        let model = sandbox.makeModel()
        model.setCatalogForTesting(korean)
        model.availabilityDetails = koreanDirectory
        makeSwitcher(model)
        switcher.show(on: nil)
        for query in ["south korea", "kbroad", "seoul", "korean"] {
            switcher.setQueryForTesting(query)
            XCTAssertEqual(switcher.resultNames, ["Arirang"], query)
        }
    }

    func testSearchUsesCountryShortcuts() {
        let listed: [(code: String, name: String)] = [
            ("UK", "United Kingdom"), ("US", "United States"), ("TR", "Turkiye"), ("MO", "Macao"), ("MM", "Myanmar"),
        ]
        let catalog = Catalog(
            channels: listed.map { Channel(id: $0.code, name: "Station \($0.code)", country: $0.code, categories: ["news"], streams: [StreamSource(url: deadURL)]) },
            countries: listed.map { CatalogCountry(code: $0.code, name: $0.name, flag: "") }
        )
        let model = sandbox.makeModel()
        model.setCatalogForTesting(catalog)
        makeSwitcher(model)
        switcher.show(on: nil)
        for (query, code) in [("britain", "UK"), ("england", "UK"), ("gb", "UK"), ("turkey", "TR"), ("usa", "US"), ("macau", "MO"), ("burma", "MM"), ("usa news", "US")] {
            switcher.setQueryForTesting(query)
            XCTAssertEqual(switcher.resultNames, ["Station \(code)"], query)
        }
    }
}
