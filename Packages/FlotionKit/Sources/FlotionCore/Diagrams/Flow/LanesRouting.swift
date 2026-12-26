import Foundation

extension LanesLayout {
    // MARK: Dependency Routing

    /// Arrow heads leave a bar at these offsets from its middle, so up to three arrows share one edge without touching.
    static let arrowSlots: [Double] = [0, -8, 8]

    /// Each arrow leaves its source to the right, runs on a free track between rows, and enters its target from the left.
    /// Returns one route per dependency (empty when it cannot be drawn clear) and the indices that failed.
    static func routeDependencies(
        _ model: LanesModel,
        placedBars: [PlacedBar],
        markerXs: [Double],
        axis: Axis
    ) -> (routes: [[FlowPoint]], failed: [Int]) {
        guard !model.dependencies.isEmpty else { return ([], []) }
        let boxes = placedBars.map(\.box)
        var router = LanesRouter(boxes: boxes, markerXs: markerXs, minEntryX: axis.left - 11)
        var outCount = Array(repeating: 0, count: placedBars.count)
        var inCount = Array(repeating: 0, count: placedBars.count)
        var routes: [[FlowPoint]] = []
        var failed: [Int] = []
        routes.reserveCapacity(model.dependencies.count)
        for (index, dep) in model.dependencies.enumerated() {
            let src = placedBars[dep.fromBar]
            let dst = placedBars[dep.toBar]
            let out = min(outCount[dep.fromBar], arrowSlots.count - 1)
            let into = min(inCount[dep.toBar], arrowSlots.count - 1)
            outCount[dep.fromBar] += 1
            inCount[dep.toBar] += 1
            let start = FlowPoint(x: src.x + src.w, y: src.y + src.h / 2 + arrowSlots[out])
            let end = FlowPoint(x: dst.x, y: dst.y + dst.h / 2 + arrowSlots[into])
            if let route = router.route(from: dep.fromBar, to: dep.toBar, start: start, end: end) {
                routes.append(route)
            } else {
                routes.append([start, end])
                failed.append(index)
            }
        }
        return (routes, failed)
    }

    // MARK: Edges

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
