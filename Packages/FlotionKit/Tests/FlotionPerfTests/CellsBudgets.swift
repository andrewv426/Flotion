import Foundation
import Testing
import FlotionCore

@Suite(.serialized) struct CellsBudgets {
    @Test func largestCellsParseAndLayout() throws {
        var lines = ["cells"]
        // 4 rows of 64 cells = 256 cells, with indices, 16 pointers, 40 arrows.
        for r in 0..<4 {
            let vals = (0..<64).map { String($0) }.joined(separator: ", ")
            lines.append("row r\(r) \"Row \(r)\": \(vals)")
            lines.append("index r\(r) = 0")
        }
        for p in 0..<16 {
            lines.append("pointer p\(p) \"p\(p)\" at r\(p % 4)[\(p * 3)]")
        }
        for a in 0..<40 {
            let s1 = a % 4
            let s2 = (a + 1) % 4
            lines.append("r\(s1)[\(a)] -> r\(s2)[\((a + 5) % 64)]: e\(a)")
        }
        for s in 0..<10 {
            lines.append("step \"Step \(s)\": Update.")
            lines.append("  move p\(s % 16) to r\(s % 4)[\((s * 5) % 64)]")
            lines.append("  mark r\(s % 4)[\(s)]: accent")
        }
        let source = lines.joined(separator: "\n")
        let scene = try FlowScene(source: source)
        let bytes = try JSONEncoder().encode(scene).count
        #expect(bytes < 2_000_000, "encoded worst-case cells scene is \(bytes) bytes (> 2 MB)")

        let t = measure("parse and lay out 256-cell figure with 16 pointers and 40 arrows", runs: 20) { _ in
            _ = try? FlowScene(source: source)
        }
        #expect(t.p95 < 10)
    }

    @Test func largestTreemapParseAndLayout() throws {
        var lines = ["cells treemap", "unit MB"]
        for g in 0..<4 {
            lines.append("group g\(g) \"Group \(g)\" {")
            for i in 0..<8 {
                lines.append("  g\(g)_i\(i) = \((i + 1) * (g + 2) * 10)")
            }
            lines.append("}")
        }
        for i in 0..<8 {
            lines.append("top\(i) = \((i + 1) * 15)")
        }
        for s in 0..<10 {
            lines.append("step \"Step \(s)\": Resize.")
            lines.append("  set top\(s % 8) = \((s + 2) * 30)")
            lines.append("  mark g\(s % 4): accent")
        }
        let source = lines.joined(separator: "\n")
        let scene = try FlowScene(source: source)
        let bytes = try JSONEncoder().encode(scene).count
        #expect(bytes < 2_000_000, "encoded worst-case treemap scene is \(bytes) bytes (> 2 MB)")

        let t = measure("parse and lay out 40-item treemap across 10 steps", runs: 20) { _ in
            _ = try? FlowScene(source: source)
        }
        #expect(t.p95 < 10)
    }
}
