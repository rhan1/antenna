import Foundation
import XCTest
@testable import AntennaCore

final class ScheduleProviderTests: XCTestCase {
    private func gzip(_ s: String) throws -> Data {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/gzip")
        p.arguments = ["-c", "-n"]
        let inPipe = Pipe(), outPipe = Pipe()
        p.standardInput = inPipe
        p.standardOutput = outPipe
        try p.run()
        inPipe.fileHandleForWriting.write(Data(s.utf8))
        try inPipe.fileHandleForWriting.close()
        let data = outPipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return data
    }

    func testGzipRoundTrip() throws {
        let text = String(repeating: "<tv>hello antenna</tv>\n", count: 500)
        let gz = try gzip(text)
        XCTAssertEqual(gz.prefix(2), Data([0x1f, 0x8b]))
        XCTAssertEqual(String(data: try Gzip.decompressIfNeeded(gz), encoding: .utf8), text)
        XCTAssertEqual(try Gzip.decompressIfNeeded(Data(text.utf8)), Data(text.utf8)) // plain passes through
        XCTAssertThrowsError(try Gzip.decompress(Data([0x1f, 0x8b, 8, 0])))
    }

    func testCoverageOfSeedChannels() {
        let provider = XMLTVProvider(mappings: XMLTVProvider.verifiedMappings, fetcher: { _ in Data() })
        func seed(_ id: String) -> Channel { Seed.channels.first { $0.id == id }! }
        XCTAssertTrue(provider.covers(FirstLaunchFixture.channel))
        XCTAssertFalse(provider.covers(seed("bloomberg-us"))) // its only source has generic titles: no schedule text
        XCTAssertTrue(provider.covers(seed("bloomberg-eu")))
        XCTAssertTrue(provider.covers(seed("bloomberg-originals")))
        XCTAssertFalse(provider.covers(seed("bloomberg-asia")))  // no verified source
        XCTAssertFalse(provider.covers(seed("bloomberg-aus")))
        XCTAssertEqual(XMLTVProvider.feed(of: FirstLaunchFixture.channel), "Plus")
        let plusRow = Channel(id: "BloombergTV.us@Plus", name: "x", streams: [], iptvChannelID: "BloombergTV.us")
        let asiaRow = Channel(id: "BloombergTV.us@Asia", name: "x", streams: [], iptvChannelID: "BloombergTV.us")
        let bbc = Channel(id: "BBCNews.uk@HD", name: "BBC News", streams: [], iptvChannelID: "BBCNews.uk")
        let loose = Channel(id: "stream:abc", name: "Loose", streams: [])
        XCTAssertTrue(provider.covers(plusRow))
        XCTAssertFalse(provider.covers(asiaRow))
        XCTAssertTrue(provider.covers(bbc))      // any feed
        XCTAssertFalse(provider.covers(loose))   // no iptv-org id: no schedule text
        XCTAssertEqual(provider.mappings(for: plusRow).first?.sourceID, "GBBA3300033C2")
    }

    func testProgramsFromGzippedXMLTVWithFallbackSource() async throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?><tv>
        <programme start="20261202150000 +0000" stop="20261202160000 +0000" channel="54ff7ba69222cb1c2624c584"><title>Pluto Show</title></programme>
        <programme start="20261202160000 +0000" stop="20261202170000 +0000" channel="54ff7ba69222cb1c2624c584"><title>Pluto Next</title></programme>
        </tv>
        """
        let gz = try gzip(xml)
        let emptyGz = try gzip("<tv></tv>")
        final class Calls: @unchecked Sendable { var urls: [URL] = [] }
        let calls = Calls()
        let provider = XMLTVProvider(mappings: XMLTVProvider.verifiedMappings, fetcher: { url in
            calls.urls.append(url)
            if url.absoluteString == XMLTVProvider.guideGB { return emptyGz } // first source has nothing
            return gz
        })
        let plus = FirstLaunchFixture.channel
        let programs = try await provider.programs(for: plus)
        XCTAssertEqual(programs.map(\.title), ["Pluto Show", "Pluto Next"])
        XCTAssertEqual(calls.urls.map(\.absoluteString), [XMLTVProvider.guideGB, XMLTVProvider.plutoUS])
        _ = try await provider.programs(for: plus) // files are cached: no new downloads
        XCTAssertEqual(calls.urls.count, 2)
        let service = ScheduleService(providers: [provider], now: { XMLTVParser.parseDate("20261202153000 +0000")! })
        let nn = await service.nowNext(for: plus)
        XCTAssertEqual(nn.now?.title, "Pluto Show")
        XCTAssertEqual(nn.next?.title, "Pluto Next")
    }
}
