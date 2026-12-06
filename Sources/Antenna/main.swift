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
    app.setActivationPolicy(options.isSelfTest ? .accessory : .regular)
    withExtendedLifetime(delegate) { app.run() }
}
