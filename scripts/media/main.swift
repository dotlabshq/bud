// Renders the app icon and the README images with the app's own engine and drawing code. To run: scripts/render-media.sh
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

let size = CGSize(width: 680, height: 104)
let top = 80.0      // top of the visible part, in reference space
func rgb(_ h: Int) -> Color { Color(red: Double(h >> 16 & 255) / 255, green: Double(h >> 8 & 255) / 255, blue: Double(h & 255) / 255) }

@MainActor final class Stage {
    var director = DropDirector()
    var engine = DropEngine()
    var time = 0.0
    var cursor: CGPoint?
    private let liquid = LiquidShape(layout: .dock)
    private var shown = DropDirector.Display(), shownAt = 0.0

    init() { director.fiveHour = 42; director.week = 61; engine.limit = 42; engine.level = 42 }

    func session(_ id: String, _ state: SessionState, _ source: AgentSource = .claude, _ message: String? = nil) -> AgentSession {
        AgentSession(id: id, source: source, project: "web", cwd: nil, state: state, message: message, updatedAt: Date(timeIntervalSince1970: 0))
    }

    func tick() {
        time += 1 / K.tickHz
        _ = director.expire(now: time)
        let d = director.display(now: time)
        if d.state != shown.state || (d.label != shown.label && d.state != .open) { shownAt = time }
        shown = d
        engine.state = d.state; engine.codex = d.codex; engine.subtasks = d.subtasks
        engine.openWidth = d.openWidth; engine.codexOpenWidth = d.codexOpenWidth; engine.textWidth = d.textWidth
        engine.step()
    }
    func run(_ seconds: Double) { for _ in 0..<Int(seconds * K.tickHz) { tick() } }

    func image(scale: CGFloat) -> CGImage {
        let e = engine, d = shown
        var s = DropScene()
        s.glass = liquid.outline(e.drops.indices.map(e.shape))
        s.wave = e.state == .work ? K.waveA : 0
        s.time = time
        s.isError = d.isError
        if d.claudeLiquid, e.isOut(0), e.drops[0].w <= K.liquidHiddenAbove, e.state != .done {
            s.liquids = [.init(drop: e.shape(0), speed: e.drops[0].vx, level: e.level, color: DropScene.claude)]
        }
        s.labels = [(d.label, CGPoint(x: e.drops[0].x, y: e.drops[0].y))]
        s.labelOpacity = min(1, max(0, (time - shownAt - K.textDelay) / K.textFade))
        let pointer = cursor
        let v = Canvas { ctx, _ in
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .linearGradient(Gradient(colors: [rgb(0x1E3B3F), rgb(0x2C565B)]), startPoint: .zero, endPoint: CGPoint(x: size.width, y: size.height)))
            var c = ctx
            c.translateBy(x: 0, y: -top)
            let dock = Path(roundedRect: CGRect(x: -60, y: K.CY - 30, width: K.D + 60, height: 60), cornerRadius: K.dockRadius)
            c.fill(dock, with: .color(rgb(0x548085)))
            c.stroke(dock, with: .color(DropScene.edge), lineWidth: 1)
            s.drawGlass(in: c, fill: rgb(0x548085), edge: DropScene.edge)
            for (i, color) in [0xE6F1FB, 0xF0997B, 0x85B7EB, 0xD1D1D1].enumerated() {
                c.fill(Path(roundedRect: CGRect(x: 96 + Double(i) * 48, y: 113, width: 38, height: 38), cornerRadius: 9), with: .color(rgb(color)))
            }
            s.drawContents(in: c)
            if let p = pointer {
                var a = Path()
                a.addLines([(0, 0), (0, 15), (3.6, 11.8), (6, 17), (8.4, 16), (6, 10.8), (10.6, 10.6)].map { CGPoint(x: p.x + $0.0, y: p.y + $0.1) })
                a.closeSubpath()
                c.fill(a, with: .color(.black)); c.stroke(a, with: .color(.white), lineWidth: 1)
            }
        }.frame(width: size.width, height: size.height)
        let r = ImageRenderer(content: v); r.scale = scale
        return r.cgImage!
    }
}

