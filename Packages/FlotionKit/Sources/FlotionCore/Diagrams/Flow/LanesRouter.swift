import Foundation

/// Draws the dependency arrows of a `lanes` figure by a fixed construction, so no dependency is refused.
/// An arrow leaves its source bar at the end and enters its target at the start. Three shapes:
/// - straight: same row, room between, nothing in the way. One plain arrow into the target's left edge.
/// - bend: right along the source row, then one corner down or up into the target.
/// - track: out of the source, along a free track in the gap beside the target's row, then into the target.
/// A vertical may pass behind a bar. A horizontal run never touches a bar other than its own ends.
enum LanesRouter {
    static let stubLength = 7.0
    /// Stubs leaving one bar's end are this far apart in x, the first one nearest the bar.
    static let exitStep = 6.0
    /// The outer arrows leaving a bar sit this far from its middle: half of the 22 pt bar, less 4 pt at each corner.
    static let exitSpread = 7.0
    /// Arrows entering one bar start this far from its left end, then every `entryStep`.
    static let entryInset = 4.0
    static let entryStep = 12.0
    /// Arrowheads on one edge stay this far apart at least: a head is 6.8 pt wide.
    static let headSpacing = 8.0
    /// Arrowheads on one edge are 12 pt apart where the bar has room, less half a point for rounding in the path.
    static let entrySpacing = 11.5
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

    /// Where an arrow may start on a bar's top or bottom edge: within 24 pt of the right end, or in the right half of a bar
    /// narrower than 48 pt. Half a point inside the rule, so rounding in the path cannot take it past.
    static func startLimit(_ x0: Double, _ x1: Double) -> Double {
        x1 - x0 < 48 ? x0 + (x1 - x0) / 2 + 0.5 : x1 - 23.5
    }

    /// Where an arrow may enter a bar's top or bottom edge: within 40 pt of the left end, or in the left half of a bar
    /// narrower than 48 pt. Half a point inside the rule, so rounding in the path cannot take it past.
    static func entryLimit(_ x0: Double, _ x1: Double) -> Double {
        x1 - x0 < 48 ? x0 + (x1 - x0) / 2 - 0.5 : x0 + 39.5
    }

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
        /// Bend and track shapes: how far the arrow leaves the source's middle, up for negative.
        var exitOffset = 0.0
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

