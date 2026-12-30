import AppKit

/// Where the drop is drawn: the transform from reference space to the screen.
struct DropPlacement: Equatable {
    var layout: DropLayout
    var scale: Double           // s = Dock height / 60
    /// The screen position (AppKit) of (D, CY) in reference space, or of (cornerRight, cornerEdgeY) in the corner layout.
    var anchor: CGPoint
    var screen: CGRect
    /// Usable width between the Dock's edge and the right edge of the screen, in reference units.
    var room: Double

    /// The area the window covers, in reference space.
    var canvas: CGRect {
        switch layout {
        case .dock:
            return CGRect(x: K.D - 20, y: K.CY - 45, width: min(room + 28, 470), height: 90)
        case .corner:
            return CGRect(x: K.cornerRight - 460, y: K.cornerEdgeY - 100, width: 472, height: 100)
        }
    }

    var referenceAnchor: CGPoint {
        layout == .dock ? CGPoint(x: K.D, y: K.CY) : CGPoint(x: K.cornerRight, y: K.cornerEdgeY)
    }

    var panelFrame: CGRect {
        let c = canvas, a = referenceAnchor
        return CGRect(x: anchor.x + (c.minX - a.x) * scale, y: anchor.y - (c.maxY - a.y) * scale,
                      width: c.width * scale, height: c.height * scale)
    }

    func reference(from p: CGPoint) -> CGPoint {
        let a = referenceAnchor
        return CGPoint(x: a.x + (p.x - anchor.x) / scale, y: a.y - (p.y - anchor.y) / scale)
    }

    /// Next to the Dock if its frame is known, or from the bottom right of the screen if it is unknown or there is no room.
    static func resolve(dock: CGRect?, screen: CGRect, dockHeightHint: Double) -> DropPlacement {
        if let dock, dock.height > 20 {
            let s = dock.height / K.dockH
            let room = (screen.maxX - dock.maxX - 8) / s
            if room >= K.left + K.dropW {
                return DropPlacement(layout: .dock, scale: s, anchor: CGPoint(x: dock.maxX, y: dock.midY), screen: screen, room: room)
            }
        }
        let s = max(0.7, min(1.5, dockHeightHint / K.dockH))
        return DropPlacement(layout: .corner, scale: s, anchor: CGPoint(x: screen.maxX - 12 * s, y: screen.minY), screen: screen, room: 400)
    }
}

/// Reads the real Dock's position without asking for permission.
/// `CoreDockGetRect` is an undocumented macOS call (not allowed on the App Store). If it is ever removed,
/// the drop falls back to the corner layout. The only documented way would be asking for Accessibility access.
@MainActor
enum DockLocator {
    private typealias GetRect = @convention(c) (UnsafeMutablePointer<CGRect>) -> Void
    private static let getRect: GetRect? = {
        let path = "/System/Library/Frameworks/ApplicationServices.framework/Frameworks/HIServices.framework/HIServices"
        guard let library = dlopen(path, RTLD_LAZY), let symbol = dlsym(library, "CoreDockGetRect") else { return nil }
        return unsafeBitCast(symbol, to: GetRect.self)
    }()

    static func placement(insetRight: Double, insetHeight: Double) -> DropPlacement? {
        guard let main = NSScreen.screens.first else { return nil }
        let prefs = UserDefaults(suiteName: "com.apple.dock")
        let atBottom = (prefs?.string(forKey: "orientation") ?? "bottom") == "bottom" && prefs?.bool(forKey: "autohide") != true
        let reserved = atBottom ? dockFrame(mainHeight: main.frame.maxY) : nil
        let screen = reserved.flatMap { d in NSScreen.screens.first { $0.frame.contains(CGPoint(x: d.midX, y: d.midY)) } } ?? main
        let dock = reserved.map(glass).map {
            CGRect(x: $0.minX, y: $0.minY - insetHeight / 2, width: $0.width + insetRight, height: $0.height + insetHeight)
        }
        let visible = screen.visibleFrame.minY - screen.frame.minY
        return .resolve(dock: dock, screen: screen.frame, dockHeightHint: visible > 30 ? visible : K.dockH)
    }

    /// Finds the visible glass inside the area the Dock reserves.
    /// Measured on macOS 27, icon size 36: the area is 56 pt from the bottom, the glass 6–55 pt; same width.
    nonisolated static func glass(reserved r: CGRect) -> CGRect {
        CGRect(x: r.minX, y: r.minY + 6, width: r.width, height: max(0, r.height - 7))
    }

    /// The area the Dock reserves, in AppKit coordinates (the call counts from the top left).
    private static func dockFrame(mainHeight: CGFloat) -> CGRect? {
        guard let getRect else { return nil }
        var r = CGRect.zero
        getRect(&r)
        guard r.width > 40, r.height > 20 else { return nil }
        return CGRect(x: r.minX, y: mainHeight - r.maxY, width: r.width, height: r.height)
    }
}
