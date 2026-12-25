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

    /// The big list with a folder name that can change; counts how often it was fetched.
    actor MovingCatalog: CatalogFetcher {
        private(set) var calls = 0
        private var folder: String
        init(_ folder: String) { self.folder = folder }
        func move(to name: String) { folder = name }
        func fetch(_ name: String) async throws -> Data {
            calls += 1
            return Data(#"[{"site":"i.mjh.nz","site_id":"\#(folder)/gb#GBBA3300033C2"}]"#.utf8)
        }
    }

    /// Answers for the guide host inside this process: 200 only below `folder`, no connection at all when it is nil.
    final class GuideHost: URLProtocol, @unchecked Sendable {
        nonisolated(unsafe) static var folder: String?
        nonisolated(unsafe) static var paths: [String] = []
        private static let lock = NSLock()
        static func set(_ name: String?) { lock.withLock { folder = name; paths = [] } }
        static var asked: [String] { lock.withLock { paths } }
        override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "i.mjh.nz" }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            let url = request.url!
            let folder = Self.lock.withLock { Self.paths.append(url.path); return Self.folder }
            guard let folder else { client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost)); return }
            let status = url.path.hasPrefix("/\(folder)/") ? 200 : 404
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data("guide".utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
        override func stopLoading() {}
    }

    func testFolderNameIsSavedAndTheBigListIsFetchedAgainOnlyWhenADownloadWithItFails() async throws {
        URLProtocol.registerClass(GuideHost.self)
        defer { URLProtocol.unregisterClass(GuideHost.self) }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("folder")
        let gb = try XCTUnwrap(GuideSource.url(for: "SG")), us = try XCTUnwrap(GuideSource.url(for: "SU"))
        let catalog = MovingCatalog("First")
        func newStart() -> HTTPGuideFetcher { HTTPGuideFetcher(resolver: GuideDirectoryResolver(fetcher: catalog, folderFile: file)) }

        GuideHost.set("First")
        _ = try await newStart().fetch(gb)
        var calls = await catalog.calls
        XCTAssertEqual(calls, 1)
        _ = try await newStart().fetch(gb)
        calls = await catalog.calls
        XCTAssertEqual(calls, 1, "the next start must use the saved name")

        GuideHost.set(nil)
        do { _ = try await newStart().fetch(gb); XCTFail("no connection") } catch {}
        calls = await catalog.calls
        XCTAssertEqual(calls, 1, "no connection says nothing about the name")

        await catalog.move(to: "Second")
        GuideHost.set("Second")
        let fetcher = newStart()
        async let first = fetcher.fetch(gb)
        async let second = fetcher.fetch(us)
        _ = try await (first, second)
        calls = await catalog.calls
        XCTAssertEqual(calls, 2, "two files that miss the moved folder share one look at the big list")
        _ = try await newStart().fetch(gb)
        XCTAssertEqual(GuideHost.asked.last, "/Second/gb.xml.gz")
        calls = await catalog.calls
        XCTAssertEqual(calls, 2)

        GuideHost.set("Elsewhere")
        let stuck = newStart()
        for _ in 0..<3 { do { _ = try await stuck.fetch(gb); XCTFail("missing file") } catch {} }
        calls = await catalog.calls
        XCTAssertEqual(calls, 3, "a file that stays missing must not fetch the big list every time")
    }
}
