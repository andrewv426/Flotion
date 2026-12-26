import Foundation

extension Cells {
    static func distribute(lo: Double, hi: Double, n: Int) -> [Double] {
        guard n > 0 else { return [] }
        if n == 1 || hi <= lo + 0.01 { return [(lo + hi) / 2] }
        let step = (hi - lo) / Double(n - 1)
        return (0..<n).map { lo + Double($0) * step }
    }

    static func simplifyOrthogonal(_ pts: [FlowPoint]) -> [FlowPoint] {
        guard pts.count > 2 else { return pts }
        var out: [FlowPoint] = [pts[0]]
        for i in 1..<pts.count {
            let p = pts[i]
            let last = out[out.count - 1]
            if abs(p.x - last.x) < 0.05 && abs(p.y - last.y) < 0.05 { continue }
            if out.count >= 2 {
                let prev = out[out.count - 2]
                let sameX = abs(prev.x - last.x) < 0.05 && abs(last.x - p.x) < 0.05
                let sameY = abs(prev.y - last.y) < 0.05 && abs(last.y - p.y) < 0.05
                if sameX || sameY {
                    out[out.count - 1] = p
                    continue
                }
            }
            out.append(p)
        }
        return out
    }

    /// Orders arrows in a horizontal corridor to minimize crossings using span sort + adjacent swaps.
    static func orderCorridor(_ indices: [Int], model: Model, cellBoxes: [[Box]], horizontal: Bool) -> [Int] {
        guard indices.count > 1 else { return indices }
        var order = indices.sorted { a, b in
            let ba1 = cellBoxes[model.arrows[a].from.stripIndex][model.arrows[a].from.cellIndex]
            let ba2 = cellBoxes[model.arrows[a].to.stripIndex][model.arrows[a].to.cellIndex]
            let bb1 = cellBoxes[model.arrows[b].from.stripIndex][model.arrows[b].from.cellIndex]
            let bb2 = cellBoxes[model.arrows[b].to.stripIndex][model.arrows[b].to.cellIndex]
            let sa = horizontal ? abs(ba2.midX - ba1.midX) : abs(ba2.midY - ba1.midY)
            let sb = horizontal ? abs(bb2.midX - bb1.midX) : abs(bb2.midY - bb1.midY)
            if abs(sa - sb) > 0.5 { return sa < sb }
            return a < b
        }
        func pairCost(_ a: Int, _ b: Int) -> Int {
            let ax1 = cellBoxes[model.arrows[a].from.stripIndex][model.arrows[a].from.cellIndex].midX
            let ax2 = cellBoxes[model.arrows[a].to.stripIndex][model.arrows[a].to.cellIndex].midX
            let bx1 = cellBoxes[model.arrows[b].from.stripIndex][model.arrows[b].from.cellIndex].midX
            let bx2 = cellBoxes[model.arrows[b].to.stripIndex][model.arrows[b].to.cellIndex].midX
            let alo = min(ax1, ax2), ahi = max(ax1, ax2)
            var cross = 0
            if bx1 > alo && bx1 < ahi { cross += 1 }
            if bx2 > alo && bx2 < ahi { cross += 1 }
            return cross
        }
        for _ in 0..<2 {
            for i in 0..<(order.count - 1) {
                if pairCost(order[i + 1], order[i]) < pairCost(order[i], order[i + 1]) {
                    order.swapAt(i, i + 1)
                }
            }
        }
        return order
    }

    /// Orders arrows in a vertical corridor (such as between two columns) to keep crossings low.
    static func orderVerticalCorridor(_ indices: [Int], model: Model, cellBoxes: [[Box]]) -> [Int] {
        guard indices.count > 1 else { return indices }
        func yPair(_ ai: Int) -> (Double, Double) {
            let a = model.arrows[ai]
            return (cellBoxes[a.from.stripIndex][a.from.cellIndex].midY,
                    cellBoxes[a.to.stripIndex][a.to.cellIndex].midY)
        }
        var order = indices.sorted { a, b in
            let (af, at) = yPair(a), (bf, bt) = yPair(b)
            let adir = at >= af ? 1 : -1
            let bdir = bt >= bf ? 1 : -1
            if adir != bdir { return adir < bdir }
            if adir > 0 { return af != bf ? af > bf : at < bt }
            return af != bf ? af < bf : at > bt
        }
        func crossings(_ ord: [Int]) -> Int {
            var c = 0
            for i in ord.indices {
                let (yf1, yt1) = yPair(ord[i])
                let lo1 = min(yf1, yt1), hi1 = max(yf1, yt1)
                for j in (i + 1)..<ord.count {
                    let (yf2, yt2) = yPair(ord[j])
                    let lo2 = min(yf2, yt2), hi2 = max(yf2, yt2)
                    if yt1 > lo2 && yt1 < hi2 { c += 1 }
                    if yf2 > lo1 && yf2 < hi1 { c += 1 }
                }
            }
            return c
        }
        var best = crossings(order)
        for _ in 0..<2 {
            var improved = false
            for i in 0..<(order.count - 1) {
                order.swapAt(i, i + 1)
                let cur = crossings(order)
                if cur < best { best = cur; improved = true }
                else { order.swapAt(i, i + 1) }
            }
            if !improved { break }
        }
        return order
    }

