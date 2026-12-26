import Foundation

/// Draws the dependency arrows of a `lanes` figure by a fixed construction, so no dependency is refused.
/// An arrow leaves its source bar at the end and enters its target at the start. Three shapes:
/// - straight: same row, room between, nothing in the way. One plain arrow into the target's left edge.
/// - bend: right along the source row, then one corner down or up into the target.
/// - track: out of the source, along a free track in the gap beside the target's row, then into the target.
/// A vertical may pass behind a bar. A horizontal run never touches a bar other than its own ends.
enum LanesRouter {
    static let stubLength = 7.0
    /// Arrows leaving one bar are spaced this far apart, one step higher and further right each.
    static let exitStep = 6.0
    static let entryInset = 8.0
    /// Arrows entering one bar are spaced this far apart along its start.
    static let entryStep = 8.0
    /// The last run into a bar. Long enough to hold the arrowhead.
    static let entryRun = 11.0
    static let trackStep = 6.0
    static let straightMinGap = 14.0
    /// A vertical this close to an `at` line is moved sideways.
    static let markerClearance = 4.0
    /// Two bars of one lane joined by a dependency and closer than this (pt) go on different rows.
    static let separateRowsBelow = 30.0
    /// Two lines closer than this read as one line.
    static let lineTolerance = 3.5

    /// Nearest-first shifts tried when a vertical column is taken by another arrow.
    static let columnOffsets: [Double] = {
        var out: [Double] = [0]
        for step in 1...20 {
            out.append(4 * Double(step))
            out.append(-4 * Double(step))
        }
        return out
    }()
    static let edgeOffsets: [Double] = (0...4).map { Double(4 * $0) }

    struct Span {
        var x0: Double
        var x1: Double
    }

    enum Shape {
        case straight, bend, track
    }

    struct Arrow {
        var from: Int
        var to: Int
        var shape: Shape
        /// Order among the arrows that leave `from`.
        var exitOrdinal: Int
        /// The column the arrow leaves on. Track shape: the vertical that drops or rises into the gap.
        var exitX: Double
        /// The column the arrow enters the target on.
        var entryX: Double
        /// Track shape only: the stub is blocked by another bar, so the arrow leaves the source's top or bottom edge.
        var fromEdge = false
        /// Track shape only: gap index, 0 through the slot count. Gap g lies above slot g.
        var gap = -1
        /// Track shape only: the target is the lower of the two bars beside the gap.
        var targetIsLower = false
        /// Track shape only: place among the tracks of its gap and side.
        var trackOrdinal = 0
    }

    struct Plan {
        var arrows: [Arrow]
        /// Per gap, the number of tracks on the upper side and on the lower side.
        var upper: [Int]
        var lower: [Int]
    }

