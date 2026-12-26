import Foundation

struct SetsCircle: Sendable, Equatable {
    var cx: Double
    var cy: Double
    var r: Double

    func contains(_ p: FlowPoint, margin: Double = 0) -> Bool {
        let dx = p.x - cx, dy = p.y - cy
        let limit = r - margin
        return limit > 0 && dx * dx + dy * dy <= limit * limit
    }

    func outside(_ p: FlowPoint, margin: Double = 0) -> Bool {
        let dx = p.x - cx, dy = p.y - cy
        let limit = r + margin
        return dx * dx + dy * dy >= limit * limit
    }

    /// Signed distance to boundary: positive strictly inside, negative outside.
    func signedDistance(_ p: FlowPoint) -> Double {
        r - ((p.x - cx) * (p.x - cx) + (p.y - cy) * (p.y - cy)).squareRoot()
    }

    func point(at angle: Double) -> FlowPoint {
        FlowPoint(x: cx + r * cos(angle), y: cy + r * sin(angle))
    }
}

struct SetsRegionSample: Sendable {
    var pole: FlowPoint
    var clearance: Double
    /// Candidate points sorted by descending clearance from all circle boundaries.
    var candidates: [FlowPoint]
    /// A denser set of the same kind, for placing text that must keep clear of other text (up to 64 points, 8 pt apart).
    var dense: [FlowPoint]
}

/// Pure circle geometry, mask classification, exact arc-boundary path construction,
/// and interior-point sampling for 2- and 3-set Venn/Euler diagrams.
enum SetsGeometry {
    static let twoPi = 2.0 * .pi

    static func mask(at point: FlowPoint, circles: [SetsCircle], activeMask: Int) -> Int {
        var bits = 0
        for i in circles.indices where (activeMask & (1 << i)) != 0 {
            if circles[i].contains(point) { bits |= (1 << i) }
        }
        return bits
    }

    static func circleBounds(_ circles: [SetsCircle]) -> FlowRect {
        guard let first = circles.first else { return FlowRect(x: -80, y: -80, w: 160, h: 160) }
        var minX = first.cx - first.r, maxX = first.cx + first.r
        var minY = first.cy - first.r, maxY = first.cy + first.r
        for c in circles.dropFirst() {
            minX = min(minX, c.cx - c.r)
            maxX = max(maxX, c.cx + c.r)
            minY = min(minY, c.cy - c.r)
            maxY = max(maxY, c.cy + c.r)
        }
        return FlowRect(x: minX, y: minY, w: maxX - minX, h: maxY - minY)
    }

    /// Chooses symmetric, non-tangent circle placements realizing the exact `possibleMasks`
    /// implied by `apart` and `in` constraints. Returns `nil` when no clean circle layout matches.
    static func placeCircles(
        count: Int,
        apart: Set<Int>,
        subset: Set<Int>,
        possibleMasks: Set<Int>
    ) -> [SetsCircle]? {
        let circles: [SetsCircle]?
        if count == 2 {
            circles = placeTwoCircles(apart: apart, subset: subset)
        } else if count == 3 {
            circles = placeThreeCircles(apart: apart, subset: subset)
        } else {
            circles = nil
        }
        guard let placed = circles else { return nil }
        // Confirm the drawn geometry exhibits the exact set of non-empty atomic masks.
        let realized = realizedMasks(circles: placed)
        guard realized == possibleMasks else { return nil }
        return placed
    }

    /// Encodes an unordered pair `(i, j)` for `apart` lookup.
    static func pairKey(_ i: Int, _ j: Int) -> Int {
        let a = min(i, j), b = max(i, j)
        return a * 8 + b
    }

    /// Encodes a directed pair `(inner, outer)` for `in` lookup.
    static func dirKey(_ inner: Int, _ outer: Int) -> Int {
        inner * 8 + outer
    }

    private static func placeTwoCircles(apart: Set<Int>, subset: Set<Int>) -> [SetsCircle]? {
        if apart.contains(pairKey(0, 1)) {
            return [
                SetsCircle(cx: -82, cy: 0, r: 66),
                SetsCircle(cx: 82, cy: 0, r: 66),
            ]
        }
        if subset.contains(dirKey(0, 1)) {
            return [
                SetsCircle(cx: 0, cy: 16, r: 46),
                SetsCircle(cx: 0, cy: 0, r: 88),
            ]
        }
        if subset.contains(dirKey(1, 0)) {
            return [
                SetsCircle(cx: 0, cy: 0, r: 88),
                SetsCircle(cx: 0, cy: 16, r: 46),
            ]
        }
        return [
            SetsCircle(cx: -46, cy: 0, r: 76),
            SetsCircle(cx: 46, cy: 0, r: 76),
        ]
    }

