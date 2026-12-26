import Foundation

extension LanesLayout {
    // MARK: Dependency Routing

    /// The horizontal extent of a bar. Bars narrower than 4 pt are drawn 4 pt wide.
    static func barSpan(_ bar: LanesModel.Bar, axis: Axis) -> LanesRouter.Span {
        let x0 = axis.x(for: bar.start)
        return LanesRouter.Span(x0: x0, x1: x0 + max(4.0, axis.x(for: bar.end) - x0))
    }

    static func barBox(_ bar: LanesModel.Bar, index: Int, geo: RowGeometry, axis: Axis) -> LanesGeo.Box {
        let span = barSpan(bar, axis: axis)
        return LanesGeo.Box(x0: span.x0, y0: geo.barY[index], x1: span.x1, y1: geo.barY[index] + barHeight)
    }

    /// One route per dependency, in order. Never empty and never refused: every dependency is drawn.
    static func routeDependencies(_ model: LanesModel, geo: RowGeometry, axis: Axis, markerXs: [Double]) -> [[FlowPoint]] {
        let boxes = model.bars.indices.map { barBox(model.bars[$0], index: $0, geo: geo, axis: axis) }
        return LanesRouter.routeAll(geo.plan, boxes: boxes, gapTop: geo.gapTop, gapH: geo.gapH, markerXs: markerXs)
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
