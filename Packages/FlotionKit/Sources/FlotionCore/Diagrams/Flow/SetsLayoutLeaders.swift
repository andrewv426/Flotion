import Foundation

/// Leader routing. A leader starts at a text box and ends inside the circle or region it names.
extension SetsLayout {
    /// The anchor point on the edge of `box` nearest to `target`.
    static func leaderStart(from box: TextBox, toward target: FlowPoint) -> FlowPoint {
        if target.x > box.right + 4 {
            return FlowPoint(x: box.right + 4, y: box.centerY)
        } else if target.x < box.x - 4 {
            return FlowPoint(x: box.x - 4, y: box.centerY)
        } else if target.y > box.bottom + 4 {
            return FlowPoint(x: box.centerX, y: box.bottom + 3)
        }
        return FlowPoint(x: box.centerX, y: box.y - 3)
    }

    /// Start points on the edge of `box` facing the target: the nearest one, plus two spread along that edge.
    static func startPoints(from box: TextBox, toward target: FlowPoint) -> [FlowPoint] {
        var out = [leaderStart(from: box, toward: target)]
        let fractions = [0.25, 0.75]
        if target.y > box.bottom + 4 {
            out += fractions.map { FlowPoint(x: box.x + box.w * $0, y: box.bottom + 3) }
        } else if target.y < box.y - 4 {
            out += fractions.map { FlowPoint(x: box.x + box.w * $0, y: box.y - 3) }
        }
        return out
    }

    static func pathIsClear(_ pts: [FlowPoint], avoid: [TextBox]) -> Bool {
        for i in 0..<(pts.count - 1) {
            let a = pts[i], b = pts[i + 1]
            for rect in avoid where segmentIntersectsRect(a, b, rect.padded(2.5)) {
                return false
            }
        }
        return true
    }

    /// Chooses the inside point of a region that a straight leader reaches with the fewest circle
    /// boundary crossings, never through text and never along a circle intersection point.
    static func leaderRoute(
        from box: TextBox,
        target: FlowPoint,
        mask: Int,
        candidates: [FlowPoint],
        circles: [SetsCircle],
        activeMask: Int,
        occupied: [TextBox]
    ) -> LeaderRoute? {
        let avoid = occupied.filter { !$0.intersects(box, pad: -0.5) }
        let targets = leaderTargets(candidates, mask: mask, circles: circles, activeMask: activeMask)
            .filter { p in !avoid.contains { $0.padded(2.5).contains(p) } }
        var best: (score: Double, start: FlowPoint, target: FlowPoint)?
        for candidate in targets {
            for start in startPoints(from: box, toward: candidate) {
                guard pathIsClear([start, candidate], avoid: avoid) else { continue }
                var score = Double(circleCrossings(start, candidate, circles: circles, activeMask: activeMask))
                if passesNearIntersection(start, candidate, circles: circles, activeMask: activeMask) { score += 10 }
                score += hypot(candidate.x - start.x, candidate.y - start.y) / 10_000 // shorter wins a tie
                if best.map({ score < $0.score }) ?? true {
                    best = (score, start, candidate)
                }
            }
        }
        // No clear route: the caller moves the text under the figure instead. A leader never runs through text.
        guard let best else { return nil }
        return LeaderRoute(path: polyline([best.start, best.target]), target: best.target)
    }

    /// The region's sampled candidates plus nearby points that stay inside the same region with some clearance.
    static func leaderTargets(
        _ candidates: [FlowPoint], mask: Int, circles: [SetsCircle], activeMask: Int
    ) -> [FlowPoint] {
        var out = candidates
        for c in candidates.prefix(4) {
            for dy in [-10.0, 0, 10] {
                for dx in [-10.0, 0, 10] where dx != 0 || dy != 0 {
                    let p = FlowPoint(x: c.x + dx, y: c.y + dy)
                    guard SetsGeometry.mask(at: p, circles: circles, activeMask: activeMask) == mask else { continue }
                    let clear = circles.indices.allSatisfy { i in
                        (activeMask & (1 << i)) == 0 || abs(circles[i].signedDistance(p)) >= 3
                    }
                    if clear { out.append(p) }
                }
            }
        }
        return out
    }

    /// Number of circle boundaries a straight segment crosses.
    static func circleCrossings(_ a: FlowPoint, _ b: FlowPoint, circles: [SetsCircle], activeMask: Int) -> Int {
        let dx = b.x - a.x, dy = b.y - a.y
        var count = 0
        for i in circles.indices where (activeMask & (1 << i)) != 0 {
            let c = circles[i]
            let fx = a.x - c.cx, fy = a.y - c.cy
            let qa = dx * dx + dy * dy
            let qb = 2 * (fx * dx + fy * dy)
            let qc = fx * fx + fy * fy - c.r * c.r
            let disc = qb * qb - 4 * qa * qc
            guard qa > 0, disc > 0 else { continue }
            let root = disc.squareRoot()
            for t in [(-qb - root) / (2 * qa), (-qb + root) / (2 * qa)] where t > 0 && t < 1 {
                count += 1
            }
        }
        return count
    }

