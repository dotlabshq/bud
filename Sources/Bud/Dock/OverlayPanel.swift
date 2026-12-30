import AppKit
import SwiftUI

/// Dock'un hemen üstünde duran, saydam ve odak almayan pencere.
final class OverlayPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)) + 1)
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenNone]
        ignoresMouseEvents = true
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        isMovable = false
    }

    /// Dock'un üstüne ve ekranın altına taşabilsin.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

/// SwiftUI içeriğinin üstünde tıklamaları yakalar.
final class ClickView: NSView {
    /// Ekran koordinatıyla.
    var onClick: ((CGPoint) -> Void)?
    var contextMenu: (() -> NSMenu?)?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseUp(with event: NSEvent) { onClick?(NSEvent.mouseLocation) }
    override func mouseDown(with event: NSEvent) {}
    override func rightMouseDown(with event: NSEvent) {
        contextMenu?()?.popUp(positioning: nil, at: convert(event.locationInWindow, from: nil), in: self)
    }
}

/// Damlanın malzemesi.
enum DropMaterial {
    case glass, solid

    /// Liquid Glass macOS 26 ile geldi; öncesinde ve "Saydamlığı Azalt" açıkken düz renk.
    static func resolve(preferSolid: Bool) -> DropMaterial {
        guard #available(macOS 26, *), !preferSolid, !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency else { return .solid }
        return .glass
    }
}

@MainActor
final class DropViewModel: ObservableObject {
    @Published var scene = DropScene()
    @Published var placement: DropPlacement?
    @Published var material = DropMaterial.solid
    @Published var showGuides = false
}

private struct GlassShape: Shape {
    var outline: Path
    func path(in rect: CGRect) -> Path { outline }
}

struct DropView: View {
    @ObservedObject var model: DropViewModel
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        if let p = model.placement {
            let toView = CGAffineTransform(scaleX: p.scale, y: p.scale).translatedBy(x: -p.canvas.minX, y: -p.canvas.minY)
            ZStack {
                if model.material == .glass, #available(macOS 26, *) {
                    var t = toView
                    let path = model.scene.glass.body.copy(using: &t) ?? CGMutablePath()
                    if !path.isEmpty {
                        // Cam doğrudan bu biçimle çizilirse koyu bir kenar ve Dock'la birleşen yerde ikinci bir çizgi çıkıyor.
                        // Bu yüzden pencereden büyük bir cam, damlanın biçimiyle kesiliyor.
                        Color.clear.glassEffect(.regular, in: Rectangle()).padding(-20).mask(GlassShape(outline: Path(path)))
                    }
                }
                Canvas { ctx, _ in
                    var ctx = ctx
                    ctx.concatenate(toView)
                    // Değerler gerçek Dock'tan ölçüldü (macOS 27, koyu görünüm): ton farkı ve kenar çizgisi
                    let glass = model.material == .glass
                    model.scene.drawGlass(in: ctx, fill: glass ? glassTint : solidFill, edge: .white.opacity(scheme == .dark ? 0.26 : 0.5),
                                          line: 1 / p.scale)
                    model.scene.drawContents(in: ctx, ink: glass && scheme == .light ? .black.opacity(0.8) : .white)
                    if model.showGuides { drawGuides(ctx, p) }
                }
            }
        }
    }

    private var glassTint: Color { scheme == .dark ? .black.opacity(0.15) : .clear }

    /// Dock'un tonuna yakın; beyaz yazı iki görünümde de okunur.
    private var solidFill: Color {
        let c = scheme == .dark ? Color(white: 0.27) : Color(red: 0.42, green: 0.45, blue: 0.49)
        return c.opacity(reduceTransparency ? 1 : 0.82)
    }

    /// Geliştirici: Dock'un hesaplanan sağ kenarı, üst ve alt çizgisi.
    private func drawGuides(_ ctx: GraphicsContext, _ p: DropPlacement) {
        var g = Path()
        let c = p.canvas
        if p.layout == .dock {
            g.move(to: CGPoint(x: K.D, y: c.minY)); g.addLine(to: CGPoint(x: K.D, y: c.maxY))
            for y in [K.CY - K.dockH / 2, K.CY + K.dockH / 2] {
                g.move(to: CGPoint(x: c.minX, y: y)); g.addLine(to: CGPoint(x: K.D + 30, y: y))
            }
        } else {
            g.move(to: CGPoint(x: K.cornerRight, y: c.minY)); g.addLine(to: CGPoint(x: K.cornerRight, y: c.maxY))
        }
        ctx.stroke(g, with: .color(.red), lineWidth: 1 / p.scale)
    }
}
