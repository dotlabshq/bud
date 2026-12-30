import Foundation

enum DropState: String {
    case idle, work, open, ask, done
    /// A short text notice (finished work, limit alert, ntfy). Same shape as `ask`, without buttons.
    case note
}

/// Where the drop buds from.
enum DropLayout {
    case dock       // from the right edge of the Dock
    case corner     // from the bottom right of the screen, upward
}

struct Drop: Equatable {
    var x: Double, y: Double, w: Double, h: Double
    var vx = 0.0, vy = 0.0, vw = 0.0, vh = 0.0
}

/// An exact port of the ENGINE-BEGIN / ENGINE-END block in the reference HTML. Contains no UI.
/// Drops: 0 Claude, 1 Codex, 2–4 droplets.
struct DropEngine {
    var state = DropState.idle
    var codex = false
    var subtasks = 0
    /// Used percentage of the 5-hour window.
    var limit = 0.0
    var level = 0.0
    /// Widths of `open` / `ask` / `note`; they vary with the content and the room.
    var openWidth = K.openW
    var codexOpenWidth = K.codexOpenW
    var textWidth = K.askW

    private(set) var layout: DropLayout
    private(set) var drops: [Drop]

    init(layout: DropLayout = .dock) {
        self.layout = layout
        drops = (0..<5).map { Self.hidden($0, layout) }
    }

    /// When the layout changes, start again at the source instead of sliding from the old position.
    mutating func move(to layout: DropLayout) {
        guard layout != self.layout else { return }
        self.layout = layout
        drops = (0..<5).map { Self.hidden($0, layout) }
    }

    private static func hidden(_ i: Int, _ layout: DropLayout) -> Drop {
        let s = i > 1 ? K.idleSub : K.idleMain
        switch layout {
        case .dock: return Drop(x: K.D + K.idleX, y: K.CY, w: s, h: s)
        case .corner: return Drop(x: K.cornerRight - K.dropW / 2, y: K.cornerEdgeY - K.idleX, w: s, h: s)
        }
    }

    private var mainWidth: Double {
        switch state {
        case .open: return openWidth
        case .ask, .note: return textWidth
        default: return K.dropW
        }
    }

    func goals() -> [Drop] {
        var g = (0..<5).map { Self.hidden($0, layout) }
        guard state != .idle else { return g }
        let w = mainWidth, v = state == .open ? codexOpenWidth : K.dropW
        let shown = state == .done ? 0 : min(subtasks, 3)
        switch layout {
        case .dock:
            let l = K.D + K.left
            g[0] = Drop(x: l + w / 2, y: K.CY, w: w, h: K.dropH)
            var r = l + w
            if codex {
                g[1] = Drop(x: r + K.gap + v / 2, y: K.CY, w: v, h: K.dropH)
                r += K.gap + v
            }
            for i in 0..<shown {
                g[2 + i] = Drop(x: min(K.D + K.maxX, r + K.subDX + (i > 1 ? K.subDX2 : 0)), y: K.CY + K.subDY[i], w: K.subW, h: K.subW)
            }
        case .corner:
            // Same measurements on a vertical axis: rises from the bottom edge, grows to the left
            let y = K.cornerEdgeY - K.cornerGap - K.dropH / 2
            g[0] = Drop(x: K.cornerRight - w / 2, y: y, w: w, h: K.dropH)
            var l = K.cornerRight - w
            if codex {
                g[1] = Drop(x: l - K.gap - v / 2, y: y, w: v, h: K.dropH)
                l -= K.gap + v
            }
            for i in 0..<shown {
                g[2 + i] = Drop(x: l - K.subDX - (i > 1 ? K.subDX2 : 0), y: y + K.subDY[i], w: K.subW, h: K.subW)
            }
        }
        return g
    }

    /// One tick (1/60 s).
    mutating func step() {
        let g = goals()
        level += (limit - level) * K.levelEase
        for i in drops.indices {
            var d = drops[i]
            Self.spring(&d.x, &d.vx, g[i].x)
            Self.spring(&d.y, &d.vy, g[i].y)
            Self.spring(&d.w, &d.vw, g[i].w)
            Self.spring(&d.h, &d.vh, g[i].h)
            drops[i] = d
        }
    }

    private static func spring(_ value: inout Double, _ v: inout Double, _ goal: Double) {
        v = (v + (goal - value) * K.stiff) * K.damp
        value += v
    }

    /// Reduce Motion: straight to the goal.
    mutating func settle() {
        drops = goals()
        level = limit
    }

    var isSettled: Bool {
        abs(limit - level) < K.restEpsilon && zip(drops, goals()).allSatisfy { d, g in
            [d.x - g.x, d.y - g.y, d.w - g.w, d.h - g.h, d.vx, d.vy, d.vw, d.vh].allSatisfy { abs($0) < K.restEpsilon }
        }
    }

    /// The shape used for drawing, stretched by speed. Does not change the engine's values.
    func shape(_ i: Int) -> Drop {
        var b = drops[i]
        switch layout {
        case .dock:
            let s = min(K.stretchMax, abs(b.vx) * K.stretchK)
            b.w += s; b.h -= s * K.squash
        case .corner:
            let s = min(K.stretchMax, abs(b.vy) * K.stretchK)
            b.h += s; b.w -= s * K.squash
        }
        return b
    }

    /// Has the drop fully left its source?
    func isOut(_ i: Int) -> Bool {
        let b = drops[i]
        switch layout {
        case .dock: return b.x - b.w / 2 > K.D + 2
        case .corner: return b.y + b.h / 2 < K.cornerEdgeY - 2
        }
    }
}
