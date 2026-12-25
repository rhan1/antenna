import Foundation
import XCTest
@testable import AntennaCore

final class ProofV3Tests: XCTestCase {
    private static var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    func testFirstLaunchReferenceHasNoBundledStreams() {
        XCTAssertFalse(Seed.channels.contains { $0.id == Seed.firstLaunchChannelID })
        XCTAssertEqual(Seed.defaultChannelID, "BloombergTV.us@Plus")
        XCTAssertEqual(Seed.channels.first?.id, "bloomberg-us")
    }

    func testGuideMapPreservesAll17VerifiedV2Rows() throws {
        let mapURL = Self.repoRoot.appendingPathComponent("Resources/guide-map.json")
        let map = try GuideMap.load(from: mapURL)
        let expected = [
            "BloombergTV.us|Plus|SG|GBBA3300033C2",
            "BloombergTV.us|Plus|PU|54ff7ba69222cb1c2624c584",
            "BloombergTV.us|Plus|PG|61559552dd585f0007321eca",
            "BloombergTV.us|Europe|XG|64305451fc3be5947773c339-61d73ab0a7b7c7f703418516",
            "BloombergOriginals.us|SD|SU|USAJ30000041W",
            "CNNInternational.us|*|O|CNNInternational.uk",
            "BBCNews.uk|*|O|BBCNews.uk",
            "AlJazeera.qa|English|O|AlJazeeraEnglish.uk",
            "SkyNews.uk|*|PU|55b285cd2665de274553d66f",
            "ABCNewsLive.us|*|PU|6508be683a0d700008c534e4",
            "NBCNewsNOW.us|*|PU|5df97894467dfa00091c873c",
            "EuronewsEnglish.fr|*|PG|5ca1da6c593a5d78f0e7edce",
            "NHKWorldJapan.jp|*|O|NHKWorld.uk",
            "TRTWorld.tr|*|O|TRTWorld.uk",
            "NewsmaxTV.us|*|XG|64305451fc3be5947773c339-6abd4743e1b65dffbc995e44",
            "LiveNOWfromFOX.us|*|PU|63d025db4e83e700086eaa96",
            "ScrippsNews.us|*|PU|5459795fc9f133a519bc0bef",
        ]
        let actual = Set(map.rows.map { [$0.iptvChannel, $0.feed ?? "*", $0.source, $0.sourceChannel].joined(separator: "|") })
        XCTAssertEqual(Set(expected).subtracting(actual), [])
    }

    func testBloombergOriginalsFavoriteHasTheListingOfItsOtherEdition() throws {
        let map = try GuideMap.load(from: Self.repoRoot.appendingPathComponent("Resources/guide-map.json"))
        let favorite = try XCTUnwrap(Seed.channels.first { $0.id == "bloomberg-originals" })
        XCTAssertEqual(map.matchingRows(for: favorite).map { "\($0.source)|\($0.sourceChannel)" }, ["SU|USAJ30000041W"])
    }

    func testGuideMapFeedMatchingRedGreen() {
        let map = GuideMap(rows: [
            GuideMap.Row(iptvChannel: "BloombergTV.us", feed: "Plus", source: "SG", sourceChannel: "GBBA3300033C2"),
            GuideMap.Row(iptvChannel: "BBCNews.uk", feed: nil, source: "O", sourceChannel: "BBCNews.uk"),
        ])

        let plus = Channel(id: "BloombergTV.us@Plus", name: "BloombergTV.us@Plus", streams: [], iptvChannelID: "BloombergTV.us")
        let us = Channel(id: "BloombergTV.us@US", name: "Bloomberg TV US", streams: [], iptvChannelID: "BloombergTV.us")
        let bbcHD = Channel(id: "BBCNews.uk@HD", name: "BBC News", streams: [], iptvChannelID: "BBCNews.uk")
        let unmatched = Channel(id: "Unknown.xx@SD", name: "Unknown", streams: [], iptvChannelID: "Unknown.xx")

        // GREEN: exact feed match and wildcard-feed match succeed.
        XCTAssertTrue(map.hasMatch(for: plus))
        XCTAssertTrue(map.hasMatch(for: bbcHD))
        // RED: wrong feed and unknown channel are rejected.
        XCTAssertFalse(map.hasMatch(for: us))
        XCTAssertFalse(map.hasMatch(for: unmatched))
    }

    func testProbeScriptExists() {
        let script = Self.repoRoot.appendingPathComponent("scripts/probe-channels.sh")
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: script.path))
    }
}
