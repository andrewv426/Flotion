import Foundation

/// Routes the forks and merges of a `lanes git` figure by a fixed construction. Every commit has a column of its own,
/// so a vertical through a commit's x never meets another commit. Nothing is searched, so nothing is refused.
/// - A fork drops or rises from its parent at the parent's x, turns with a rounded corner, and runs along its own row.
///   A merge into a commit that already has a fork on the same side moves that fork 10 pt right of the commit.
/// - A merge runs along its source's row to the merge commit's x, turns, and rises or drops into the merge commit.
///   When another commit sits on the source's row before that x, the merge drops or rises into the gap next to the
///   source and runs along a track between rows.
extension LanesGitLayout {
    /// Fork offset from the parent commit when a merge already enters the parent on the same side.
    static let sideForkOffset = 10.0
    static let cornerRadius = 8.0
    /// Distance of the merge track from the source row, in the gap beside it.
    static let trackOffset = 14.0

    /// Routes every connection. Same-branch links are straight lines; forks and merges are rounded polylines.
    static func routeConnections(_ model: LanesGitModel, commitPos: [FlowPoint], colStep: Double) -> [Connection] {
        // Sides from which merges enter each commit, as +1 (below) or -1 (above).
        var mergeSides = Array(repeating: Set<Double>(), count: model.commits.count)
        for (i, c) in model.commits.enumerated() {
            if let m = c.mergeFrom, c.mergeBranchIndex != nil {
                mergeSides[i].insert(direction(commitPos[m].y - commitPos[i].y))
            }
        }
        var out: [Connection] = []
        for (i, c) in model.commits.enumerated() {
            let dst = commitPos[i]
            if let p = c.parent, model.commits[p].branchIndex == c.branchIndex {
                out.append(Connection(from: p, to: i, branchIndex: c.branchIndex, isMerge: false,
                                      points: [commitPos[p], dst], path: polyline([commitPos[p], dst])))
            } else if let p = c.parent {
                let src = commitPos[p]
                let side = direction(dst.y - src.y)
                let points: [FlowPoint]
                if mergeSides[p].contains(side) {
                    let x = src.x + sideForkOffset
                    points = [src, FlowPoint(x: x, y: src.y), FlowPoint(x: x, y: dst.y), dst]
                } else {
                    points = [src, FlowPoint(x: src.x, y: dst.y), dst]
                }
                out.append(Connection(from: p, to: i, branchIndex: c.branchIndex, isMerge: false,
                                      points: points, path: roundedPath(points)))
            }
            if let m = c.mergeFrom, let mergeBranch = c.mergeBranchIndex {
                let src = commitPos[m]
                let points = mergePoints(src: src, dst: dst, srcCommit: m, commitPos: commitPos, colStep: colStep)
                out.append(Connection(from: m, to: i, branchIndex: mergeBranch, isMerge: true,
                                      points: points, path: roundedPath(points)))
            }
        }
        return out
    }

    /// Along the source row to the merge commit's x, then into the merge commit. Falls back to a track when another
    /// commit sits on the source row in between.
    private static func mergePoints(
        src: FlowPoint, dst: FlowPoint, srcCommit: Int, commitPos: [FlowPoint], colStep: Double
    ) -> [FlowPoint] {
        let lo = min(src.x, dst.x), hi = max(src.x, dst.x)
        var blocked = false
        for j in commitPos.indices where j != srcCommit && commitPos[j].y == src.y {
            let x = commitPos[j].x
            if x > lo + 0.5 && x < hi - 0.5 { blocked = true }
        }
        if !blocked {
            return [src, FlowPoint(x: dst.x, y: src.y), dst]
        }
        let trackX = src.x + colStep / 2
        let trackY = src.y + direction(dst.y - src.y) * trackOffset
        return [src, FlowPoint(x: trackX, y: src.y), FlowPoint(x: trackX, y: trackY), FlowPoint(x: dst.x, y: trackY), dst]
    }

    private static func direction(_ delta: Double) -> Double {
        delta >= 0 ? 1 : -1
    }

    static func polyline(_ points: [FlowPoint]) -> String {
        guard let first = points.first else { return "" }
        var d = "M\(FlowScene.n(first.x)),\(FlowScene.n(first.y))"
        for p in points.dropFirst() { d += "L\(FlowScene.n(p.x)),\(FlowScene.n(p.y))" }
        return d
    }

    /// A polyline whose inner corners are rounded with `cornerRadius`, shortened when a segment is too short.
    static func roundedPath(_ points: [FlowPoint]) -> String {
        guard let first = points.first, let last = points.last else { return "" }
        var d = "M\(FlowScene.n(first.x)),\(FlowScene.n(first.y))"
        for i in points.indices.dropFirst().dropLast() {
            let a = points[i - 1], p = points[i], b = points[i + 1]
            let lenIn = hypot(p.x - a.x, p.y - a.y)
            let lenOut = hypot(b.x - p.x, b.y - p.y)
            guard lenIn > 0.5, lenOut > 0.5 else {
                d += "L\(FlowScene.n(p.x)),\(FlowScene.n(p.y))"
                continue
            }
            let r = min(cornerRadius, lenIn / 2, lenOut / 2)
            let enter = FlowPoint(x: p.x + (a.x - p.x) / lenIn * r, y: p.y + (a.y - p.y) / lenIn * r)
            let leave = FlowPoint(x: p.x + (b.x - p.x) / lenOut * r, y: p.y + (b.y - p.y) / lenOut * r)
            d += "L\(FlowScene.n(enter.x)),\(FlowScene.n(enter.y))"
            d += "Q\(FlowScene.n(p.x)),\(FlowScene.n(p.y)) \(FlowScene.n(leave.x)),\(FlowScene.n(leave.y))"
        }
        d += "L\(FlowScene.n(last.x)),\(FlowScene.n(last.y))"
        return d
    }
}