    /// True when a segment comes within `within` points of any pairwise circle intersection.
    static func passesNearIntersection(
        _ a: FlowPoint, _ b: FlowPoint, circles: [SetsCircle], activeMask: Int, within: Double = 6
    ) -> Bool {
        let active = circles.indices.filter { (activeMask & (1 << $0)) != 0 }
        for (ai, i) in active.enumerated() {
            for j in active[(ai + 1)...] {
                for p in circleIntersections(circles[i], circles[j]) where distance(from: p, toSegment: a, b) < within {
                    return true
                }
            }
        }
        return false
    }

    static func circleIntersections(_ c1: SetsCircle, _ c2: SetsCircle) -> [FlowPoint] {
        let dx = c2.cx - c1.cx, dy = c2.cy - c1.cy
        let d = (dx * dx + dy * dy).squareRoot()
        guard d > 0, d < c1.r + c2.r, d > abs(c1.r - c2.r) else { return [] }
        let along = (c1.r * c1.r - c2.r * c2.r + d * d) / (2 * d)
        let h = (max(0, c1.r * c1.r - along * along)).squareRoot()
        let bx = c1.cx + along * dx / d, by = c1.cy + along * dy / d
        return [
            FlowPoint(x: bx - h * dy / d, y: by + h * dx / d),
            FlowPoint(x: bx + h * dy / d, y: by - h * dx / d),
        ]
    }

    static func distance(from p: FlowPoint, toSegment a: FlowPoint, _ b: FlowPoint) -> Double {
        let dx = b.x - a.x, dy = b.y - a.y
        let len2 = dx * dx + dy * dy
        let t = len2 > 0 ? max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / len2)) : 0
        return hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy))
    }

    /// Set leaders take the shortest of the direct, elbow or detour routes that clears all text.
    static func routeLeader(from box: TextBox, to target: FlowPoint, avoid: [TextBox]) -> String? {
        let start = leaderStart(from: box, toward: target)
        func clearPath(_ pts: [FlowPoint]) -> Bool { pathIsClear(pts, avoid: avoid) }

        if clearPath([start, target]) {
            return polyline([start, target])
        }
        let hv = [start, FlowPoint(x: target.x, y: start.y), target]
        if clearPath(hv) { return polyline(hv) }
        let vh = [start, FlowPoint(x: start.x, y: target.y), target]
        if clearPath(vh) { return polyline(vh) }

        // Outer shoulder detour outside all avoided boxes.
        let leftX = (avoid.map(\.x).min() ?? start.x) - 10
        let rightX = (avoid.map(\.right).max() ?? start.x) + 10
        let topY = (avoid.map(\.y).min() ?? start.y) - 10
        let botY = (avoid.map(\.bottom).max() ?? start.y) + 10
        let detours: [[FlowPoint]] = [
            [start, FlowPoint(x: leftX, y: start.y), FlowPoint(x: leftX, y: target.y), target],
            [start, FlowPoint(x: rightX, y: start.y), FlowPoint(x: rightX, y: target.y), target],
            [start, FlowPoint(x: start.x, y: topY), FlowPoint(x: target.x, y: topY), target],
            [start, FlowPoint(x: start.x, y: botY), FlowPoint(x: target.x, y: botY), target],
        ]
        for d in detours where clearPath(d) {
            return polyline(d)
        }
        return nil
    }
}

extension SetsLayout.Context {
    /// Routes every leader: set names to their circle rims, region contents to a point inside the region.
    /// Stores the routes for the mark states. Returns the regions with a leader that has no clear route;
    /// their text moves under the figure as a note, so the caller places again.
    mutating func routeLeaders() -> Set<Int> {
        setPaths = [:]
        regionRoutes = [:]
        for sp in setPlacements {
            guard let target = sp.block.leaderTarget else { continue }
            var combined = sp.block.box
            if let tb = sp.tagBlock?.box { combined = combined.union(tb) }
            let avoid = leaderAvoidBoxes.filter { !$0.intersects(combined, pad: -0.5) }
            setPaths[sp.setIndex] = SetsLayout.routeLeader(from: combined, to: target, avoid: avoid)
        }

        var blocked = Set<Int>()
        for reg in model.regions {
            guard let cp = contentPlacements[reg.index], let maskVal = reg.masks.first,
                  let sample = atomicSamples[maskVal] else { continue }
            if let target = cp.block.leaderTarget {
                // A value that leaves its region anchors on the outer edge of its text and tag block.
                var combined = cp.block.box
                if let tb = cp.tagBlock, tb.leaderTarget == nil { combined = combined.union(tb.box) }
                if let route = SetsLayout.leaderRoute(
                    from: combined, target: target, mask: maskVal, candidates: sample.candidates,
                    circles: model.circles, activeMask: fullMask, occupied: occupied
                ) {
                    regionRoutes[SetsLayout.LeaderSlot(regionIndex: reg.index, isTag: false)] = route
                } else {
                    blocked.insert(reg.index)
                }
            }
            if let tb = cp.tagBlock, let target = tb.leaderTarget {
                if let route = SetsLayout.leaderRoute(
                    from: tb.box, target: target, mask: maskVal, candidates: sample.candidates,
                    circles: model.circles, activeMask: fullMask, occupied: occupied
                ) {
                    regionRoutes[SetsLayout.LeaderSlot(regionIndex: reg.index, isTag: true)] = route
                } else {
                    blocked.insert(reg.index)
                }
            }
        }
        return blocked
    }
}
