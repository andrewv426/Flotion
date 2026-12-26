import Foundation

extension FlowSankeyLayout {
    // MARK: - Labels pass

    static func placeLabels(
        slotGraph: SlotGraph, columns: [[Int]], labels: LabelInfo, offsets: [Double], nodes: inout [NodeLayout]
    ) {
        let numCols = slotGraph.numCols
        // Outer columns: left of col 0, right of last col, with vertical collision nudge.
        for c in [0, numCols - 1].uniqued() {
            let sideIsLeft = (c == 0)
            let realList = columns[c].filter { $0 < slotGraph.realCount }
            var ys = realList.map { nodes[$0].y + nodes[$0].peakH / 2 }
            let heights = realList.map { labels.heights[$0] + 2 }
            resolveVerticalOverlap(&ys, heights: heights)
            for (idx, u) in realList.enumerated() {
                nodes[u].labelX = sideIsLeft ? nodes[u].x - labelGap : nodes[u].x + barWidth + labelGap
                nodes[u].labelY = ys[idx] - (nodes[u].hasTag ? tagHeight / 2 : 0)
                nodes[u].anchor = sideIsLeft ? "end" : "start"
            }
        }
        // Inner columns: centered on the bar, directly above or below it in the space placeNodes reserved.
        for u in 0..<slotGraph.realCount where isInner(u, numCols: numCols, slotGraph: slotGraph) {
            let lx = nodes[u].x + barWidth / 2
            let b = innerLabelBox(nodes[u], side: nodes[u].labelSide, height: labels.heights[u], offset: offsets[u])
            nodes[u].labelX = lx
            nodes[u].labelY = b.yCenter
            nodes[u].anchor = "middle"
        }
    }

    static func isInner(_ u: Int, numCols: Int, slotGraph: SlotGraph) -> Bool {
        let c = slotGraph.slotCol[u]
        return c > 0 && c < numCols - 1
    }

    /// Box of an inner label, touching its own side of the bar at `labelBarPad`.
    static func innerLabelBox(
        _ n: NodeLayout, side: LabelSide, height h: Double, offset: Double = 0
    ) -> (yCenter: Double, y1: Double, y2: Double) {
        if side == .above {
            let y2 = n.y - labelBarPad - offset
            return (y2 - h + labelLineHeight / 2, y2 - h, y2)
        }
        let y1 = n.y + n.peakH + labelBarPad + offset
        return (y1 + labelLineHeight / 2, y1, y1 + h)
    }

    // MARK: - Scene emission pass

    static func buildScene(plan: Plan, states: [FlowItemState]) -> FlowScene {
        let (marks, tagMarkIdx) = makeMarks(plan)
        var extent = Extent(
            minX: 0,
            maxX: (plan.colXs.last ?? 0) + barWidth,
            minY: plan.slotY.min() ?? 0,
            maxY: zip(plan.slotY, plan.slotPeakH).map(+).max() ?? 0
        )

        var steps: [FlowScene.Step] = []
        steps.reserveCapacity(states.count)
        for (stepIdx, st) in states.enumerated() {
            var ms = Array(repeating: FlowScene.MarkState(on: false), count: marks.count)
            let flow = stepFlow(plan: plan, st: st)
            emitBands(plan: plan, flow: flow, st: st, ms: &ms)
            emitNodes(plan: plan, flow: flow, st: st, tagMarkIdx: tagMarkIdx, ms: &ms, extent: &extent)
            steps.append(FlowScene.Step(
                title: stepIdx < plan.doc.steps.count ? plan.doc.steps[stepIdx].title : "",
                caption: stepIdx < plan.doc.steps.count ? plan.doc.steps[stepIdx].caption : "",
                marks: ms
            ))
        }

        let bx = (extent.minX - margin).rounded(.down)
        let by = (extent.minY - margin).rounded(.down)
        let bw = ((extent.maxX + margin) - bx).rounded(.up)
        let bh = ((extent.maxY + margin) - by).rounded(.up)
        let titleWidth = plan.doc.steps.map { FlowText.width($0.title, size: 12, medium: true) }.max() ?? 0

        return FlowScene(
            x: bx, y: by, w: bw, h: bh,
            stepped: !plan.doc.steps.isEmpty,
            titleWidth: titleWidth,
            marks: marks,
            steps: steps
        )
    }