    /// Offsets from the middle of a bar's end for the arrows leaving it, top first, spread evenly over its height.
    /// With `straightInMiddle` the middle slot is left to a straight arrow.
    /// - Parameter above: for each arrow, whether its target is above the bar. Used only for a lone arrow beside a straight one.
    static func fanOffsets(above: [Bool], straightInMiddle: Bool) -> [Double] {
        let count = above.count
        guard count > 0 else { return [] }
        if count == 1 { return [straightInMiddle ? (above[0] ? -exitSpread : exitSpread) : 0] }
        let slots = straightInMiddle ? count + 1 : count
        var offsets = (0..<slots).map { -exitSpread + 2 * exitSpread * Double($0) / Double(slots - 1) }
        if straightInMiddle, let nearest = offsets.indices.min(by: { abs(offsets[$0]) < abs(offsets[$1]) }) {
            offsets.remove(at: nearest)
        }
        return offsets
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
        /// The nearest column to `x` within `lo...hi` that is clear of `at` lines and of every column taken so far,
        /// `gap` apart from each. Nil when none is clear.
        func clearColumn(_ x: Double, _ lo: Double, _ hi: Double, offsets: [Double] = columnOffsets, gap: Double = lineTolerance) -> Double? {
            for d in offsets {
                let c = x + d
                guard c >= lo, c <= hi else { continue }
                guard !markerXs.contains(where: { abs($0 - c) < markerClearance }) else { continue }
                guard !columns.contains(where: { abs($0 - c) < gap }) else { continue }
                return c
            }
            return nil
        }
        func freeColumn(_ x: Double, _ lo: Double, _ hi: Double, offsets: [Double] = columnOffsets) -> Double {
            clearColumn(x, lo, hi, offsets: offsets) ?? x
        }
        /// An arrowhead column on a bar: `entrySpacing` from the others when it fits, else `headSpacing`, else a line width.
        func freeEntry(_ x: Double, _ lo: Double, _ hi: Double) -> Double {
            clearColumn(x, lo, hi, gap: entrySpacing) ?? clearColumn(x, lo, hi, gap: headSpacing)
                ?? clearColumn(x, lo, hi, gap: lineTolerance) ?? x
        }
        func reserve(_ x: Double) { columns.append(x) }
        /// The left end of the nearest bar to the right of `from` in its row. A horizontal run out of `from` stops short of it.
        func rowLimit(_ from: Int) -> Double {
            var limit = Double.infinity
            for i in spans.indices where i != from && slot[i] == slot[from] && spans[i].x0 >= spans[from].x1 {
                limit = min(limit, spans[i].x0)
            }
            return limit
        }
        /// True when a bar other than `skip` in `row` reaches into the x range `lo...hi`.
        func rowBusy(_ row: Int, _ lo: Double, _ hi: Double, skip: [Int]) -> Bool {
            for i in spans.indices where slot[i] == row && !skip.contains(i) {
                if spans[i].x0 < hi + 0.5 && spans[i].x1 > lo - 0.5 { return true }
            }
            return false
        }

        // Only the first arrow out of a bar may leave straight, and only into a clear row. It keeps the middle of the bar,
        // and the other arrows out of that bar fan out around it.
        var outgoing = Array(repeating: [Int](), count: spans.count)
        var straight = Array(repeating: false, count: deps.count)
        for (i, dep) in deps.enumerated() {
            outgoing[dep.from].append(i)
            let a = spans[dep.from], b = spans[dep.to]
            straight[i] = outgoing[dep.from].count == 1 && slot[dep.from] == slot[dep.to]
                && b.x0 - a.x1 >= straightMinGap && !rowBusy(slot[dep.from], a.x1, b.x0, skip: [dep.from, dep.to])
        }
        var offset = Array(repeating: 0.0, count: deps.count)
        for from in spans.indices {
            let others = outgoing[from].filter { !straight[$0] }
                .sorted { (slot[deps[$0].to], $0) < (slot[deps[$1].to], $1) }
            let fan = fanOffsets(above: others.map { slot[deps[$0].to] < slot[from] },
                                 straightInMiddle: others.count < outgoing[from].count)
            for (n, dep) in others.enumerated() { offset[dep] = fan[n] }
        }

        for (i, dep) in deps.enumerated() {
            let from = dep.from, to = dep.to
            let a = spans[from], b = spans[to]
            let sA = slot[from], sB = slot[to]
            let k = outCount[from]
            outCount[from] += 1
            let j = inCount[to]
            inCount[to] += 1
            let entryRaw = min(max(b.x0 + entryInset + entryStep * Double(j), b.x0 + 1), entryLimit(b.x0, b.x1))

            if straight[i] {
                arrows.append(Arrow(from: from, to: to, shape: .straight, exitOrdinal: k, exitX: a.x1, entryX: b.x0))
                continue
            }
            if sA != sB {
                let entryX = freeEntry(entryRaw, b.x0 + 1, entryLimit(b.x0, b.x1))
                if entryX >= a.x1 + 8, !rowBusy(sA, a.x1, entryX, skip: [from]) {
                    reserve(entryX)
                    arrows.append(Arrow(from: from, to: to, shape: .bend, exitOrdinal: k, exitX: a.x1, entryX: entryX,
                                        exitOffset: offset[i]))
                    continue
                }
            }

            var arrow = Arrow(from: from, to: to, shape: .track, exitOrdinal: k, exitX: a.x1, entryX: entryRaw,
                              exitOffset: offset[i])
            let stubRaw = a.x1 + stubLength + exitStep * Double(k)
            if rowBusy(sA, a.x1, stubRaw, skip: [from]) {
                arrow.fromEdge = true
                // An edge exit stays within the start range of the bar, so it only moves right.
                let lo = startLimit(a.x0, a.x1)
                arrow.exitX = freeColumn(max(lo, a.x1 - 6 - exitStep * Double(k)), lo, a.x1 - 1.5, offsets: edgeOffsets)
            } else {
                arrow.exitX = freeColumn(stubRaw, a.x1 + 1, rowLimit(from) - 2)
            }
            reserve(arrow.exitX)
            arrow.entryX = freeEntry(entryRaw, b.x0 + 1, entryLimit(b.x0, b.x1))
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
    static func routeAll(_ input: Plan, boxes: [LanesGeo.Box], gapTop: [Double], gapH: [Double], markerXs: [Double]) -> [[FlowPoint]] {
        let plan = untangleExits(input, boxes: boxes, gapTop: gapTop, gapH: gapH, markerXs: markerXs)
        var drawn: [(FlowPoint, FlowPoint)] = []
        var routes: [[FlowPoint]] = []
        routes.reserveCapacity(plan.arrows.count)
        for original in plan.arrows {
            var arrow = original
            var pts = points(arrow, boxes: boxes, gapTop: gapTop, gapH: gapH)
            if clashes(pts, drawn) {
                let b = boxes[arrow.to]
                let entries = columnCandidates(near: arrow.entryX, lo: b.x0 + 1, hi: entryLimit(b.x0, b.x1), markerXs: markerXs)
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
                // A horizontal run may not reach the next bar in its row.
                let next = nextInRow(boxes, from: arrow.from)
                let range = arrow.fromEdge ? (startLimit(a.x0, a.x1), a.x1 - 1.5) : (a.x1 + 1, min(a.x1 + 400, next - 2))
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

    /// The first free column past `from`'s end, in its row: a horizontal run out of `from` stops short of it.
    static func nextInRow(_ boxes: [LanesGeo.Box], from: Int) -> Double {
        let a = boxes[from]
        return boxes.indices.filter { $0 != from && abs(boxes[$0].y0 - a.y0) < 0.5 && boxes[$0].x0 >= a.x1 }
            .map { boxes[$0].x0 }.min() ?? .infinity
    }

    /// The y of the edge an arrow enters its target on: the top or bottom edge, or the middle for a straight arrow.
    static func entryEdgeY(_ r: Arrow, boxes: [LanesGeo.Box]) -> Double {
        let a = boxes[r.from], b = boxes[r.to]
        switch r.shape {
        case .straight: return b.midY
        case .bend: return b.midY > a.midY ? b.y0 : b.y1
        case .track: return r.targetIsLower ? b.y0 : b.y1
        }
    }

    /// The tracks and bends that leave one bar take the columns that cross the fewest arrows, with no clash, no arrow
    /// on an `at` line and no arrowhead crowding another on the same edge. Shapes never change: a bend keeps its row
    /// and moves only its entry, a track moves its exit and entry. Exit columns come from those the plan chose and
    /// from the spots just past each bend, where its run ends. Entry columns range over the target's entry span.
    static func untangleExits(_ input: Plan, boxes: [LanesGeo.Box], gapTop: [Double], gapH: [Double], markerXs: [Double]) -> Plan {
        var plan = input
        for from in boxes.indices {
            let current = plan
            let own = current.arrows.indices.filter { current.arrows[$0].from == from }
            let movable = own.filter { current.arrows[$0].shape == .bend || (current.arrows[$0].shape == .track && !current.arrows[$0].fromEdge) }
            guard movable.count > 1, movable.count <= 4 else { continue }
            // The arrows this search does not move: their verticals and arrowheads stay where the plan put them.
            let fixed = current.arrows.indices.filter { !movable.contains($0) }
            let fixedVerticals: [Double] = fixed.flatMap { i -> [Double] in
                let r = current.arrows[i]
                return r.shape == .track ? [r.exitX, r.entryX] : (r.shape == .bend ? [r.entryX] : [])
            }
            // An arrowhead is on one edge of its target. Two on the same edge crowd each other, not two on opposite edges.
            let fixedEntries: [(to: Int, x: Double, y: Double)] = fixed.map { i in
                let r = current.arrows[i]
                return (to: r.to, x: r.entryX, y: entryEdgeY(r, boxes: boxes))
            }
            let movableSides = movable.map { entryEdgeY(current.arrows[$0], boxes: boxes) }
            let fixedSegments: [(FlowPoint, FlowPoint)] = fixed.flatMap { i -> [(FlowPoint, FlowPoint)] in
                let pts = points(current.arrows[i], boxes: boxes, gapTop: gapTop, gapH: gapH)
                return zip(pts, pts.dropFirst()).map { ($0.0, $0.1) }
            }

            // Crossings count one each. A clash of two routes or a vertical on an `at` line counts as much as a crossing.
            func cost(_ exits: [Double], _ entries: [Double]) -> Int {
                var routes: [[FlowPoint]] = []
                for g in own {
                    var trial = current.arrows[g]
                    if let i = movable.firstIndex(of: g) {
                        trial.exitX = exits[i]
                        trial.entryX = entries[i]
                    }
                    routes.append(points(trial, boxes: boxes, gapTop: gapTop, gapH: gapH))
                }
                var count = 0
                for route in routes where clashes(route, fixedSegments) { count += 100 }
                // A horizontal run may not reach a bar other than its own ends.
                for (k, route) in routes.enumerated() {
                    let to = current.arrows[own[k]].to
                    for (a, b) in zip(route, route.dropFirst()) where abs(a.y - b.y) < 0.5 {
                        for bi in boxes.indices where bi != from && bi != to && boxes[bi].intersectsSegment(a, b) {
                            count += 100
                        }
                    }
                }
                for x in routes.indices {
                    for y in routes.indices where y > x {
                        count += crossingCount(routes[x], routes[y])
                        let drawn = zip(routes[x], routes[x].dropFirst()).map { ($0.0, $0.1) }
                        if clashes(routes[y], drawn) { count += 100 }
                    }
                    for (a, b) in zip(routes[x], routes[x].dropFirst()) where abs(a.x - b.x) < 0.5 {
                        if markerXs.contains(where: { abs($0 - a.x) < markerClearance }) { count += 100 }
                    }
                }
                // Against the arrows that stay as the plan drew them: no vertical on another's line, no arrowhead on another's.
                for (k, i) in movable.enumerated() {
                    let to = current.arrows[i].to
                    for c in [exits[k], entries[k]] where fixedVerticals.contains(where: { abs($0 - c) < lineTolerance }) {
                        count += 100
                    }
                    if fixedEntries.contains(where: {
                        $0.to == to && abs($0.y - movableSides[k]) < 0.5 && abs($0.x - entries[k]) < headSpacing - 0.5
                    }) { count += 100 }
                    for m in movable.indices where m > k && current.arrows[movable[m]].to == to
                        && abs(movableSides[m] - movableSides[k]) < 0.5 && abs(entries[m] - entries[k]) < headSpacing - 0.5 {
                        count += 100
                    }
                }
                return count
            }

            var exits = movable.map { current.arrows[$0].exitX }
            var entries = movable.map { current.arrows[$0].entryX }
            guard cost(exits, entries) > 0 else { continue }

            let next = nextInRow(boxes, from: from)
            var exitCandidates = exits
            for g in own where current.arrows[g].shape == .bend {
                for step in 0..<3 { exitCandidates.append(current.arrows[g].entryX + 4 + exitStep * Double(step)) }
            }
            exitCandidates = exitCandidates.filter { $0 >= boxes[from].x1 + 1 && $0 <= next - 2 }

            // Two passes over the movable arrows: each takes the best exit and entry the others leave it.
            for _ in 0..<2 {
                for i in movable.indices {
                    let to = boxes[current.arrows[movable[i]].to]
                    let entryCandidates = stride(from: to.x0 + 1, through: entryLimit(to.x0, to.x1), by: 4).map { $0 }
                        + [entries[i]]
                    var bestCost = cost(exits, entries)
                    var bestExit = exits[i], bestEntry = entries[i]
                    // A bend leaves its source on its own row, so only its entry moves.
                    let isBend = current.arrows[movable[i]].shape == .bend
                    let exitOptions = isBend ? [exits[i]] : exitCandidates
                    for e in exitOptions where isBend || !exits.indices.contains(where: { $0 != i && abs(exits[$0] - e) < lineTolerance }) {
                        for n in entryCandidates {
                            exits[i] = e
                            entries[i] = n
                            let c = cost(exits, entries)
                            if c < bestCost {
                                bestCost = c
                                bestExit = e
                                bestEntry = n
                            }
                        }
                    }
                    exits[i] = bestExit
                    entries[i] = bestEntry
                }
            }
            for (i, g) in movable.enumerated() {
                plan.arrows[g].exitX = exits[i]
                plan.arrows[g].entryX = entries[i]
            }
        }
        return plan
    }

    /// Crossings between two routes: a horizontal run of one meets a vertical run of the other inside both.
    static func crossingCount(_ p: [FlowPoint], _ q: [FlowPoint]) -> Int {
        var count = 0
        for (a, b) in zip(p, p.dropFirst()) {
            for (c, d) in zip(q, q.dropFirst()) {
                let aH = abs(a.y - b.y) < 0.5, cH = abs(c.y - d.y) < 0.5
                let aV = abs(a.x - b.x) < 0.5, cV = abs(c.x - d.x) < 0.5
                if aH && cV, crossesInside(a, b, c, d) { count += 1 }
                if aV && cH, crossesInside(c, d, a, b) { count += 1 }
            }
        }
        return count
    }

    /// True when the horizontal run `h0`-`h1` meets the vertical run `v0`-`v1` strictly inside both.
    private static func crossesInside(_ h0: FlowPoint, _ h1: FlowPoint, _ v0: FlowPoint, _ v1: FlowPoint) -> Bool {
        let xLo = min(h0.x, h1.x), xHi = max(h0.x, h1.x)
        let yLo = min(v0.y, v1.y), yHi = max(v0.y, v1.y)
        return v0.x > xLo + 0.5 && v0.x < xHi - 0.5 && h0.y > yLo + 0.5 && h0.y < yHi - 0.5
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
        switch arrow.shape {
        case .straight:
            return [FlowPoint(x: a.x1, y: yA), FlowPoint(x: b.x0, y: yA)]
        case .bend:
            let sgn: Double = b.midY > yA ? 1 : -1
            let yS = yA + arrow.exitOffset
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
            let yS = yA + arrow.exitOffset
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