    private static func placeThreeCircles(apart: Set<Int>, subset: Set<Int>) -> [SetsCircle]? {
        func isApart(_ i: Int, _ j: Int) -> Bool { apart.contains(pairKey(i, j)) }
        func isSub(_ i: Int, _ j: Int) -> Bool { subset.contains(dirKey(i, j)) }

        var c = Array(repeating: SetsCircle(cx: 0, cy: 0, r: 0), count: 3)

        // Check transitive closure of subsets.
        let perms = [[0, 1, 2], [0, 2, 1], [1, 0, 2], [1, 2, 0], [2, 0, 1], [2, 1, 0]]

        // 1. Chain subset: x in y in z
        for p in perms {
            let x = p[0], y = p[1], z = p[2]
            if isSub(x, y) && isSub(y, z) {
                c[z] = SetsCircle(cx: 0, cy: 0, r: 108)
                c[y] = SetsCircle(cx: 0, cy: 18, r: 72)
                c[x] = SetsCircle(cx: 0, cy: 34, r: 38)
                return c
            }
        }

        // 2. Two subsets inside one: x in z and y in z (apart or overlapping)
        for p in perms {
            let x = p[0], y = p[1], z = p[2]
            if isSub(x, z) && isSub(y, z) {
                c[z] = SetsCircle(cx: 0, cy: 0, r: 108)
                if isApart(x, y) {
                    c[x] = SetsCircle(cx: -46, cy: 14, r: 38)
                    c[y] = SetsCircle(cx: 46, cy: 14, r: 38)
                } else {
                    c[x] = SetsCircle(cx: -32, cy: 14, r: 52)
                    c[y] = SetsCircle(cx: 32, cy: 14, r: 52)
                }
                return c
            }
        }

        // 3. One subset inside intersection of two overlapping sets: x in y and x in z
        for p in perms {
            let x = p[0], y = p[1], z = p[2]
            if isSub(x, y) && isSub(x, z) && !isApart(y, z) {
                c[y] = SetsCircle(cx: -46, cy: 0, r: 88)
                c[z] = SetsCircle(cx: 46, cy: 0, r: 88)
                c[x] = SetsCircle(cx: 0, cy: 12, r: 30)
                return c
            }
        }

        // 4. One subset + third set
        for p in perms {
            let x = p[0], y = p[1], z = p[2]
            if isSub(x, y) {
                if isApart(y, z) {
                    c[y] = SetsCircle(cx: -56, cy: 0, r: 86)
                    c[x] = SetsCircle(cx: -56, cy: 16, r: 44)
                    c[z] = SetsCircle(cx: 112, cy: 0, r: 56)
                    return c
                }
                if isApart(x, z) {
                    c[y] = SetsCircle(cx: -52, cy: 0, r: 86)
                    c[x] = SetsCircle(cx: -80, cy: 0, r: 40)
                    c[z] = SetsCircle(cx: 68, cy: 0, r: 72)
                    return c
                }
                // z overlaps both x and y
                c[y] = SetsCircle(cx: -40, cy: 0, r: 88)
                c[x] = SetsCircle(cx: -26, cy: 0, r: 46)
                c[z] = SetsCircle(cx: 54, cy: 0, r: 70)
                return c
            }
        }

        // 5. All three mutually exclusive
        if isApart(0, 1) && isApart(1, 2) && isApart(0, 2) {
            return [
                SetsCircle(cx: -136, cy: 0, r: 54),
                SetsCircle(cx: 0, cy: 0, r: 54),
                SetsCircle(cx: 136, cy: 0, r: 54),
            ]
        }

        // 6. Two pairs apart: x apart y, x apart z, y overlaps z
        for p in perms {
            let x = p[0], y = p[1], z = p[2]
            if isApart(x, y) && isApart(x, z) && !isApart(y, z) {
                c[x] = SetsCircle(cx: -134, cy: 0, r: 56)
                c[y] = SetsCircle(cx: 18, cy: 0, r: 68)
                c[z] = SetsCircle(cx: 102, cy: 0, r: 68)
                return c
            }
        }

        // 7. One pair apart: x apart y, z overlaps both x and y
        for p in perms {
            let x = p[0], y = p[1], z = p[2]
            if isApart(x, y) && !isApart(x, z) && !isApart(y, z) {
                c[x] = SetsCircle(cx: -108, cy: 0, r: 70)
                c[y] = SetsCircle(cx: 108, cy: 0, r: 70)
                c[z] = SetsCircle(cx: 0, cy: 0, r: 76)
                return c
            }
        }

        // 8. Default symmetric three-circle Venn diagram
        let d = 54.0
        let r = 84.0
        let dx = d * (3.0).squareRoot() / 2.0
        let dy = d / 2.0
        return [
            SetsCircle(cx: -dx, cy: -dy, r: r),
            SetsCircle(cx: dx, cy: -dy, r: r),
            SetsCircle(cx: 0, cy: d, r: r),
        ]
    }

