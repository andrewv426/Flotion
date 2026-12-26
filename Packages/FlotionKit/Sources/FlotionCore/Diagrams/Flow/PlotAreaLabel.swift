import Foundation

extension Plot2D {
    private struct AreaObstacles {
        let strokeSegs: [(x0: Double, y0: Double, x1: Double, y1: Double)]
        let gridSegs: [(x0: Double, y0: Double, x1: Double, y1: Double)]
        let dots: [(x: Double, y: Double, r: Double)]
    }

    /// Places an area label strictly inside its shaded pocket, clearing rules, curves, gridlines, dots
    /// and edges. If no interior spot is completely clear, moves it outside with a thin leader line.
    static func placeAreaLabel(
        _ a: AreaCandidate,
        plotRect: PlotAxes.Rect,
        mapX: (Double) -> Double,
        mapY: (Double) -> Double,
        strokeSegs: [(x0: Double, y0: Double, x1: Double, y1: Double)],
        gridSegs: [(x0: Double, y0: Double, x1: Double, y1: Double)],
        dots: [(x: Double, y: Double, r: Double)],
        placedRects: [PlotAxes.Rect]
    ) -> (rect: PlotAxes.Rect, anchorX: Double, anchorY: Double, leaderEnd: (x: Double, y: Double)?) {
        let obstacles = AreaObstacles(strokeSegs: strokeSegs, gridSegs: gridSegs, dots: dots)
        if let rect = interiorSpot(a, plotRect: plotRect, mapX: mapX, mapY: mapY, obstacles: obstacles, placedRects: placedRects) {
            return (rect, a.anchorX, a.anchorY, nil)
        }
        let target = leaderTarget(a, plotRect: plotRect, mapX: mapX, mapY: mapY)
        let hit = aboveSpot(a, target: target, plotRect: plotRect, placedRects: placedRects)
            ?? sideSpot(a, target: target, plotRect: plotRect, placedRects: placedRects)
        return (hit.rect, target.x, target.y, hit.end)
    }

