import CoreGraphics
import Foundation

/// Command-line options. Normal launches pass none; `--self-test` is for unattended proof runs.
struct LaunchOptions {
    var batmanLineup: [String]?
    var batmanDeadTile: Int?
    var regionAlwaysChannels: [String]?
    var batman = false
    var batmanSeconds: Double?
    var batmanCaptions = false
    var batmanFocus: Int?
    var batmanEnlarge: Int?
    var batmanHover: Int?
    var batmanViaButton = false
    var selfTestSeconds: Double?
    var offscreen = false
    var virtualScreen = CGSize(width: 1800, height: 1169)
    var muted = false
    var allowPrimaryDisplay = false
    var channel: String?
    var channelName: String?
    var fullScreenCycles: Int?
    var fullScreenAt: Double?
    var seedRecents: [String]?
    var seedPins: [String]?
    var frame: CGRect?
    var frameUsesAppKitCoordinates = false
    var out: String?
    var dataDir: String?
    var refreshCatalog = false
    var pointer: CGPoint?
    var defaultsSuite: String?
    var capture: String?
    var captureAt: Double?
    var showBrowser = false
    var browserSearch: String?
    var browserSection: String?
    var browserSelect: String?
    var captureBrowser: String?
    var dumpMenus: String?
    var offlineCatalog = false
    var openGuide = false
    var guideOpenAt: Double?
    var filterCountry: String?
    var selectRow: Int?
    var quickSwitch: String?
    /// Self-test: open the guide's country picker with this text typed (shown in the guide `--shot`).
    var countryPicker: String?
    /// Self-test: open this Batman tile's menu and write the wall with the menu to `batmanMenuShot`.
    var batmanMenu: Int?
    var batmanMenuShot: String?
    var batmanMenuAt: Double?
    var qualityMenuShot: String?
    var qualityMenuAt: Double?
    var shot: String?
    var shotAt: Double?
    var guideSize: CGSize?
    var favoritesOnly = false
    var popOutAt: Double?
    var guideCloseRoute: String?
    var guideCycles: Int?
    var runsGuideCycles: Bool { guideCycles != nil || guideCloseRoute != nil }
    var checkAvailability = false
    var clickRow: Int?
    var filterCategory: String?
    var filterQuality: Int?
    var hideUnavailable: Bool?
    var settingsPreview: String?
    var settingsCredentialsPhase: String?
    var credentialsFile: String?
    var regionAlwaysChannel: String?
    var settingsRoundTrip = false
    var regionSwitches: Int?
    var regionMeasure = false
    var regionFixtureCatalog: String?
    var castTo: String?
    var castSwitch: String?
    var castStopAfter: Double?
    var castEndpoint: String?
    var castMenuAt: Double?
    /// Self-test: write the bat symbol at 16, 32 and 128 pt on dark and light to this PNG, then exit.
    var batSheet: String?

    var isSelfTest: Bool { selfTestSeconds != nil }
    var allowsPrimaryDisplayForProof: Bool { isSelfTest && muted && allowPrimaryDisplay }

