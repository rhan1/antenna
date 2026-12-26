import AVFoundation
import AntennaCore
import AppKit
import Combine
import CoreGraphics
import SwiftUI

/// Catalog fetcher that always fails, for offline proofs.
struct FailingFetcher: CatalogFetcher {
    struct Offline: Error {}
    func fetch(_ name: String) async throws -> Data { throw Offline() }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate, NSMenuItemValidation {
    let options: LaunchOptions
    private(set) var model: AppModel!
    private var playerWindow: PlayerWindow?
    private var rootView: PlayerRootView?
    private var channelStarts: AnyCancellable?
    private(set) var fullScreenController: FullScreenController?
    var fullScreenProof: FullScreenProof?
    private var fullScreenMenuItem: NSMenuItem?
    private(set) var batmanController: BatmanController?
    private var batmanMenuItem: NSMenuItem?
    private var batmanCaptionsMenuItem: NSMenuItem?
    private var finishingSelfTest = false
    private var batmanResult: [String: Any]?
    private var guideModel: GuideModel?
    private(set) var guideController: GuideWindowController?
    private(set) var quickSwitchController: QuickSwitchController?
    private var continuity: PlayerContinuityProbe?
    private var quickSwitchProbe: QuickSwitchProbe?
    private var dataDir: URL!
    private var regionSettings: RegionSettingsIntegration?
    private var guideStore: GuideSourcesStore?
    private var directoryStore: DirectoryStore!
    private(set) var directoryPreload: Task<Void, Never>?
    /// Player window frame when the picture moved into the guide; restored exactly on pop-out.
    private var frameBeforeDock: NSRect?
    private var displayBeforeDock: NSNumber?
    private var channelMenu = NSMenu(title: "Channel")
    private var castMenuController: CastMenuController?
    private var tempDataDir: URL?
    private var launchErrors: [String] = []
    private var appWasActive = false
    private var activeObserver: NSObjectProtocol?
    private var requestedChannelPending = false
    private var regionGateProof: RegionGateProof?
    private var castProof: CastProof?
    private var guideDockedForProof = false
    private var guidePoppedForProof = false

    init(options: LaunchOptions) {
        self.options = options
        super.init()
        appWasActive = NSApp.isActive
        activeObserver = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.appWasActive = true }
        }
    }

    // MARK: Launch

    func applicationDidFinishLaunching(_ notification: Notification) {
        if options.isSelfTest, let phase = options.settingsCredentialsPhase {
            let began = Date()
            let ok = options.muted && options.credentialsFile.map { SettingsSelfTest.credentials(phase: phase, file: URL(fileURLWithPath: $0)) } == true
            let result: [String: Any] = ["ok": ok, "phase": phase, "seconds": Date().timeIntervalSince(began)]
            if let path = options.out, let bytes = try? JSONSerialization.data(withJSONObject: result, options: [.sortedKeys]) {
                try? bytes.write(to: URL(fileURLWithPath: path))
            }
            exit(ok ? 0 : 1)
        }
        let defaults: UserDefaults
        let dataDir: URL
        if options.isSelfTest {
            // Self-test never touches the real preferences or the real Application Support folder. Its defaults
            // suite is a plist at an absolute path inside a scratch folder (removed at exit), so nothing is left
            // in ~/Library/Preferences. `--defaults-suite <name or absolute path>` keeps a suite across runs.
            let scratchBase = options.dataDir.map { URL(fileURLWithPath: $0, isDirectory: true) } ?? FileManager.default.temporaryDirectory
            let scratch = scratchBase.appendingPathComponent("antenna-selftest-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
            try? FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
            tempDataDir = scratch
            if let named = options.defaultsSuite {
                if named.hasPrefix("/") {
                    try? FileManager.default.createDirectory(at: URL(fileURLWithPath: named).deletingLastPathComponent(), withIntermediateDirectories: true)
                }
                defaults = UserDefaults(suiteName: named)!
            } else {
                defaults = UserDefaults(suiteName: scratch.appendingPathComponent("defaults").path)!
            }
            if let d = options.dataDir {
                dataDir = URL(fileURLWithPath: d, isDirectory: true)
            } else {
                dataDir = scratch.appendingPathComponent("data", isDirectory: true)
            }
        } else {
            defaults = .standard
            dataDir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Antenna", isDirectory: true)
        }
        self.dataDir = dataDir
        let fetcher: CatalogFetcher = options.offlineCatalog ? FailingFetcher() : HTTPCatalogFetcher()
        let store = CatalogStore(cacheDirectory: dataDir, fetcher: fetcher, includeNonHLS: MPVEngine.isAvailable)
        directoryStore = DirectoryStore(cacheDirectory: dataDir, fetcher: fetcher)
        // One program guide store (G2) shared by the guide window and the hover bar's now/next.
        let guideFolder = GuideDirectoryResolver(folderFile: dataDir.appendingPathComponent("Guide/folder"))
        let guideList = GuideModel.guideMapURL().map { GuideListUpdate(builtIn: $0, directory: dataDir) }
        // Self-tests use the built-in list and fetch no other.
        guideStore = (options.isSelfTest ? GuideModel.guideMapURL() : guideList?.newest).map { GuideSourcesStore(cacheDirectory: dataDir, mapURL: $0, fallbackURL: GuideModel.guideMapURL(), fetcher: HTTPGuideFetcher(resolver: guideFolder)) }
        // The guide store is the only schedule source: it downloads each source file at most once per 6 h and shares it with the grid.
        let schedule = ScheduleService(providers: guideStore.map { [GuideSourcesScheduleProvider(store: $0)] } ?? [])
        let prefs = Preferences(defaults: defaults)
        if options.isSelfTest, let recents = options.seedRecents { prefs.recents = recents }
        if options.isSelfTest, let pins = options.seedPins { prefs.pinned = pins }
        model = AppModel(prefs: prefs, store: store, schedule: schedule,
                         logos: LogoCache(directory: dataDir.appendingPathComponent("Logos", isDirectory: true)),
                         forceMuted: options.muted, availabilityStore: AvailabilityStore(cacheDirectory: dataDir, isSelfTest: options.isSelfTest, checkAvailability: options.checkAvailability))
        model.directoryStore = directoryStore
        model.isSelfTest = options.isSelfTest
        model.playerController.selfTest = options.isSelfTest
        // Self-tests never watch the real network: path changes there are injected, never observed.
        model.playerController.startRecovery(monitor: options.isSelfTest ? nil : SystemNetworkPathMonitor())
        if options.isSelfTest, let path = options.regionFixtureCatalog,
           let bytes = try? Data(contentsOf: URL(fileURLWithPath: path)) {
            let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
            if let fixture = try? decoder.decode(Catalog.self, from: bytes) { model.setCatalogForTesting(fixture) }
        }
        regionSettings = RegionSettingsIntegration(model: model, dataDirectory: dataDir,
            credentialsFile: options.credentialsFile.map { URL(fileURLWithPath: $0) })
        if options.isSelfTest, let id = options.regionAlwaysChannel {
            model.regionRouter.settings.channelOverrides[id] = .always
        }
        if options.isSelfTest {
            for id in options.regionAlwaysChannels ?? [] { model.regionRouter.settings.channelOverrides[id] = .always }
        }
        if options.isSelfTest && options.settingsRoundTrip {
            Task {
                let ok: Bool
                if options.muted {
                    ok = (try? await SettingsSelfTest.saveTestRoundTrip(dataDirectory: dataDir.appendingPathComponent("SettingsRoundTrip"))) == true
                } else { ok = false }
                if let path = options.out, let bytes = try? JSONSerialization.data(withJSONObject: ["ok": ok]) {
                    try? bytes.write(to: URL(fileURLWithPath: path))
                }
                if let d = tempDataDir { try? FileManager.default.removeItem(at: d) }
                exit(ok ? 0 : 1)
            }
            return
        }
        buildMainMenu()
        showPlayerWindow(activate: !options.offscreen && (!options.isSelfTest || options.allowsPrimaryDisplayForProof))
        if options.allowsPrimaryDisplayForProof && !options.offscreen {
            // Native menus and key panels need an active app on the explicitly
            // approved primary display. Other self-tests keep their background behavior.
            NSApp.activate()
        }
        startPlayback()
        // Picture first; then the guide's large list, so the first Cmd-G does not read it on the main thread.
        GuideModel.whenPlaying(model.playerController, maxWait: 8) { [weak self] in
            guard let self, let store = self.directoryStore else { return }
            self.directoryPreload = Task.detached(priority: .userInitiated) { _ = store.loadCached() }
        }
        if options.isSelfTest, let raw = options.settingsPreview,
           let provider = RegionSettingsStore.Provider(rawValue: raw) { regionSettings?.preview(provider) }

        if options.isSelfTest {
            runSelfTest()
        } else {
            model.casting.discover()
            model.refreshCatalogIfNeeded()
            if let guideList { Task.detached(priority: .utility) { await guideList.refresh() } }
            if !options.offscreen { NSApp.activate() }
        }
    }

    private func startPlayback() {
        if options.isSelfTest, options.regionSwitches != nil { return }
        guard options.channelName != nil || options.channel != nil else { model.playLaunchChannel(); return }
        if let text = options.channel, let url = URL(string: text), ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.user == nil, url.password == nil {
            model.play(Channel(id: "custom:\(text)", name: url.host ?? "Stream", streams: [StreamSource(url: url)]))
            return
        }
        func find() -> Channel? {
            if let name = options.channelName { return ChannelSearch.preferred(named: name, in: model.catalog.channels) }
            return options.channel.flatMap { model.channel(id: $0) }
        }
        if let channel = find(), options.channelName == nil || channel.country?.isEmpty == false {
            model.play(channel); return
        }
        requestedChannelPending = true
        // A fixture is already a complete catalog. Other missing IDs must wait for refresh, never play the default.
        if options.regionFixtureCatalog == nil { model.refreshCatalogIfNeeded(force: true) }
        Task { [self] in
            await model.catalogRefreshTask?.value
            guard requestedChannelPending else { return }
            requestedChannelPending = false
            if let channel = find() { model.play(channel) }
            else { launchErrors.append("Requested channel was not found in the catalog."); rootView?.skipStartScreen() }
        }
    }

    // MARK: Player window

    private func initialFrame() -> CGRect {
        if options.offscreen {
            let f = options.frame ?? CGRect(x: 0, y: 0, width: 640, height: 360)
            return CGRect(x: Offscreen.virtualScreen.minX + f.minX, y: Offscreen.virtualScreen.minY + f.minY, width: f.width, height: f.height)
        }
        if let frame = options.frame {
            return options.isSelfTest && options.frameUsesAppKitCoordinates
                ? frame : ScreenGeometry.appKitRect(fromTopLeft: frame)
        }
        let saved = FrameRules.launchFrame(saved: model.prefs.savedFrame, displays: ScreenGeometry.displays)
        return ScreenGeometry.appKitRect(fromTopLeft: saved)
    }

    func showPlayerWindow(activate: Bool) {
        if playerWindow == nil {
            let frame = initialFrame()
            let w = PlayerWindow(frame: frame)
            let root = PlayerRootView(model: model)
            root.onOpenGuide = { [weak self] in self?.openGuide(nil) }
            root.onQuickSwitch = { [weak self] in self?.openQuickSwitch(nil) }
            root.onToggleFullScreen = { [weak self] in self?.togglePlayerFullScreen(nil) }
            root.onToggleBatman = { [weak self] in self?.toggleBatmanMode(nil) }
            w.contentView = root
            w.delegate = self
            w.setFrame(frame, display: false)
            playerWindow = w
            rootView = root
            root.showStartScreen()
            let fullScreen = FullScreenController(window: w, root: root, prefs: model.prefs, selfTest: options.isSelfTest,
                allowPrimaryDisplay: options.allowsPrimaryDisplayForProof)
            fullScreen.onChange = { [weak self] active in
                self?.fullScreenMenuItem?.title = active ? "Exit Full Screen" : "Enter Full Screen"
            }
            fullScreenController = fullScreen
            // A channel started while the player is closed brings the window back: no sound without a picture.
            channelStarts = model.$current.dropFirst().sink { [weak self] _ in
                DispatchQueue.main.async { self?.showPlayerForStartedChannel() }
            }
            if let p = options.pointer { root.simulatedPointer = p }
        }
        guard let w = playerWindow else { return }
        if activate && !options.offscreen {
            w.makeKeyAndOrderFront(nil)
        } else {
            // Self-test: bring the window to the front of its (normal) level without activating the app or taking keyboard focus.
            w.orderFrontRegardless()
        }
        w.makeFirstResponder(rootView)
    }

    private func showPlayerForStartedChannel(activate: Bool = false) {
        guard let w = playerWindow, !w.isVisible, guideController?.isOpen != true, batmanController?.isActive != true,
              model.playerController.hasActivePlayback || model.casting.isActive else { return }
        if w.isMiniaturized { w.deminiaturize(nil) }
        showPlayerWindow(activate: activate)
    }

    func windowWillClose(_ notification: Notification) {
        if (notification.object as? NSWindow) === playerWindow {
            fullScreenController?.exit()
            model.stopPlayback() // no audio from a closed window
        }
    }

    func windowDidMove(_ notification: Notification) { saveFrame(notification) }
    func windowDidResize(_ notification: Notification) { saveFrame(notification) }

    private func saveFrame(_ notification: Notification) {
        guard !options.offscreen, let w = notification.object as? PlayerWindow, w === playerWindow, w.isVisible,
              !w.isPlayerFullScreen else { return }
        model.prefs.savedFrame = ScreenGeometry.topLeftRect(fromAppKit: w.frame)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if guideController?.isOpen == true {
            guideController?.show(activate: true)
        } else if playerWindow?.isVisible != true {
            showPlayerWindow(activate: true)
            model.resumeIfStopped()
        }
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    // MARK: Actions

    // MARK: Guide (docked picture)

    private func ensureGuide() -> GuideWindowController {
        if let g = guideController { return g }
        let gm = GuideModel(app: model, directoryStore: directoryStore, guideStore: guideStore)
        let g = GuideWindowController(guide: gm)
        g.onPopOut = { [weak self] in self?.popOutPlayer() }
        g.onToggleBatman = { [weak self] in self?.toggleBatmanMode(nil) }
        guideModel = gm
        guideController = g
        return g
    }

    /// Moves the live picture from the floating window into the guide (same player, same video output) and hides the floating window.
    @objc func openGuide(_ sender: Any?) {
        batmanController?.exit("guide")
        let g = ensureGuide()
        model.refreshCatalogIfNeeded()
        Task { await model.availabilityStore.setGuideOpen(true) }
        if g.isOpen, g.dockedView != nil { g.show(activate: !options.isSelfTest); return }
        if playerWindow == nil { showPlayerWindow(activate: false) }
        guard let w = playerWindow, let root = rootView else { return }
        let screen = ScreenGeometry.display(containing: w.frame)
        // Off-screen proof, so a test can run in the background: `--offscreen`, or a player framed outside
        // every display, docks into a guide that is also kept outside every display.
        let offscreenProof = options.isSelfTest && (options.offscreen || screen == nil)
        if options.isSelfTest && !offscreenProof {
            guard let screen, screen.frame.origin != .zero || options.allowsPrimaryDisplayForProof else {
                launchErrors.append("Secondary display required for guide proof")
                return
            }
        }
        fullScreenController?.exit()
        if options.isSelfTest { guideDockedForProof = true }
        if !model.playerController.hasActivePlayback { model.resumeIfStopped() }
        frameBeforeDock = w.frame
        displayBeforeDock = screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
        if options.offscreen {
            let offset = options.frame?.origin ?? .zero
            g.window.setFrameOrigin(NSPoint(x: Offscreen.virtualScreen.minX + offset.x, y: Offscreen.virtualScreen.minY + offset.y))
        } else if offscreenProof {
            g.window.setFrameOrigin(NSPoint(x: w.frame.minX, y: w.frame.minY))
        } else if !g.hasSavedFrame, let screen = screen ?? NSScreen.main { g.center(on: screen) }
        let placeholder = NSView(frame: root.frame)
        w.contentView = placeholder
        root.isDocked = true
        g.dock(root)
        w.orderOut(nil)
        g.show(activate: !options.isSelfTest)
    }

    /// Puts the picture back in the floating window at its saved frame and closes the guide.
    @objc func popOutPlayer() {
        Task { await model.availabilityStore.setGuideOpen(false) }
        guard let g = guideController, let root = g.undock() as? PlayerRootView, let w = playerWindow else {
            guideController?.hideSilently()
            return
        }
        root.isDocked = false
        root.autoresizingMask = [.width, .height]
        w.contentView = root
        if let f = frameBeforeDock {
            w.setFrame(fullScreenController?.restoredFrame(f, on: displayBeforeDock) ?? f, display: false)
        }
        g.hideSilently()
        if options.isSelfTest { guidePoppedForProof = true }
        if options.isSelfTest { w.orderFrontRegardless() } else { w.makeKeyAndOrderFront(nil) }
        w.makeFirstResponder(root)
    }

    @objc func openGuideSearch(_ sender: Any?) {
        openGuide(sender)
        guideController?.focusSearch()
    }

    @objc func toggleGuide(_ sender: Any?) {
        if guideController?.isOpen == true { popOutPlayer() } else { openGuide(sender) }
    }

    private func ensureQuickSwitchController() -> QuickSwitchController {
        if let controller = quickSwitchController { return controller }
        let gm = guideModel
        let controller = QuickSwitchController(
            model: model,
            nowTitle: { [weak self] c in (gm ?? self?.guideModel)?.current(for: c)?.title },
            flag: { [weak self] code in self?.model.catalog.countries.first { $0.code == code }?.flag ?? "" },
            openGuide: { [weak self] in self?.openGuide(nil) },
            directoryStore: directoryStore)
        quickSwitchController = controller
        return controller
    }

    @objc func openQuickSwitch(_ sender: Any?) {
        if let controller = batmanController, controller.isActive { controller.showQuickSwitch(); return }
        _ = ensureQuickSwitchController()
        let referenceWindow = guideController?.isOpen == true ? guideController?.window : playerWindow
        let screen = referenceWindow.flatMap { ScreenGeometry.display(containing: $0.frame) }
        if options.isSelfTest && !options.offscreen {
            guard let screen, screen.frame.origin != .zero || options.allowsPrimaryDisplayForProof else {
                launchErrors.append("Secondary display required for Quick Switch proof")
                return
            }
        }
        let quality = guideController?.window.isKeyWindow == true ? guideController?.guide.filter.minQualityLines : nil
        // Full screen raises the player above the menu bar; the search box goes one layer above it, as on the Batman wall.
        let level: NSWindow.Level = fullScreenController?.isFullScreen == true
            ? NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 2) : .floating
        quickSwitchController?.show(on: screen, level: level, qualityMinimum: quality)
    }

    @objc func toggleFavoriteCurrent(_ sender: Any?) {
        if batmanController?.isActive != true, let c = model.current { model.toggleFavorite(c.id) }
    }

    @objc func playFavoriteItem(_ sender: NSMenuItem) {
        model.playFavorite(sender.tag)
        batmanController?.exit("favorite")
        if playerWindow?.isVisible != true && guideController?.isOpen != true { showPlayerWindow(activate: true) }
    }

    @objc func playPinnedItem(_ sender: NSMenuItem) {
        model.playPinned(sender.tag)
        batmanController?.exit("pin")
        if playerWindow?.isVisible != true && guideController?.isOpen != true { showPlayerWindow(activate: true) }
    }

    @objc func toggleMuteItem(_ sender: Any?) { model.toggleMute() }
    @objc func showSettings(_ sender: Any?) {
        batmanController?.exit("settings")
        regionSettings?.show()
        // Full screen lies above ordinary windows: Settings on that screen would be hidden behind it.
        if fullScreenController?.isFullScreen == true, let picture = playerWindow?.frame,
           let settings = regionSettings?.controller?.window, settings.frame.intersects(picture) {
            fullScreenController?.exit()
        }
    }

    @objc func togglePlayerFullScreen(_ sender: Any?) {
        guard batmanController?.isActive != true else { return }
        if guideController?.isOpen == true { popOutPlayer() }
        fullScreenController?.toggle()
    }

    @objc func toggleBatmanMode(_ sender: Any?) {
        if batmanController == nil {
            if playerWindow == nil { showPlayerWindow(activate: false) }
            guard let window = playerWindow, let root = rootView else { return }
            let controller = BatmanController(model: model, window: window, root: root, options: options,
                prepareEntry: { [weak self] in
                    guard let self else { return }
                    if self.guideController?.isOpen == true { self.popOutPlayer() }
                    self.fullScreenController?.exit()
                }, quickSwitch: { [unowned self] in self.ensureQuickSwitchController() })
            controller.makeTranscriber = { [weak controller] language in
                guard await BatmanTranscriber.supports(language: language),
                      let service = BatmanTranscriber(language: language) else { return nil }
                if let controller, let index = controller.audibleIndex, controller.tiles.indices.contains(index) {
                    let tile = controller.tiles[index]
                    if let url = (tile.player.currentItem?.asset as? AVURLAsset)?.url {
                        service.httpHeaders = tile.channel?.streams.first { $0.url == url }?.httpHeaders ?? [:]
                    }
                }
                return service
            }
            controller.onChange = { [weak self] in self?.updateBatmanMenus() }
            controller.pressButtonForProof = { [weak self] in self?.rootView?.onToggleBatman() }
            controller.onLaunchError = { [weak self] in self?.launchErrors.append($0) }
            batmanController = controller
        }
        batmanController?.toggle()
        updateBatmanMenus()
    }

    @objc func toggleBatmanCaptions(_ sender: Any?) {
        if let controller = batmanController { controller.toggleCaptions() }
        else { model.prefs.batmanCaptions.toggle() }
        updateBatmanMenus()
    }

    private func updateBatmanMenus() {
        batmanMenuItem?.state = batmanController?.isActive == true ? .on : .off
        batmanCaptionsMenuItem?.state = model.prefs.batmanCaptions ? .on : .off
    }

    @objc func reloadChannel(_ sender: Any?) {
        if let wall = batmanController, wall.isActive { wall.reloadTiles(); return }
        if model.casting.isActive { model.casting.reload() }
        else if model.casting.stoppedOnTV { model.casting.playHere() }
        else { model.playerController.reload() }
        if playerWindow?.isMiniaturized != true { showPlayerForStartedChannel(activate: true) }
    }
    @objc func actualSize(_ sender: Any?) { resizePlayer(to: FrameRules.defaultSize) }
    @objc func doubleSize(_ sender: Any?) { resizePlayer(to: CGSize(width: FrameRules.defaultSize.width * 2, height: FrameRules.defaultSize.height * 2)) }

    private func resizePlayer(to size: CGSize) {
        guard let w = playerWindow, guideController?.isOpen != true, batmanController?.isActive != true else { return }
        fullScreenController?.exit()
        let f = w.frame
        var sized = NSRect(x: f.minX, y: f.maxY - size.height, width: size.width, height: size.height)
        func overlap(_ d: DisplayInfo) -> CGFloat {
            let i = d.frame.intersection(ScreenGeometry.topLeftRect(fromAppKit: f))
            return i.isNull ? 0 : i.width * i.height
        }
        if let screen = fullScreenController?.displays().filter({ overlap($0) > 0 }).max(by: { overlap($0) < overlap($1) }) {
            sized = ScreenGeometry.appKitRect(fromTopLeft: FrameRules.fitted(ScreenGeometry.topLeftRect(fromAppKit: sized), on: screen))
        }
        w.setFrame(sized, display: true, animate: false)
    }

    // MARK: Menus

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        // The player lives in the guide then; its own window is hidden and gets its old frame back.
        if item.action == #selector(actualSize(_:)) || item.action == #selector(doubleSize(_:)) { return guideController?.isOpen != true }
        return true
    }

    private func buildMainMenu() {
        let main = NSMenu()

        let appItem = NSMenuItem()
        let appMenu = NSMenu(title: "Antenna")
        appMenu.addItem(withTitle: "About Antenna", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        let settings = appMenu.addItem(withTitle: "Settings…", action: #selector(showSettings(_:)), keyEquivalent: ",")
        settings.target = self
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide Antenna", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let hideOthers = appMenu.addItem(withTitle: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(withTitle: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit Antenna", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        main.addItem(appItem)

        let editItem = NSMenuItem()
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        main.addItem(editItem)

        let channelItem = NSMenuItem()
        channelMenu.delegate = self
        channelItem.submenu = channelMenu
        main.addItem(channelItem)
        rebuildChannelMenu(channelMenu)

        let viewItem = NSMenuItem()
        let view = NSMenu(title: "View")
        view.addItem(withTitle: "Actual Size (668 x 376)", action: #selector(actualSize(_:)), keyEquivalent: "0").target = self
        view.addItem(withTitle: "Double Size", action: #selector(doubleSize(_:)), keyEquivalent: "").target = self
        view.addItem(.separator())
        let reload = view.addItem(withTitle: "Reload Channel", action: #selector(reloadChannel(_:)), keyEquivalent: "r")
        reload.target = self
        view.addItem(.separator())
        let fullScreen = view.addItem(withTitle: "Enter Full Screen", action: #selector(togglePlayerFullScreen(_:)), keyEquivalent: "f")
        fullScreen.keyEquivalentModifierMask = [.control, .command]
        fullScreen.target = self
        fullScreenMenuItem = fullScreen
        view.addItem(.separator())
        let batman = view.addItem(withTitle: "Batman Mode", action: #selector(toggleBatmanMode(_:)), keyEquivalent: "b")
        batman.keyEquivalentModifierMask = [.command]
        batman.target = self
        batmanMenuItem = batman
        let captions = view.addItem(withTitle: "Show Captions", action: #selector(toggleBatmanCaptions(_:)), keyEquivalent: "")
        captions.target = self
        batmanCaptionsMenuItem = captions
        updateBatmanMenus()
        viewItem.submenu = view
        main.addItem(viewItem)

        let windowItem = NSMenuItem()
        let window = NSMenu(title: "Window")
        window.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        window.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        window.addItem(.separator())
        window.addItem(withTitle: "Bring All to Front", action: #selector(NSApplication.arrangeInFront(_:)), keyEquivalent: "")
        windowItem.submenu = window
        main.addItem(windowItem)
        NSApp.windowsMenu = window

        NSApp.mainMenu = main
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        if menu === channelMenu { rebuildChannelMenu(menu) }
    }

    private func favoriteItems(withShortcuts: Bool) -> [NSMenuItem] {
        // Pins own Cmd-1 to Cmd-4; a number no pin uses still plays that favorite.
        let pinCount = model.pinnedChannels.count
        return model.favoriteChannels.prefix(9).enumerated().map { i, ch in
            let item = NSMenuItem(title: ch.name, action: #selector(playFavoriteItem(_:)), keyEquivalent: withShortcuts && i >= pinCount ? "\(i + 1)" : "")
            item.target = self
            item.tag = i
            item.state = ch.id == model.current?.id ? .on : .off
            return item
        }
    }

    private func pinnedItems() -> [NSMenuItem] {
        model.pinnedChannels.enumerated().map { i, ch in
            let item = NSMenuItem(title: ch.name, action: #selector(playPinnedItem(_:)), keyEquivalent: "\(i + 1)")
            item.target = self
            item.tag = i
            item.state = ch.id == model.current?.id ? .on : .off
            return item
        }
    }

    private func rebuildChannelMenu(_ menu: NSMenu) {
        menu.removeAllItems()
        let castController = CastMenuController(session: model.casting, anchor: rootView)
        castController.sessionIsSelfTest = options.isSelfTest
        castMenuController = castController
        let cast = NSMenuItem(title: "Cast To", action: nil, keyEquivalent: "")
        cast.submenu = castController.menu()
        menu.addItem(cast)
        menu.addItem(.separator())
        let pins = pinnedItems()
        if !pins.isEmpty {
            for item in pins { menu.addItem(item) }
            menu.addItem(.separator())
        }
        for item in favoriteItems(withShortcuts: true) { menu.addItem(item) }
        menu.addItem(.separator())
        let isFav = model.current.map { model.isFavorite($0.id) } ?? false
        let fav = NSMenuItem(title: isFav ? "Remove Current Channel from Favorites" : "Add Current Channel to Favorites",
                             action: #selector(toggleFavoriteCurrent(_:)), keyEquivalent: "d")
        fav.target = self
        fav.isEnabled = model.current != nil
        menu.addItem(fav)
        menu.addItem(.separator())
        let guide = NSMenuItem(title: "Guide…", action: #selector(toggleGuide(_:)), keyEquivalent: "g")
        guide.target = self
        menu.addItem(guide)
        let qs = NSMenuItem(title: "Quick Switch…", action: #selector(openQuickSwitch(_:)), keyEquivalent: "k")
        qs.target = self
        menu.addItem(qs)
        // Round-1 shortcuts Cmd-L and Cmd-F open the guide too, without extra visible menu items.
        for key in ["l", "f"] {
            let hidden = NSMenuItem(title: "Guide (\(key.uppercased()))", action: key == "f" ? #selector(openGuideSearch(_:)) : #selector(openGuide(_:)), keyEquivalent: key)
            hidden.target = self
            hidden.isHidden = true
            hidden.allowsKeyEquivalentWhenHidden = true
            menu.addItem(hidden)
        }
    }

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let menu = NSMenu()
        let batman = menu.addItem(withTitle: "Batman Mode", action: #selector(toggleBatmanMode(_:)), keyEquivalent: "")
        batman.target = self
        batman.state = batmanController?.isActive == true ? .on : .off
        menu.addItem(.separator())
        if model.casting.isActive {
            let stop = NSMenuItem(title: "Stop Casting", action: #selector(stopCasting(_:)), keyEquivalent: "")
            stop.target = self
            menu.addItem(stop)
            menu.addItem(.separator())
        }
        for item in favoriteItems(withShortcuts: false) { menu.addItem(item) }
        menu.addItem(.separator())
        let mute = NSMenuItem(title: model.isSilent ? "Unmute" : "Mute", action: #selector(toggleMuteItem(_:)), keyEquivalent: "")
        mute.target = self
        menu.addItem(mute)
        let guide = NSMenuItem(title: "Guide…", action: #selector(openGuide(_:)), keyEquivalent: "")
        guide.target = self
        menu.addItem(guide)
        return menu
    }

    @objc private func stopCasting(_ sender: Any?) { model.casting.stop() }

    static func dump(_ menu: NSMenu, indent: String = "") -> String {
        var out = ""
        for item in menu.items {
            if item.isSeparatorItem { out += "\(indent)----\n"; continue }
            let sub = item.submenu?.title ?? ""
            let title = sub.isEmpty ? item.title : sub
            var line = indent + (item.state == .on ? "✓ " : "  ") + title
            if !item.keyEquivalent.isEmpty {
                var mods = ""
                if item.keyEquivalentModifierMask.contains(.control) { mods += "⌃" }
                if item.keyEquivalentModifierMask.contains(.option) { mods += "⌥" }
                if item.keyEquivalentModifierMask.contains(.shift) { mods += "⇧" }
                if item.keyEquivalentModifierMask.contains(.command) { mods += "⌘" }
                line += "    \(mods)\(item.keyEquivalent.uppercased())"
            }
            if item.isHidden { line += "    (hidden; shortcut only)" }
            out += line + "\n"
            if let sub = item.submenu { out += dump(sub, indent: indent + "    ") }
        }
        return out
    }

    // MARK: Self-test

    private func runSelfTest() {
        let seconds = options.selfTestSeconds ?? 30
        // A file left by an earlier run must not count as this run's screenshot; unlink never removes a folder.
        for path in SelfTestVerdict.screenshots(options) { unlink(path) }
        if options.batman {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                guard let self, !self.finishingSelfTest else { return }
                // Enter once the normal player is playing (max 20 s) so the exact-restore comparison is meaningful.
                GuideModel.whenPlaying(self.model.playerController, maxWait: 20) { [weak self] in
                    guard let self, !self.finishingSelfTest else { return }
                    // --batman-via-button drives the hover bar button's own action closure (no synthesized clicks).
                    if self.options.batmanViaButton { self.rootView?.onToggleBatman() } else { self.toggleBatmanMode(nil) }
                }
            }
        }
        if let at = options.fullScreenAt, at.isFinite, at >= 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + at) { [self] in
                guard options.muted, let window = playerWindow,
                      (options.offscreen || (ScreenGeometry.display(containing: window.frame).map { $0.frame.origin != .zero } ?? false) || options.allowsPrimaryDisplayForProof) else {
                    launchErrors.append("Full-screen hover proof requires muted playback on the secondary display.")
                    return
                }
                fullScreenController?.enter()
            }
        }
        if options.castTo != nil {
            let proof = CastProof(model: model, options: options, window: { [weak self] in self?.playerWindow })
            castProof = proof
            proof.start()
        }
        if options.regionMeasure || options.regionSwitches != nil {
            let proof = RegionGateProof(model: model, switches: options.regionSwitches,
                finish: { [weak self] in self?.finishSelfTest() })
            regionGateProof = proof
            proof.start()
        }
        if options.refreshCatalog || options.quickSwitch != nil {
            model.refreshCatalogIfNeeded(force: options.refreshCatalog)
        } else if options.openGuide || options.showBrowser {
            // The guide needs the full catalog; a fresh self-test data folder has only the built-in seed channels.
            // Fetched once the stream is playing (as the guide's own downloads are), so it never slows the picture's start.
            GuideModel.whenPlaying(model.playerController, maxWait: 6) { [weak self] in self?.model.refreshCatalogIfNeeded() }
        }
        if options.showBrowser {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [self] in
                openGuide(nil)
                if let q = options.browserSearch { guideModel?.filter.searchText = q }
            }
        }
        if let query = options.countryPicker {
            let at = (options.guideOpenAt ?? 2) + 8
            DispatchQueue.main.asyncAfter(deadline: .now() + at) { [self] in guideModel?.countryPickerTestQuery = query }
        }
        if let path = options.capture {
            let at = options.captureAt ?? max(1, seconds - 2)
            DispatchQueue.main.asyncAfter(deadline: .now() + at) { [self] in
                if let n = playerWindow?.windowNumber { Self.captureWindow(n, to: path) }
            }
        }
        if let path = options.captureBrowser {
            DispatchQueue.main.asyncAfter(deadline: .now() + max(2, seconds - 1)) { [self] in
                if let n = guideController?.window.windowNumber { Self.captureWindow(n, to: path) }
            }
        }
        let probe = PlayerContinuityProbe(player: model.playerController.player)
        continuity = probe
        let qs = QuickSwitchProbe(delegate: self)
        quickSwitchProbe = qs
        var shotOptions = options
        if options.castMenuAt != nil, let path = options.shot {
            shotOptions.shot = nil
            let at = options.shotAt ?? max(1, seconds - 2)
            if at.isFinite {
                // Native menu tracking runs its own loop; common-mode timers still fire.
                let timer = Timer(timeInterval: max(0.01, at), repeats: false) { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let self, let window = self.shotTargetWindow() else { return }
                        _ = self.writeShot(window, to: path)
                    }
                }
                RunLoop.main.add(timer, forMode: .common)
            }
        }
        SelfTestGuide.schedule(options: shotOptions, guide: self, quickSwitch: options.quickSwitch == nil ? nil : qs, continuity: probe,
                               shotWindow: { [weak self] in self?.shotTargetWindow() },
                               shotWriter: { [weak self] w, path in self?.writeShot(w, to: path) ?? false })
        scheduleFullScreenProof(continuity: probe)
        if options.openGuide {
            // Grid render timing: jump to row 5,000 once the full list, the directory and the guide data are loaded
            // (1.5 s after the last of them, so the number is the grid's, not a concurrent JSON parse's).
            let deadline = Date().addingTimeInterval(seconds - 2.5)
            var readySince: Date?
            func poll() {
                guard let g = guideController, Date() < deadline else { measureJumps(); return }
                let ready = g.guide.rows.count > 5000 && g.guide.directory != nil && g.guide.snapshot != nil
                if ready { readySince = readySince ?? Date() } else { readySince = nil }
                if let r = readySince, Date().timeIntervalSince(r) >= 1.5 { measureJumps(); return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { poll() }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { poll() }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [self] in finishSelfTest() }
    }

    private func measureJumps() {
        guard jumpTimings.isEmpty, let g = guideController, g.guide.rows.count > 5000 else { return }
        let saved = g.grid.offset
        jumpTimings = [5000, 2500, 7500, 5000].map { row in
            let ms = g.grid.measureJump(toRow: row)
            let split = g.grid.lastJumpSplit
            let drawMs: Double = (split.draw * 10).rounded() / 10
            let flushMs: Double = (split.flush * 10).rounded() / 10
            jumpSplits.append([Double(row), drawMs, flushMs])
            return ms
        }
        jumpMeasuredAt = (Date().timeIntervalSince(launchTime) * 10).rounded() / 10
        g.grid.setOffset(saved)
        filterTimingMs = g.guide.lastFilterMs
    }

    private let launchTime = Date()
    private var jumpMeasuredAt: Double = -1
    private var jumpTimings: [Double] = []
    private var jumpSplits: [[Double]] = []
    private var filterTimingMs: Double = -1

    /// Batman's live layer wall takes priority; otherwise Quick Switch, the guide, then the player.
    private func shotTargetWindow() -> NSWindow? {
        if let wall = batmanController?.window { return wall }
        if options.settingsPreview != nil, let window = regionSettings?.controller?.window { return window }
        if let q = quickSwitchController, q.isOpen, let w = q.panelWindow { return w }
        if let g = guideController, g.isOpen { return g.window }
        return playerWindow
    }

    /// Writes the window's own image; the live picture is composited from the last decoded frame
    /// (the IOSurface-backed video layer does not render through cacheDisplay).
    private func writeShot(_ w: NSWindow, to path: String) -> Bool {
        if options.offscreen {
            Self.captureWindow(w.windowNumber, to: path)
            if NSImage(contentsOfFile: path) != nil { return true }
            return WindowShot.write(w, to: path)
        }
        if w === batmanController?.window {
            try? FileManager.default.removeItem(atPath: path)
            Self.captureWindow(w.windowNumber, to: path)
            return NSImage(contentsOfFile: path) != nil
        }
        if options.isSelfTest, let proof = castProof, proof.menuIsOpenForCapture {
            // Query public window metadata, then capture only this process's popup
            // overlapping the test player. Never capture the desktop or another app.
            let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] ?? []
            let playerRect = ScreenGeometry.topLeftRect(fromAppKit: w.frame)
            let menu = windows.first { info in
                guard info[kCGWindowOwnerPID as String] as? Int == Int(getpid()),
                      let level = info[kCGWindowLayer as String] as? Int,
                      level >= NSWindow.Level.popUpMenu.rawValue,
                      let bounds = info[kCGWindowBounds as String] as? [String: Any],
                      let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary) else { return false }
                return rect.intersects(playerRect)
            }
            guard let number = menu?[kCGWindowNumber as String] as? Int else {
                proof.recordMenuCapture(succeeded: false, windowID: nil)
                return false
            }
            try? FileManager.default.removeItem(atPath: path)
            Self.captureWindow(number, to: path)
            let succeeded = NSImage(contentsOfFile: path) != nil
            proof.recordMenuCapture(succeeded: succeeded, windowID: number)
            return succeeded
        }
        if options.isSelfTest, options.settingsPreview != nil,
           let controller = regionSettings?.controller, controller.window === w {
            Task { _ = await controller.writeSelfTestShot(to: URL(fileURLWithPath: path)) }
            return true
        }
        let frame = model.playerController.latestFrameImage()
        let written: Bool
        if let root = rootView, root.window === w, let content = w.contentView {
            let video = content.convert(root.videoRectForShot, from: root)
            let fitted = GuideGridView.aspectFit(model.playerController.lastFrameSize, in: video)
            written = WindowShot.writeComposited(w, videoFrame: frame, videoRect: fitted,
                overlays: root.subviews.filter { !($0 is VideoView) }, cornerRadius: root.layer?.cornerRadius ?? 0, to: path)
        } else {
            written = WindowShot.write(w, to: path)
        }
        guard written else { return false }
        if options.countryPicker != nil, w === guideController?.window {
            // The popover is a child window that cacheDisplay cannot draw. The window server captures a child window
            // together with its parent, so capturing the popover gives the guide with the open picker.
            // Only this process's windows are considered: the smallest one inside the guide other than the guide.
            let guideRect = ScreenGeometry.topLeftRect(fromAppKit: w.frame)
            let infos = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
            let popover = infos.compactMap { info -> (Int, CGFloat)? in
                guard info[kCGWindowOwnerPID as String] as? Int == Int(getpid()),
                      let number = info[kCGWindowNumber as String] as? Int, number != w.windowNumber,
                      let bounds = info[kCGWindowBounds as String] as? [String: Any],
                      let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary),
                      guideRect.contains(rect), rect.width < guideRect.width / 2 else { return nil }
                return (number, rect.width * rect.height)
            }.min { $0.1 < $1.1 }
            if let (number, _) = popover { Self.captureWindow(number, to: path) }
        }
        return true
    }

    static func captureWindow(_ number: Int, to path: String) {
        if Offscreen.isOn {
            if let window = NSApp.windows.first(where: { $0.windowNumber == number }) { _ = WindowShot.write(window, to: path) }
            return
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        p.arguments = ["-x", "-o", "-l", "\(number)", path]
        try? p.run()
        p.waitUntilExit()
    }

    private func finishSelfTest() {
        guard !finishingSelfTest else { return }
        finishingSelfTest = true
        Task { [self] in
            if let controller = batmanController { batmanResult = await controller.finishProof() }
            writeSelfTestResult()
        }
    }

    private func writeSelfTestResult() {
        if requestedChannelPending {
            requestedChannelPending = false
            launchErrors.append("Requested channel could not be resolved before the self-test ended.")
        }
        let pc = model.playerController
        let player = pc.player
        let size = pc.presentationSize
        let advanced = pc.secondsAdvanced
        let playing: Bool = {
            if case .playing = pc.phase { return pc.isPlaying }
            return false
        }()
        let frame = playerWindow.map { ScreenGeometry.topLeftRect(fromAppKit: $0.frame) } ?? .zero
        let playerWindows = NSApp.windows.filter { $0 is PlayerWindow }.count
        let visibleFrames = NSApp.windows.filter(\.isVisible).map(\.frame)
        var result: [String: Any] = [
            "offscreen": options.offscreen,
            "windowFrames": visibleFrames.map { [$0.minX, $0.minY, $0.width, $0.height] },
            "windowsIntersectingScreens": visibleFrames.filter { OffscreenGeometry.intersectsAny($0, screens: NSScreen.screens.map(\.frame)) }.count,
            "appWasActive": appWasActive || NSApp.isActive,
            "avItemStatus": player.currentItem?.status.rawValue ?? -1,
            "avTrackTypes": player.currentItem?.tracks.compactMap { $0.assetTrack?.mediaType.rawValue } ?? [],
            "avTimeControl": player.timeControlStatus.rawValue,
            "avWaitingReason": player.reasonForWaitingToPlay?.rawValue ?? "",
            "route": pc.route,
            "routeCountry": pc.routeCountry,
            "routeSetupSeconds": pc.routeSetupSeconds,
            "relayRunning": model.regionRouter.relayIsRunning,
            "relayBytes": model.regionRouter.relayStats?.bytesRelayed ?? 0,
            "relayRecoveries": model.regionRouter.relayStats?.playbackRecoveries ?? 0,
            "guideDockedAndPoppedOut": guideDockedForProof && guidePoppedForProof,
            "unavailableReason": pc.unavailableReason ?? "",
            "routeFailureReason": pc.unavailableReason ?? "",
            "engine": pc.engineName,
            "engineLoadCount": pc.mpvEngine?.snapshot.loadCount ?? 0,
            "engineStats": pc.mpvEngine?.snapshot.engineStats ?? [:],
            "engineSetupSeconds": pc.engineSetupSeconds,
            "codecProbeSeconds": pc.codecProbeSeconds,
            "styleMask": playerWindow?.styleMask.rawValue ?? 0,
            "muteButtonRect": { let r = rootView?.muteButtonRectForProof ?? .zero; return [r.minX, r.minY, r.width, r.height] }(),
            "barRect": { let r = rootView?.barRectForProof ?? .zero; return [r.minX, r.minY, r.width, r.height] }(),
            "isFullScreen": fullScreenController?.isFullScreen ?? false,
            "secondaryDisplay": playerWindow.flatMap { ScreenGeometry.display(containing: $0.frame) }.map { $0.frame.origin != .zero } ?? false,
            "hoverBarChannels": model.hoverBarChannels.map(\.id),
            "recents": model.recents,
            "pinned": model.pinned,
            "playing": playing,
            "presentationWidth": Int(size.width),
            "presentationHeight": Int(size.height),
            "secondsAdvanced": (advanced * 10).rounded() / 10,
            "muted": player.isMuted,
            "windowLevel": playerWindow?.level.rawValue ?? -1,
            "frame": [frame.minX, frame.minY, frame.width, frame.height],
            "cornerRadius": rootView?.layer?.cornerRadius ?? 0,
            "channel": model.current?.id ?? "",
            "channelName": model.current?.name ?? "",
            "errors": pc.errors + launchErrors,
            "unavailable": pc.isUnavailable,
            "nowNextText": model.nowNextText ?? "",
            "lastFrameWidth": Int(pc.lastFrameSize.width),
            "lastFrameHeight": Int(pc.lastFrameSize.height),
            "accessLog": (player.currentItem?.accessLog()?.events ?? []).suffix(4).map {
                ["indicatedBitrate": Int($0.indicatedBitrate), "observedBitrate": Int($0.observedBitrate), "switchBitrate": Int($0.switchBitrate), "stalls": $0.numberOfStalls, "dropped": $0.numberOfDroppedVideoFrames, "seconds": Int($0.durationWatched)]
            },
            "startupSeconds": pc.startupSeconds.map { ($0 * 10).rounded() / 10 } ?? -1,
            "everUnavailable": pc.everUnavailable,
            "playerWindowCount": playerWindows,
            "windowNumber": playerWindow?.windowNumber ?? -1,
            "barVisible": rootView?.barVisible ?? false,
            "muteButtonVisible": rootView?.muteVisible ?? false,
            "unavailableLineVisible": rootView?.unavailableVisible ?? false,
            "catalogChannels": model.catalog.channels.count,
            "savedMuted": model.prefs.muted,
            "lastChannelSaved": model.prefs.lastChannelID ?? "",
        ]
        if let c = continuity {
            result.merge(SelfTestGuide.fields(guide: self, quickSwitch: quickSwitchProbe, continuity: c)) { _, new in new }
        }
        if let fields = batmanResult { result.merge(fields) { _, value in value } }
        if let proof = regionGateProof { result.merge(proof.fields()) { _, value in value } }
        if let proof = castProof { result.merge(proof.fields()) { _, value in value } }
        if let proof = fullScreenProof {
            result.merge(proof.fields()) { _, new in new }
        }
        if let name = options.channelName {
            result["channelNameRequested"] = name
            result["channelNameMatched"] = model.current?.name.localizedCaseInsensitiveCompare(name) == .orderedSame
        }
        if let g = guideController {
            result["guideWindowLevel"] = g.window.level.rawValue
            result["guideLayout"] = g.debugLayout
            result["guideFrame"] = { let f = ScreenGeometry.topLeftRect(fromAppKit: g.window.frame); return [f.minX, f.minY, f.width, f.height] }()
            result["guideContentSize"] = [g.window.contentLayoutRect.width, g.window.contentLayoutRect.height]
            result["guideRevision"] = g.guide.revision
            result["guideSnapshotLoaded"] = g.guide.snapshot != nil
            result["directoryLoaded"] = g.guide.directory != nil
            result["selectedRow"] = g.guide.selectedRowID ?? ""
            result["selectedProgram"] = g.guide.selectedProgram?.title ?? ""
            result["filterMs"] = (filterTimingMs * 10).rounded() / 10
            result["firstRows"] = g.guide.rows.prefix(8).map(\.name)
        }
        result["jumpRenderMs"] = jumpTimings.map { ($0 * 10).rounded() / 10 }
        result["jumpSplitsRowDrawFlush"] = jumpSplits
        result["jumpMeasuredAtSeconds"] = jumpMeasuredAt
        if let f = frameBeforeDock {
            let t = ScreenGeometry.topLeftRect(fromAppKit: f)
            result["frameBeforeDock"] = [t.minX, t.minY, t.width, t.height]
        }
        result["playerWindowVisible"] = playerWindow?.isVisible ?? false
        if let path = options.dumpMenus {
            rebuildChannelMenu(channelMenu)
            var text = "MAIN MENU\n" + Self.dump(NSApp.mainMenu ?? NSMenu())
            if let dock = applicationDockMenu(NSApp) { text += "\nDOCK MENU\n" + Self.dump(dock) }
            try? text.write(toFile: path, atomically: true, encoding: .utf8)
        }
        let failures = SelfTestVerdict.failures(result, options: options, launchErrors: launchErrors)
        result["selfTestFailures"] = failures
        if let out = options.out, let data = try? JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: URL(fileURLWithPath: out))
        }
        model.stopPlayback()
        model.prefs.defaults.synchronize()
        Task {
            await regionSettings?.shutdown()
            await model.casting.waitForStop()
            if let d = tempDataDir { try? FileManager.default.removeItem(at: d) }
            exit(failures.isEmpty ? 0 : 1)
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        batmanController?.exit()
        model?.stopPlayback()
        guard regionSettings != nil else { return .terminateNow }
        Task {
            await regionSettings?.shutdown()
            if let model { await model.casting.waitForStop() }
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
