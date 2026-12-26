import Foundation

/// Shared axis scale, round tick calculation, number formatting, geometry clipping,
/// and label-collision helpers for `plot`, `plot bars`, `plot radar` and `plot quadrant`.
enum PlotAxes {
    struct Scale: Sendable, Equatable {
        var min: Double
        var max: Double
        var step: Double
        var ticks: [Double]
    }

    struct Rect: Sendable, Equatable {
        var x: Double
        var y: Double
        var w: Double
        var h: Double

        var left: Double { x }
        var right: Double { x + w }
        var top: Double { y }
        var bottom: Double { y + h }

        func intersects(_ other: Rect, pad: Double = 0) -> Bool {
            left - pad < other.right && right + pad > other.left
                && top - pad < other.bottom && bottom + pad > other.top
        }
    }

    /// Computes a round step of the form 1, 2 or 5 times a power of ten.
    static func niceStep(rawStep: Double) -> Double {
        guard rawStep.isFinite && rawStep > 0 else { return 1 }
        let exp = floor(log10(rawStep))
        let frac = rawStep / pow(10, exp)
        let base: Double
        if frac <= 1.0 + 1e-12 { base = 1 }
        else if frac <= 2.0 + 1e-12 { base = 2 }
        else if frac <= 5.0 + 1e-12 { base = 5 }
        else { base = 10 }
        return base * pow(10, exp)
    }

    /// Generates an axis scale with 4 to 7 round ticks (steps of 1, 2, 5 × 10^k).
    /// When `fixed` is `true`, the axis bounds stay exact and ticks lie inside them.
    static func scale(min rawMin: Double, max rawMax: Double, fixed: Bool, includeZero: Bool = false) -> Scale {
        var lo = rawMin.isFinite ? rawMin : 0
        var hi = rawMax.isFinite ? rawMax : 1
        if includeZero {
            lo = Swift.min(lo, 0)
            hi = Swift.max(hi, 0)
        }
        if lo == hi {
            if includeZero && lo == 0 {
                lo = 0; hi = 1
            } else {
                let pad = lo == 0 ? 1.0 : abs(lo) * 0.2
                lo -= pad; hi += pad
            }
        }
        if lo > hi { swap(&lo, &hi) }
        let span = hi - lo

        if fixed {
            return fixedScale(lo: lo, hi: hi, span: span)
        }

        // Try target tick counts around 5 to land cleanly in 4...7 ticks.
        var best: Scale?
        for target in [5, 4, 6, 7, 3] {
            let step = niceStep(rawStep: span / Double(max(1, target - 1)))
            let nLo = floor(lo / step + 1e-9) * step
            let nHi = ceil(hi / step - 1e-9) * step
            let ticks = buildTicks(from: nLo, to: nHi, step: step)
            let candidate = Scale(min: nLo, max: nHi, step: step, ticks: ticks)
            if (4...7).contains(ticks.count) {
                if ticks.count >= 4 && ticks.count <= 6 { return candidate }
                if best == nil { best = candidate }
            } else if best == nil {
                best = candidate
            }
        }
        return best ?? fixedScale(lo: lo, hi: hi, span: span)
    }

    private static func fixedScale(lo: Double, hi: Double, span: Double) -> Scale {
        var best: Scale?
        for div in [4.0, 5.0, 3.0, 6.0, 2.0, 7.0] {
            let raw = span / div
            let exp = floor(log10(raw))
            for mult in [1.0, 2.0, 5.0, 10.0, 0.5] {
                let step = mult * pow(10, exp)
                guard step > 0, step.isFinite else { continue }
                let first = ceil((lo - step * 1e-9) / step) * step
                let last = floor((hi + step * 1e-9) / step) * step
                let ticks = buildTicks(from: first, to: last, step: step)
                if (4...7).contains(ticks.count) {
                    let score = abs(Double(ticks.count) - 5.0)
                    if best == nil || score < abs(Double(best!.ticks.count) - 5.0) {
                        best = Scale(min: lo, max: hi, step: step, ticks: ticks)
                    }
                }
            }
        }
        if let best { return best }
        let step = niceStep(rawStep: span / 4.0)
        let first = ceil((lo - step * 1e-9) / step) * step
        let last = floor((hi + step * 1e-9) / step) * step
        var ticks = buildTicks(from: first, to: last, step: step)
        if ticks.count < 2 {
            ticks = [lo, hi]
        }
        return Scale(min: lo, max: hi, step: step, ticks: ticks)
    }

