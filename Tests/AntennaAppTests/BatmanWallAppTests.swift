import AntennaCore
import AppKit
import XCTest
@testable import Antenna

@MainActor
final class BatmanWallAppTests: XCTestCase {
    private var sandbox: AppSandbox!
    private var server: LoopbackHLS!
    private var controller: BatmanController?
    private var normalWindow: PlayerWindow?
    private var switcher: QuickSwitchController?

    override func setUp() async throws {
        sandbox = try AppSandbox()
        server = try await LoopbackHLS.start()
        Offscreen.isOn = true
        Offscreen.size = CGSize(width: 1800, height: 1169)
    }

    override func tearDown() async throws {
        switcher?.close()
        switcher = nil
        controller?.exit("test teardown")
        controller = nil
        normalWindow?.orderOut(nil)
        normalWindow = nil
        sandbox?.close()
        server?.stop()
        sandbox = nil
        server = nil
    }

    private func defaultCatalog(extra: [Channel] = [], urlFor: ((String) -> [URL])? = nil) -> [Channel] {
        var channels = BatmanLineup.defaultEntries.map { entry in
            let urls = urlFor?(entry.id) ?? [server.url(entry.id)]
            return Channel(id: entry.id, name: entry.id, streams: urls.map { StreamSource(url: $0) })
        }
        channels.append(contentsOf: extra)
        return channels
    }

    private func makeController(channels: [Channel]) -> (AppModel, BatmanController, QuickSwitchController) {
        let model = sandbox.makeModel(channels: channels)
        let window = PlayerWindow(frame: Offscreen.virtualScreen)
        let root = PlayerRootView(model: model)
        window.contentView = root
        normalWindow = window
        let qs = QuickSwitchController(model: model, nowTitle: { _ in nil }, flag: { _ in "" }, openGuide: {})
        switcher = qs
        var options = LaunchOptions()
        options.offscreen = true
        options.muted = true
        options.selfTestSeconds = 1_000_000
        let ctrl = BatmanController(model: model, window: window, root: root, options: options,
            prepareEntry: {}, quickSwitch: { qs })
        controller = ctrl
        return (model, ctrl, qs)
    }

    func testReplacingTileKeepsNeighborsAndExcludesFailedChannels() async throws {
        let custom = testChannel("CustomNews.xx@SD", server.url("CustomNews.xx@SD"))
        let (_, ctrl, qs) = makeController(channels: defaultCatalog(extra: [custom]))
        ctrl.enter()
        let initialReady = await waitUntil(15) {
            ctrl.tiles.count == 20 && ctrl.tiles.allSatisfy { $0.channel != nil }
        }
        XCTAssertTrue(initialReady, "initial 20 tiles did not load: \(ctrl.tiles.map { $0.channel?.id ?? "" })")
        let shown = NSApp.windows.filter(\.isVisible).map(\.frame)
        XCTAssertFalse(shown.contains { OffscreenGeometry.intersectsAny($0, screens: NSScreen.screens.map(\.frame)) })

        let initialIDs = ctrl.tiles.map { $0.channel?.id ?? "" }
        XCTAssertEqual(initialIDs[4], "France24.fr@English")
        XCTAssertEqual(initialIDs[5], "tagesschau24.de@SD")
        XCTAssertEqual(initialIDs[19], "ABCNews.au@Sydney")
        let tile5Ready = await waitUntil(15) { ctrl.tiles[5].player.currentItem != nil }
        XCTAssertTrue(tile5Ready)
        let germanyItemBefore = try XCTUnwrap(ctrl.tiles[5].player.currentItem)

        // Replace France (tile 4) with an off-wall channel through the real QuickSwitch pick handler.
        ctrl.showQuickSwitch(for: 4)
        qs.onPick?(custom)
        qs.close()
        let replaced = await waitUntil(15) { ctrl.tiles[4].channel?.id == custom.id }
        XCTAssertTrue(replaced, "tile 4 did not switch to custom: \(ctrl.tiles[4].channel?.id ?? "")")
        var expected = initialIDs
        expected[4] = custom.id
        XCTAssertEqual(ctrl.tiles.map { $0.channel?.id ?? "" }, expected,
                       "replacing tile 4 must not shift neighbors or drop Australia")
        XCTAssertTrue(ctrl.tiles[5].player.currentItem === germanyItemBefore,
                      "neighbor tile 5 must not reload when tile 4 is replaced")

        // Now test automatic session replacement followed by a second resolve pass.
        ctrl.exit("reset for auto-replacement check")
        let (model2, ctrl2, qs2) = makeController(channels: defaultCatalog(extra: [custom]))
        model2.prefs.batmanOverrides = [:]
        ctrl2.enter()
        let ready2 = await waitUntil(15) {
            ctrl2.tiles.count == 20 && ctrl2.tiles.allSatisfy { $0.channel != nil }
        }
        XCTAssertTrue(ready2)
        // Simulate France 24 exhausting on tile 4 -> auto-replaced by Franceinfo.
        ctrl2.tiles[4].onExhausted?(4)
        let autoReplaced = await waitUntil(15) { ctrl2.tiles[4].channel?.id == "Franceinfo.fr@SD" }
        XCTAssertTrue(autoReplaced, "tile 4 expected Franceinfo.fr@SD, got \(ctrl2.tiles[4].channel?.id ?? "")")

        // Trigger a second resolveLineup pass by swapping tile 0.
        ctrl2.showQuickSwitch(for: 0)
        qs2.onPick?(custom)
        qs2.close()
        let swapped0 = await waitUntil(15) { ctrl2.tiles[0].channel?.id == custom.id }
        XCTAssertTrue(swapped0)
        let afterIDs = ctrl2.tiles.map { $0.channel?.id ?? "" }
        XCTAssertEqual(afterIDs[4], "Franceinfo.fr@SD", "session replacement must stay at tile 4")
        XCTAssertEqual(afterIDs[5], "tagesschau24.de@SD", "tile 5 must stay Germany")
        XCTAssertEqual(afterIDs[19], "ABCNews.au@Sydney", "Australia must stay at tile 19")
        XCTAssertFalse(afterIDs.contains { BatmanLineup.sameChannel($0, "France24.fr@English") },
                       "failed channel France24.fr must not return on a later resolve pass")
    }
}
