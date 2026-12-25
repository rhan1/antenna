import AntennaCore
import AppKit
import XCTest
@testable import Antenna

/// Return and the arrow keys in the guide's real country list.
@MainActor
final class CountryReturnAppTests: XCTestCase {
    private var sandbox: AppSandbox!

    override func setUp() async throws { sandbox = try AppSandbox() }

    override func tearDown() async throws {
        sandbox?.close()
        sandbox = nil
    }

    private func field(in view: NSView) -> NSTextField? {
        if let field = view as? NSTextField, field.placeholderString == "Type a country" { return field }
        return view.subviews.lazy.compactMap { self.field(in: $0) }.first
    }

    func testReturnPicksAllCountriesUntilAnotherRowIsLit() async throws {
        let model = sandbox.makeModel()
        model.setCatalogForTesting(Catalog(
            channels: ["AF", "US"].map { Channel(id: $0, name: "Station \($0)", country: $0, streams: [StreamSource(url: deadURL)]) },
            countries: [CatalogCountry(code: "AF", name: "Afghanistan", flag: ""), CatalogCountry(code: "US", name: "United States", flag: "")]))
        let guide = GuideModel(app: model, directoryStore: DirectoryStore(cacheDirectory: sandbox.folder, fetcher: FailingFetcher()), guideStore: nil)
        let controller = GuideWindowController(guide: guide)
        controller.show(activate: false)
        controller.setContentSize(GuideWindowController.defaultSize)
        defer { controller.hideSilently() }
        let loaded = await waitUntil(10) { guide.countryOptions.count == 2 }
        XCTAssertTrue(loaded)
        let window = try XCTUnwrap(controller.grid.window)
        let content = try XCTUnwrap(window.contentView)

        /// Opens the list on an empty field, presses the arrows, then Return; the country filter afterwards.
        func pick(_ arrows: [UInt16], from start: String?) async throws -> String? {
            guide.filter.country = start
            guide.countryPickerTestQuery = nil
            try await Task.sleep(nanoseconds: 100_000_000)
            guide.countryPickerTestQuery = ""
            try await Task.sleep(nanoseconds: 1_500_000_000)
            let field = try XCTUnwrap(self.field(in: content), "the list did not open")
            window.makeFirstResponder(field)
            for code in arrows {
                let character = code == 125 ? "\u{F701}" : "\u{F700}"
                window.sendEvent(try XCTUnwrap(NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [.numericPad, .function], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, characters: character, charactersIgnoringModifiers: character,
                    isARepeat: false, keyCode: code)))
                try await Task.sleep(nanoseconds: 200_000_000)
            }
            try XCTUnwrap(field.currentEditor()).doCommand(by: #selector(NSResponder.insertNewline(_:)))
            try await Task.sleep(nanoseconds: 300_000_000)
            XCTAssertNil(self.field(in: content), "Return did not close the list")
            return guide.filter.country
        }

        let plain = try await pick([], from: nil)
        XCTAssertNil(plain, "Return on opening")
        let selected = try await pick([], from: "US")
        XCTAssertNil(selected, "Return on opening with a country chosen")
        let down = try await pick([125], from: nil)
        XCTAssertEqual(down, "AF", "one row down")
        let back = try await pick([125, 125, 126, 126, 126], from: "US")
        XCTAssertNil(back, "the arrows do not reach All Countries")
    }
}
