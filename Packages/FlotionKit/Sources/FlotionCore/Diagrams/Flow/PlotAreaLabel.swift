import Foundation

extension Plot2D {
    typealias Point = (x: Double, y: Double)

    /// The dot that marks where a leader ends inside its area.
    static let leaderDotRadius = 2.0
    /// Shorter than this, a leader reads as a stray tick rather than a line.
    static let minLeader = 18.0

    /// Where an area label sits. `end` is nil when the label sits on its area.
    struct AreaPlacement {
        var rect: PlotAxes.Rect
        var anchor: Point
        var end: Point?
    }

    /// Which 2 pt cells of the plot hold a curve, rule, gridline or dot. Built once per step, so a label
    /// is checked in constant time. A query grows the rect by its pad, so a clear answer keeps that pad.
    struct Occupancy {
        static let cell = 2.0
        let originX: Double
        let originY: Double
        let cols: Int
        let rows: Int
        /// Prefix sums over the marked cells, one extra row and column of zeros.
        let sums: [Int32]

        init(segs: [OwnedSegment], grid: [Segment], dots: [DotObstacle], plot: PlotAxes.Rect) {
            let ox = plot.left, oy = plot.top
            let nc = Int((plot.w / Occupancy.cell).rounded(.up)) + 1
            let nr = Int((plot.h / Occupancy.cell).rounded(.up)) + 1
            originX = ox
            originY = oy
            cols = nc
            rows = nr
            var marks = [UInt8](repeating: 0, count: nc * nr)
            // Cells covering the box from (x0, y0) to (x1, y1), clamped to the plot.
            func fill(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double) {
                let c0 = max(0, Int(((x0 - ox) / Occupancy.cell).rounded(.down)))
                let c1 = min(nc - 1, Int(((x1 - ox) / Occupancy.cell).rounded(.down)))
                let r0 = max(0, Int(((y0 - oy) / Occupancy.cell).rounded(.down)))
                let r1 = min(nr - 1, Int(((y1 - oy) / Occupancy.cell).rounded(.down)))
                guard c0 <= c1, r0 <= r1 else { return }
                for r in r0...r1 { for c in c0...c1 { marks[r * nc + c] = 1 } }
            }
            // Sampled every half point, so no cell a line crosses is skipped.
            func line(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double) {
                let steps = max(1, Int(2 * ((x1 - x0) * (x1 - x0) + (y1 - y0) * (y1 - y0)).squareRoot()))
                for k in 0...steps {
                    let t = Double(k) / Double(steps)
                    let x = x0 + (x1 - x0) * t, y = y0 + (y1 - y0) * t
                    fill(x, y, x, y)
                }
            }
            for s in segs { line(s.x0, s.y0, s.x1, s.y1) }
            for g in grid { line(g.x0, g.y0, g.x1, g.y1) }
            for d in dots { fill(d.x - d.r - 1, d.y - d.r - 1, d.x + d.r + 1, d.y + d.r + 1) }
            var table = [Int32](repeating: 0, count: (nc + 1) * (nr + 1))
            for r in 0..<nr {
                var rowSum: Int32 = 0
                for c in 0..<nc {
                    rowSum += Int32(marks[r * nc + c])
                    table[(r + 1) * (nc + 1) + c + 1] = table[r * (nc + 1) + c + 1] + rowSum
                }
            }
            sums = table
        }

        /// True when any marked cell touches the rect, grown by `pad`.
        func isOccupied(_ r: PlotAxes.Rect, pad: Double) -> Bool {
            let c0 = Int(((r.left - pad - originX) / Occupancy.cell).rounded(.down))
            let c1 = Int(((r.right + pad - originX) / Occupancy.cell).rounded(.down))
            let r0 = Int(((r.top - pad - originY) / Occupancy.cell).rounded(.down))
            let r1 = Int(((r.bottom + pad - originY) / Occupancy.cell).rounded(.down))
            if c1 < 0 || r1 < 0 || c0 >= cols || r0 >= rows { return false }
            let a = max(0, c0), b = min(cols - 1, c1), top = max(0, r0), bottom = min(rows - 1, r1)
            let stride = cols + 1
            let total = sums[(bottom + 1) * stride + b + 1] - sums[top * stride + b + 1]
                - sums[(bottom + 1) * stride + a] + sums[top * stride + a]
            return total > 0
        }
    }

