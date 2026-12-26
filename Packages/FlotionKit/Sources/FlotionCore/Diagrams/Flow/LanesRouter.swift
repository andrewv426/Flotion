import Foundation

/// Picks orthogonal routes for `lanes` arrows. No route crosses a bar that is not its end, two routes never share
/// a stretch or touch at a bend, and no route runs along an `at` line.
/// A route leaves its source beside the bar or off its top or bottom edge, runs on a free track between bar rows,
/// and enters its target beside the bar or from above or below.
struct LanesRouter {
    /// Arrowhead tip gap plus head length: the last run into a bar must be at least this long to hold the head.
    static let entryRun = 11.0
    static let channelStep = 4.0
    static let channelCount = 6
    static let trackSpacing = 5.0
    /// Two routes closer than this read as one line.
    static let lineTolerance = 3.5
    /// Search budget per arrow. A figure that needs more is refused with an issue rather than drawn wrong.
    static let maxChecks = 4000

    let boxes: [LanesGeo.Box]
    let markerXs: [Double]
    let tracks: [Double]
    let minEntryX: Double

    private var drawn = RouteIndex()
    private var checks = 0

    init(boxes: [LanesGeo.Box], markerXs: [Double], minEntryX: Double) {
        self.boxes = boxes
        self.markerXs = markerXs
        self.minEntryX = minEntryX
        self.tracks = LanesRouter.trackYs(boxes)
    }

    /// Horizontal track positions in every gap between bar rows (bars padded by 3 pt).
    static func trackYs(_ boxes: [LanesGeo.Box]) -> [Double] {
        let bands = boxes.map { ($0.y0 - 3, $0.y1 + 3) }.sorted { $0.0 < $1.0 }
        var merged: [(Double, Double)] = []
        for band in bands {
            if let last = merged.last, band.0 <= last.1 {
                merged[merged.count - 1].1 = max(last.1, band.1)
            } else {
                merged.append(band)
            }
        }
        var ys: [Double] = []
        for (above, below) in zip(merged, merged.dropFirst()) {
            var y = above.1 + trackSpacing / 2
            while y <= below.0 - trackSpacing / 2 {
                ys.append(y)
                y += trackSpacing
            }
        }
        return ys
    }

    /// The first clear route, recorded so later routes keep clear of it. Nil when none is clear within the budget.
    mutating func route(from: Int, to: Int, start: FlowPoint, end: FlowPoint) -> [FlowPoint]? {
        checks = 0
        let req = Request(from: from, to: to, start: start, end: end)
        if let straight = straightRoute(req) {
            commit(straight)
            return straight
        }
        let exits = [Port(point: start, horizontal: true, side: 0)] + Port.edges(of: boxes[from])
        let entries = [Port(point: end, horizontal: true, side: 0)] + Port.edges(of: boxes[to])
        let startColumns = exitChannels(from: start.x)
        let endColumns = entryChannels(before: end.x)
        let mid = (start.y + end.y) / 2
        for track in tracks.sorted(by: { abs($0 - mid) < abs($1 - mid) }) {
            for ex in exits where ex.allows(track) {
                for en in entries where en.allows(track) && (en.horizontal || abs(track - en.point.y) >= LanesRouter.entryRun) {
                    if let pts = route(ex, en, track: track, startColumns: startColumns, endColumns: endColumns, req: req) {
                        commit(pts)
                        return pts
                    }
                    if checks > LanesRouter.maxChecks { return nil }
                }
            }
        }
        return nil
    }

    private struct Request {
        var from: Int
        var to: Int
        var start: FlowPoint
        var end: FlowPoint
    }

    /// A place where a route touches a bar: beside it (`horizontal`), or straight off its top or bottom edge.
    /// `side` is the direction the track must lie from the point: +1 below, -1 above, 0 beside the bar.
    private struct Port {
        var point: FlowPoint
        var horizontal: Bool
        var side: Double

        func allows(_ track: Double) -> Bool {
            side == 0 || (track - point.y) * side > 0
        }

