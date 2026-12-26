import AppKit

if CommandLine.arguments.contains(LanguageProbe.flag) {
    LanguageProbe.run()
    exit(0)
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    // A troca de nome copia os dados antes de qualquer coisa os ler.
    Rename.runAtLaunch()
    let delegate = AppDelegate()
    app.delegate = delegate
    withExtendedLifetime(delegate) { app.run() }
}