    /// What a label or leader must avoid in one step. Owners below 0 are rules.
    struct AreaObstacles {
        var segs: [OwnedSegment]
        var occupancy: Occupancy
        var dots: [DotObstacle]
        var placed: [PlotAxes.Rect]
        var plot: PlotAxes.Rect
    }

    /// The shaded region in pixels, one column per sample. Non-finite samples are NaN.
    struct AreaRegion {
        let loPx: Double
        let hiPx: Double
        let xs: [Double]
        let upper: [Double]
        let lower: [Double]
        let boundary: [Int]
        let bbox: PlotAxes.Rect

        init(_ a: AreaCandidate, plot: PlotAxes.Rect, mapX: (Double) -> Double, mapY: (Double) -> Double) {
            let count = min(a.upperPts.count, a.lowerPts.count)
            let lo = mapX(a.clampedLo), hi = mapX(a.clampedHi)
            func clampY(_ y: Double) -> Double { max(plot.top, min(plot.bottom, mapY(y))) }
            let columns = (0..<count).map { lo + (hi - lo) * Double($0) / Double(max(1, count - 1)) }
            let up = (0..<count).map { a.upperPts[$0].y.isFinite ? clampY(a.upperPts[$0].y) : Double.nan }
            let low = (0..<count).map { a.lowerPts[$0].y.isFinite ? clampY(a.lowerPts[$0].y) : Double.nan }
            let ys = (up + low).filter { $0.isFinite }
            let top = ys.min() ?? plot.top, bottom = ys.max() ?? plot.top
            loPx = lo
            hiPx = hi
            xs = columns
            upper = up
            lower = low
            boundary = a.boundary
            bbox = PlotAxes.Rect(x: lo, y: top, w: hi - lo, h: max(0, bottom - top))
        }

        /// Top and bottom of the region at a pixel column, or nil outside it or where a curve is not finite.
        func span(atX px: Double) -> (top: Double, bottom: Double)? {
            let n = xs.count
            guard n >= 2, px >= loPx - 0.1, px <= hiPx + 0.1 else { return nil }
            let frac = max(0, min(1, (px - loPx) / max(1e-9, hiPx - loPx)))
            let fIdx = frac * Double(n - 1)
            let k = min(n - 2, max(0, Int(fIdx)))
            let t = fIdx - Double(k)
            let u = upper[k] + t * (upper[k + 1] - upper[k])
            let l = lower[k] + t * (lower[k + 1] - lower[k])
            guard u.isFinite && l.isFinite else { return nil }
            return (min(u, l), max(u, l))
        }

        /// True when the rect touches the shaded region at any column.
        func overlaps(_ r: PlotAxes.Rect) -> Bool {
            var px = r.left
            while px <= r.right + 3 {
                if let s = span(atX: min(px, r.right)), s.top < r.bottom, s.bottom > r.top { return true }
                px += 3
            }
            return false
        }

        /// True when the whole rect is inside the region, at least `pad` from every edge.
        func insideRect(_ r: PlotAxes.Rect, pad: Double, plot: PlotAxes.Rect) -> Bool {
            if r.left < loPx + pad || r.right > hiPx - pad { return false }
            if r.top < plot.top + pad || r.bottom > plot.bottom - pad { return false }
            for frac in [0.0, 0.25, 0.5, 0.75, 1.0] {
                guard let s = span(atX: r.left + r.w * frac) else { return false }
                if r.top < s.top + pad || r.bottom > s.bottom - pad { return false }
            }
            return true
        }
    }