    /// Chooses a shape and columns for every dependency. Uses only bar spans and rows, never heights.
    /// - Parameters:
    ///   - slot: the row slot of each bar. Slots run top to bottom across lanes.
    static func plan(spans: [Span], slot: [Int], slotCount: Int, deps: [(from: Int, to: Int)], markerXs: [Double]) -> Plan {
        var outCount = Array(repeating: 0, count: spans.count)
        var inCount = Array(repeating: 0, count: spans.count)
        var arrows: [Arrow] = []
        arrows.reserveCapacity(deps.count)

        // Columns already taken by a vertical of another arrow. Two verticals closer than a line width read as one.
        var columns: [Double] = []
        /// The nearest column to `x` within `lo...hi` that is clear of `at` lines and of every column taken so far.
        /// Falls back to `x` itself when none is clear.
        func freeColumn(_ x: Double, _ lo: Double, _ hi: Double, offsets: [Double] = columnOffsets) -> Double {
            for d in offsets {
                let c = x + d
                guard c >= lo, c <= hi else { continue }
                guard !markerXs.contains(where: { abs($0 - c) < markerClearance }) else { continue }
                guard !columns.contains(where: { abs($0 - c) < lineTolerance }) else { continue }
                return c
            }
            return x
        }
        func reserve(_ x: Double) { columns.append(x) }
        /// True when a bar other than `skip` in `row` reaches into the x range `lo...hi`.
        func rowBusy(_ row: Int, _ lo: Double, _ hi: Double, skip: [Int]) -> Bool {
            for i in spans.indices where slot[i] == row && !skip.contains(i) {
                if spans[i].x0 < hi + 0.5 && spans[i].x1 > lo - 0.5 { return true }
            }
            return false
        }

        for (from, to) in deps {
            let a = spans[from], b = spans[to]
            let sA = slot[from], sB = slot[to]
            let k = outCount[from]
            outCount[from] += 1
            let j = inCount[to]
            inCount[to] += 1
            let entryRaw = min(max(b.x0 + entryInset + entryStep * Double(j), b.x0 + 4), b.x1 - 4)

            if sA == sB, k == 0, b.x0 - a.x1 >= straightMinGap, !rowBusy(sA, a.x1, b.x0, skip: [from, to]) {
                arrows.append(Arrow(from: from, to: to, shape: .straight, exitOrdinal: k, exitX: a.x1, entryX: b.x0))
                continue
            }
            if sA != sB {
                let entryX = freeColumn(entryRaw, b.x0 + 1, b.x1 - 1)
                if entryX >= a.x1 + 8, !rowBusy(sA, a.x1, entryX, skip: [from]) {
                    reserve(entryX)
                    arrows.append(Arrow(from: from, to: to, shape: .bend, exitOrdinal: k, exitX: a.x1, entryX: entryX))
                    continue
                }
            }

            var arrow = Arrow(from: from, to: to, shape: .track, exitOrdinal: k, exitX: a.x1, entryX: entryRaw)
            let stubRaw = a.x1 + stubLength + exitStep * Double(k)
            if rowBusy(sA, a.x1, stubRaw, skip: [from]) {
                arrow.fromEdge = true
                // An edge exit stays within 6 pt steps of the bar's end, so it only moves right.
                arrow.exitX = freeColumn(max(a.x0 + 4, a.x1 - 6 - exitStep * Double(k)), a.x0 + 4, a.x1 - 2, offsets: edgeOffsets)
            } else {
                arrow.exitX = freeColumn(stubRaw, a.x1 + 1, .infinity)
            }
            reserve(arrow.exitX)
            arrow.entryX = freeColumn(entryRaw, b.x0 + 1, b.x1 - 1)
            reserve(arrow.entryX)
            if sB > sA {
                arrow.gap = sB
                arrow.targetIsLower = true
            } else {
                arrow.gap = sB + 1
            }
            arrows.append(arrow)
        }

        // Tracks in one gap and on one side get their own ordinal where their x ranges overlap.
        var upper = Array(repeating: 0, count: slotCount + 1)
        var lower = Array(repeating: 0, count: slotCount + 1)
        var placed: [(gap: Int, lower: Bool, ordinal: Int, lo: Double, hi: Double)] = []
        for i in arrows.indices where arrows[i].shape == .track {
            let r = arrows[i]
            let lo = min(r.exitX, r.entryX) - 3, hi = max(r.exitX, r.entryX) + 3
            var ordinal = 0
            while placed.contains(where: { $0.gap == r.gap && $0.lower == r.targetIsLower && $0.ordinal == ordinal && $0.lo < hi && lo < $0.hi }) {
                ordinal += 1
            }
            arrows[i].trackOrdinal = ordinal
            placed.append((r.gap, r.targetIsLower, ordinal, lo, hi))
            if r.targetIsLower {
                lower[r.gap] = max(lower[r.gap], ordinal + 1)
            } else {
                upper[r.gap] = max(upper[r.gap], ordinal + 1)
            }
        }
        return Plan(arrows: arrows, upper: upper, lower: lower)
    }

    /// Height a gap needs for its tracks. Upper tracks sit 11 pt below the gap top and lower tracks 11 pt above its bottom,
    /// so the two sides never meet while the gap holds 16 pt plus 6 pt per track.
    static func gapHeight(base: Double, upper: Int, lower: Int) -> Double {
        let tracks = upper + lower
        return tracks > 0 ? max(base, 16 + trackStep * Double(tracks)) : base
    }

    /// Routes every arrow in order. An arrow that would share a stretch with one already drawn tries, in turn, the other
    /// tracks of its gap (the gap already holds them), then the nearest clear entry column on its bar, and for a track
    /// that leaves a bar's edge or a stub, the nearest clear exit column. Only tracks and columns are searched.
    static func routeAll(_ plan: Plan, boxes: [LanesGeo.Box], gapTop: [Double], gapH: [Double], markerXs: [Double]) -> [[FlowPoint]] {
        var drawn: [(FlowPoint, FlowPoint)] = []
        var routes: [[FlowPoint]] = []
        routes.reserveCapacity(plan.arrows.count)
        for original in plan.arrows {
            var arrow = original
            var pts = points(arrow, boxes: boxes, gapTop: gapTop, gapH: gapH)
            if clashes(pts, drawn) {
                let b = boxes[arrow.to]
                let entries = columnCandidates(near: arrow.entryX, lo: b.x0 + 1, hi: b.x1 - 1, markerXs: markerXs)
                let tracks = trackChoices(arrow, plan)
                search: for track in tracks {
                    var trial = arrow
                    trial.trackOrdinal = track
                    for x in entries {
                        trial.entryX = x
                        let candidate = points(trial, boxes: boxes, gapTop: gapTop, gapH: gapH)
                        if !clashes(candidate, drawn) {
                            arrow = trial
                            pts = candidate
                            break search
                        }
                    }
                }
            }
            if clashes(pts, drawn), arrow.shape == .track {
                // A stub leaves the source's end and may move right; an edge exit stays on the source's edge.
                let a = boxes[arrow.from]
                let range = arrow.fromEdge ? (a.x0 + 4, a.x1 - 2) : (a.x1 + 1, a.x1 + 400)
                let exits = columnCandidates(near: arrow.exitX, lo: range.0, hi: range.1, markerXs: markerXs)
                search: for x in exits {
                    var trial = arrow
                    trial.exitX = x
                    let candidate = points(trial, boxes: boxes, gapTop: gapTop, gapH: gapH)
                    if !clashes(candidate, drawn) {
                        arrow = trial
                        pts = candidate
                        break search
                    }
                }
            }
            for (a, b) in zip(pts, pts.dropFirst()) { drawn.append((a, b)) }
            routes.append(pts)
        }
        return routes
    }