    static func realizedMasks(circles: [SetsCircle], activeMask: Int? = nil) -> Set<Int> {
        let active = activeMask ?? ((1 << circles.count) - 1)
        let b = circleBounds(circles)
        var out = Set<Int>([0])
        let step = 4.0
        var y = b.y + 2
        while y <= b.y + b.h - 2 {
            var x = b.x + 2
            while x <= b.x + b.w - 2 {
                let p = FlowPoint(x: x, y: y)
                // Skip points right on a circle edge so tiny grazing touches never fabricate masks.
                var nearEdge = false
                for i in circles.indices where (active & (1 << i)) != 0 {
                    if abs(circles[i].signedDistance(p)) < 1.0 { nearEdge = true; break }
                }
                if !nearEdge {
                    out.insert(mask(at: p, circles: circles, activeMask: active))
                }
                x += step
            }
            y += step
        }
        return out
    }

    /// Samples the interior of every visible atomic mask on a fixed grid to find its pole of inaccessibility
    /// and a small set of high-clearance candidate anchor points.
    static func sampleAtomicRegions(circles: [SetsCircle], activeMask: Int) -> [Int: SetsRegionSample] {
        let b = circleBounds(circles)
        let step = 4.0
        var byMask: [Int: [(point: FlowPoint, clearance: Double)]] = [:]

        var y = b.y + step / 2
        while y <= b.y + b.h - step / 2 {
            var x = b.x + step / 2
            while x <= b.x + b.w - step / 2 {
                let p = FlowPoint(x: x, y: y)
                var m = 0
                var minDist = Double.greatestFiniteMagnitude
                for i in circles.indices where (activeMask & (1 << i)) != 0 {
                    let sd = circles[i].signedDistance(p)
                    if sd >= 0 { m |= (1 << i) }
                    minDist = min(minDist, abs(sd))
                }
                if m != 0 && minDist > 1.5 {
                    byMask[m, default: []].append((p, minDist))
                }
                x += step
            }
            y += step
        }

        var result: [Int: SetsRegionSample] = [:]
        for (m, entries) in byMask {
            guard let maxClear = entries.map(\.clearance).max() else { continue }
            // Average all top-clearance points so symmetric regions (lenses, crescents, circles)
            // center text symmetrically instead of drifting toward the grid scan's top-left corner.
            let topBand = entries.filter { $0.clearance >= maxClear - 2.0 }
            let avgX = topBand.reduce(0.0) { $0 + $1.point.x } / Double(topBand.count)
            let avgY = topBand.reduce(0.0) { $0 + $1.point.y } / Double(topBand.count)
            let centroid = FlowPoint(x: avgX, y: avgY)
            let centroidClear = minBoundaryDistance(at: centroid, circles: circles, activeMask: activeMask)
            let centroidMatches = mask(at: centroid, circles: circles, activeMask: activeMask) == m

            let sorted = entries.sorted { a, b in
                let ca = abs(a.clearance - b.clearance)
                if ca > 1.5 { return a.clearance > b.clearance }
                let da = (a.point.x - avgX) * (a.point.x - avgX) + (a.point.y - avgY) * (a.point.y - avgY)
                let db = (b.point.x - avgX) * (b.point.x - avgX) + (b.point.y - avgY) * (b.point.y - avgY)
                if abs(da - db) > 1e-6 { return da < db }
                if a.point.y != b.point.y { return a.point.y < b.point.y }
                return a.point.x < b.point.x
            }
            guard let fallback = sorted.first else { continue }
            let bestPoint = (centroidMatches && centroidClear >= maxClear - 2.0) ? centroid : fallback.point
            let bestClear = (centroidMatches && centroidClear >= maxClear - 2.0) ? centroidClear : fallback.clearance

            // Keep up to 16 well-spaced candidates so text placement stays fast.
            var picked: [FlowPoint] = [bestPoint]
            for entry in sorted where picked.count < 16 {
                let p = entry.point
                let far = picked.allSatisfy { q in
                    let dx = p.x - q.x, dy = p.y - q.y
                    return dx * dx + dy * dy >= 64
                }
                if far { picked.append(p) }
            }
            var dense: [FlowPoint] = []
            for entry in sorted where dense.count < 64 {
                let p = entry.point
                if dense.allSatisfy({ q in (p.x - q.x) * (p.x - q.x) + (p.y - q.y) * (p.y - q.y) >= 64 }) { dense.append(p) }
            }
            result[m] = SetsRegionSample(pole: bestPoint, clearance: bestClear, candidates: picked, dense: dense)
        }
        return result
    }

