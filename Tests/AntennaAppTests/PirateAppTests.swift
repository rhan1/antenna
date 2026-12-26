import AntennaCore
import AppKit
import XCTest
@testable import Antenna

@MainActor
final class PirateAppTests: XCTestCase {
    private func root(of app: AppDelegate) throws -> PlayerRootView {
        let window = try XCTUnwrap(NSApp.windows.first { $0 is PlayerWindow && $0.delegate === app })
        return try XCTUnwrap(window.contentView as? PlayerRootView)
    }
    private func key(_ characters: String, _ flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
            context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: 7))
    }

    func testThePirateStaysUntilTheFirstPictureAndNeverComesBack() async throws {
        let server = try await LoopbackHLS.start(), sandbox = try AppSandbox()
        defer { sandbox.close(); server.stop() }
        let app = try sandbox.launchApp(channels: [testChannel("news", server.url("news")), testChannel("music", server.url("music"))], start: "news")
        let root = try root(of: app)
        let pirate = try XCTUnwrap(root.startScreen, "the window opened without the pirate")
        XCTAssertTrue(pirate.superview === root)
        XCTAssertFalse(root.unavailableVisible, "no other message over the pirate")
        let named = await waitUntil(5) { pirate.tuningText == "TUNING IN: Test news" }
        XCTAssertTrue(named)
        XCTAssertNil(pirate.hitTest(NSPoint(x: 5, y: 5)), "clicks reach the picture")
        let player = app.model.playerController
        app.model.muted = false; app.model.volume = 0 // unmuted without a sound
        XCTAssertTrue(player.player.isMuted, "the channel is heard behind the pirate")
        let opened = Date()
        let pictured = await waitUntil(30) { player.startStep == .picture }
        XCTAssertTrue(pictured)
        if Date().timeIntervalSince(opened) < 2.5 { XCTAssertNotNil(root.startScreen, "gone before anyone could see it") }
        let gone = await waitUntil(30) { root.startScreen == nil && pirate.superview == nil }
        XCTAssertTrue(gone, "the picture plays and the pirate is still there")
        XCTAssertGreaterThan(Date().timeIntervalSince(opened), 2.7)
        XCTAssertFalse(player.player.isMuted, "the sound does not come back")
        app.model.muted = true
        XCTAssertEqual(app.model.playerController.startStep, .picture)
        app.model.play(id: "music")
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertNil(root.startScreen, "only at the start of the app")
    }

    /// Nobody pulls frames for a window that is hidden, minimized or covered: the sound must not wait for one.
    func testAChannelThatStartsUnseenIsHeard() async throws {
        let server = try await LoopbackHLS.start(), sandbox = try AppSandbox()
        defer { sandbox.close(); server.stop() }
        let app = try sandbox.launchApp(channels: [testChannel("news", server.url("news"))], start: "news")
        let root = try root(of: app)
        let video = try XCTUnwrap(root.subviews.compactMap { $0 as? VideoView }.first)
        video.offscreenTimer?.invalidate()
        app.model.muted = false; app.model.volume = 0 // unmuted without a sound
        let player = app.model.playerController
        XCTAssertTrue(player.player.isMuted)
        let heard = await waitUntil(15) { !player.player.isMuted }
        XCTAssertTrue(heard, "the channel plays and stays silent because nobody sees the window")
        XCTAssertTrue(player.isPlaying)
        XCTAssertNil(root.startScreen)
        app.model.muted = true
    }

    func testAKeySkipsItAndStillDoesItsWork() throws {
        let sandbox = try AppSandbox(), silent = URL(string: "http://10.255.255.1/never.m3u8")!
        defer { sandbox.close() }
        let app = try sandbox.launchApp(channels: [testChannel("news", silent)], start: "news")
        let root = try root(of: app)
        XCTAssertNotNil(root.startScreen)
        let muted = app.model.muted
        root.keyDown(with: try key("m"))
        XCTAssertNil(root.startScreen)
        XCTAssertNotEqual(app.model.muted, muted, "the key was swallowed")
        app.model.muted = true
    }

    func testAShortcutAndTheGuideSkipIt() throws {
        let sandbox = try AppSandbox(), silent = URL(string: "http://10.255.255.1/never.m3u8")!
        defer { sandbox.close() }
        let app = try sandbox.launchApp(channels: [testChannel("news", silent)], start: "news")
        let root = try root(of: app)
        XCTAssertFalse(root.performKeyEquivalent(with: try key("k", .command)), "the menu still has to get it")
        XCTAssertNil(root.startScreen)
        let second = try AppSandbox()
        defer { second.close() }
        let other = try second.launchApp(channels: [testChannel("news", silent)], start: "news")
        let docked = try self.root(of: other)
        XCTAssertNotNil(docked.startScreen)
        other.openGuide(nil)
        XCTAssertNil(docked.startScreen)
        other.popOutPlayer()
    }

    func testADeadFirstChannelShowsTodaysMessage() async throws {
        let sandbox = try AppSandbox()
        defer { sandbox.close() }
        let app = try sandbox.launchApp(channels: [testChannel("news", deadURL)], start: "news")
        let root = try root(of: app)
        XCTAssertNotNil(root.startScreen)
        let told = await waitUntil(60) { root.startScreen == nil && root.unavailableVisible }
        XCTAssertTrue(told, "the pirate hides that the channel is dead")
    }

    func testAnotherChannelEndsIt() async throws {
        let sandbox = try AppSandbox(), silent = URL(string: "http://10.255.255.1/never.m3u8")!
        defer { sandbox.close() }
        let app = try sandbox.launchApp(channels: [testChannel("news", silent), testChannel("music", silent)], start: "news")
        let root = try root(of: app)
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertNotNil(root.startScreen)
        app.model.play(id: "music")
        let gone = await waitUntil(5) { root.startScreen == nil }
        XCTAssertTrue(gone)
    }

    func testTheSeaIsReadWithTheWindowStandsStillUnseenAndIsLetGo() async throws {
        let sandbox = try AppSandbox()
        defer { sandbox.close() }
        let settings = SettingsWindowController(store: try RegionSettingsStore(dataDirectory: sandbox.folder, onChange: { _ in }))
        let window = try XCTUnwrap(settings.window)
        settings.showWindow(nil)
        window.layoutIfNeeded()
        func find(_ view: NSView) -> PirateSeaView? { view as? PirateSeaView ?? view.subviews.lazy.compactMap(find).first }
        let sea = try XCTUnwrap(find(try XCTUnwrap(window.contentView)))
        let there = await waitUntil(10) { sea.parts.count == 5 }
        XCTAssertTrue(there)
        XCTAssertFalse(sea.isMoving, "moves in a window nobody sees")
        XCTAssertEqual(sea.bounds.height, PirateSeaView.height)
        XCTAssertNil(sea.hitTest(NSPoint(x: 5, y: 5)))
        if let folder = ProcessInfo.processInfo.environment["ANTENNA_SHOTS"] {
            settings.prepareShot()
            window.layoutIfNeeded()
            XCTAssertTrue(WindowShot.write(window, to: folder + "/settings.png"))
            window.setContentSize(NSSize(width: 1500, height: 800)); window.layoutIfNeeded()
            XCTAssertTrue(WindowShot.write(window, to: folder + "/settings-wide.png"))
        }
        window.close()
        window.orderOut(nil); sea.seenChanged()
        XCTAssertTrue(sea.parts.isEmpty, "the pictures stay in memory")
    }

    func testTheStartScreenDraws() async throws {
        let folder = ProcessInfo.processInfo.environment["ANTENNA_SHOTS"]
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 960, height: 540), styleMask: .borderless, backing: .buffered, defer: false)
        for (name, size) in [("start", NSSize(width: 960, height: 540)), ("start-small", NSSize(width: 480, height: 270)), ("start-tall", NSSize(width: 960, height: 600))] {
            let view = PirateStartView(frame: NSRect(origin: .zero, size: size))
            view.wantsMotion = { false }
            window.setContentSize(size); window.contentView = view
            view.show(1, channel: "CNN International")
            let complete = await waitUntil(10) { view.isComplete }
            XCTAssertTrue(complete)
            if let folder { XCTAssertTrue(WindowShot.write(window, to: folder + "/\(name).png")) }
        }
    }
}

private extension SettingsWindowController {
    /// The two example proxies of the approved picture.
    func prepareShot() {
        model.configuration.provider = .custom
        model.configuration.customRows = [.init(country: "US", host: "east.example.com", port: 443, scheme: "https"), .init(country: "US", host: "west.example.com", port: 443, scheme: "https")]
        model.status = "Use a unique two-letter country for each proxy."
    }
}
