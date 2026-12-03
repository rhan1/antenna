import Foundation
import XCTest
@testable import AntennaCore

final class GuideDirectoryResolverTests: XCTestCase {
    actor CatalogFixture: CatalogFetcher {
        private(set) var calls = 0
        func fetch(_ name: String) async throws -> Data {
            calls += 1
            return Data(#"[{"site":null,"site_id":null},{"site":"other","site_id":"Wrong/gb#GBBA3300033C2"},{"site":"i.mjh.nz","site_id":"ExampleGuide/gb#GBBA3300033C2"}]"#.utf8)
        }
    }

    func testDirectoryResolutionUsesSourceIdentityAndSharesCatalogAcrossFiles() async throws {
        let fixture = CatalogFixture()
        let resolver = GuideDirectoryResolver(fetcher: fixture)
        let direct = URL(string: "https://example.com/guide.xml.gz")!
        let untouched = try await resolver.resolve(direct)
        XCTAssertEqual(untouched, direct)
        let reference = try XCTUnwrap(GuideSource.url(for: "SG"))
        let gb = try await resolver.resolve(reference)
        let us = try await resolver.resolve(try XCTUnwrap(GuideSource.url(for: "SU")))
        XCTAssertEqual(gb.absoluteString, "https://i.mjh.nz/ExampleGuide/gb.xml.gz")
        XCTAssertEqual(us.absoluteString, "https://i.mjh.nz/ExampleGuide/us.xml.gz")
        let calls = await fixture.calls
        XCTAssertEqual(calls, 1)
    }
}
