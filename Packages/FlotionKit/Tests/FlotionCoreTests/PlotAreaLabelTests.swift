import Foundation
import Testing
@testable import FlotionCore

/// Area labels that sit off their area must use a short leader that starts inside the shaded region,
/// is never vertical, and crosses no curve that is not a boundary of the area.
@Suite struct PlotAreaLabelTests {
    static let sources: [String] = [
        // Right tail of a normal curve, with its critical value as a rule at the edge.
        """
        plot
        x: X = -4..4
        y: Density = 0..0.5
        curve f: N = normal(x, 0, 1)
        rule m: Critical = x 1.96
        area t: 2.5% = f, 1.96..4
        """,
        // Left tail.
        """
        plot
        x: X = -4..4
        y: Density = 0..0.5
        curve f: N = normal(x, 0, 1)
        area t: 2.5% = f, -4..-1.96
        """,
        // Exponential tail with another curve passing through the empty space beside it.
        """
        plot
        x: Time (h) = 0..6
        y: Density = 0..1
        curve f: "rate 1" = exp(-x)
        curve g: "rate 0.5" = 0.5*exp(-0.5*x)
        area t: P(X > 2) = f, 2..6
        """,
        // Narrow band under a tall peak.
        """
        plot
        x: X = -4..4
        curve f: N = normal(x, 0, 1)
        area t: 1% = f, -0.15..0.15
        """,
        // Two curves with an unrelated curve crossing the region.
        """
        plot
        x: X = 0..6
        curve f: A = normal(x, 2, 1)
        curve g: B = normal(x, 3, 1.5)
        curve h: C = 0.2 + 0.05*x
        area d: Gap = f, g, 2..4
        """,
        // Same tail with steps and a mark that changes between them.
        """
        plot
        x: X = -4..4
        y: Density = 0..0.5
        curve f: N = normal(x, 0, 1)
        area t: 2.5% = f, 1.96..4
        step "Start": The tail is small.
        step "Move": The cut moves.
          rule m: Critical = x 1.5
        mark t: accent
        """,
    ]

    @Test(arguments: sources)
    func leaderIsShortClearAndStartsInsideTheArea(_ source: String) throws {
        try assertReadableLayout(source, label: "area leaders")
        let scene = try FlowScene(source: source)
        for step in scene.steps {
            var bandEdges: [TestSegment] = []
            var leaders: [TestSegment] = []
            var curves: [TestSegment] = []
            var dots: [(cx: Double, cy: Double, r: Double)] = []
            for (m, state) in step.marks.enumerated() where state.on && !state.d.isEmpty {
                let segs = parsePathGeometry(state.d).segments
                switch scene.marks[m].role {
                case .band: bandEdges += segs
                case .leader: leaders += segs
                case .dot: dots += parsePathGeometry(state.d).circles.map { ($0.cx, $0.cy, $0.r) }
                case .line: curves += segs.filter { !isAxisAligned($0) }
                default: break
                }
            }
            let boundary = curves.filter { s in
                let mx = (s.x0 + s.x1) / 2, my = (s.y0 + s.y1) / 2
                return bandEdges.contains { distance(mx, my, $0) < 0.8 }
            }
            let others = curves.filter { s in !boundary.contains { same($0, s) } }

            for leader in leaders {
                let dx = leader.x1 - leader.x0, dy = leader.y1 - leader.y0
                let len = (dx * dx + dy * dy).squareRoot()
                #expect(len >= Plot2D.minLeader - 0.5, "a \(len) pt leader reads as a stray tick")
                #expect(dots.contains { abs($0.cx - leader.x0) < 0.2 && abs($0.cy - leader.y0) < 0.2 }, "a leader ends in a dot on its area")
                #expect(len <= Plot2D.plotH / 3 + 0.5, "leader is \(len) pt long in `\(source.prefix(40))`")
                #expect(abs(dx) >= 0.35 * abs(dy), "leader is nearly vertical: dx \(dx), dy \(dy)")
                #expect(insideArea(leader.x0, leader.y0, bandEdges), "leader does not start inside the area")
                #expect(bandEdges.isEmpty || distanceToEdges(leader.x0, leader.y0, bandEdges) >= 3,
                        "leader starts within 3 pt of the area's edge")
                for other in others {
                    #expect(segmentDistance(leader, other) >= 0.5, "leader crosses an unrelated curve")
                }
            }
        }
    }

    // MARK: Geometry helpers

    private func isAxisAligned(_ s: TestSegment) -> Bool {
        abs(s.x1 - s.x0) < 0.01 || abs(s.y1 - s.y0) < 0.01
    }

    private func same(_ a: TestSegment, _ b: TestSegment) -> Bool {
        a.x0 == b.x0 && a.y0 == b.y0 && a.x1 == b.x1 && a.y1 == b.y1
    }

    private func distance(_ px: Double, _ py: Double, _ s: TestSegment) -> Double {
        let vx = s.x1 - s.x0, vy = s.y1 - s.y0
        let len2 = vx * vx + vy * vy
        let t = len2 > 0 ? max(0, min(1, ((px - s.x0) * vx + (py - s.y0) * vy) / len2)) : 0
        let cx = s.x0 + t * vx - px, cy = s.y0 + t * vy - py
        return (cx * cx + cy * cy).squareRoot()
    }

    private func distanceToEdges(_ px: Double, _ py: Double, _ edges: [TestSegment]) -> Double {
        edges.map { distance(px, py, $0) }.min() ?? .infinity
    }

    /// Even-odd test against the closed outline of the shaded region.
    private func insideArea(_ px: Double, _ py: Double, _ edges: [TestSegment]) -> Bool {
        var inside = false
        for e in edges where (e.y0 > py) != (e.y1 > py) {
            let x = e.x0 + (py - e.y0) * (e.x1 - e.x0) / (e.y1 - e.y0)
            if px < x { inside.toggle() }
        }
        return inside
    }

    /// Smallest distance between two segments. Zero when they cross.
    private func segmentDistance(_ a: TestSegment, _ b: TestSegment) -> Double {
        func orient(_ px: Double, _ py: Double, _ qx: Double, _ qy: Double, _ rx: Double, _ ry: Double) -> Double {
            (qx - px) * (ry - py) - (qy - py) * (rx - px)
        }
        let d1 = orient(b.x0, b.y0, b.x1, b.y1, a.x0, a.y0), d2 = orient(b.x0, b.y0, b.x1, b.y1, a.x1, a.y1)
        let d3 = orient(a.x0, a.y0, a.x1, a.y1, b.x0, b.y0), d4 = orient(a.x0, a.y0, a.x1, a.y1, b.x1, b.y1)
        if d1 * d2 <= 0 && d3 * d4 <= 0 { return 0 }
        return min(
            distance(a.x0, a.y0, b), distance(a.x1, a.y1, b),
            distance(b.x0, b.y0, a), distance(b.x1, b.y1, a)
        )
    }
}

@Suite struct PlotLeaderEndTests {
    private let label = PlotAxes.Rect(x: 100, y: 50, w: 40, h: 16)

    @Test func sideLeaderMeetsTheMiddleHeightWithAGap() {
        let left = Plot2D.leaderEnd(from: (60, 70), to: label)
        #expect(left.x == 97)
        #expect(left.y == 58)
        let right = Plot2D.leaderEnd(from: (200, 40), to: label)
        #expect(right.x == 143)
        #expect(right.y == 58)
    }

    @Test func leaderFromBelowMeetsTheBottomEdge() {
        let below = Plot2D.leaderEnd(from: (120, 90), to: label)
        #expect(below == (120, 66))
    }
}