        /// The top and bottom edge points of a bar, a few steps in from its ends so arrows do not stack on a corner.
        static func edges(of box: LanesGeo.Box) -> [Port] {
            [box.x1 - 4, box.x0 + 4].flatMap { x in
                [Port(point: FlowPoint(x: x, y: box.y1), horizontal: false, side: 1),
                 Port(point: FlowPoint(x: x, y: box.y0), horizontal: false, side: -1)]
            }
        }
    }

    private func straightRoute(_ req: Request) -> [FlowPoint]? {
        guard abs(req.start.y - req.end.y) < 0.5, req.start.x < req.end.x else { return nil }
        let pts = [req.start, req.end]
        return isFree(pts, req) ? pts : nil
    }

    /// Joins an exit port to an entry port through one track. Each leg is checked before the next is tried.
    private mutating func route(
        _ ex: Port, _ en: Port, track: Double, startColumns: [Double], endColumns: [Double], req: Request
    ) -> [FlowPoint]? {
        let exitColumns = ex.horizontal ? startColumns : [ex.point.x]
        let entryColumns = en.horizontal ? endColumns : [en.point.x]
        for xc in exitColumns {
            let exitLeg = ex.horizontal
                ? [ex.point, FlowPoint(x: xc, y: ex.point.y), FlowPoint(x: xc, y: track)]
                : [ex.point, FlowPoint(x: xc, y: track)]
            checks += 1
            guard clear(exitLeg, req) else { continue }
            for xe in entryColumns where abs(xc - xe) > 1 {
                let entryLeg = en.horizontal
                    ? [FlowPoint(x: xe, y: track), FlowPoint(x: xe, y: en.point.y), en.point]
                    : [FlowPoint(x: xe, y: track), en.point]
                checks += 1
                guard clear(entryLeg, req) else { continue }
                let pts = exitLeg + entryLeg
                if isFree(pts, req) { return pts }
            }
        }
        return nil
    }

    /// A full route: every leg clear, and no bend lying on a route already drawn.
    private func isFree(_ pts: [FlowPoint], _ req: Request) -> Bool {
        clear(pts, req) && !pts.contains { drawn.touches($0) }
    }

    /// Legs clear of every bar (own ends may be touched on their edge), every `at` line, and every route drawn so far.
    private func clear(_ pts: [FlowPoint], _ req: Request) -> Bool {
        for (a, b) in zip(pts, pts.dropFirst()) where !segmentIsClear(a, b, req) { return false }
        return true
    }

    private func segmentIsClear(_ a: FlowPoint, _ b: FlowPoint, _ req: Request) -> Bool {
        if abs(a.x - b.x) < 0.5, markerXs.contains(where: { abs($0 - a.x) < LanesRouter.lineTolerance }) { return false }
        for (idx, box) in boxes.enumerated() {
            let zone = idx == req.from || idx == req.to ? box.padded(-0.5) : box.padded(0.5)
            if zone.intersectsSegment(a, b) { return false }
        }
        return !drawn.conflicts(a, b)
    }

    private mutating func commit(_ pts: [FlowPoint]) {
        drawn.add(pts)
    }

    /// True when point `p` lies on the axis-aligned segment `a`-`b` (a bend or end touching a route).
    static func onSegment(_ p: FlowPoint, _ a: FlowPoint, _ b: FlowPoint) -> Bool {
        if abs(a.y - b.y) < 0.5 {
            return abs(p.y - a.y) < 0.5 && p.x >= min(a.x, b.x) - 0.5 && p.x <= max(a.x, b.x) + 0.5
        }
        return abs(p.x - a.x) < 0.5 && p.y >= min(a.y, b.y) - 0.5 && p.y <= max(a.y, b.y) + 0.5
    }

    /// Columns to leave a source edge on, nearest first. Columns 3 pt clear of a bar edge come before tight ones (1 pt).
    private func exitChannels(from x: Double) -> [Double] {
        var near = (0..<LanesRouter.channelCount).map { x + 1 + Double($0) * LanesRouter.channelStep }
        var tight: [Double] = []
        for box in boxes {
            near += [box.x1 + 3, box.x0 - 3].filter { $0 > x + 0.5 }
            tight += [box.x1 + 1, box.x0 - 1].filter { $0 > x + 0.5 }
        }
        return LanesRouter.sortedChannels(near: near, tight: tight, origin: x)
    }

