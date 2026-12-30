import AppKit

// Giriş noktası. Dock'ta simge göstermeyen bir menü çubuğu uygulaması olarak başlıyoruz.
// main.swift ana iş parçacığında çalışır; assumeIsolated bunu derleyiciye söyler.
MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    withExtendedLifetime(delegate) {
        app.run()
    }
}