    /// Places an area label. Order: a clear spot on the area, then empty space in the plot with a short
    /// leader into the area, then a spot beside the plot, then above it. A label that was valid last step
    /// stays where it was.
    static func placeAreaLabel(
        _ a: AreaCandidate,
        obs: AreaObstacles,
        mapX: (Double) -> Double,
        mapY: (Double) -> Double,
        prev: AreaPlacement?
    ) -> AreaPlacement {
        let region = AreaRegion(a, plot: obs.plot, mapX: mapX, mapY: mapY)
        if let p = prev, isStillValid(p, region: region, obs: obs) { return p }
        if let rect = interiorSpot(a, region: region, obs: obs) {
            return AreaPlacement(rect: rect, anchor: (a.anchorX, a.anchorY), end: nil)
        }
        // Prefer a label that stays off the fill. Only when none exists may it touch the fill.
        if let p = exteriorSpot(a, region: region, obs: obs, allowFill: false) ?? exteriorSpot(a, region: region, obs: obs, allowFill: true) {
            return p
        }
        let target = fallbackTarget(a, region: region, plot: obs.plot)
        if let p = sideSpot(a, target: target, region: region, obs: obs) { return p }
        if let p = aboveSpot(a, target: target, region: region, obs: obs) { return p }
        let rx = obs.plot.right + 10
        let r = PlotAxes.Rect(x: rx, y: obs.plot.top, w: a.width, h: a.height)
        return AreaPlacement(rect: r, anchor: target, end: (r.left, r.top + a.height / 2))
    }

    private static func isStillValid(_ p: AreaPlacement, region: AreaRegion, obs: AreaObstacles) -> Bool {
        guard let end = p.end else {
            return region.insideRect(p.rect, pad: 3, plot: obs.plot) && labelClear(p.rect, obs, insidePlot: true)
        }
        return labelClear(p.rect, obs, insidePlot: true) && leaderOK(from: p.anchor, to: end, region: region, obs: obs, strict: true)
    }

    /// The clear spot inside the region, closest to the area's own anchor. Nil when none is clear.
    private static func interiorSpot(_ a: AreaCandidate, region: AreaRegion, obs: AreaObstacles) -> PlotAxes.Rect? {
        let edgePad = 3.0
        guard a.width + edgePad * 2 <= region.hiPx - region.loPx else { return nil }
        var best: (rect: PlotAxes.Rect, score: Double)?
        let minCX = region.loPx + a.width / 2 + edgePad
        let maxCX = region.hiPx - a.width / 2 - edgePad
        let stepX = max(4.0, (maxCX - minCX) / 14.0)
        var cx = minCX
        while cx <= maxCX + 0.01 {
            let clampedCX = min(maxCX, cx)
            if let span = region.span(atX: clampedCX) {
                let minCY = span.top + a.height / 2 + edgePad
                let maxCY = span.bottom - a.height / 2 - edgePad
                if minCY <= maxCY {
                    let stepY = max(4.0, (maxCY - minCY) / 10.0)
                    var cy = minCY
                    while cy <= maxCY + 0.01 {
                        let clampedCY = min(maxCY, cy)
                        let r = PlotAxes.Rect(x: clampedCX - a.width / 2, y: clampedCY - a.height / 2, w: a.width, h: a.height)
                        if region.insideRect(r, pad: edgePad, plot: obs.plot) && labelClear(r, obs, insidePlot: true) {
                            let dx = clampedCX - a.anchorX
                            let dy = clampedCY - a.anchorY
                            let dist = (dx * dx + dy * dy).squareRoot()
                            if best == nil || dist < best!.score {
                                best = (r, dist)
                            }
                        }
                        if stepY <= 0 || minCY == maxCY { break }
                        cy += stepY
                    }
                }
            }
            if stepX <= 0 || minCX == maxCX { break }
            cx += stepX
        }
        return best?.rect
    }

