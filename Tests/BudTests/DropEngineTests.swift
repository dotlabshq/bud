import Foundation
import Testing
@testable import Bud

/// Expected values tick by tick, provided by the design (design/reference/golden.json).
@Suite struct DropEngineTests {
    struct Golden: Decodable {
        struct Setup: Decodable { var state: String, codex: Bool, subtasks: Int }
        struct Sample: Decodable { var tick: Int, drops: [[Double]] }
        struct Scenario: Decodable { var name: String, from: Setup, to: Setup, samples: [Sample] }
        var tolerance: Double
        var dropFields: [String]
        var scenarios: [Scenario]
    }

    static let designDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("design/reference")

    @Test func matchesGoldenValues() throws {
        let golden = try JSONDecoder().decode(Golden.self, from: Data(contentsOf: Self.designDir.appendingPathComponent("golden.json")))
        #expect(golden.scenarios.count == 7)
        #expect(golden.dropFields == ["x", "y", "w", "h", "vx"])
        for sc in golden.scenarios {
            var e = DropEngine()
            func apply(_ s: Golden.Setup) throws {
                e.state = try #require(DropState(rawValue: s.state)); e.codex = s.codex; e.subtasks = s.subtasks
            }
            try apply(sc.from)
            for _ in 0..<600 { e.step() }
            try apply(sc.to)
            var tick = 0, worst = 0.0
            for sample in sc.samples {
                while tick < sample.tick { e.step(); tick += 1 }
                for (d, want) in zip(e.drops, sample.drops) {
                    worst = max(worst, zip([d.x, d.y, d.w, d.h, d.vx], want).map { abs($0 - $1) }.max() ?? 0)
                }
            }
            #expect(worst <= golden.tolerance, "\(sc.name): \(worst)")
        }
    }

    @Test func cornerDropRisesFromScreenEdgeAndGrowsLeft() {
        var e = DropEngine(layout: .corner)
        #expect(e.drops[0].y - e.drops[0].h / 2 > K.cornerEdgeY)    // below the screen when idle, invisible
        e.state = .open
        e.settle()
        #expect(e.drops[0].x + e.drops[0].w / 2 == K.cornerRight)
        #expect(e.drops[0].y + e.drops[0].h / 2 == K.cornerEdgeY - K.cornerGap)
        #expect(e.drops[0].y - e.drops[0].h / 2 > K.cornerEdgeY - K.dockH)   // never above the Dock's top line
        #expect(e.isOut(0) && e.isSettled)
    }

    @Test func returnsToRest() {
        var e = DropEngine()
        e.state = .work; e.limit = 40
        for _ in 0..<300 { e.step() }
        #expect(e.isSettled)
        e.state = .idle
        #expect(!e.isSettled)
        for _ in 0..<300 { e.step() }
        #expect(e.isSettled)
    }
}