    /// Mark layout:
    ///   0..<edgeCount                         : bands (.band, .back)
    ///   edgeCount..<edgeCount+nodeCount       : node bars (.dot, .front)
    ///   edgeCount+nodeCount..<+nodeCount      : node labels (.title, .front)
    ///   optional node tags                    : (.note, .front)
    static func makeMarks(_ plan: Plan) -> (marks: [FlowScene.Mark], tagMarkIdx: [Int: Int]) {
        let nodeCount = plan.graph.nodeCount
        var marks: [FlowScene.Mark] = []
        for _ in 0..<plan.graph.edgeCount { marks.append(.init(role: .band, layer: .back, anchor: "middle")) }
        for _ in 0..<nodeCount { marks.append(.init(role: .dot, layer: .front, anchor: "middle")) }
        for u in 0..<nodeCount { marks.append(.init(role: .title, layer: .front, anchor: plan.nodes[u].anchor)) }
        var tagMarkIdx: [Int: Int] = [:]
        for u in 0..<nodeCount where plan.nodes[u].hasTag {
            tagMarkIdx[u] = marks.count
            marks.append(.init(role: .note, layer: .front, anchor: plan.nodes[u].anchor))
        }
        return (marks, tagMarkIdx)
    }

    static func stepFlow(plan: Plan, st: FlowItemState) -> StepFlow {
        let graph = plan.graph
        var flow = StepFlow(
            edgeVisible: Array(repeating: false, count: graph.edgeCount),
            edgeVal: Array(repeating: 0.0, count: graph.edgeCount),
            inSum: Array(repeating: 0.0, count: graph.nodeCount),
            outSum: Array(repeating: 0.0, count: graph.nodeCount),
            hasVisibleIn: Array(repeating: false, count: graph.nodeCount)
        )
        for ei in 0..<graph.edgeCount {
            let u = graph.edgeSrc[ei], v = graph.edgeDst[ei]
            let eItem = st.items[plan.edges[ei].itemIndex]
            let vis = eItem.visible && st.items[graph.nodeItemIdx[u]].visible && st.items[graph.nodeItemIdx[v]].visible
            flow.edgeVisible[ei] = vis
            let val = vis ? max(0, eItem.numbers.first ?? 0) : 0
            flow.edgeVal[ei] = val
            if vis {
                flow.outSum[u] += val
                flow.inSum[v] += val
                flow.hasVisibleIn[v] = true
            }
        }
        return flow
    }

