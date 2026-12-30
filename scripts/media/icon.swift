// The app icon: one large drop with liquid and three droplets.
import SwiftUI

private struct Bead { var x, y, diameter: Double; var level: Double? }

@MainActor func appIcon() -> CGImage {
    // In a space of 122 units across the plate, centered on (0, 0)
    let beads = [Bead(x: -19, y: 8, diameter: 62, level: 0.48), Bead(x: 32, y: -8, diameter: 22),
                 Bead(x: 18, y: -37, diameter: 17), Bead(x: 43, y: -34, diameter: 11)]
    let side = 824.0, unit = side / 122
    let view = Canvas { ctx, _ in
        let plate = Path(roundedRect: CGRect(x: 100, y: 100, width: side, height: side), cornerRadius: 185, style: .continuous)
        var c = ctx
        c.addFilter(.shadow(color: .black.opacity(0.3), radius: 12, y: 10))
        c.fill(plate, with: .linearGradient(Gradient(colors: [rgb(0x2F636A), rgb(0x0F2629)]), startPoint: CGPoint(x: 512, y: 100), endPoint: CGPoint(x: 512, y: 924)))

        c = ctx
        c.clip(to: plate)
        c.fill(Path(ellipseIn: CGRect(x: 60, y: -260, width: 904, height: 720)),
               with: .radialGradient(Gradient(colors: [.white.opacity(0.16), .clear]), center: CGPoint(x: 512, y: 100), startRadius: 0, endRadius: 450))
        c.translateBy(x: 512, y: 512)
        c.scaleBy(x: unit, y: unit)

        var glass = Path()
        for b in beads { glass.addEllipse(in: circle(b, 1)) }
        let box = glass.boundingRect
        var shadowed = c
        shadowed.addFilter(.shadow(color: .black.opacity(0.28), radius: 4, y: 3))
        shadowed.fill(glass, with: .linearGradient(Gradient(colors: [rgb(0xBFDCDE).opacity(0.85), rgb(0x5A8D93).opacity(0.75)]),
                                                   startPoint: CGPoint(x: 0, y: box.minY), endPoint: CGPoint(x: 0, y: box.maxY)))

        for b in beads {
            guard let level = b.level else { continue }
            let r = b.diameter / 2 * 0.87, top = b.y + r - 2 * r * level
            var inside = c
            inside.clip(to: Path(ellipseIn: circle(b, 0.87)))
            var p = Path()
            p.move(to: CGPoint(x: b.x - r, y: b.y + r + 1))
            for i in 0...48 {
                let t = Double(i) / 24 - 1
                p.addLine(to: CGPoint(x: b.x + r * t, y: top + sin(t * 3 + 0.6) * r * 0.085))
            }
            p.addLine(to: CGPoint(x: b.x + r, y: b.y + r + 1))
            inside.fill(p, with: .linearGradient(Gradient(colors: [DropScene.claude, DropScene.claude.opacity(0.86)]),
                                                 startPoint: CGPoint(x: 0, y: top), endPoint: CGPoint(x: 0, y: b.y + r)))
        }

        var edge = c
        edge.clip(to: glass)
        edge.stroke(glass, with: .color(rgb(0xEAF7F8).opacity(0.95)), lineWidth: 3.6)
        for b in beads where b.diameter > 20 {
            var shine = Path()
            shine.addArc(center: CGPoint(x: b.x, y: b.y), radius: b.diameter / 2 * 0.74, startAngle: .degrees(205), endAngle: .degrees(250), clockwise: false)
            c.stroke(shine, with: .color(.white.opacity(0.75)), style: StrokeStyle(lineWidth: b.diameter / 22, lineCap: .round))
        }
    }.frame(width: 1024, height: 1024)
    let r = ImageRenderer(content: view)
    r.scale = 1
    return r.cgImage!
}

private func circle(_ b: Bead, _ k: Double) -> CGRect {
    CGRect(x: b.x - b.diameter / 2 * k, y: b.y - b.diameter / 2 * k, width: b.diameter * k, height: b.diameter * k)
}