    private static func minBoundaryDistance(at p: FlowPoint, circles: [SetsCircle], activeMask: Int) -> Double {
        var minDist = Double.greatestFiniteMagnitude
        for i in circles.indices where (activeMask & (1 << i)) != 0 {
            minDist = min(minDist, abs(circles[i].signedDistance(p)))
        }
        return minDist
    }

    // MARK: Exact SVG Paths

    static func circlePath(_ c: SetsCircle) -> String {
        let r = FlowScene.n(c.r)
        return "M\(FlowScene.n(c.cx)),\(FlowScene.n(c.cy - c.r))"
            + "A\(r),\(r) 0 1 1 \(FlowScene.n(c.cx)),\(FlowScene.n(c.cy + c.r))"
            + "A\(r),\(r) 0 1 1 \(FlowScene.n(c.cx)),\(FlowScene.n(c.cy - c.r))Z"
    }

    static func rectPath(_ rect: FlowRect) -> String {
        let x0 = FlowScene.n(rect.x), y0 = FlowScene.n(rect.y)
        let x1 = FlowScene.n(rect.x + rect.w), y1 = FlowScene.n(rect.y + rect.h)
        return "M\(x0),\(y0)L\(x1),\(y0)L\(x1),\(y1)L\(x0),\(y1)Z"
    }

    private enum BoundarySegment {
        case line(from: FlowPoint, to: FlowPoint)
        case arc(center: FlowPoint, r: Double, start: FlowPoint, end: FlowPoint, largeArc: Int, sweep: Int)

        var startPoint: FlowPoint {
            switch self {
            case .line(let f, _): f
            case .arc(_, _, let s, _, _, _): s
            }
        }
        var endPoint: FlowPoint {
            switch self {
            case .line(_, let t): t
            case .arc(_, _, _, let e, _, _): e
            }
        }
    }

    /// Builds a single seam-free closed SVG path for the union of all atomic masks in `regionMasks`.
    /// Outer boundaries are oriented clockwise (SVG y-down, winding +1) and holes counter-clockwise
    /// (winding -1), so SVG's default nonzero fill rule fills the exact region with zero internal seams.
    static func regionPath(
        for regionMasks: Set<Int>,
        circles: [SetsCircle],
        activeMask: Int,
        box: FlowRect?
    ) -> String {
        guard !regionMasks.isEmpty else { return "" }
        let visibleIndices = circles.indices.filter { (activeMask & (1 << $0)) != 0 }
        var segments: [BoundarySegment] = []

        for i in visibleIndices {
            let ci = circles[i]
            var angles: [Double] = []
            for j in visibleIndices where j != i {
                angles.append(contentsOf: intersectionAngles(of: ci, with: circles[j]))
            }
            angles = dedupeAngles(angles)

            if angles.isEmpty {
                let midAngle = 0.25 // arbitrary angle away from seam
                let mp = ci.point(at: midAngle)
                var baseMask = 0
                for j in visibleIndices where j != i {
                    if circles[j].contains(mp) { baseMask |= (1 << j) }
                }
                let maskIn = baseMask | (1 << i)
                let maskOut = baseMask
                let inIncluded = regionMasks.contains(maskIn)
                let outIncluded = regionMasks.contains(maskOut)
                guard inIncluded != outIncluded else { continue }
                let top = ci.point(at: -.pi / 2)
                let bot = ci.point(at: .pi / 2)
                let center = FlowPoint(x: ci.cx, y: ci.cy)
                if inIncluded {
                    segments.append(.arc(center: center, r: ci.r, start: top, end: bot, largeArc: 0, sweep: 1))
                    segments.append(.arc(center: center, r: ci.r, start: bot, end: top, largeArc: 0, sweep: 1))
                } else {
                    segments.append(.arc(center: center, r: ci.r, start: top, end: bot, largeArc: 0, sweep: 0))
                    segments.append(.arc(center: center, r: ci.r, start: bot, end: top, largeArc: 0, sweep: 0))
                }
                continue
            }

            let count = angles.count
            for k in 0..<count {
                let a0 = angles[k]
                let a1 = k + 1 < count ? angles[k + 1] : angles[0] + twoPi
                let span = a1 - a0
                guard span > 1e-6 else { continue }
                let mid = (a0 + a1) / 2.0
                let mp = ci.point(at: mid)
                var baseMask = 0
                for j in visibleIndices where j != i {
                    if circles[j].contains(mp) { baseMask |= (1 << j) }
                }
                let maskIn = baseMask | (1 << i)
                let maskOut = baseMask
                let inIncluded = regionMasks.contains(maskIn)
                let outIncluded = regionMasks.contains(maskOut)
                guard inIncluded != outIncluded else { continue }

                let center = FlowPoint(x: ci.cx, y: ci.cy)
                // Split arcs > pi slightly? SVG supports largeArc=1 directly as long as span < 2*pi - eps.
                let p0 = ci.point(at: a0)
                let p1 = ci.point(at: a1)
                let largeArc = span > .pi ? 1 : 0
                if inIncluded {
                    segments.append(.arc(center: center, r: ci.r, start: p0, end: p1, largeArc: largeArc, sweep: 1))
                } else {
                    segments.append(.arc(center: center, r: ci.r, start: p1, end: p0, largeArc: largeArc, sweep: 0))
                }
            }
        }

        if regionMasks.contains(0), let box {
            let tl = FlowPoint(x: box.x, y: box.y)
            let tr = FlowPoint(x: box.x + box.w, y: box.y)
            let br = FlowPoint(x: box.x + box.w, y: box.y + box.h)
            let bl = FlowPoint(x: box.x, y: box.y + box.h)
            segments.append(.line(from: tl, to: tr))
            segments.append(.line(from: tr, to: br))
            segments.append(.line(from: br, to: bl))
            segments.append(.line(from: bl, to: tl))
        }

        return chainSegments(segments)
    }