    /// Empty space in the plot, with a leader from a point well inside the region. Takes the label whose
    /// leader is shortest. Labels are tried nearest first, and the search stops once no label can beat the best.
    private static func exteriorSpot(_ a: AreaCandidate, region: AreaRegion, obs: AreaObstacles, allowFill: Bool) -> AreaPlacement? {
        let plot = obs.plot
        let maxLen = plot.h / 3
        // The leader ends this far inside the region; a narrow band gets a smaller margin.
        let margin = min(8.0, (region.hiPx - region.loPx) / 4)
        var targets: [Point] = []
        let stepX = max(4.0, (region.hiPx - region.loPx - 2 * margin) / 10)
        var px = region.loPx + margin
        while px <= region.hiPx - margin + 0.01 {
            let x = min(region.hiPx - margin, px)
            if let s = region.span(atX: x), s.bottom - s.top >= 2 * margin {
                let stepY = max(3.0, (s.bottom - s.top - 2 * margin) / 4)
                var py = s.top + margin
                while py <= s.bottom - margin + 0.01 {
                    targets.append((x, min(s.bottom - margin, py)))
                    py += stepY
                }
            }
            px += stepX
        }
        guard !targets.isEmpty else { return nil }

        var best: AreaPlacement?
        var bestLen = maxLen
        let bbox = region.bbox
        var x = plot.left + 3
        while x <= plot.right - 3 - a.width + 0.01 {
            var y = plot.top + 3
            while y <= plot.bottom - 3 - a.height + 0.01 {
                let r = PlotAxes.Rect(x: x, y: y, w: a.width, h: a.height)
                let dx = max(0, max(bbox.left - r.right, r.left - bbox.right))
                let dy = max(0, max(bbox.top - r.bottom, r.top - bbox.bottom))
                // No leader from this spot can be shorter than its distance to the region.
                if (dx * dx + dy * dy).squareRoot() < bestLen, labelClear(r, obs, insidePlot: true) {
                    for t in targets {
                        let e = leaderEnd(from: t, to: r)
                        let len = ((e.x - t.x) * (e.x - t.x) + (e.y - t.y) * (e.y - t.y)).squareRoot()
                        guard len < bestLen, leaderOK(from: t, to: e, region: region, obs: obs, strict: true) else { continue }
                        // Checked only for a spot that would win, since it is the costly test.
                        guard allowFill || !region.overlaps(r) else { break }
                        bestLen = len
                        best = AreaPlacement(rect: r, anchor: t, end: e)
                    }
                }
                y += 5
            }
            x += 5
        }
        return best
    }

    /// A point on the region's edge facing the plot top: the top of the first tall column. Used by the fallbacks.
    private static func fallbackTarget(_ a: AreaCandidate, region: AreaRegion, plot: PlotAxes.Rect) -> Point {
        var target: Point = (a.anchorX, a.anchorY)
        var highest = plot.bottom
        for k in region.xs.indices {
            let u = region.upper[k], l = region.lower[k]
            guard u.isFinite && l.isFinite, abs(l - u) > 14, u < highest else { continue }
            highest = u
            target = (region.xs[k], min(plot.bottom - 6, max(plot.top + 6, u + min(18, abs(l - u) * 0.35))))
        }
        return target
    }

    /// A label to the right of the plot, moved down until it is clear.
    private static func sideSpot(_ a: AreaCandidate, target: Point, region: AreaRegion, obs: AreaObstacles) -> AreaPlacement? {
        let rx = obs.plot.right + 10
        var ry = max(obs.plot.top, min(obs.plot.bottom - a.height, target.y - a.height / 2))
        while ry <= obs.plot.bottom + 80 {
            let r = PlotAxes.Rect(x: rx, y: ry, w: a.width, h: a.height)
            let e = leaderEnd(from: target, to: r)
            if labelClear(r, obs, insidePlot: false) && leaderOK(from: target, to: e, region: region, obs: obs, strict: false) {
                return AreaPlacement(rect: r, anchor: target, end: e)
            }
            ry += 18
        }
        return nil
    }

    /// A label above the plot, with a slanted leader.
    private static func aboveSpot(_ a: AreaCandidate, target: Point, region: AreaRegion, obs: AreaObstacles) -> AreaPlacement? {
        let aboveY = obs.plot.top - 10 - a.height / 2
        var best: (placement: AreaPlacement, score: Double)?
        for xShift in [-30.0, 30.0, -60.0, 60.0, -90.0, 90.0] {
            let cx = max(obs.plot.left + a.width / 2 + 4, min(obs.plot.right - a.width / 2 - 4, target.x + xShift))
            let r = PlotAxes.Rect(x: cx - a.width / 2, y: aboveY - a.height / 2, w: a.width, h: a.height)
            let e: Point = (r.x + r.w / 2, r.bottom)
            guard labelClear(r, obs, insidePlot: false), leaderOK(from: target, to: e, region: region, obs: obs, strict: true) else { continue }
            let score = abs(xShift)
            if best == nil || score < best!.score {
                best = (AreaPlacement(rect: r, anchor: target, end: e), score)
            }
        }
        return best?.placement
    }