    /// The arrow's own track first, then the other tracks of its gap and side. Other shapes keep their one choice.
    static func trackChoices(_ arrow: Arrow, _ plan: Plan) -> [Int] {
        guard arrow.shape == .track, arrow.gap >= 0 else { return [arrow.trackOrdinal] }
        let count = arrow.targetIsLower ? plan.lower[arrow.gap] : plan.upper[arrow.gap]
        return [arrow.trackOrdinal] + (0..<count).filter { $0 != arrow.trackOrdinal }
    }

    /// Columns within `lo...hi`, nearest `x` first, 1.5 pt apart, away from `at` lines.
    static func columnCandidates(near x: Double, lo: Double, hi: Double, markerXs: [Double]) -> [Double] {
        var out: [Double] = []
        var step = 0
        while step <= 400 {
            for c in [x + Double(step) * 1.5, x - Double(step) * 1.5] where c >= lo && c <= hi {
                if !markerXs.contains(where: { abs($0 - c) < markerClearance }) { out.append(c) }
            }
            step += 1
            if out.count >= 60 { break }
        }
        return out
    }

    /// True when a segment of `pts` shares a stretch with a drawn segment: parallel and within a line width, overlapping.
    static func clashes(_ pts: [FlowPoint], _ drawn: [(FlowPoint, FlowPoint)]) -> Bool {
        for (a, b) in zip(pts, pts.dropFirst()) {
            let vertical = abs(a.x - b.x) < 0.5
            let horizontal = abs(a.y - b.y) < 0.5
            for (c, d) in drawn {
                if vertical, abs(c.x - d.x) < 0.5, abs(a.x - c.x) < lineTolerance {
                    if min(max(a.y, b.y), max(c.y, d.y)) - max(min(a.y, b.y), min(c.y, d.y)) > 0.5 { return true }
                }
                if horizontal, abs(c.y - d.y) < 0.5, abs(a.y - c.y) < lineTolerance {
                    if min(max(a.x, b.x), max(c.x, d.x)) - max(min(a.x, b.x), min(c.x, d.x)) > 0.5 { return true }
                }
            }
        }
        return false
    }

    /// The polyline of one arrow, from the source's end to the target's start.
    static func points(_ arrow: Arrow, boxes: [LanesGeo.Box], gapTop: [Double], gapH: [Double]) -> [FlowPoint] {
        let a = boxes[arrow.from], b = boxes[arrow.to]
        let yA = a.midY
        let k = Double(arrow.exitOrdinal)
        switch arrow.shape {
        case .straight:
            return [FlowPoint(x: a.x1, y: yA), FlowPoint(x: b.x0, y: yA)]
        case .bend:
            let sgn: Double = b.midY > yA ? 1 : -1
            let yS = yA - sgn * exitStep * k
            let yEdge = sgn > 0 ? b.y0 : b.y1
            return withoutRepeats([
                FlowPoint(x: a.x1, y: yS),
                FlowPoint(x: arrow.entryX, y: yS),
                FlowPoint(x: arrow.entryX, y: yEdge),
            ])
        case .track:
            let g = arrow.gap
            let kt = Double(arrow.trackOrdinal)
            let trackY = arrow.targetIsLower
                ? gapTop[g] + gapH[g] - entryRun - trackStep * kt
                : gapTop[g] + entryRun + trackStep * kt
            let yEdge = arrow.targetIsLower ? b.y0 : b.y1
            let sgn: Double = trackY > yA ? 1 : -1
            if arrow.fromEdge {
                let yS = sgn > 0 ? a.y1 : a.y0
                return withoutRepeats([
                    FlowPoint(x: arrow.exitX, y: yS),
                    FlowPoint(x: arrow.exitX, y: trackY),
                    FlowPoint(x: arrow.entryX, y: trackY),
                    FlowPoint(x: arrow.entryX, y: yEdge),
                ])
            }
            let yS = yA - sgn * exitStep * k
            return withoutRepeats([
                FlowPoint(x: a.x1, y: yS),
                FlowPoint(x: arrow.exitX, y: yS),
                FlowPoint(x: arrow.exitX, y: trackY),
                FlowPoint(x: arrow.entryX, y: trackY),
                FlowPoint(x: arrow.entryX, y: yEdge),
            ])
        }
    }

    private static func withoutRepeats(_ pts: [FlowPoint]) -> [FlowPoint] {
        var out: [FlowPoint] = []
        for p in pts {
            if let last = out.last, abs(last.x - p.x) < 0.5, abs(last.y - p.y) < 0.5 { continue }
            out.append(p)
        }
        return out
    }
}
