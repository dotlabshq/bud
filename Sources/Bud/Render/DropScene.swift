import AppKit
import SwiftUI

/// The text or symbol inside the drop.
enum DropLabel: Equatable {
    case none
    case check
    case cross
    /// A permission request. If not `decidable`, a single "Open" button is drawn instead of ✓ / ✕.
    case request(String, decidable: Bool)
    case text(String)
    /// `extra`: working sessions that do not fit in the three droplets.
    case limits(five: Double?, week: Double?, extra: Int = 0)
    case fiveHour(Double?)

    static func percent(_ v: Double?) -> String { v.map(percentText) ?? "-" }

    /// (text, is it a number) parts.
    var parts: [(String, Bool)] {
        switch self {
        case .none, .check, .cross: return []
        case .request(let s, _): return [(s, false)]
        case .text(let s): return [(s, false)]
        case .limits(let five, let week, let extra):
            return [(L("5-hour ", "5 saat "), false), (Self.percent(five), true), (L("  week ", "  hafta "), false), (Self.percent(week), true)]
                + (extra > 0 ? [("  +", false), ("\(extra)", true)] : [])
        case .fiveHour(let v): return [(L("5-hour ", "5 saat "), false), (Self.percent(v), true)]
        }
    }

    private static func font(_ bold: Bool) -> NSFont { .systemFont(ofSize: K.fontSize, weight: bold ? .medium : .regular) }

    private static let mono = NSFont.monospacedSystemFont(ofSize: K.fontSize, weight: .regular)

    /// Total width of the buttons, including the gap to the text.
    var buttonsWidth: Double {
        guard case .request(_, let decidable) = self else { return 0 }
        return K.textToButton + (decidable ? 2 * K.buttonSize + K.buttonGap : Self.openButtonWidth)
    }
    static let openButtonWidth = 46.0

    /// Button areas relative to the drop's center: ✓ and ✕, or only "Open".
    func buttons(at c: CGPoint) -> [(DropButton, CGRect)] {
        guard case .request(_, let decidable) = self else { return [] }
        let right = c.x + width / 2, y = c.y - K.buttonSize / 2
        if !decidable { return [(.open, CGRect(x: right - Self.openButtonWidth, y: y, width: Self.openButtonWidth, height: K.buttonSize))] }
        return [(.allow, CGRect(x: right - 2 * K.buttonSize - K.buttonGap, y: y, width: K.buttonSize, height: K.buttonSize)),
                (.deny, CGRect(x: right - K.buttonSize, y: y, width: K.buttonSize, height: K.buttonSize))]
    }

    /// Width at reference scale (including buttons).
    var width: Double {
        if case .request(let s, _) = self { return (s as NSString).size(withAttributes: [.font: Self.mono]).width + buttonsWidth }
        return textWidth
    }

    private var textWidth: Double {
        parts.reduce(0) { $0 + ($1.0 as NSString).size(withAttributes: [.font: Self.font($1.1)]).width }
    }

    /// Fits the text into `limit`, cutting the end if needed.
    static func fitting(_ s: String, limit: Double) -> DropLabel {
        var s = s
        if DropLabel.text(s).width <= limit { return .text(s) }
        while !s.isEmpty, DropLabel.text(s + "…").width > limit { s.removeLast() }
        return .text(s.trimmingCharacters(in: .whitespaces) + "…")
    }
}

enum DropButton { case allow, deny, open }

/// Everything drawn in one frame, in reference space.
struct DropScene {
    struct Liquid {
        var drop: Drop          // stretched shape
        var speed: Double       // vx, for the sloshing
        var level: Double       // 0–100
        var color: Color
    }

    var glass = LiquidShape.Outline.empty
    var liquids: [Liquid] = []
    var wave = 0.0              // wave height
    var time = 0.0
    var labels: [(label: DropLabel, center: CGPoint)] = []
    var labelOpacity = 0.0

    /// Error notice: a red edge and a slight red tint.
    var isError = false
    static let error = Color(red: 0xF2 / 255.0, green: 0x55 / 255.0, blue: 0x5A / 255.0)

    static let claude = Color(red: 0xF0 / 255.0, green: 0x99 / 255.0, blue: 0x7B / 255.0)
    static let codex = Color(red: 0x85 / 255.0, green: 0xB7 / 255.0, blue: 0xEB / 255.0)
    static let deny = Color(red: 0x24 / 255.0, green: 0x47 / 255.0, blue: 0x4B / 255.0)
    static let edge = Color(red: 0xBF / 255.0, green: 0xDB / 255.0, blue: 0xDE / 255.0).opacity(0.8)