    static func emitBands(plan: Plan, flow: StepFlow, st: FlowItemState, ms: inout [FlowScene.MarkState]) {
        let graph = plan.graph
        let slotGraph = plan.slotGraph
        let ends = segmentEnds(
            slotGraph: slotGraph,
            slotY: plan.slotY,
            slotPeakH: plan.slotPeakH,
            orderedOutSegs: plan.orderedOutSegs,
            orderedInSegs: plan.orderedInSegs,
            thickness: slotGraph.segEdge.map { flow.edgeVal[$0] * plan.scale }
        )
        // A band's ends are the segments that touch its real source and target.
        var bandStartY = Array(repeating: 0.0, count: graph.edgeCount)
        var bandEndY = Array(repeating: 0.0, count: graph.edgeCount)
        for si in slotGraph.segEdge.indices {
            let ei = slotGraph.segEdge[si]
            if slotGraph.segSrc[si] < slotGraph.realCount { bandStartY[ei] = ends.startY[si] }
            if slotGraph.segDst[si] < slotGraph.realCount { bandEndY[ei] = ends.endY[si] }
        }

        let hasFocus = st.items.contains { $0.dim }
        for ei in 0..<graph.edgeCount {
            let u = graph.edgeSrc[ei], v = graph.edgeDst[ei]
            let eItem = st.items[plan.edges[ei].itemIndex]
            let uItem = st.items[graph.nodeItemIdx[u]]
            let vItem = st.items[graph.nodeItemIdx[v]]
            let h = flow.edgeVal[ei] * plan.scale
            let chain = slotGraph.edgeSlots[ei]
            let xs = chain.map { plan.colXs[slotGraph.slotCol[$0]] }
            var ys: [Double] = []
            ys.reserveCapacity(chain.count)
            for (k, s) in chain.enumerated() {
                if k == 0 {
                    ys.append(bandStartY[ei])
                } else if k == chain.count - 1 {
                    ys.append(bandEndY[ei])
                } else {
                    // Center the active band thickness inside its reserved dummy slot.
                    ys.append(plan.slotY[s] + (plan.slotPeakH[s] - h) / 2)
                }
            }
            let d = bandPath(xs: xs, ys: ys, h: h)

            let neutral = ei % 2 == 0 ? "n2" : "n1"
            let effectiveTone: String
            if let explicit = eItem.tone {
                effectiveTone = explicit.rawValue
            } else if let targetTone = vItem.tone {
                effectiveTone = targetTone.rawValue
            } else if !flow.hasVisibleIn[u], let srcTone = uItem.tone {
                effectiveTone = srcTone.rawValue
            } else {
                effectiveTone = neutral
            }

            let dim: Bool
            if !hasFocus {
                dim = false
            } else if !eItem.dim {
                dim = false
            } else if !vItem.dim || (!flow.hasVisibleIn[u] && !uItem.dim) {
                dim = false
            } else {
                dim = true
            }

            let active = eItem.active || vItem.active || (!flow.hasVisibleIn[u] && uItem.active)
            ms[ei] = FlowScene.MarkState(
                on: flow.edgeVisible[ei] && h > 0,
                dim: dim,
                d: d,
                text: "",
                x: 0, y: 0,
                tone: effectiveTone,
                active: active
            )
        }
    }

    static func emitNodes(
        plan: Plan,
        flow: StepFlow,
        st: FlowItemState,
        tagMarkIdx: [Int: Int],
        ms: inout [FlowScene.MarkState],
        extent: inout Extent
    ) {
        let graph = plan.graph
        let edgeCount = graph.edgeCount
        let nodeCount = graph.nodeCount
        let hasFocus = st.items.contains { $0.dim }
        for u in 0..<nodeCount {
            let n = plan.nodes[u]
            let uItem = st.items[n.itemIndex]
            let total = max(flow.inSum[u], flow.outSum[u])
            let barH = total * plan.scale
            let barD = rectPath(x: n.x, y: n.y, w: barWidth, h: barH)

            let touchingBandFocused = hasFocus && (
                graph.inEdges[u].contains { !st.items[plan.edges[$0].itemIndex].dim }
                    || graph.outEdges[u].contains { !st.items[plan.edges[$0].itemIndex].dim }
            )
            let dim = hasFocus && uItem.dim && !touchingBandFocused
            let nodeActive = uItem.active || touchingBandFocused

            ms[edgeCount + u] = FlowScene.MarkState(
                on: uItem.visible && barH > 0,
                dim: dim,
                d: barD,
                text: "",
                x: 0, y: 0,
                tone: uItem.tone?.rawValue,
                active: nodeActive
            )

            let text = nodeLabelText(label: uItem.label, val: total, unitSuffix: plan.unitSuffix)
            ms[edgeCount + nodeCount + u] = FlowScene.MarkState(
                on: uItem.visible,
                dim: dim,
                d: "",
                text: text,
                x: n.labelX,
                y: n.labelY,
                tone: uItem.tone?.rawValue,
                active: nodeActive
            )

            let w = FlowText.width(text, size: labelSize, medium: true)
            let x1 = n.anchor == "middle" ? n.labelX - w / 2 : (n.anchor == "end" ? n.labelX - w : n.labelX)
            extent.minX = min(extent.minX, x1, n.x)
            extent.maxX = max(extent.maxX, x1 + w, n.x + barWidth)
            extent.minY = min(extent.minY, n.labelY - labelLineHeight / 2, n.y)
            extent.maxY = max(extent.maxY, n.labelY + labelLineHeight / 2, n.y + barH)

            if let ti = tagMarkIdx[u] {
                let tagY = n.labelY + tagHeight
                ms[ti] = FlowScene.MarkState(
                    on: uItem.visible && !uItem.tag.isEmpty,
                    dim: dim,
                    d: "",
                    text: uItem.tag,
                    x: n.labelX,
                    y: tagY,
                    tone: uItem.tone?.rawValue,
                    active: uItem.active
                )
                if !uItem.tag.isEmpty {
                    let tw = FlowText.width(uItem.tag, size: tagSize, medium: false)
                    let tx1 = n.anchor == "middle" ? n.labelX - tw / 2 : (n.anchor == "end" ? n.labelX - tw : n.labelX)
                    extent.minX = min(extent.minX, tx1)
                    extent.maxX = max(extent.maxX, tx1 + tw)
                    extent.maxY = max(extent.maxY, tagY + tagHeight / 2)
                }
            }
        }
    }

