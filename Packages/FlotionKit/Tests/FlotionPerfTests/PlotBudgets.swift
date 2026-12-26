import Foundation
import Testing
import FlotionCore

@Suite(.serialized) struct PlotBudgets {
    @Test func largestPlotParseAndLayout() throws {
        var lines = ["plot", "x: x = 0..100", "y: y = 0..100"]
        for i in 1...4 {
            lines.append("curve c\(i): Curve \(i) = 50 + \(i * 8)*sin(x/\(i + 2)) + 2*cos(x/3)")
        }
        let pts = (0..<200).map { "(\(Double($0) * 0.5), \(Double($0 % 50) * 1.8))" }.joined(separator: ", ")
        lines.append("line l1: Line 1 = \(pts)")
        lines.append("points p1: Points 1 = \(pts)")
        lines.append("area a1: Band = c1, c2, 10..80")
        lines.append("rule r1: Ref = x 50")
        for s in 1...10 {
            lines.append("step \"S\(s)\": Update curve.")
            lines.append("  set c1 = 50 + \(s)*sin(x/4)")
            lines.append("  mark c1: accent")
        }
        let source = lines.joined(separator: "\n")
        let scene = try FlowScene(source: source)
        let bytes = try JSONEncoder().encode(scene).count
        #expect(bytes < 2_000_000, "encoded scene too large: \(bytes) bytes")
        let t = measure("parse and lay out max plot (8 series, 200 pts, 10 steps)", runs: 20) { _ in
            _ = try? FlowScene(source: source)
        }
        #expect(t.p95 < 10)
    }

    @Test func largestPlotBarsParseAndLayout() {
        var lines = ["plot bars", "unit ms", "axes " + (1...12).map { "C\($0)" }.joined(separator: ", ")]
        for s in 1...6 {
            let vals = (1...12).map { "\($0 * s)" }.joined(separator: ", ")
            lines.append("s\(s): Series \(s) = \(vals)")
        }
        let source = lines.joined(separator: "\n")
        let t = measure("parse and lay out max grouped bars (12x6)", runs: 30) { _ in
            _ = try? FlowScene(source: source)
        }
        #expect(t.p95 < 10)
    }

    @Test func largestPlotRadarParseAndLayout() {
        var lines = ["plot radar 0..10", "axes " + (1...10).map { "Axis\($0)" }.joined(separator: ", ")]
        for s in 1...4 {
            let vals = (1...10).map { "\(($0 + s) % 10)" }.joined(separator: ", ")
            lines.append("s\(s): Series \(s) = \(vals)")
        }
        let source = lines.joined(separator: "\n")
        let t = measure("parse and lay out max radar (10 axes x 4 series)", runs: 40) { _ in
            _ = try? FlowScene(source: source)
        }
        #expect(t.p95 < 10)
    }

    @Test func largestPlotQuadrantParseAndLayout() {
        var lines = ["plot quadrant", "x: Low .. High", "y: Low .. High"]
        for i in 0..<40 {
            let x = Double((i * 7) % 10) / 10.0 + 0.05
            let y = Double((i * 11) % 10) / 10.0 + 0.05
            lines.append("p\(i): Task \(i) = \(x), \(y)")
        }
        let source = lines.joined(separator: "\n")
        let t = measure("parse and lay out max quadrant (40 points)", runs: 20) { _ in
            _ = try? FlowScene(source: source)
        }
        #expect(t.p95 < 10)
    }
}