    /// The glass body's tone and its inner edge line.
    func drawGlass(in ctx: GraphicsContext, fill: Color, edge: Color, line: Double = 1) {
        ctx.fill(Path(glass.body), with: .color(fill))
        var c = ctx
        c.clip(to: Path(glass.body))
        if isError { c.fill(Path(glass.body), with: .color(Self.error.opacity(0.22))) }
        c.stroke(Path(glass.edge), with: .color(isError ? Self.error : edge),
                 style: StrokeStyle(lineWidth: (isError ? 3 : 2) * line, lineJoin: .round))
    }

    func drawContents(in ctx: GraphicsContext, ink: Color = .white) {
        for l in liquids {
            let d = l.drop, w = max(4, d.w - K.inset), h = max(4, d.h - K.inset)
            var c = ctx
            c.clip(to: Path(roundedRect: CGRect(x: d.x - w / 2, y: d.y - h / 2, width: w, height: h), cornerRadius: min(w, h) / 2, style: .circular))
            let top = d.y + (d.h - K.inset) / 2 - (d.h - K.inset) * l.level / 100
            let left = d.x - d.w / 2, right = d.x + d.w / 2, bottom = d.y + d.h
            var p = Path()
            p.move(to: CGPoint(x: left, y: bottom))
            for j in 0...12 {
                let x = left + (right - left) * Double(j) / 12
                p.addLine(to: CGPoint(x: x, y: top + sin(time * K.waveW + x * K.waveK) * wave + l.speed * K.slosh * (x - d.x) / 22))
            }
            p.addLine(to: CGPoint(x: right, y: bottom))
            p.closeSubpath()
            c.fill(p, with: .color(l.color))
        }

        guard labelOpacity > 0 else { return }
        var c = ctx
        c.opacity = labelOpacity
        for (label, center) in labels {
            if label == .check || label == .cross {
                Self.icon(c, cross: label == .cross, at: center, size: K.checkSize, color: ink)
            } else if case .request(let s, _) = label {
                let text = Text(s).font(.system(size: K.fontSize, design: .monospaced)).foregroundColor(ink)
                c.draw(text, at: CGPoint(x: center.x - label.width / 2, y: center.y), anchor: .leading)
                for (button, r) in label.buttons(at: center) {
                    let mid = CGPoint(x: r.midX, y: r.midY), shape = Path(roundedRect: r, cornerRadius: r.height / 2, style: .circular)
                    switch button {
                    case .allow:
                        c.fill(shape, with: .color(.white))
                        Self.icon(c, cross: false, at: mid, size: K.buttonIcon, color: Color(white: 0x19 / 255.0))
                    case .deny:
                        c.fill(shape, with: .color(Self.deny))
                        Self.icon(c, cross: true, at: mid, size: K.buttonIcon, color: .white)
                    case .open:
                        c.fill(shape, with: .color(Self.deny))
                        c.draw(Text(L("Open", "Aç")).font(.system(size: K.fontSize, weight: .medium)).foregroundColor(.white), at: mid)
                    }
                }
            } else if label != .none {
                let text = label.parts.reduce(Text("")) { t, part in
                    t + Text(part.0).font(.system(size: K.fontSize, weight: part.1 ? .medium : .regular))
                }
                c.draw(text.foregroundColor(ink), at: center)
            }
        }
    }

    /// A ✓ or ✕ defined in a box of 24, line width 2.
    private static func icon(_ c: GraphicsContext, cross: Bool, at center: CGPoint, size: Double, color: Color) {
        let k = size / 24
        var p = Path()
        if cross {
            p.move(to: CGPoint(x: 18, y: 6)); p.addLine(to: CGPoint(x: 6, y: 18))
            p.move(to: CGPoint(x: 6, y: 6)); p.addLine(to: CGPoint(x: 18, y: 18))
        } else {
            p.move(to: CGPoint(x: 5, y: 12)); p.addLine(to: CGPoint(x: 10, y: 17)); p.addLine(to: CGPoint(x: 20, y: 7))
        }
        p = p.applying(CGAffineTransform(translationX: center.x - size / 2, y: center.y - size / 2).scaledBy(x: k, y: k))
        c.stroke(p, with: .color(color), style: StrokeStyle(lineWidth: 2 * k, lineCap: .round, lineJoin: .round))
    }
}
