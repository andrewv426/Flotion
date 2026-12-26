import Foundation

/// Routes the forks and merges of a `lanes git` figure.
/// A fork leaves its parent commit diagonally, drops down or up in a column gap, and runs along its own row to its
/// first commit. A merge runs along its own row (or leaves its commit diagonally when more commits follow on that row),
/// rises in a column gap, and enters the merge commit diagonally. Routes never share a stretch, never touch a
/// commit they do not belong to, and cross others only at right angles.
extension LanesGitLayout {
    struct Segment {
        var a: FlowPoint
        var b: FlowPoint
    }

    /// Routes every connection, or returns nil when one cannot be drawn clear at this column step.
    static func routeConnections(_ model: LanesGitModel, commitPos: [FlowPoint], colStep: Double) -> [Connection]? {
        var router = GitRouter(dots: commitPos, colStep: colStep)
        // Same-branch lines are fixed first, so every fork and merge keeps clear of them.
        for (i, c) in model.commits.enumerated() {
            if let p = c.parent, model.commits[p].branchIndex == c.branchIndex {
                router.register([commitPos[p], commitPos[i]])
            }
        }
        var out: [Connection] = []
        for (i, c) in model.commits.enumerated() {
            let dst = commitPos[i]
            if let p = c.parent, model.commits[p].branchIndex == c.branchIndex {
                out.append(Connection(from: p, to: i, branchIndex: c.branchIndex, isMerge: false,
                                      points: [commitPos[p], dst], path: polyline([commitPos[p], dst])))
            } else if let p = c.parent {
                guard let points = router.route(from: commitPos[p], to: dst, fromCommit: p, toCommit: i,
                                                isFork: true, sourceIsLast: false) else { return nil }
                out.append(Connection(from: p, to: i, branchIndex: c.branchIndex, isMerge: false,
                                      points: points, path: polyline(points)))
            }
            if let m = c.mergeFrom, let mergeBranch = c.mergeBranchIndex {
                let sourceLast = !model.commits.contains { $0.parent == m && $0.branchIndex == model.commits[m].branchIndex }
                guard let points = router.route(from: commitPos[m], to: dst, fromCommit: m, toCommit: i,
                                                isFork: false, sourceIsLast: sourceLast) else { return nil }
                out.append(Connection(from: m, to: i, branchIndex: mergeBranch, isMerge: true,
                                      points: points, path: polyline(points)))
            }
        }
        return out
    }

    static func polyline(_ points: [FlowPoint]) -> String {
        guard let first = points.first else { return "" }
        var d = "M\(FlowScene.n(first.x)),\(FlowScene.n(first.y))"
        for p in points.dropFirst() { d += "L\(FlowScene.n(p.x)),\(FlowScene.n(p.y))" }
        return d
    }

    /// Lays out one connection at a time, keeping the segments already drawn.
    struct GitRouter {
        let dots: [FlowPoint]
        let colStep: Double
        var drawn: [Segment] = []
        static let dotClearance = 7.0
        static let spacing = 5.0

        init(dots: [FlowPoint], colStep: Double) {
            self.dots = dots
            self.colStep = colStep
        }

        mutating func register(_ points: [FlowPoint]) {
            for (a, b) in zip(points, points.dropFirst()) { drawn.append(Segment(a: a, b: b)) }
        }

        /// The first candidate that is clear, after recording it. Candidates try the column gap nearest the middle first.
        mutating func route(from src: FlowPoint, to dst: FlowPoint, fromCommit: Int, toCommit: Int,
                            isFork: Bool, sourceIsLast: Bool) -> [FlowPoint]? {
            let ends = [src, dst]
            for path in candidates(src: src, dst: dst, isFork: isFork, sourceIsLast: sourceIsLast) {
                let segments = zip(path, path.dropFirst()).map { Segment(a: $0.0, b: $0.1) }
                guard segments.allSatisfy({ clear($0, ends: ends) }) else { continue }
                register(path)
                return path
            }
            return nil
        }