    static func parse(_ args: [String]) -> LaunchOptions {
        var o = LaunchOptions()
        var i = 1
        func value() -> String? {
            guard i + 1 < args.count else { return nil }
            i += 1
            return args[i]
        }
        while i < args.count {
            switch args[i] {
            case "--region-switches": o.regionSwitches = value().flatMap(Int.init)
            case "--region-measure": o.regionMeasure = true
            case "--region-fixture-catalog": o.regionFixtureCatalog = value()
            case "--cast-to": o.castTo = value()
            case "--cast-switch": o.castSwitch = value()
            case "--cast-stop-after": o.castStopAfter = value().flatMap(Double.init)
            case "--cast-endpoint": o.castEndpoint = value()
            case "--bat-sheet": o.batSheet = value()
            case "--cast-menu-at": o.castMenuAt = value().flatMap(Double.init)
            case "--settings-preview": o.settingsPreview = value()
            case "--settings-credentials-phase": o.settingsCredentialsPhase = value()
            case "--credentials-file": o.credentialsFile = value()
            case "--region-always-channel": o.regionAlwaysChannel = value()
            case "--settings-roundtrip": o.settingsRoundTrip = true
            case "--batman-lineup": o.batmanLineup = value()?.split(separator: ",").map(String.init)
            case "--batman-dead-tile": o.batmanDeadTile = value().flatMap(Int.init)
            case "--region-always-channels": o.regionAlwaysChannels = value()?.split(separator: ",").map(String.init)
            case "--batman": o.batman = true
            case "--batman-seconds": o.batmanSeconds = value().flatMap(Double.init)
            case "--batman-captions": o.batmanCaptions = true
            case "--batman-focus": o.batmanFocus = value().flatMap(Int.init)
            case "--batman-enlarge": o.batmanEnlarge = value().flatMap(Int.init)
            case "--batman-hover": o.batmanHover = value().flatMap(Int.init)
            case "--batman-via-button": o.batmanViaButton = true
            case "--self-test": o.selfTestSeconds = value().flatMap(Double.init)
            case "--offscreen": o.offscreen = true
            case "--virtual-screen":
                if let v = value() {
                    let p = v.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
                    if p.count == 2, p.allSatisfy({ $0.isFinite && $0 > 0 }) { o.virtualScreen = CGSize(width: p[0], height: p[1]) }
                }
            case "--muted": o.muted = true
            case "--allow-primary-display": o.allowPrimaryDisplay = true
            case "--channel": o.channel = value()
            case "--channel-name": o.channelName = value()
            case "--fullscreen-cycle": o.fullScreenCycles = value().flatMap(Int.init) ?? 0
            case "--full-screen-at": o.fullScreenAt = value().flatMap(Double.init)
            case "--seed-recents": o.seedRecents = value()?.split(separator: ",").map(String.init)
            case "--seed-pins": o.seedPins = value()?.split(separator: ",").map(String.init)
            case "--appkit-frame": o.frameUsesAppKitCoordinates = true
            case "--frame":
                if let v = value() {
                    let p = v.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
                    if p.count == 4 { o.frame = CGRect(x: p[0], y: p[1], width: p[2], height: p[3]) }
                }
            case "--out": o.out = value()
            case "--data-dir": o.dataDir = value()
            case "--refresh-catalog": o.refreshCatalog = true
            case "--offline-catalog": o.offlineCatalog = true
            case "--pointer":
                if let v = value() {
                    let p = v.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
                    if p.count == 2 { o.pointer = CGPoint(x: p[0], y: p[1]) }
                }
            case "--defaults-suite": o.defaultsSuite = value()
            case "--capture": o.capture = value()
            case "--capture-at": o.captureAt = value().flatMap(Double.init)
            case "--show-browser": o.showBrowser = true
            case "--browser-search": o.browserSearch = value()
            case "--browser-section": o.browserSection = value()
            case "--browser-select": o.browserSelect = value()
            case "--capture-browser": o.captureBrowser = value()
            case "--open-guide": o.openGuide = true
            case "--guide-open-at": o.guideOpenAt = value().flatMap(Double.init)
            case "--filter-country": o.filterCountry = value()
            case "--select-row": o.selectRow = value().flatMap(Int.init)
            case "--quick-switch": o.quickSwitch = value()
            case "--country-picker": o.countryPicker = value()
            case "--batman-menu": o.batmanMenu = value().flatMap(Int.init)
            case "--batman-menu-shot": o.batmanMenuShot = value()
            case "--batman-menu-at": o.batmanMenuAt = value().flatMap(Double.init)
            case "--quality-menu-shot": o.qualityMenuShot = value()
            case "--quality-menu-at": o.qualityMenuAt = value().flatMap(Double.init)
            case "--shot": o.shot = value()
            case "--shot-at": o.shotAt = value().flatMap(Double.init)
            case "--guide-size":
                if let v = value() {
                    let p = v.split(separator: ",", omittingEmptySubsequences: false)
                    if p.count == 2,
                       let width = Double(p[0].trimmingCharacters(in: .whitespaces)),
                       let height = Double(p[1].trimmingCharacters(in: .whitespaces)),
                       width.isFinite, height.isFinite, width > 0, height > 0 {
                        o.guideSize = CGSize(width: width, height: height)
                    }
                }
            case "--favorites-only": o.favoritesOnly = true
            case "--pop-out-at": o.popOutAt = value().flatMap(Double.init)
            case "--dump-menus": o.dumpMenus = value()
            case "--guide-close-route": o.guideCloseRoute = value()?.lowercased() ?? ""
            case "--guide-cycles": o.guideCycles = value().flatMap(Int.init) ?? 0
            case "--check-availability": o.checkAvailability = true
            case "--click-row": o.clickRow = value().flatMap(Int.init)
            case "--filter-quality":
                if let raw = value()?.lowercased() {
                    o.filterQuality = ["4k": 2160, "fullhd": 1080, "hd": 720][raw] ?? Int(raw)
                    if ![2160, 1080, 720].contains(o.filterQuality ?? 0) { o.filterQuality = nil }
                }
            case "--filter-category": o.filterCategory = value()
            case "--show-unavailable": o.hideUnavailable = false
            case "--hide-unavailable":
                if i + 1 < args.count {
                    switch args[i + 1].lowercased() {
                    case "0", "false", "no", "off":
                        i += 1
                        o.hideUnavailable = false
                    case "1", "true", "yes", "on":
                        i += 1
                        o.hideUnavailable = true
                    default:
                        o.hideUnavailable = true
                    }
                } else {
                    o.hideUnavailable = true
                }
            default: break // Finder may pass -psn_… and similar; ignore anything unknown.
            }
            i += 1
        }
        if !o.isSelfTest {
            o.batmanLineup = nil
            o.batmanDeadTile = nil
            o.regionAlwaysChannels = nil
            o.batman = false
            o.batmanSeconds = nil
            o.batmanCaptions = false
            o.batmanFocus = nil
            o.batmanEnlarge = nil
            o.batmanHover = nil
            o.batmanViaButton = false
            o.fullScreenAt = nil
            o.seedRecents = nil
            o.seedPins = nil
        }
        return o
    }
}
