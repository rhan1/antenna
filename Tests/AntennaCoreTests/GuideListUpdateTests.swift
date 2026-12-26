import XCTest
@testable import AntennaCore

final class GuideListUpdateTests: XCTestCase {
    private var folder: URL!
    private var builtIn: URL { folder.appendingPathComponent("built-in.json") }

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("guide-list-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try list("2026-12-26T08:00Z").write(to: builtIn)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    private func list(_ date: String, rows: Int = 1200, address: String = "https://www.open-epg.com/files/moved.xml.gz") -> Data {
        let guides = (0..<rows).map { #"{"iptvChannel":"C\#($0).us","feed":null,"source":"oepg-moved","sourceChannel":"c\#($0)","method":"name"}"# }
        return Data(#"{"generated":"\#(date)","sources":{"oepg-moved":"\#(address)"},"guides":[\#(guides.joined(separator: ","))]}"#.utf8)
    }
    private func update(_ answer: Data?, at time: Date = Date(), asked: @escaping @Sendable () -> Void = {}) -> GuideListUpdate {
        GuideListUpdate(builtIn: builtIn, directory: folder.appendingPathComponent("data"), fetch: { url in
            XCTAssertEqual(url.absoluteString, "https://raw.githubusercontent.com/rhan1/antenna/main/Resources/guide-map.json")
            asked()
            guard let answer else { throw URLError(.notConnectedToInternet) }
            return answer
        }, now: { time })
    }

    func testANewerListIsUsedFromTheNextStartWithItsOwnAddresses() async throws {
        let fresh = update(list("2027-01-02T05:00Z"))
        XCTAssertEqual(fresh.newest, builtIn)
        let saved = await fresh.refresh()
        XCTAssertTrue(saved)
        XCTAssertNotEqual(fresh.newest, builtIn)
        let map = try GuideSourceMap.load(from: fresh.newest)
        XCTAssertEqual(map.rows.count, 1200)
        XCTAssertEqual(map.addresses["oepg-moved"]?.absoluteString, "https://www.open-epg.com/files/moved.xml.gz")
        // A later app brings a newer list of its own.
        try list("2027-02-01T05:00Z").write(to: builtIn)
        XCTAssertEqual(fresh.newest, builtIn)
    }

    func testASavedListThatCannotBeReadGivesTheBuiltInOne() async throws {
        let broken = folder.appendingPathComponent("broken.json")
        try Data("{".utf8).write(to: broken)
        let rescued = await GuideSourcesStore(cacheDirectory: folder, mapURL: broken, fallbackURL: builtIn).map.rows.count
        let alone = await GuideSourcesStore(cacheDirectory: folder, mapURL: broken).map.rows.count
        XCTAssertEqual(rescued, 1200)
        XCTAssertEqual(alone, 0)
    }

    func testAnOldBrokenOrTinyListAndNoAnswerChangeNothing() async {
        let answers: [Data?] = [list("2026-12-26T08:00Z"), list("2026-12-01T08:00Z"), list("2027-01-02T05:00Z", rows: 20),
                                Data(list("2027-01-02T05:00Z").dropLast(40)), Data("<html>".utf8), nil]
        for answer in answers {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent("data"))
            let same = update(answer), saved = await same.refresh()
            XCTAssertFalse(saved)
            XCTAssertEqual(same.newest, builtIn)
        }
    }

    func testAsksOnceADayAndAgainAtOnceAfterNoAnswer() async {
        final class Count: @unchecked Sendable { var n = 0 }
        let count = Count(), start = Date()
        for (answer, hours, expected) in [(nil, 0.0, 1), (list("2026-12-26T08:00Z"), 0, 2), (list("2027-01-02T05:00Z"), 23, 2), (list("2027-01-02T05:00Z"), 25, 3)] as [(Data?, Double, Int)] {
            await update(answer, at: start.addingTimeInterval(hours * 3600)) { count.n += 1 }.refresh()
            XCTAssertEqual(count.n, expected)
        }
    }

    func testAddressesStayOnTheKnownSites() {
        for bad in ["http://www.open-epg.com/files/a.xml.gz", "https://example.com/a.xml.gz", "file:///etc/passwd", "https://i.mjh.nz@example.com/a"] {
            XCTAssertNil(GuideListUpdate.address(bad), bad)
        }
        XCTAssertNotNil(GuideListUpdate.address("https://i.mjh.nz/PlutoTV/us.xml.gz"))
    }

    func testTheListInTheAppNamesAnAddressForEverySourceItUses() throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Resources/guide-map.json")
        let map = try GuideSourceMap.load(from: file)
        XCTAssertFalse(GuideListUpdate.date(of: file).isEmpty)
        XCTAssertEqual(Set(map.rows.map(\.source)).subtracting(map.addresses.keys), [])
    }
}
