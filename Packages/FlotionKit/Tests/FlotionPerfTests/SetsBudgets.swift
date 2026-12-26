import Foundation
import Testing
import FlotionCore

@Suite(.serialized) struct SetsBudgets {
    @Test func largestThreeSetFigureWithSixtySteps() {
        var lines = [
            "sets",
            "universe: Sample space Ω",
            "a: Event Alpha",
            "b: Event Beta",
            "c: Event Gamma",
            "a only: 1, 2, 3, 4",
            "b only: 5, 6, 7, 8",
            "c only: 9, 10, 11, 12",
            "a & b only: 13, 14",
            "a & c only: 15, 16",
            "b & c only: 17, 18",
            "a & b & c: 19, 20",
            "outside: 21, 22, 23",
        ]
        for s in 0..<FlowParser.maxSteps {
            lines.append("step \"Step \(s)\": Update regions for step \(s).")
            let region = ["a", "b", "c", "a & b", "b & c", "a & c", "a & b & c", "outside a | b"][s % 8]
            let tone = ["accent", "good", "warn", "bad", "muted"][s % 5]
            lines.append("  mark \(region): \(tone)")
            lines.append("  focus \(region)")
        }
        let source = lines.joined(separator: "\n")
        let t = measure("parse and lay out 3-set figure with 8 regions and 60 steps", runs: 20) { _ in
            _ = try? FlowScene(source: source)
        }
        // The plan's budget: 5 ms at the 95th percentile in release.
        #expect(t.p95 <= 5)
    }
}