    /// Columns to enter a target edge from, nearest its entry run first. Columns 3 pt clear of a bar edge come first.
    private func entryChannels(before x: Double) -> [Double] {
        let origin = x - LanesRouter.entryRun
        var near = (0..<LanesRouter.channelCount).map { origin - Double($0) * LanesRouter.channelStep }
        var tight: [Double] = []
        for box in boxes {
            near += [box.x1 + 3, box.x0 - 3].filter { $0 < origin - 0.5 }
            tight += [box.x1 + 1, box.x0 - 1].filter { $0 < origin - 0.5 }
        }
        return LanesRouter.sortedChannels(near: near, tight: tight, origin: origin).filter { $0 >= minEntryX }
    }

    private static func sortedChannels(near: [Double], tight: [Double], origin: Double) -> [Double] {
        let clear = Set(near.map { ($0 * 10).rounded() / 10 })
        let loose = Set(tight.map { ($0 * 10).rounded() / 10 }).subtracting(clear)
        let byDistance = { (a: Double, b: Double) in abs(a - origin) < abs(b - origin) }
        return Array(clear.sorted(by: byDistance).prefix(40)) + Array(loose.sorted(by: byDistance).prefix(20))
    }
}

/// Routes already drawn, bucketed by coordinate so a new leg only compares with the few lines near it.
struct RouteIndex {
    private static let bucketSize = 8.0
    private var horizontal: [Int: [(y: Double, x0: Double, x1: Double)]] = [:]
    private var vertical: [Int: [(x: Double, y0: Double, y1: Double)]] = [:]
    private var points: [Int: [FlowPoint]] = [:]

    private static func bucket(_ v: Double) -> Int { Int((v / bucketSize).rounded(.down)) }

    mutating func add(_ pts: [FlowPoint]) {
        for (a, b) in zip(pts, pts.dropFirst()) {
            if abs(a.y - b.y) < 0.5 {
                horizontal[Self.bucket(a.y), default: []].append((a.y, min(a.x, b.x), max(a.x, b.x)))
            } else if abs(a.x - b.x) < 0.5 {
                vertical[Self.bucket(a.x), default: []].append((a.x, min(a.y, b.y), max(a.y, b.y)))
            }
        }
        for p in pts { points[Self.bucket(p.y), default: []].append(p) }
    }

    /// True when the segment a-b runs along a drawn line and shares a stretch, or meets a drawn bend or end.
    func conflicts(_ a: FlowPoint, _ b: FlowPoint) -> Bool {
        let tolerance = LanesRouter.lineTolerance
        if abs(a.y - b.y) < 0.5 {
            let lo = min(a.x, b.x), hi = max(a.x, b.x)
            for k in Self.bucket(a.y - tolerance)...Self.bucket(a.y + tolerance) {
                for s in horizontal[k] ?? [] where abs(s.y - a.y) < tolerance && min(hi, s.x1) - max(lo, s.x0) > 0.5 {
                    return true
                }
            }
        } else if abs(a.x - b.x) < 0.5 {
            let lo = min(a.y, b.y), hi = max(a.y, b.y)
            for k in Self.bucket(a.x - tolerance)...Self.bucket(a.x + tolerance) {
                for s in vertical[k] ?? [] where abs(s.x - a.x) < tolerance && min(hi, s.y1) - max(lo, s.y0) > 0.5 {
                    return true
                }
            }
        }
        for k in Self.bucket(min(a.y, b.y) - 0.5)...Self.bucket(max(a.y, b.y) + 0.5) {
            for p in points[k] ?? [] where LanesRouter.onSegment(p, a, b) { return true }
        }
        return false
    }

    /// True when point `p` lies on a drawn line.
    func touches(_ p: FlowPoint) -> Bool {
        for s in horizontal[Self.bucket(p.y)] ?? [] where abs(s.y - p.y) < 0.5 && p.x >= s.x0 - 0.5 && p.x <= s.x1 + 0.5 {
            return true
        }
        for s in vertical[Self.bucket(p.x)] ?? [] where abs(s.x - p.x) < 0.5 && p.y >= s.y0 - 0.5 && p.y <= s.y1 + 0.5 {
            return true
        }
        return false
    }
}
