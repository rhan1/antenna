import AppKit

MainActor.assumeIsolated {
    let options = LaunchOptions.parse(CommandLine.arguments)
    if let path = options.batSheet { exit(BatGlyph.writeSheet(to: path) ? 0 : 1) }
    if options.offscreen && (!options.isSelfTest || !options.muted) {
        let error = "--offscreen requires --self-test and --muted"
        if let path = options.out, let data = try? JSONSerialization.data(withJSONObject: ["errors": [error]]) { try? data.write(to: URL(fileURLWithPath: path)) }
        fputs(error + "\n", stderr)
        exit(1)
    }
    PirateStartView.prepare()
    Offscreen.isOn = options.offscreen
    Offscreen.size = options.virtualScreen
    let app = NSApplication.shared
    let delegate = AppDelegate(options: options)
    app.delegate = delegate
    app.setActivationPolicy(options.offscreen ? .prohibited : (options.isSelfTest ? .accessory : .regular))
    withExtendedLifetime(delegate) { app.run() }
}
