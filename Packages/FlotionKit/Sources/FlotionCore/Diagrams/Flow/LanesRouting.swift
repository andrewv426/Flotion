import Foundation

extension LanesLayout {
    // MARK: Dependency Routing

    /// Routes orthogonal end-to-start dependency arrows using dedicated track offsets
    /// so no arrow passes through a bar and no two arrows share a stretch.
    static func routeDependencies(
        _ model: LanesModel,
        placedBars: [PlacedBar],
        geo: RowGeometry,
        axis: Axis
    ) -> [[FlowPoint]] {
        guard !model.dependencies.isEmpty else { return [] }
        let barBoxes = placedBars.map(\.box)
        let headRun = FlowMetrics.tipGap + FlowMetrics.headLength + 3.0 // keeps final horizontal run flush with arrowhead
        var usedHoriz: [(y: Double, x0: Double, x1: Double)] = []
        var usedVert: [(x: Double, y0: Double, y1: Double)] = []

        func isClearSegment(_ a: FlowPoint, _ b: FlowPoint, excludeA: Int, excludeB: Int) -> Bool {
            for idx in barBoxes.indices where idx != excludeA && idx != excludeB {
                if barBoxes[idx].padded(0.5).intersectsSegment(a, b) { return false }
            }
            return true
        }

        func isClearRoute(_ pts: [FlowPoint], excludeA: Int, excludeB: Int) -> Bool {
            for (a, b) in zip(pts, pts.dropFirst()) {
                if !isClearSegment(a, b, excludeA: excludeA, excludeB: excludeB) { return false }
            }
            return true
        }

        func sharesSegment(_ pts: [FlowPoint]) -> Bool {
            for (a, b) in zip(pts, pts.dropFirst()) {
                if abs(a.y - b.y) < 0.5 {
                    let lo = min(a.x, b.x), hi = max(a.x, b.x)
                    if usedHoriz.contains(where: { abs($0.y - a.y) < 3.5 && max(lo, $0.x0) < min(hi, $0.x1) - 0.5 }) { return true }
                } else if abs(a.x - b.x) < 0.5 {
                    let lo = min(a.y, b.y), hi = max(a.y, b.y)
                    if usedVert.contains(where: { abs($0.x - a.x) < 3.5 && max(lo, $0.y0) < min(hi, $0.y1) - 0.5 }) { return true }
                }
            }
            return false
        }

        func record(_ pts: [FlowPoint]) {
            for (a, b) in zip(pts, pts.dropFirst()) {
                if abs(a.y - b.y) < 0.5 {
                    usedHoriz.append((a.y, min(a.x, b.x), max(a.x, b.x)))
                } else if abs(a.x - b.x) < 0.5 {
                    usedVert.append((a.x, min(a.y, b.y), max(a.y, b.y)))
                }
            }
        }

        func freeHorizY(_ preferred: Double, x0: Double, x1: Double, step: Double, excludeA: Int, excludeB: Int) -> Double {
            let lo = min(x0, x1), hi = max(x0, x1)
            for k in 0..<24 {
                let sign: Double = k % 2 == 0 ? 1 : -1
                let dist = Double((k + 1) / 2) * step
                let cand = preferred + sign * dist
                let hitsBar = barBoxes.indices.contains { idx in
                    idx != excludeA && idx != excludeB
                        && cand > barBoxes[idx].y0 - 2 && cand < barBoxes[idx].y1 + 2
                        && hi > barBoxes[idx].x0 && lo < barBoxes[idx].x1
                }
                let hitsSeg = usedHoriz.contains { abs($0.y - cand) < 3.5 && max(lo, $0.x0) < min(hi, $0.x1) - 0.5 }
                if !hitsBar && !hitsSeg { return cand }
            }
            return preferred
        }

        func freeVertX(_ preferred: Double, y0: Double, y1: Double, step: Double,
                       excludeA: Int, excludeB: Int, minX: Double = -Double.infinity, maxX: Double = Double.infinity) -> Double {
            let lo = min(y0, y1), hi = max(y0, y1)
            for k in 0..<24 {
                let sign: Double = k % 2 == 0 ? 1 : -1
                let dist = Double((k + 1) / 2) * step
                let cand = preferred + sign * dist
                guard cand >= minX && cand <= maxX else { continue }
                let hitsBar = barBoxes.indices.contains { idx in
                    idx != excludeA && idx != excludeB
                        && cand > barBoxes[idx].x0 - 2 && cand < barBoxes[idx].x1 + 2
                        && hi > barBoxes[idx].y0 && lo < barBoxes[idx].y1
                }
                let hitsSeg = usedVert.contains { abs($0.x - cand) < 3.5 && max(lo, $0.y0) < min(hi, $0.y1) - 0.5 }
                if !hitsBar && !hitsSeg { return cand }
            }
            return min(maxX, max(minX, preferred))
        }

        func bestForwardRoute(start: FlowPoint, end: FlowPoint, dep: LanesModel.Dependency) -> [FlowPoint]? {
            if abs(start.y - end.y) < 1 && isClearSegment(start, end, excludeA: dep.fromBar, excludeB: dep.toBar) {
                let straight = [start, end]
                if !sharesSegment(straight) { return straight }
            }
            if end.x >= start.x + headRun + 4 {
                let idealMid = start.x + min(18, (end.x - start.x) / 2)
                for k in 0..<12 {
                    let sign: Double = k % 2 == 0 ? 1 : -1
                    let midX = idealMid + sign * Double((k + 1) / 2) * trackSpacing
                    guard midX > start.x + 4 && midX <= end.x - headRun else { continue }
                    let cand = [start, FlowPoint(x: midX, y: start.y), FlowPoint(x: midX, y: end.y), end]
                    if isClearRoute(cand, excludeA: dep.fromBar, excludeB: dep.toBar) && !sharesSegment(cand) {
                        return cand
                    }
                }
            }
            return nil
        }

        func bestDetourRoute(start: FlowPoint, end: FlowPoint, src: PlacedBar, dst: PlacedBar, dep: LanesModel.Dependency) -> [FlowPoint] {
            let gutterBase = dst.y >= src.y ? src.y + src.h + 7 : src.y - 7
            let touchesRight = barBoxes.indices.contains { idx in
                idx != dep.fromBar
                    && abs(barBoxes[idx].x0 - start.x) < 1.5
                    && barBoxes[idx].y0 < src.y + src.h
                    && barBoxes[idx].y1 > src.y
            }
            let exitStart = touchesRight
                ? FlowPoint(x: start.x, y: dst.y >= src.y ? src.y + src.h : src.y)
                : start
            let exitX = touchesRight
                ? start.x
                : freeVertX(start.x + 8, y0: start.y, y1: gutterBase, step: trackSpacing,
                            excludeA: dep.fromBar, excludeB: dep.toBar, minX: start.x + 2)
            let entryX = freeVertX(end.x - headRun, y0: gutterBase, y1: end.y, step: trackSpacing,
                                   excludeA: dep.fromBar, excludeB: dep.toBar, maxX: end.x - headRun)

            var yCandidates: [Double] = [gutterBase]
            if dst.y > src.y {
                yCandidates.append(dst.y - 7)
                yCandidates.append((src.y + src.h + dst.y) / 2)
            } else if src.y > dst.y {
                yCandidates.append(dst.y + dst.h + 7)
                yCandidates.append((dst.y + dst.h + src.y) / 2)
            }

            // If bars lie directly between source and target vertically, detour cleanly around their left or right side.
            let blocking = barBoxes.indices.filter { idx in
                idx != dep.fromBar && idx != dep.toBar
                    && barBoxes[idx].y0 < max(exitStart.y, end.y)
                    && barBoxes[idx].y1 > min(exitStart.y, end.y)
                    && barBoxes[idx].x0 < max(exitX, entryX) + 2
                    && barBoxes[idx].x1 > min(exitX, entryX) - 2
            }
            if !blocking.isEmpty {
                let minBlkX = blocking.map { barBoxes[$0].x0 }.min() ?? entryX
                let maxBlkX = blocking.map { barBoxes[$0].x1 }.max() ?? exitX
                let sideLeft = max(axis.left + 2, minBlkX - 8)
                let sideRight = maxBlkX + 8
                let orderedSides = abs(sideLeft - end.x) <= abs(sideRight - end.x) ? [sideLeft, sideRight] : [sideRight, sideLeft]
                for sideX in orderedSides {
                    let sX = freeVertX(sideX, y0: gutterBase, y1: end.y, step: trackSpacing, excludeA: dep.fromBar, excludeB: dep.toBar)
                    for baseY in yCandidates {
                        let tY = freeHorizY(baseY, x0: exitX, x1: sX, step: trackSpacing, excludeA: dep.fromBar, excludeB: dep.toBar)
                        if sX <= end.x - headRun {
                            let cand = touchesRight
                                ? [exitStart, FlowPoint(x: exitX, y: tY), FlowPoint(x: sX, y: tY), FlowPoint(x: sX, y: end.y), end]
                                : [exitStart, FlowPoint(x: exitX, y: exitStart.y), FlowPoint(x: exitX, y: tY),
                                   FlowPoint(x: sX, y: tY), FlowPoint(x: sX, y: end.y), end]
                            if isClearRoute(cand, excludeA: dep.fromBar, excludeB: dep.toBar) && !sharesSegment(cand) {
                                return cand
                            }
                        } else {
                            let lowerBase = end.y > src.y ? dst.y - 7 : dst.y + dst.h + 7
                            let lowerY = freeHorizY(lowerBase, x0: sX, x1: entryX, step: trackSpacing, excludeA: dep.fromBar, excludeB: dep.toBar)
                            let cand = touchesRight
                                ? [exitStart, FlowPoint(x: exitX, y: tY), FlowPoint(x: sX, y: tY),
                                   FlowPoint(x: sX, y: lowerY), FlowPoint(x: entryX, y: lowerY), FlowPoint(x: entryX, y: end.y), end]
                                : [exitStart, FlowPoint(x: exitX, y: exitStart.y), FlowPoint(x: exitX, y: tY),
                                   FlowPoint(x: sX, y: tY), FlowPoint(x: sX, y: lowerY),
                                   FlowPoint(x: entryX, y: lowerY), FlowPoint(x: entryX, y: end.y), end]
                            if isClearRoute(cand, excludeA: dep.fromBar, excludeB: dep.toBar) && !sharesSegment(cand) {
                                return cand
                            }
                        }
                    }
                }
            }

            for baseY in yCandidates {
                let trackY = freeHorizY(baseY, x0: entryX, x1: exitX, step: trackSpacing, excludeA: dep.fromBar, excludeB: dep.toBar)
                let cand = touchesRight
                    ? [exitStart, FlowPoint(x: exitX, y: trackY), FlowPoint(x: entryX, y: trackY), FlowPoint(x: entryX, y: end.y), end]
                    : [exitStart, FlowPoint(x: exitX, y: exitStart.y), FlowPoint(x: exitX, y: trackY),
                       FlowPoint(x: entryX, y: trackY), FlowPoint(x: entryX, y: end.y), end]
                if isClearRoute(cand, excludeA: dep.fromBar, excludeB: dep.toBar) && !sharesSegment(cand) {
                    return cand
                }
            }

            let trackY = freeHorizY(gutterBase, x0: entryX, x1: exitX, step: trackSpacing, excludeA: dep.fromBar, excludeB: dep.toBar)
            return touchesRight
                ? [exitStart, FlowPoint(x: exitX, y: trackY), FlowPoint(x: entryX, y: trackY), FlowPoint(x: entryX, y: end.y), end]
                : [exitStart, FlowPoint(x: exitX, y: exitStart.y), FlowPoint(x: exitX, y: trackY),
                   FlowPoint(x: entryX, y: trackY), FlowPoint(x: entryX, y: end.y), end]
        }

        var routes: [[FlowPoint]] = []
        routes.reserveCapacity(model.dependencies.count)
        for (depIdx, dep) in model.dependencies.enumerated() {
            let src = placedBars[dep.fromBar]
            let dst = placedBars[dep.toBar]
            let offsetY = Double((depIdx % 3) - 1) * 3.0
            let start = FlowPoint(x: src.x + src.w, y: src.y + src.h / 2 + offsetY)
            let end = FlowPoint(x: dst.x, y: dst.y + dst.h / 2 + offsetY)

            let pts = bestForwardRoute(start: start, end: end, dep: dep)
                ?? bestDetourRoute(start: start, end: end, src: src, dst: dst, dep: dep)
            record(pts)
            routes.append(pts)
        }
        return routes
    }
    static func buildDependencyEdges(
        _ model: LanesModel, placedDeps: [[FlowPoint]], states: [FlowItemState]
    ) -> ([FlowScene.Edge], [[FlowScene.EdgeState]]) {
        var edges: [FlowScene.Edge] = []
        var stepEdges: [[FlowScene.EdgeState]] = Array(repeating: [], count: states.count)

        for (i, dep) in model.dependencies.enumerated() {
            let pts = placedDeps[i]
            edges.append(FlowScene.Edge(
                lineHi: FlowScene.line(pts, trimStart: false, trimEnd: true),
                lineLo: FlowScene.line(pts, trimStart: true, trimEnd: false),
                lineBoth: FlowScene.line(pts, trimStart: true, trimEnd: true),
                lineNone: FlowScene.line(pts, trimStart: false, trimEnd: false),
                headHi: FlowScene.head(pts, atEnd: true),
                headLo: FlowScene.head(pts, atEnd: false),
                lx: 0, ly: 0, anchor: "start", solid: true, inGroup: false
            ))
            let srcBar = model.bars[dep.fromBar]
            let dstBar = model.bars[dep.toBar]
            for stepIdx in states.indices {
                let sSt = states[stepIdx].items[srcBar.itemIndex]
                let dSt = states[stepIdx].items[dstBar.itemIndex]
                let on = dep.enter <= stepIdx && srcBar.enter <= stepIdx && dstBar.enter <= stepIdx && sSt.visible && dSt.visible
                let dim = sSt.dim && dSt.dim
                let live = sSt.tone == .accent || dSt.tone == .accent
                stepEdges[stepIdx].append(FlowScene.EdgeState(on: on, dim: dim, live: live, label: "", heads: "hi"))
            }
        }
        return (edges, stepEdges)
    }
}