    /// True when a label rect lies in free space: clear of text, curves, rules, gridlines and dots.
    private static func labelClear(_ r: PlotAxes.Rect, _ obs: AreaObstacles, insidePlot: Bool) -> Bool {
        if insidePlot {
            let p = obs.plot
            if r.left < p.left + 3 || r.right > p.right - 3 || r.top < p.top + 3 || r.bottom > p.bottom - 3 { return false }
        }
        if obs.placed.contains(where: { $0.intersects(r, pad: 2) }) { return false }
        return !obs.occupancy.isOccupied(r, pad: 2)
    }

    /// True when a leader is short enough, and does not cross a curve, rule, dot or text. Its own area's
    /// boundary curves may be crossed inside the region. `strict` also refuses a leader near vertical.
    private static func leaderOK(from p: Point, to q: Point, region: AreaRegion, obs: AreaObstacles, strict: Bool) -> Bool {
        let dx = q.x - p.x, dy = q.y - p.y
        let len = (dx * dx + dy * dy).squareRoot()
        guard len >= minLeader else { return false }
        if strict && abs(dx) < 0.4 * abs(dy) { return false }
        let minX = min(p.x, q.x) - 1, maxX = max(p.x, q.x) + 1
        let minY = min(p.y, q.y) - 1, maxY = max(p.y, q.y) + 1
        for s in obs.segs {
            // Most segments are nowhere near the leader; a bounding-box test rejects them cheaply.
            if max(s.x0, s.x1) < minX || min(s.x0, s.x1) > maxX || max(s.y0, s.y1) < minY || min(s.y0, s.y1) > maxY { continue }
            if region.boundary.contains(s.owner) {
                let mx = (s.x0 + s.x1) / 2
                if mx >= region.loPx - 1 && mx <= region.hiPx + 1 { continue }
            }
            // A rule may be crossed, but a leader may not run along it.
            if s.owner < 0 && segmentsCross(p, q, (s.x0, s.y0), (s.x1, s.y1)) { continue }
            if segmentDistance(p, q, (s.x0, s.y0), (s.x1, s.y1)) < 1.0 { return false }
        }
        for d in obs.dots where pointSegmentDistance((d.x, d.y), p, q) < d.r + 1 { return false }
        for r in obs.placed where PlotAxes.segmentIntersectsRect(x0: p.x, y0: p.y, x1: q.x, y1: q.y, rect: r, pad: 1) {
            return false
        }
        return true
    }

    private static func nearestPoint(_ p: Point, on r: PlotAxes.Rect) -> Point {
        (max(r.left, min(r.right, p.x)), max(r.top, min(r.bottom, p.y)))
    }

    /// Where a leader meets its label. From the side it meets the middle height, 3 pt short of the edge,
    /// so it does not look like an underline. From above or below it meets the nearest point of the edge.
    static func leaderEnd(from t: Point, to r: PlotAxes.Rect) -> Point {
        if t.x < r.left { return (r.left - 3, r.top + r.h / 2) }
        if t.x > r.right { return (r.right + 3, r.top + r.h / 2) }
        return nearestPoint(t, on: r)
    }

    private static func pointSegmentDistance(_ p: Point, _ a: Point, _ b: Point) -> Double {
        let vx = b.x - a.x, vy = b.y - a.y
        let len2 = vx * vx + vy * vy
        let t = len2 > 0 ? max(0, min(1, ((p.x - a.x) * vx + (p.y - a.y) * vy) / len2)) : 0
        let cx = a.x + t * vx - p.x, cy = a.y + t * vy - p.y
        return (cx * cx + cy * cy).squareRoot()
    }

    private static func segmentsCross(_ a0: Point, _ a1: Point, _ b0: Point, _ b1: Point) -> Bool {
        func orient(_ p: Point, _ q: Point, _ r: Point) -> Double {
            (q.x - p.x) * (r.y - p.y) - (q.y - p.y) * (r.x - p.x)
        }
        return orient(b0, b1, a0) * orient(b0, b1, a1) <= 0 && orient(a0, a1, b0) * orient(a0, a1, b1) <= 0
    }

    private static func segmentDistance(_ a0: Point, _ a1: Point, _ b0: Point, _ b1: Point) -> Double {
        if segmentsCross(a0, a1, b0, b1) { return 0 }
        return min(
            pointSegmentDistance(a0, b0, b1), pointSegmentDistance(a1, b0, b1),
            pointSegmentDistance(b0, a0, a1), pointSegmentDistance(b1, a0, a1)
        )
    }
}
