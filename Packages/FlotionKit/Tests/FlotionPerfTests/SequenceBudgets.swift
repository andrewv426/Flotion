import Foundation
import Testing
import FlotionCore

@Suite(.serialized) struct SequenceBudgets {
    static let largestSource: String = {
        var lines = ["sequence"]
        for i in 0..<12 { lines.append("p\(i): Service \(i)") }
        for s in 0..<60 {
            lines.append("step \"S\(s)\": Step \(s).")
            let a = s % 12
            let b = (s + 1) % 12
            if s < 20 {
                lines.append("  group g\(s) \"Group \(s)\" {")
                lines.append("    p\(a) -> p\(b): msg \(s)")
                lines.append("    note p\(b): note \(s)")
                lines.append("  }")
            } else if s < 30 {
                lines.append("  p\(a) -> p\(b): msg \(s)")
                lines.append("  note p\(b): note \(s)")
            } else {
                lines.append("  p\(a) -> p\(b): msg \(s)")
            }
        }
        return lines.joined(separator: "\n")
    }()

    @Test func largestSequenceParseAndLayout() throws {
        let source = Self.largestSource
        let scene = try FlowScene(source: source)
        #expect(scene.nodes.count == 12)
        #expect(scene.edges.count == 60)
        #expect(scene.steps.count == 60)
        let bytes = try JSONEncoder().encode(scene).count
        #expect(bytes < 2_000_000, "encoded scene was \(bytes) bytes (limit 2 MB)")

        let t = measure("parse and lay out 12p/60m/30n/20g/60s sequence", runs: 20) { _ in
            _ = try? FlowScene(source: source)
        }
        #expect(t.p95 < 10)
    }
}
