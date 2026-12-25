import AntennaCore
import AppKit
import XCTest
@testable import Antenna

/// Answers for the logo host, the guide host and the big list inside this process; `up` false means no connection.
private final class FakeHosts: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var log: [URL] = []
    nonisolated(unsafe) private static var online = true
    nonisolated(unsafe) private static var held: [FakeHosts]?
    static func reset(up: Bool) { lock.withLock { log = []; online = up; held = nil } }
    static var up: Bool { get { lock.withLock { online } } set { lock.withLock { online = newValue } } }
    static func requests(_ host: String) -> [URL] { lock.withLock { log.filter { $0.host == host } } }
    /// Keeps requests open until `failHeld`.
    static func hold() { lock.withLock { held = [] } }
    static func failHeld() {
        let open = lock.withLock { let open = held ?? []; held = nil; return open }
        for request in open { request.client?.urlProtocol(request, didFailWithError: URLError(.networkConnectionLost)) }
    }

    static let logo: Data = {
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2, bitsPerSample: 8, samplesPerPixel: 4,
                                      hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        return bitmap.representation(using: .png, properties: [:])!
    }()

    override class func canInit(with request: URLRequest) -> Bool {
        ["logo.test", "i.mjh.nz", "iptv-org.github.io"].contains(request.url?.host ?? "")
    }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        let (online, waits) = Self.lock.withLock { () -> (Bool, Bool) in
            Self.log.append(url)
            Self.held?.append(self)
            return (Self.online, Self.held != nil)
        }
        if waits { return }
        guard online else { client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet)); return }
        let status = url.host == "logo.test" ? 200 : 404
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Self.logo)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

/// Logos after a network problem, and what the app reads or downloads around the start.
@MainActor
final class ListLoadingAppTests: XCTestCase {
    private var sandbox: AppSandbox!
    private let clock = AppAvailabilityClock()
    private let logo = URL(string: "https://logo.test/a.png")!

    override func setUp() async throws { sandbox = try AppSandbox() }
    override func tearDown() async throws {
        sandbox?.close()
        sandbox = nil
    }

    private func makeLogos() -> LogoCache {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FakeHosts.self]
        return LogoCache(directory: sandbox.folder.appendingPathComponent("Logos"), configuration: configuration, now: { [clock] in clock.now() })
    }

    func testFailedLogoIsTriedAgainAfterTenMinutes() async {
        FakeHosts.reset(up: false)
        let logos = makeLogos()
        let offline = await logos.image(for: logo)
        XCTAssertNil(offline)
        FakeHosts.up = true
        clock.advance(9 * 60)
        let early = await logos.image(for: logo)
        XCTAssertNil(early)
        XCTAssertEqual(FakeHosts.requests("logo.test").count, 1, "no new download for each scroll")
        clock.advance(61)
        let late = await logos.image(for: logo)
        XCTAssertNotNil(late, "a logo that failed once must get another try")
    }

    func testFailedLogoIsTriedAgainWhenTheInternetReturns() async {
        FakeHosts.reset(up: false)
        let model = sandbox.makeModel(logos: makeLogos())
        await sandbox.network.push(FakeNetworkPath.down)
        let offline = await model.logos.image(for: logo)
        XCTAssertNil(offline)

        // One more download is still under way when the internet returns, and fails only afterwards.
        let slow = URL(string: "https://logo.test/slow.png")!
        FakeHosts.hold()
        let pending = Task { await model.logos.image(for: slow) }
        let started = await waitUntil(10) { FakeHosts.requests("logo.test").contains(slow) }
        XCTAssertTrue(started)
        await sandbox.network.push(FakeNetworkPath.wifi)
        FakeHosts.failHeld()
        let missed = await pending.value
        XCTAssertNil(missed)

        FakeHosts.up = true
        let back = await model.logos.image(for: logo)
        XCTAssertNotNil(back, "the logo must come back with the internet")
        let slowBack = await model.logos.image(for: slow)
        XCTAssertNotNil(slowBack, "a download from before the return must not block the logo either")
    }

    func testDirectoryIsReadOnceThePicturePlaysAndTheGuideOpensWithoutReadingItAgain() async throws {
        let server = try await LoopbackHLS.start()
        defer { server.stop() }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let file = sandbox.folder.appendingPathComponent("directory.json")
        try encoder.encode(DirectoryData(fetchedAt: Date())).write(to: file)
        let app = try sandbox.launchApp(channels: [testChannel("start", server.url("start"))], start: "start")
        XCTAssertNil(app.directoryPreload, "picture first")
        _ = await waitUntil(20) { app.directoryPreload != nil }
        await app.directoryPreload?.value
        try FileManager.default.removeItem(at: file) // reading it on Cmd-G would find nothing
        app.openGuide(nil)
        XCTAssertNotNil(app.guideController?.guide.directory, "the guide must open with the list that is already in memory")
        app.popOutPlayer()
    }

    func testAppUsesTheSavedGuideFolderInsteadOfTheBigList() async throws {
        FakeHosts.reset(up: true)
        URLProtocol.registerClass(FakeHosts.self)
        defer { URLProtocol.unregisterClass(FakeHosts.self) }
        let guide = sandbox.folder.appendingPathComponent("Guide", isDirectory: true)
        try FileManager.default.createDirectory(at: guide, withIntermediateDirectories: true)
        try Data("Saved".utf8).write(to: guide.appendingPathComponent("folder"))
        let channel = Channel(id: "NEWKPOP.us@SD", name: "Test guide", streams: [StreamSource(url: deadURL)], iptvChannelID: "NEWKPOP.us")
        _ = try sandbox.launchApp(channels: [channel], start: channel.id)
        let asked = await waitUntil(20) { !FakeHosts.requests("i.mjh.nz").isEmpty || !FakeHosts.requests("iptv-org.github.io").isEmpty }
        XCTAssertTrue(asked)
        XCTAssertEqual(FakeHosts.requests("i.mjh.nz").first?.path, "/Saved/gb.xml.gz", "the saved name must be used before any look at the big list")
    }
}
