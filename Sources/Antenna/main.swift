import AppKit

MainActor.assumeIsolated {
    let options = LaunchOptions.parse(CommandLine.arguments)
    BatStyle.selected = options.batStyle.flatMap(BatStyle.init(rawValue:)) ?? .current
    TerminalTheme.on = options.theme == "terminal"
    GuideFilterBarOption.style = options.filterBar?.uppercased().first.flatMap { "ABC".contains($0) ? $0 : nil }
    if let path = options.batSheet { exit(BatGlyph.writeSheet(to: path) ? 0 : 1) }
    if let result = CastCredentialAudit.runIfRequested(options: options, arguments: CommandLine.arguments) { exit(result) }
    let app = NSApplication.shared
    let delegate = AppDelegate(options: options)
    app.delegate = delegate
    if options.offscreen {
        let size = options.virtualScreen ?? CGSize(width: 1800, height: 1169)
        ScreenGeometry.offscreenDisplay = NSRect(x: -30000, y: 0, width: size.width, height: size.height)
    }
    app.setActivationPolicy(options.offscreen ? .prohibited : options.isSelfTest ? .accessory : .regular)
    withExtendedLifetime(delegate) { app.run() }
}
