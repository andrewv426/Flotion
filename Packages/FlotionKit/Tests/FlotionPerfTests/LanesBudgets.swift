import Foundation
import Testing
import FlotionCore

@Suite(.serialized) struct LanesBudgets {
    static let largestLanes: String = {
        var lines = ["lanes", "unit ms"]
        for i in 0..<16 { lines.append("l\(i): Lane \(i)") }
        for i in 0..<80 {
            let lane = i % 16
            let start = (i / 16) * 10
            lines.append("on l\(lane): b\(i) = \(start)..\(start + 6)")
        }
        for i in 0..<40 {
            lines.append("b\(i) -> b\((i + 17) % 80)")
        }
        for i in 0..<12 {
            let samples = (0..<32).map { ($0 + i) % 2 == 0 ? "0" : "1" }.joined(separator: ", ")
            lines.append("signal s\(i): Sig \(i) = \(samples)")
        }
        for i in 0..<12 {
            lines.append("at \(i * 4): M\(i)")
        }
        for s in 0..<30 {
            lines.append("step \"S\(s)\": Step \(s).")
            lines.append("  mark b\(s % 80): accent")
        }
        return lines.joined(separator: "\n")
    }()

    static let largestGit: String = {
        var lines = ["lanes git", "on main: c0, c1, c2"]
        for b in 1..<12 {
            lines.append("branch br\(b) from c\((b - 1) % 3): f\(b)a, f\(b)b, f\(b)c, f\(b)d")
        }
        lines.append("on main: merge br1, merge br2, merge br3")
        for s in 0..<40 {
            lines.append("step \"S\(s)\": Step \(s).")
            lines.append("  mark br\((s % 11) + 1): accent")
        }
        return lines.joined(separator: "\n")
    }()

    @Test func largestLanesParseAndLayout() {
        let source = Self.largestLanes
        let t = measure("parse and lay out largest lanes (16 lanes, 80 bars, 40 deps, 12 signals)", runs: 20) { _ in
            _ = try? FlowScene(source: source)
        }
        #expect(t.p95 < 10)
    }

    @Test func largestLanesGitParseAndLayout() {
        let source = Self.largestGit
        let t = measure("parse and lay out largest lanes git (12 branches, 50 commits, 40 steps)", runs: 20) { _ in
            _ = try? FlowScene(source: source)
        }
        #expect(t.p95 < 10)
    }
}