    private static func intersectionAngles(of a: SetsCircle, with b: SetsCircle) -> [Double] {
        let dx = b.cx - a.cx, dy = b.cy - a.cy
        let d = (dx * dx + dy * dy).squareRoot()
        guard d > 1e-7, d < a.r + b.r - 1e-7, d > abs(a.r - b.r) + 1e-7 else { return [] }
        let base = atan2(dy, dx)
        let cosAlpha = max(-1.0, min(1.0, (a.r * a.r + d * d - b.r * b.r) / (2.0 * a.r * d)))
        let alpha = acos(cosAlpha)
        return [normalizeAngle(base - alpha), normalizeAngle(base + alpha)]
    }

    private static func normalizeAngle(_ a: Double) -> Double {
        var out = a.truncatingRemainder(dividingBy: twoPi)
        if out < 0 { out += twoPi }
        return out
    }

    private static func dedupeAngles(_ raw: [Double]) -> [Double] {
        guard !raw.isEmpty else { return [] }
        let sorted = raw.sorted()
        var out: [Double] = [sorted[0]]
        for a in sorted.dropFirst() {
            if a - out[out.count - 1] > 1e-6 { out.append(a) }
        }
        if out.count > 1, (out[0] + twoPi) - out[out.count - 1] <= 1e-6 {
            out.removeLast()
        }
        return out
    }

    private static func chainSegments(_ segments: [BoundarySegment]) -> String {
        guard !segments.isEmpty else { return "" }
        var used = Array(repeating: false, count: segments.count)
        var d = ""

        func near(_ a: FlowPoint, _ b: FlowPoint) -> Bool {
            let dx = a.x - b.x, dy = a.y - b.y
            return dx * dx + dy * dy < 0.04 // 0.2 pt tolerance
        }

        for startIdx in segments.indices where !used[startIdx] {
            var current = startIdx
            let loopStart = segments[current].startPoint
            d += "M\(FlowScene.n(loopStart.x)),\(FlowScene.n(loopStart.y))"
            var safety = 0
            while safety <= segments.count {
                safety += 1
                used[current] = true
                let seg = segments[current]
                switch seg {
                case .line(_, let end):
                    d += "L\(FlowScene.n(end.x)),\(FlowScene.n(end.y))"
                case .arc(_, let r, _, let end, let largeArc, let sweep):
                    let nr = FlowScene.n(r)
                    d += "A\(nr),\(nr) 0 \(largeArc) \(sweep) \(FlowScene.n(end.x)),\(FlowScene.n(end.y))"
                }
                let end = seg.endPoint
                if near(end, loopStart) { break }
                guard let next = segments.indices.first(where: { !used[$0] && near(segments[$0].startPoint, end) }) else {
                    break
                }
                current = next
            }
            d += "Z"
        }
        return d
    }
}
