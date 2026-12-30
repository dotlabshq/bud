import AppKit

// Entry point. We start as a menu bar app without a Dock icon.
// main.swift runs on the main thread; assumeIsolated tells the compiler so.
MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    withExtendedLifetime(delegate) {
        app.run()
    }
}
