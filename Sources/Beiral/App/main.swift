import AppKit

if CommandLine.arguments.contains(LanguageProbe.flag) {
    LanguageProbe.run()
    exit(0)
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    // The rename copies data before anything reads it.
    Rename.runAtLaunch()
    let delegate = AppDelegate()
    app.delegate = delegate
    withExtendedLifetime(delegate) { app.run() }
}
