import Foundation
import Testing
import FlotionCore

@Suite(.serialized) struct FlowMindSankeyBudgets {
    @Test func largestMindMapParseAndLayout() throws {
        var lines = ["flow mind"]
        // 80 nodes across 8 levels (1 + 7 + ... balanced tree).
        var id = 1
        var frontier = ["n0"]
        lines.append("n0: Center Root Topic")
        for level in 1..<8 {
            var nextFrontier: [String] = []
            for parent in frontier {
                let kids = level == 1 ? 4 : 2
                for _ in 0..<kids where id < 80 {
                    let child = "n\(id)"
                    lines.append("\(parent) -> \(child)")
                    nextFrontier.append(child)
                    id += 1
                }
            }
            frontier = nextFrontier
        }
        let source = lines.joined(separator: "\n")
        let scene = try FlowScene(source: source)
        let bytes = try JSONEncoder().encode(scene).count
        #expect(bytes < 2_000_000, "encoded mind scene is \(bytes) bytes")

        let t = measure("parse and lay out 80-node 8-level mind map", runs: 20) { _ in
            _ = try? FlowScene(source: source)
        }
        #expect(t.p95 < 10)
    }

    @Test func largestSankeyParseAndLayout() throws {
        // 40 nodes across 4 columns of 10, 100 arrows.
        var lines = ["flow sankey", "unit MW"]
        var edges = 0
        for c in 0..<3 {
            for i in 0..<10 {
                let u = "c\(c)n\(i)"
                let targets = (0..<4).map { "c\(c + 1)n\((i + $0) % 10)" }
                for v in targets where edges < 100 {
                    lines.append("\(u) -> \(v) = \((i + edges) % 17 + 1)")
                    edges += 1
                }
            }
        }
        let source = lines.joined(separator: "\n")
        #expect(edges == 100)
        let scene = try FlowScene(source: source)
        let bytes = try JSONEncoder().encode(scene).count
        #expect(bytes < 2_000_000, "encoded sankey scene is \(bytes) bytes")

        let t = measure("parse and lay out 40-node 100-arrow sankey", runs: 20) { _ in
            _ = try? FlowScene(source: source)
        }
        #expect(t.p95 < 10)
    }
}
