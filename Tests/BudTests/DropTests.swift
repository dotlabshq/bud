import CoreGraphics
import Foundation
import Testing
@testable import Bud

@Suite struct DropDirectorTests {
    func session(_ state: SessionState, _ id: String = "s", source: AgentSource = .claude, message: String? = nil, at t: Double = 0) -> AgentSession {
        AgentSession(id: id, source: source, project: "web", cwd: nil, state: state, message: message, updatedAt: Date(timeIntervalSince1970: t))
    }

    @Test func followsSessions() {
        var d = DropDirector()
        #expect(d.display(now: 0).state == .idle)
        d.sessions = [session(.idle), session(.done, "b")]
        #expect(d.display(now: 0).state == .idle)           // invisible when nothing is running
        d.sessions = [session(.working)]
        #expect(d.display(now: 0).state == .work && d.display(now: 0).claudeLiquid)
    }

    @Test func codexAloneTakesClaudesPlace() {
        var d = DropDirector()
        d.sessions = [session(.working, source: .codex)]
        #expect(!d.display(now: 0).codex && !d.display(now: 0).claudeLiquid)
        d.sessions.append(session(.working, "c"))
        #expect(d.display(now: 0).codex && d.display(now: 0).claudeLiquid)
    }

    @Test func extraSessionsBecomeDroplets() {
        var d = DropDirector()
        d.sessions = (0..<6).map { session(.working, "\($0)") }
        #expect(d.display(now: 0).subtasks == 3)
        d.hovering = true
        #expect(d.display(now: 0).label == .limits(five: nil, week: nil, extra: 2))
        d.room = 300                                        // without room no droplets are drawn, the number is written
        #expect(d.display(now: 0).subtasks == 0)
        #expect(d.display(now: 0).label == .limits(five: nil, week: nil, extra: 5))
    }

    @Test func oldestWaitingSessionIsShownFirstAndHoverDoesNotHideIt() {
        var d = DropDirector()
        d.sessions = [session(.waiting, "newer", message: "x", at: 20), session(.waiting, "older", message: "y", at: 10)]
        d.hovering = true
        let s = d.display(now: 0)
        #expect(s.state == .ask && s.sessionId == "older")
        #expect(s.label == .text("web (+1) · y"))
    }

    @Test func doneShowsCheckThenTextThenLeaves() {
        var d = DropDirector()
        d.post(DropNotice(check: true, text: "web · 4 min", seconds: 5, sessionId: "s"), now: 100)
        #expect(d.display(now: 101).state == .done && d.display(now: 101).label == .check)
        #expect(d.expire(now: 101).map { abs($0 - 0.7) < 0.001 } == true)
        #expect(d.display(now: 102).state == .note && d.display(now: 102).sessionId == "s")
        #expect(d.expire(now: 107) == nil)
        #expect(d.display(now: 107).state == .idle)
    }

    @Test func urgentNoticeStaysUntilDismissed() {
        var d = DropDirector()
        d.post(DropNotice(text: "urgent", sticky: true), now: 0)
        d.post(DropNotice(text: "normal"), now: 1)
        #expect(d.expire(now: 9999) == nil)
        #expect(d.display(now: 9999).label == .text("urgent"))
        d.dismissNotice()
        #expect(d.display(now: 9999).state == .idle)
    }

    @Test func textCanBeTurnedOff() {
        var d = DropDirector()
        d.showsText = false
        d.post(DropNotice(text: "urgent", sticky: true), now: 0)
        #expect(d.display(now: 0).state == .idle)
        d.post(DropNotice(check: true, text: "web"), now: 0)
        #expect(d.display(now: 1).state == .done)
        #expect(d.expire(now: 2) == nil && d.notice == nil)
    }

    @Test func longTextIsCutToTheWidestDrop() {
        var d = DropDirector()
        d.post(DropNotice(text: String(repeating: "long text ", count: 30)), now: 0)
        let s = d.display(now: 0)
        #expect(s.textWidth <= K.maxTextW && s.textWidth > 250)
        d.room = 120
        #expect(d.display(now: 0).textWidth <= 90)
    }
}

@Suite struct DropPlacementTests {
    let screen = CGRect(x: 0, y: 0, width: 1470, height: 956)

    @Test func sitsNextToTheDock() {
        let p = DropPlacement.resolve(dock: CGRect(x: 300, y: 4, width: 800, height: 48), screen: screen, dockHeightHint: 56)
        #expect(p.layout == .dock && p.scale == 0.8)
        // Middle of the Dock's right edge is (D, CY) in reference space
        #expect(p.reference(from: CGPoint(x: 1100, y: 28)) == CGPoint(x: K.D, y: K.CY))
        #expect(p.reference(from: CGPoint(x: 1108, y: 36)) == CGPoint(x: K.D + 10, y: K.CY - 10))
        #expect(p.panelFrame.maxX <= screen.maxX + 20 * p.scale)
    }

    @Test func usesTheVisibleGlassHeight() {
        let glass = DockLocator.glass(reserved: CGRect(x: 372, y: 0, width: 725, height: 56))
        #expect(glass == CGRect(x: 372, y: 6, width: 725, height: 49))
    }

    @Test func fallsBackToTheCorner() {
        let wide = DropPlacement.resolve(dock: CGRect(x: 10, y: 4, width: 1420, height: 48), screen: screen, dockHeightHint: 56)
        let unknown = DropPlacement.resolve(dock: nil, screen: screen, dockHeightHint: 60)
        #expect(wide.layout == .corner && unknown.layout == .corner)
        #expect(unknown.panelFrame.minY == 0 && unknown.panelFrame.maxX == 1470)
    }
}

@Suite struct LiquidShapeTests {
    @Test(arguments: [DropLayout.dock, .corner]) func nothingIsLeftOnScreenAtRest(_ layout: DropLayout) {
        let e = DropEngine(layout: layout)
        #expect(LiquidShape(layout: layout).outline(e.drops).body.isEmpty)
    }

    @Test(arguments: [DropLayout.dock, .corner]) func bridgeThinsAndBreaks(_ layout: DropLayout) {
        var e = DropEngine(layout: layout)
        let shape = LiquidShape(layout: layout)
        func gap() -> Double {      // gap between the drop and its source
            let b = shape.outline(e.drops.indices.map(e.shape)).body.boundingBox
            return layout == .dock ? b.minX - K.D : K.cornerEdgeY - b.maxY
        }
        e.state = .work
        for _ in 0..<6 { e.step() }
        #expect(gap() < 1.5)        // still attached
        for _ in 0..<60 { e.step() }
        #expect(gap() > (layout == .dock ? 25 : 12))         // broke off
    }

    @Test func dropMatchesReferenceSize() {
        var e = DropEngine()
        e.state = .work
        e.settle()
        let b = LiquidShape(layout: .dock).outline(e.drops).body.boundingBox
        // Blur + threshold shrink a round drop to about 42 pt, in the reference frame too
        #expect(abs(b.midX - 342) < 0.1 && abs(b.width - 42) < 1 && abs(b.height - b.width) < 0.1)
    }
}