    /// Computes concentric ring values for a radar chart: one ring per whole step, up to `maxRings`.
    static func radarRings(low: Double, high: Double, maxRings: Int = 6) -> [Double] {
        let span = high - low
        guard span > 0 && span.isFinite else { return [] }
        let wholeStep = max(1.0, ceil(span / Double(maxRings)))
        let step: Double
        if span <= Double(maxRings) && abs(span - span.rounded()) < 1e-9 && abs(low - low.rounded()) < 1e-9 {
            step = 1
        } else if span > Double(maxRings) {
            step = niceStep(rawStep: span / Double(maxRings))
            if span / step > Double(maxRings) + 1e-9 {
                let bigger = niceStep(rawStep: step * 1.5)
                var rings: [Double] = []
                var v = low + bigger
                while v <= high + bigger * 1e-9 && rings.count < maxRings {
                    rings.append(snapZero(v, step: bigger))
                    v += bigger
                }
                return rings
            }
        } else {
            // Fractional range like 0..1: pick a nice step with at most maxRings rings.
            var s = niceStep(rawStep: span / 5.0)
            while span / s > Double(maxRings) + 1e-9 {
                s = niceStep(rawStep: s * 1.5)
            }
            step = s
        }
        let chosen = (span > 1 && wholeStep <= Double(maxRings) && abs(wholeStep * Double(Int(span / wholeStep)) - span) < 1e-9)
            ? wholeStep : step
        var rings: [Double] = []
        var v = low + chosen
        while v <= high + chosen * 1e-9 && rings.count < maxRings {
            rings.append(snapZero(v, step: chosen))
            v += chosen
        }
        if let last = rings.last, abs(last - high) > chosen * 0.25, rings.count < maxRings {
            rings.append(high)
        }
        return rings
    }

    private static func buildTicks(from first: Double, to last: Double, step: Double) -> [Double] {
        guard step > 0, step.isFinite, first <= last + step * 1e-9 else { return [] }
        var out: [Double] = []
        let count = Int(((last - first) / step).rounded())
        guard count >= 0 && count < 64 else { return [] }
        for i in 0...count {
            let v = first + Double(i) * step
            out.append(snapZero(v, step: step))
        }
        return out
    }

    private static func snapZero(_ value: Double, step: Double) -> Double {
        if abs(value) < max(step * 1e-9, 1e-12) { return 0 }
        return value
    }

    /// Formats an axis tick without floating-point noise and with enough decimals for `step`.
    static func formatTick(_ value: Double, step: Double) -> String {
        guard value.isFinite else { return "0" }
        let clean = snapZero(value, step: step)
        if clean == 0 { return "0" }
        let decimals: Int
        if step > 0 && step < 1 {
            decimals = min(6, max(1, Int(ceil(-log10(step) - 1e-9))))
        } else {
            // Handle rare cases where a fixed bound itself has extra decimals.
            decimals = 0
        }
        let rounded: Double
        if decimals == 0 {
            rounded = clean.rounded()
            if abs(clean - rounded) > max(1e-9, abs(clean) * 1e-9) {
                return formatValue(clean)
            }
        } else {
            let factor = pow(10, Double(decimals))
            rounded = (clean * factor).rounded() / factor
        }
        let absVal = abs(rounded)
        let prefix = rounded < 0 ? "\u{2212}" : ""
        if decimals == 0 && absVal < 1e15 {
            return prefix + String(Int64(absVal.rounded()))
        }
        let s = String(format: "%.\(decimals)f", absVal)
        return prefix + s
    }

    /// Formats a data value cleanly for small decimals and large integers without noise.
    static func formatValue(_ value: Double) -> String {
        guard value.isFinite else { return "0" }
        if abs(value) < 1e-12 { return "0" }
        let absVal = abs(value)
        let prefix = value < 0 ? "\u{2212}" : ""
        if absVal >= 1000 && abs(absVal - absVal.rounded()) < 1e-6 && absVal < 1e15 {
            return prefix + String(Int64(absVal.rounded()))
        }
        let decimals: Int
        if absVal >= 100 { decimals = 1 }
        else if absVal >= 1 { decimals = 2 }
        else if absVal >= 0.01 { decimals = 3 }
        else { decimals = 5 }
        var s = String(format: "%.\(decimals)f", absVal)
        if s.contains(".") {
            while s.hasSuffix("0") { s.removeLast() }
            if s.hasSuffix(".") { s.removeLast() }
        }
        if s == "0" { return "0" }
        return prefix + s
    }

    // MARK: Geometry clipping