    /// The best clear spot inside the shaded region, closest to the area's anchor. Nil when none is clear.
    private static func interiorSpot(
        _ a: AreaCandidate,
        plotRect: PlotAxes.Rect,
        mapX: (Double) -> Double,
        mapY: (Double) -> Double,
        obstacles: AreaObstacles,
        placedRects: [PlotAxes.Rect]
    ) -> PlotAxes.Rect? {
        let edgePad = 3.0
        let loPx = mapX(a.clampedLo)
        let hiPx = mapX(a.clampedHi)
        let count = min(a.upperPts.count, a.lowerPts.count)

        func verticalBounds(atPx px: Double) -> (top: Double, bottom: Double)? {
            guard count >= 2, px >= loPx - 0.1, px <= hiPx + 0.1 else { return nil }
            let frac = max(0, min(1, (px - loPx) / max(1e-9, hiPx - loPx)))
            let fIdx = frac * Double(count - 1)
            let lo = min(count - 2, max(0, Int(fIdx)))
            let t = fIdx - Double(lo)
            let u0 = a.upperPts[lo].y, u1 = a.upperPts[lo + 1].y
            let l0 = a.lowerPts[lo].y, l1 = a.lowerPts[lo + 1].y
            guard u0.isFinite && u1.isFinite && l0.isFinite && l1.isFinite else { return nil }
            let yu = mapY(u0 + t * (u1 - u0))
            let yl = mapY(l0 + t * (l1 - l0))
            let top = max(plotRect.top, min(plotRect.bottom, min(yu, yl)))
            let bottom = max(plotRect.top, min(plotRect.bottom, max(yu, yl)))
            return (top, bottom)
        }

        func rectInsideArea(_ r: PlotAxes.Rect) -> Bool {
            if r.left < loPx + edgePad || r.right > hiPx - edgePad { return false }
            if r.top < plotRect.top + edgePad || r.bottom > plotRect.bottom - edgePad { return false }
            for frac in [0.0, 0.25, 0.5, 0.75, 1.0] {
                let px = r.left + r.w * frac
                guard let bounds = verticalBounds(atPx: px) else { return false }
                if r.top < bounds.top + edgePad || r.bottom > bounds.bottom - edgePad { return false }
            }
            return true
        }

        func rectIsClear(_ r: PlotAxes.Rect) -> Bool {
            if placedRects.contains(where: { $0.intersects(r, pad: 2) }) { return false }
            for s in obstacles.strokeSegs {
                if PlotAxes.segmentIntersectsRect(x0: s.x0, y0: s.y0, x1: s.x1, y1: s.y1, rect: r, pad: 2.0) { return false }
            }
            for g in obstacles.gridSegs {
                if PlotAxes.segmentIntersectsRect(x0: g.x0, y0: g.y0, x1: g.x1, y1: g.y1, rect: r, pad: 1.5) { return false }
            }
            for d in obstacles.dots {
                let cx = max(r.left, min(r.right, d.x))
                let cy = max(r.top, min(r.bottom, d.y))
                if ((d.x - cx) * (d.x - cx) + (d.y - cy) * (d.y - cy)).squareRoot() < d.r + 1.0 { return false }
            }
            return true
        }

        guard a.width + edgePad * 2 <= (hiPx - loPx) else { return nil }
        var best: (rect: PlotAxes.Rect, score: Double)?
        let minCX = loPx + a.width / 2 + edgePad
        let maxCX = hiPx - a.width / 2 - edgePad
        let stepX = max(4.0, (maxCX - minCX) / 14.0)
        var cx = minCX
        while cx <= maxCX + 0.01 {
            let clampedCX = min(maxCX, cx)
            if let bounds = verticalBounds(atPx: clampedCX) {
                let minCY = bounds.top + a.height / 2 + edgePad
                let maxCY = bounds.bottom - a.height / 2 - edgePad
                if minCY <= maxCY {
                    let stepY = max(4.0, (maxCY - minCY) / 10.0)
                    var cy = minCY
                    while cy <= maxCY + 0.01 {
                        let clampedCY = min(maxCY, cy)
                        let r = PlotAxes.Rect(x: clampedCX - a.width / 2, y: clampedCY - a.height / 2, w: a.width, h: a.height)
                        if rectInsideArea(r) && rectIsClear(r) {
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

    /// Where a leader from outside starts: the top edge of the shaded region at the first column whose band is tall enough.
    private static func leaderTarget(
        _ a: AreaCandidate,
        plotRect: PlotAxes.Rect,
        mapX: (Double) -> Double,
        mapY: (Double) -> Double
    ) -> (x: Double, y: Double) {
        let count = min(a.upperPts.count, a.lowerPts.count)
        var targetX = a.anchorX
        var targetY = a.anchorY
        var highestMid = plotRect.bottom
        for k in 0..<count {
            let u = a.upperPts[k], l = a.lowerPts[k]
            guard u.y.isFinite && l.y.isFinite else { continue }
            let pyU = max(plotRect.top, min(plotRect.bottom, mapY(u.y)))
            let pyL = max(plotRect.top, min(plotRect.bottom, mapY(l.y)))
            if abs(pyL - pyU) > 14 && pyU < highestMid {
                highestMid = pyU
                targetX = mapX(u.x)
                targetY = min(plotRect.bottom - 6, max(plotRect.top + 6, pyU + min(18, abs(pyL - pyU) * 0.35)))
            }
        }
        return (targetX, targetY)
    }

    /// A label above the plot, aligned near the target, with a leader that crosses no placed label.
    private static func aboveSpot(
        _ a: AreaCandidate,
        target: (x: Double, y: Double),
        plotRect: PlotAxes.Rect,
        placedRects: [PlotAxes.Rect]
    ) -> (rect: PlotAxes.Rect, end: (x: Double, y: Double))? {
        var bestOut: (rect: PlotAxes.Rect, end: (x: Double, y: Double), score: Double)?
        let aboveY = plotRect.top - 10 - a.height / 2
        for xShift in [0.0, -30.0, 30.0, -60.0, 60.0, -90.0, 90.0] {
            let cx = max(plotRect.left + a.width / 2 + 4, min(plotRect.right - a.width / 2 - 4, target.x + xShift))
            let r = PlotAxes.Rect(x: cx - a.width / 2, y: aboveY - a.height / 2, w: a.width, h: a.height)
            guard !placedRects.contains(where: { $0.intersects(r, pad: 3) }) else { continue }
            guard leaderClear(from: target, to: r, placedRects: placedRects) else { continue }
            let end = (max(r.left, min(r.right, target.x)), r.bottom)
            let score = abs(xShift) + abs(end.1 - target.y) * 0.2
            if bestOut == nil || score < bestOut!.score {
                bestOut = (r, end, score)
            }
        }
        return bestOut.map { ($0.rect, $0.end) }
    }

    /// A label to the right of the plot, moved down until it is clear. Always returns a spot.
    private static func sideSpot(
        _ a: AreaCandidate,
        target: (x: Double, y: Double),
        plotRect: PlotAxes.Rect,
        placedRects: [PlotAxes.Rect]
    ) -> (rect: PlotAxes.Rect, end: (x: Double, y: Double)) {
        let rx = plotRect.right + 10
        var ry = max(plotRect.top, min(plotRect.bottom - a.height, target.y - a.height / 2))
        while ry <= plotRect.bottom + 80 {
            let r = PlotAxes.Rect(x: rx, y: ry, w: a.width, h: a.height)
            if !placedRects.contains(where: { $0.intersects(r, pad: 3) }) && leaderClear(from: target, to: r, placedRects: placedRects) {
                return (r, (r.left, max(r.top, min(r.bottom, target.y))))
            }
            ry += 18
        }
        let fallbackR = PlotAxes.Rect(x: rx, y: plotRect.top, w: a.width, h: a.height)
        return (fallbackR, (fallbackR.left, fallbackR.top + a.height / 2))
    }

    /// True when the leader from `from` to the nearest point of `r` crosses no placed label.
    private static func leaderClear(from: (x: Double, y: Double), to r: PlotAxes.Rect, placedRects: [PlotAxes.Rect]) -> Bool {
        let ex = max(r.left, min(r.right, from.x))
        let ey = max(r.top, min(r.bottom, from.y))
        let len = ((ex - from.x) * (ex - from.x) + (ey - from.y) * (ey - from.y)).squareRoot()
        let trim = min(1.5, len * 0.2)
        let ux = len > 0.01 ? (ex - from.x) / len : 0
        let uy = len > 0.01 ? (ey - from.y) / len : 0
        let tx = ex - ux * trim, ty = ey - uy * trim
        for pr in placedRects {
            if PlotAxes.segmentIntersectsRect(x0: from.x, y0: from.y, x1: tx, y1: ty, rect: pr, pad: 1) { return false }
        }
        return true
    }
}
