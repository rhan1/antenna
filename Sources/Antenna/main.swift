import AppKit

MainActor.assumeIsolated {
    let options = LaunchOptions.parse(CommandLine.arguments)
    let app = NSApplication.shared
    let delegate = AppDelegate(options: options)
    app.delegate = delegate
    app.setActivationPolicy(options.isSelfTest ? .accessory : .regular)
    withExtendedLifetime(delegate) { app.run() }
}