    /// Liang-Barsky line segment clipper against an axis-aligned rectangle.
    static func clipSegment(
        x0: Double, y0: Double, x1: Double, y1: Double,
        to rect: Rect
    ) -> (x0: Double, y0: Double, x1: Double, y1: Double)? {
        let dx = x1 - x0
        let dy = y1 - y0
        var t0 = 0.0
        var t1 = 1.0

        func clip(_ p: Double, _ q: Double) -> Bool {
            if p == 0 { return q >= 0 }
            let r = q / p
            if p < 0 {
                if r > t1 { return false }
                if r > t0 { t0 = r }
            } else {
                if r < t0 { return false }
                if r < t1 { t1 = r }
            }
            return true
        }

        if clip(-dx, x0 - rect.left)
            && clip(dx, rect.right - x0)
            && clip(-dy, y0 - rect.top)
            && clip(dy, rect.bottom - y0) {
            func clampX(_ v: Double) -> Double { Swift.max(rect.left, Swift.min(rect.right, v)) }
            func clampY(_ v: Double) -> Double { Swift.max(rect.top, Swift.min(rect.bottom, v)) }
            return (clampX(x0 + t0 * dx), clampY(y0 + t0 * dy), clampX(x0 + t1 * dx), clampY(y0 + t1 * dy))
        }
        return nil
    }

    /// Clips a polyline into zero or more contiguous visible sub-polylines inside `rect`.
    static func clipPolyline(_ points: [(x: Double, y: Double)], to rect: Rect) -> [[(x: Double, y: Double)]] {
        guard points.count >= 2 else { return [] }
        var runs: [[(x: Double, y: Double)]] = []
        var current: [(x: Double, y: Double)] = []
        for i in 1..<points.count {
            let a = points[i - 1], b = points[i]
            guard a.x.isFinite && a.y.isFinite && b.x.isFinite && b.y.isFinite else {
                if current.count >= 2 { runs.append(current) }
                current = []
                continue
            }
            guard let c = clipSegment(x0: a.x, y0: a.y, x1: b.x, y1: b.y, to: rect) else {
                if current.count >= 2 { runs.append(current) }
                current = []
                continue
            }
            if let last = current.last, abs(last.x - c.x0) < 0.05 && abs(last.y - c.y0) < 0.05 {
                current.append((c.x1, c.y1))
            } else {
                if current.count >= 2 { runs.append(current) }
                current = [(c.x0, c.y0), (c.x1, c.y1)]
            }
        }
        if current.count >= 2 { runs.append(current) }
        return runs
    }

    /// Sutherland-Hodgman polygon clipper against an axis-aligned rectangle.
    static func clipPolygon(_ polygon: [(x: Double, y: Double)], to rect: Rect) -> [(x: Double, y: Double)] {
        guard polygon.count >= 3 else { return [] }

        func clipEdge(_ pts: [(x: Double, y: Double)], inside: ((x: Double, y: Double)) -> Bool,
                      intersect: ((x: Double, y: Double), (x: Double, y: Double)) -> (x: Double, y: Double)) -> [(x: Double, y: Double)] {
            guard !pts.isEmpty else { return [] }
            var out: [(x: Double, y: Double)] = []
            var prev = pts[pts.count - 1]
            var prevIn = inside(prev)
            for curr in pts {
                let currIn = inside(curr)
                if currIn {
                    if !prevIn { out.append(intersect(prev, curr)) }
                    out.append(curr)
                } else if prevIn {
                    out.append(intersect(prev, curr))
                }
                prev = curr
                prevIn = currIn
            }
            return out
        }

        func lerpX(_ a: (x: Double, y: Double), _ b: (x: Double, y: Double), x: Double) -> (x: Double, y: Double) {
            let t = b.x == a.x ? 0 : (x - a.x) / (b.x - a.x)
            return (x, a.y + t * (b.y - a.y))
        }
        func lerpY(_ a: (x: Double, y: Double), _ b: (x: Double, y: Double), y: Double) -> (x: Double, y: Double) {
            let t = b.y == a.y ? 0 : (y - a.y) / (b.y - a.y)
            return (a.x + t * (b.x - a.x), y)
        }

        var pts = polygon
        pts = clipEdge(pts, inside: { $0.x >= rect.left - 1e-9 }, intersect: { lerpX($0, $1, x: rect.left) })
        pts = clipEdge(pts, inside: { $0.x <= rect.right + 1e-9 }, intersect: { lerpX($0, $1, x: rect.right) })
        pts = clipEdge(pts, inside: { $0.y >= rect.top - 1e-9 }, intersect: { lerpY($0, $1, y: rect.top) })
        pts = clipEdge(pts, inside: { $0.y <= rect.bottom + 1e-9 }, intersect: { lerpY($0, $1, y: rect.bottom) })
        return pts.count >= 3 ? pts : []
    }

