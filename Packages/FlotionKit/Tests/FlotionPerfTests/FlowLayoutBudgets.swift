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

    @Test func layoutAtLimitsWithLoopsAndParallelArrows() {
        var lines = (0..<40).map { "s\($0): Source \($0)" } + (0..<40).map { "t\($0): Target \($0)" }
        // 40 self-loops (one per source) + 80 parallel edges (2 per s_i -> t_i) + 80 cross edges = 200 edges.
        for i in 0..<40 {
            lines.append("s\(i) -> s\(i): retry \(i)")
            lines.append("s\(i) -> t\(i): req \(i)")
            lines.append("s\(i) -> t\(i): ack \(i)")
            lines.append("s\(i) -> t\((i * 7 + 11) % 40): side \(i)")
            lines.append("s\(i) -> t\((i * 13 + 3) % 40): alt \(i)")
        }
        let source = lines.joined(separator: "\n")
        let (diagram, issues) = FlowParser.parse(source)
        #expect(issues.isEmpty, "\(issues)")
        #expect(diagram.nodes.count == FlowParser.maxNodes && diagram.edges.count == FlowParser.maxEdges)
        let t = measure("lay out 80 nodes and 200 edges with loops and parallels", runs: 20) { _ in _ = FlowLayout.compute(diagram) }
        #expect(t.p95 < 10)
    }

    @Test func largestPieParseAndLayout() {
        let source = """
            plot pie
            unit MB
            s1: Core runtime library = 120
            s2: Tiny slice alpha = 2
            s3: Tiny slice beta = 3
            s4: Tiny slice gamma = 1
            s5: Search index storage = 84
            s6: User documents = 62
            s7: Cached thumbnails = 44
            s8: Diagnostic log files = 19
            s9: Temporary scratch = 7
            s10: Database WAL files = 28
            s11: Configuration data = 9
            s12: Miscellaneous assets = 50
            step "Baseline"
            step "Shift"
              set s1 = 150
              set s2 = 12
              mark s5: accent
              tag s5: growing
            """
        let t = measure("parse and lay out 12-slice pie", runs: 40) { _ in _ = try? FlowScene(source: source) }
        #expect(t.p95 < 10)
    }

    @Test func largestItemsWithSixtySteps() {
        var lines = (0..<FlowItems.defaultMaxItems).map { "i\($0): Item \($0) = \($0 + 1)" }
        for s in 0..<FlowParser.maxSteps {
            lines.append("step \"S\(s)\": Step \(s).")
            lines.append("  set i\(s % FlowItems.defaultMaxItems) = \(s + 10)")
            lines.append("  mark i\((s + 1) % FlowItems.defaultMaxItems): accent")
            lines.append("  focus i\(s % FlowItems.defaultMaxItems)")
        }
        let body = FlowBody(form: "items", lines: FlowSyntax.lines(lines.joined(separator: "\n")))
        let t = measure("parse and resolve 80 items across 60 steps", runs: 20) { _ in
            let doc = FlowItems.parse(body)
            _ = doc.states()
        }
        #expect(t.p95 < 10)
    }
}