        /// Paths for one connection: each has a column for the vertical and a slope for the diagonal.
        private func candidates(src: FlowPoint, dst: FlowPoint, isFork: Bool, sourceIsLast: Bool) -> [[FlowPoint]] {
            var out: [[FlowPoint]] = []
            let dir: Double = dst.y >= src.y ? 1 : -1
            let rise = abs(dst.y - src.y)
            if isFork {
                // Leaves the parent just right of it, drops in the gap, then runs along the child row.
                let columns = stride(from: src.x + 6, through: min(src.x + colStep - 6, dst.x - 6), by: Self.spacing)
                for x in columns.sorted(by: { abs($0 - (src.x + colStep / 2)) < abs($1 - (src.x + colStep / 2)) }) {
                    for run in Self.slopes(x - src.x) where run < rise - 6 {
                        let turn = FlowPoint(x: x, y: src.y + dir * run)
                        out.append([src, turn, FlowPoint(x: x, y: dst.y), dst])
                    }
                }
            } else {
                // Rises in the gap just left of the merge commit. A source that is last on its row runs along that row
                // first; otherwise it leaves diagonally, since its row goes on past it.
                let columns = stride(from: dst.x - 6, through: max(src.x + 6, dst.x - colStep + 6), by: -Self.spacing)
                for x in columns.sorted(by: { abs($0 - (dst.x - colStep / 2)) < abs($1 - (dst.x - colStep / 2)) }) {
                    let lead = sourceIsLast ? 0 : x - src.x
                    for run in Self.slopes(dst.x - x) where lead + run < rise - 6 {
                        let foot = FlowPoint(x: x, y: dst.y - dir * run)
                        if sourceIsLast {
                            out.append([src, FlowPoint(x: x, y: src.y), foot, dst])
                        } else {
                            out.append([src, FlowPoint(x: x, y: src.y + dir * lead), foot, dst])
                        }
                    }
                }
            }
            return out
        }

        /// Diagonal runs for a horizontal span, at slopes far enough apart that lines leaving one commit stay distinct.
        static func slopes(_ span: Double) -> [Double] {
            guard span > 0 else { return [] }
            return [1, 0.2, 3, 0.45, 2.2, 0.1, 5].map { span * $0 }
        }

        /// A segment is clear when it misses every commit it does not start or end at, and crosses drawn lines only
        /// at right angles. Two lines may meet at a commit they both belong to.
        private func clear(_ s: Segment, ends: [FlowPoint]) -> Bool {
            for dot in dots where !ends.contains(where: { $0 == dot }) {
                if Self.distance(dot, s.a, s.b) < Self.dotClearance { return false }
            }
            for other in drawn where Self.conflicts(s, other, dots: dots) { return false }
            return true
        }

        static func distance(_ p: FlowPoint, _ a: FlowPoint, _ b: FlowPoint) -> Double {
            let dx = b.x - a.x, dy = b.y - a.y
            let len2 = dx * dx + dy * dy
            guard len2 > 0 else { return hypot(p.x - a.x, p.y - a.y) }
            let t = max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / len2))
            return hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy))
        }

        /// True when two segments share a stretch, or meet anywhere except a commit dot or a right-angle crossing.
        static func conflicts(_ s: Segment, _ o: Segment, dots: [FlowPoint]) -> Bool {
            let d1x = s.b.x - s.a.x, d1y = s.b.y - s.a.y
            let d2x = o.b.x - o.a.x, d2y = o.b.y - o.a.y
            let denom = d1x * d2y - d1y * d2x
            let qx = o.a.x - s.a.x, qy = o.a.y - s.a.y
            if abs(denom) < 1e-9 {
                // Parallel: shared stretch if collinear and overlapping.
                // Parallel lines closer than 3.5 pt read as one line. Verticals also keep a column apart from each
                // other so that each one has its own place in a gap.
                let gap = abs(qx * d1y - qy * d1x) / max(1, hypot(d1x, d1y))
                if abs(d1x) < 0.5 { return gap < 8 }
                guard gap < LanesRouter.lineTolerance else { return false }
                let len2 = d1x * d1x + d1y * d1y
                guard len2 > 0 else { return false }
                let t0 = (qx * d1x + qy * d1y) / len2
                let t1 = t0 + (d2x * d1x + d2y * d1y) / len2
                return min(max(t0, t1), 1) - max(min(t0, t1), 0) > 1e-6
            }
            let t = (qx * d2y - qy * d2x) / denom
            let u = (qx * d1y - qy * d1x) / denom
            guard t >= -1e-9, t <= 1 + 1e-9, u >= -1e-9, u <= 1 + 1e-9 else { return false }
            let p = FlowPoint(x: s.a.x + t * d1x, y: s.a.y + t * d1y)
            if dots.contains(where: { hypot($0.x - p.x, $0.y - p.y) < dotClearance }) {
                // Two lines leaving one commit may not run nearly alongside each other.
                let cos = (d1x * d2x + d1y * d2y) / max(1e-9, hypot(d1x, d1y) * hypot(d2x, d2y))
                return abs(cos) > 0.985
            }
            let proper = t > 1e-6 && t < 1 - 1e-6 && u > 1e-6 && u < 1 - 1e-6
            let perpendicular = abs(d1x * d2x + d1y * d2y) < 1e-6 * hypot(d1x, d1y) * hypot(d2x, d2y) + 1e-9
            return !(proper && perpendicular)
        }
    }
}