@MainActor func png(_ name: String, _ prepare: (Stage) -> Void) {
    let s = Stage(); s.run(0.1); prepare(s)
    write(s.image(scale: 2), to: "\(out)/\(name).png")
}

func write(_ image: CGImage, to path: String) {
    let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, image, nil)
    CGImageDestinationFinalize(dest)
}

@MainActor func gif() {
    let s = Stage(); var frames: [CGImage] = [], due = 0.0
    let fps = 25.0
    func play(_ seconds: Double, move target: CGPoint? = nil) {
        let from = s.cursor ?? CGPoint(x: 560, y: 175), steps = Int(seconds * K.tickHz)
        for i in 0..<steps {
            if let target {
                let t = Double(i) / Double(steps), k = t * t * (3 - 2 * t)
                s.cursor = CGPoint(x: from.x + (target.x - from.x) * k, y: from.y + (target.y - from.y) * k)
            }
            s.tick()
            if s.time >= due { frames.append(s.image(scale: 1.25)); due += 1 / fps }
        }
    }
    let d = { (f: (inout DropDirector) -> Void) in f(&s.director) }
    play(0.8)
    d { $0.sessions = [s.session("a", .working)] }; play(2.2)
    d { $0.sessions = [s.session("a", .working), s.session("b", .working), s.session("c", .working)] }; play(1.8)
    play(0.6, move: CGPoint(x: 345, y: 138)); d { $0.hovering = true }; play(2)
    d { $0.hovering = false }; play(0.5, move: CGPoint(x: 560, y: 175)); s.cursor = nil
    d { $0.requests = [PermissionRequest(id: UUID(), sessionId: "a", project: "web", text: "npm test", isReviewable: true)]; $0.sessions = [s.session("a", .working)] }; play(1.4)
    let allow = s.engine.drops[0], b = s.director.display(now: s.time).label.buttons(at: CGPoint(x: allow.x, y: allow.y))[0].1
    play(0.7, move: CGPoint(x: b.midX, y: b.midY)); play(0.3)
    d { $0.requests = [] }; play(0.4); play(0.5, move: CGPoint(x: 560, y: 175)); s.cursor = nil; play(0.9)
    let now = s.time
    d { $0.sessions = []; $0.post(DropNotice(check: true, text: "web · 4 min · 12 tests pass", seconds: 2.4), now: now) }; play(4.1)
    play(1.2)
    let url = URL(fileURLWithPath: out).appendingPathComponent("bud.gif")
    let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString, frames.count, nil)!
    CGImageDestinationSetProperties(dest, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
    for f in frames { CGImageDestinationAddImage(dest, f, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFUnclampedDelayTime: 1 / fps]] as CFDictionary) }
    CGImageDestinationFinalize(dest)
    print("bud.gif: \(frames.count) frames, \(String(format: "%.1f", s.time)) s")
}

let out = CommandLine.arguments[1]
MainActor.assumeIsolated {
    write(appIcon(), to: CommandLine.arguments[2])
    png("working") { s in s.director.sessions = ["a", "b", "c", "d"].map { s.session($0, .working) }; s.run(3) }
    png("limits") { s in s.director.sessions = [s.session("a", .working)]; s.director.hovering = true; s.run(3) }
    png("waiting") { s in s.director.sessions = [s.session("a", .waiting, .claude, "Needs your answer")]; s.run(3) }
    png("permission") { s in s.director.requests = [PermissionRequest(id: UUID(), sessionId: "a", project: "web", text: "npm test", isReviewable: true)]; s.run(3) }
    png("done") { s in s.director.post(DropNotice(check: true, text: "web"), now: s.time); s.run(1.4) }
    png("error") { s in s.director.post(DropNotice(check: true, isError: true, text: "web failed · Usage limit reached", seconds: 10), now: s.time); s.run(4) }
    gif()
}