    static func nodeLabelText(label: String, val: Double, unitSuffix: String) -> String {
        "\(label) \(FlowSyntax.formatNumber(val))\(unitSuffix)"
    }

    static func resolveVerticalOverlap(_ ys: inout [Double], heights: [Double]) {
        guard ys.count >= 2 else { return }
        for _ in 0..<(ys.count * 2) {
            var moved = false
            for i in 0..<(ys.count - 1) {
                let minGap = (heights[i] + heights[i + 1]) / 2 + 2
                let overlap = minGap - (ys[i + 1] - ys[i])
                if overlap > 0.1 {
                    ys[i] -= overlap / 2
                    ys[i + 1] += overlap / 2
                    moved = true
                }
            }
            if !moved { break }
        }
    }

    /// Always emits the same SVG command structure (`M (C H)* C V (C H)* C Z`)
    /// determined solely by column span so `flowPlayer` morphs smoothly between steps.
    static func bandPath(xs: [Double], ys: [Double], h: Double) -> String {
        let m = xs.count - 1
        var d = "M\(FlowScene.n(xs[0] + barWidth)),\(FlowScene.n(ys[0]))"
        for k in 0..<m {
            let x1 = xs[k] + barWidth
            let x2 = xs[k + 1]
            let mx = (x1 + x2) / 2
            d += "C\(FlowScene.n(mx)),\(FlowScene.n(ys[k])) \(FlowScene.n(mx)),\(FlowScene.n(ys[k + 1])) \(FlowScene.n(x2)),\(FlowScene.n(ys[k + 1]))"
            if k + 1 < m {
                d += "H\(FlowScene.n(x2 + barWidth))"
            }
        }
        d += "V\(FlowScene.n(ys[m] + h))"
        for k in (0..<m).reversed() {
            let x1 = xs[k] + barWidth
            let x2 = xs[k + 1]
            let mx = (x1 + x2) / 2
            if k + 1 < m {
                d += "H\(FlowScene.n(x2))"
            }
            d += "C\(FlowScene.n(mx)),\(FlowScene.n(ys[k + 1] + h)) \(FlowScene.n(mx)),\(FlowScene.n(ys[k] + h)) \(FlowScene.n(x1)),\(FlowScene.n(ys[k] + h))"
        }
        d += "Z"
        return d
    }

    /// Always emits the same SVG command structure (`M H V H Z`) so bars morph smoothly between steps.
    static func rectPath(x: Double, y: Double, w: Double, h: Double) -> String {
        "M\(FlowScene.n(x)),\(FlowScene.n(y))H\(FlowScene.n(x + w))V\(FlowScene.n(y + h))H\(FlowScene.n(x))Z"
    }
}


private extension Array where Element: Hashable {
    func uniqued() -> [Element] {
        var seen = Set<Element>()
        return filter { seen.insert($0).inserted }
    }
}