    // MARK: Path helpers

    static func circlePath(cx: Double, cy: Double, r: Double) -> String {
        let nr = FlowScene.n(r)
        return "M\(FlowScene.n(cx - r)),\(FlowScene.n(cy))A\(nr),\(nr) 0 1 1 \(FlowScene.n(cx + r)),\(FlowScene.n(cy))A\(nr),\(nr) 0 1 1 \(FlowScene.n(cx - r)),\(FlowScene.n(cy))Z"
    }

    static func rectPath(x: Double, y: Double, w: Double, h: Double) -> String {
        let x2 = x + w, y2 = y + h
        return "M\(FlowScene.n(x)),\(FlowScene.n(y))L\(FlowScene.n(x2)),\(FlowScene.n(y))L\(FlowScene.n(x2)),\(FlowScene.n(y2))L\(FlowScene.n(x)),\(FlowScene.n(y2))Z"
    }

    static func dashedLinePath(x1: Double, y1: Double, x2: Double, y2: Double, dash: Double = 4, gap: Double = 4) -> String {
        let dx = x2 - x1, dy = y2 - y1
        let len = (dx * dx + dy * dy).squareRoot()
        guard len > 0.1 else { return "" }
        let ux = dx / len, uy = dy / len
        var d = ""
        var pos = 0.0
        while pos < len {
            let end = min(len, pos + dash)
            let sx = x1 + ux * pos, sy = y1 + uy * pos
            let ex = x1 + ux * end, ey = y1 + uy * end
            d += "M\(FlowScene.n(sx)),\(FlowScene.n(sy))L\(FlowScene.n(ex)),\(FlowScene.n(ey))"
            pos += dash + gap
        }
        return d
    }

    static func polylinePath(_ runs: [[(x: Double, y: Double)]]) -> String {
        var d = ""
        for run in runs where run.count >= 2 {
            d += "M\(FlowScene.n(run[0].x)),\(FlowScene.n(run[0].y))"
            for p in run.dropFirst() {
                d += "L\(FlowScene.n(p.x)),\(FlowScene.n(p.y))"
            }
        }
        return d
    }

    static func polygonPath(_ pts: [(x: Double, y: Double)]) -> String {
        guard pts.count >= 3 else { return "" }
        var d = "M\(FlowScene.n(pts[0].x)),\(FlowScene.n(pts[0].y))"
        for p in pts.dropFirst() {
            d += "L\(FlowScene.n(p.x)),\(FlowScene.n(p.y))"
        }
        return d + "Z"
    }

    static func inside(_ x: Double, _ y: Double, rect: Rect) -> Bool {
        x >= rect.left - 1e-6 && x <= rect.right + 1e-6 && y >= rect.top - 1e-6 && y <= rect.bottom + 1e-6
    }

    /// Resolves vertical label collisions for a set of preferred positions (`idealY`), keeping centers within `[minY, maxY]`.
    static func spreadVertical(_ items: inout [(index: Int, idealY: Double, height: Double, y: Double)],
                               minY: Double, maxY: Double, gap: Double = 3) {
        guard !items.isEmpty else { return }
        items.sort { a, b in a.idealY != b.idealY ? a.idealY < b.idealY : a.index < b.index }
        for i in items.indices { items[i].y = items[i].idealY }
        for i in 1..<items.count {
            let floor = items[i - 1].y + items[i - 1].height / 2 + items[i].height / 2 + gap
            if items[i].y < floor { items[i].y = floor }
        }
        if let last = items.last, last.y + last.height / 2 > maxY {
            let shift = (last.y + last.height / 2) - maxY
            for i in items.indices { items[i].y -= shift }
        }
        for i in stride(from: items.count - 2, through: 0, by: -1) {
            let ceil = items[i + 1].y - items[i + 1].height / 2 - items[i].height / 2 - gap
            if items[i].y > ceil { items[i].y = ceil }
        }
        if let first = items.first, first.y - first.height / 2 < minY {
            let shift = minY - (first.y - first.height / 2)
            for i in items.indices { items[i].y += shift }
            for i in 1..<items.count {
                let floor = items[i - 1].y + items[i - 1].height / 2 + items[i].height / 2 + gap
                if items[i].y < floor { items[i].y = floor }
            }
        }
    }
}