    /// Nudges endpoint stubs within their cell edges if two different arrows share a collinear Y (or X).
    static func separateOverlappingStubs(polylines: inout [[FlowPoint]], model: Model, cellBoxes: [[Box]]) {
        guard polylines.count > 1 else { return }
        struct StubRef { let arrow: Int; let isStart: Bool; let minC: Double; let maxC: Double; let pos: Double; let lo: Double; let hi: Double }

        for _ in 0..<4 {
            var changed = false
            var hStubs: [StubRef] = []
            var vStubs: [StubRef] = []
            for ai in polylines.indices {
                let pts = polylines[ai]
                guard pts.count >= 3 else { continue }
                let bf = cellBoxes[model.arrows[ai].from.stripIndex][model.arrows[ai].from.cellIndex]
                let bt = cellBoxes[model.arrows[ai].to.stripIndex][model.arrows[ai].to.cellIndex]
                let s0 = pts[0], s1 = pts[1]
                if abs(s0.y - s1.y) < 0.25 {
                    hStubs.append(StubRef(arrow: ai, isStart: true, minC: min(s0.x, s1.x), maxC: max(s0.x, s1.x), pos: s0.y, lo: bf.y + 4, hi: bf.bottom - 4))
                } else if abs(s0.x - s1.x) < 0.25 {
                    vStubs.append(StubRef(arrow: ai, isStart: true, minC: min(s0.y, s1.y), maxC: max(s0.y, s1.y), pos: s0.x, lo: bf.x + 4, hi: bf.right - 4))
                }
                let e0 = pts[pts.count - 2], e1 = pts[pts.count - 1]
                if abs(e0.y - e1.y) < 0.25 {
                    hStubs.append(StubRef(arrow: ai, isStart: false, minC: min(e0.x, e1.x), maxC: max(e0.x, e1.x), pos: e1.y, lo: bt.y + 4, hi: bt.bottom - 4))
                } else if abs(e0.x - e1.x) < 0.25 {
                    vStubs.append(StubRef(arrow: ai, isStart: false, minC: min(e0.y, e1.y), maxC: max(e0.y, e1.y), pos: e1.x, lo: bt.x + 4, hi: bt.right - 4))
                }
            }

            func resolve(_ stubs: [StubRef], isHoriz: Bool) {
                let sorted = stubs.sorted { $0.pos < $1.pos }
                for i in sorted.indices {
                    for j in (i + 1)..<sorted.count {
                        let a = sorted[i], b = sorted[j]
                        if a.arrow == b.arrow { continue }
                        if b.pos - a.pos >= segClearGap { break }
                        let overlap = min(a.maxC, b.maxC) - max(a.minC, b.minC)
                        if overlap <= -0.5 { continue }
                        let need = segClearGap - (b.pos - a.pos)
                        let slackA = max(0, a.pos - a.lo)
                        let slackB = max(0, b.hi - b.pos)
                        let shiftA = min(slackA, need / 2)
                        let shiftB = min(slackB, need - shiftA)
                        let extraA = min(slackA - shiftA, need - shiftA - shiftB)
                        let finalA = a.pos - shiftA - extraA
                        let finalB = b.pos + shiftB
                        if abs(finalA - a.pos) > 0.1 {
                            if isHoriz {
                                if a.isStart { polylines[a.arrow][0].y = finalA; polylines[a.arrow][1].y = finalA }
                                else { let k = polylines[a.arrow].count; polylines[a.arrow][k - 1].y = finalA; polylines[a.arrow][k - 2].y = finalA }
                            } else {
                                if a.isStart { polylines[a.arrow][0].x = finalA; polylines[a.arrow][1].x = finalA }
                                else { let k = polylines[a.arrow].count; polylines[a.arrow][k - 1].x = finalA; polylines[a.arrow][k - 2].x = finalA }
                            }
                            changed = true
                        }
                        if abs(finalB - b.pos) > 0.1 {
                            if isHoriz {
                                if b.isStart { polylines[b.arrow][0].y = finalB; polylines[b.arrow][1].y = finalB }
                                else { let k = polylines[b.arrow].count; polylines[b.arrow][k - 1].y = finalB; polylines[b.arrow][k - 2].y = finalB }
                            } else {
                                if b.isStart { polylines[b.arrow][0].x = finalB; polylines[b.arrow][1].x = finalB }
                                else { let k = polylines[b.arrow].count; polylines[b.arrow][k - 1].x = finalB; polylines[b.arrow][k - 2].x = finalB }
                            }
                            changed = true
                        }
                    }
                }
            }
            resolve(hStubs, isHoriz: true)
            resolve(vStubs, isHoriz: false)
            if !changed { break }
        }
    }
}
