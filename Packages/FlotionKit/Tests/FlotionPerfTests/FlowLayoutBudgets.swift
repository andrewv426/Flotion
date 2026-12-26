import Foundation
import Testing
import FlotionCore

// The layout runs on the main thread whenever a figure is drawn, so its worst case has a budget too.

@Suite(.serialized) struct FlowLayoutBudgets {
    /// The parser's limits in one gap: 80 nodes on two ranks, 200 arrows crossing between them.
    static let crowded: FlowDiagram = {
        var lines = (0..<40).map { "s\($0): Source \($0)" } + (0..<40).map { "t\($0): Target \($0)" }
        for i in 0..<40 { for k in 0..<5 { lines.append("s\(i) -> t\((i * 7 + k * 11) % 40)") } }
        return FlowParser.parse(lines.joined(separator: "\n")).diagram
    }()

    @Test func layoutAtTheParserLimits() {
        let diagram = Self.crowded
        #expect(diagram.nodes.count == FlowParser.maxNodes && diagram.edges.count == FlowParser.maxEdges)
        let t = measure("lay out 80 nodes and 200 crossing arrows", runs: 20) { _ in _ = FlowLayout.compute(diagram) }
        // About 4 ms in release; ordering the arrows in cubic time took 14.
        #expect(t.p95 < 10)
    }
}
