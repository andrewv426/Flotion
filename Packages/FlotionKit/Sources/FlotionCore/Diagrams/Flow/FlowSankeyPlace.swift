import Foundation

extension FlowSankeyLayout {
    // MARK: - Ordering pass

    /// Orders real nodes and dummy slots in each column using weighted barycenter sweeps
    /// and an O(S log S) Fenwick-tree crossing counter across adjacent column pairs.
    static func orderColumns(slotGraph: SlotGraph) -> (columns: [[Int]], posInCol: [Int]) {
        var columns = Array(repeating: [Int](), count: slotGraph.numCols)
        for s in 0..<slotGraph.slotCount {
            columns[slotGraph.slotCol[s]].append(s)
        }
        var colSegs = Array(repeating: [Int](), count: max(0, slotGraph.numCols - 1))
        for si in 0..<slotGraph.segSrc.count {
            let c = slotGraph.slotCol[slotGraph.segSrc[si]]
            if c < colSegs.count { colSegs[c].append(si) }
        }

        var posInCol = Array(repeating: 0, count: slotGraph.slotCount)
        func syncPositions(_ cols: [[Int]]) {
            for c in cols {
                for (i, s) in c.enumerated() { posInCol[s] = i }
            }
        }

        func weightedCrossings(_ cols: [[Int]]) -> Double {
            syncPositions(cols)
            var total = 0.0
            for c in 0..<colSegs.count {
                let segs = colSegs[c]
                if segs.count <= 1 { continue }
                let m = cols[c + 1].count
                if m <= 1 { continue }
                let sorted = segs.sorted { a, b in
                    let pa = posInCol[slotGraph.segSrc[a]], pb = posInCol[slotGraph.segSrc[b]]
                    if pa != pb { return pa < pb }
                    let da = posInCol[slotGraph.segDst[a]], db = posInCol[slotGraph.segDst[b]]
                    if da != db { return da < db }
                    return a < b
                }
                var bit = Array(repeating: 0.0, count: m + 1)
                var totalWeight = 0.0
                func prefixSum(_ idx: Int) -> Double {
                    var i = idx, s = 0.0
                    while i > 0 { s += bit[i]; i -= i & -i }
                    return s
                }
                func add(_ idx: Int, _ delta: Double) {
                    var i = idx
                    while i <= m { bit[i] += delta; i += i & -i }
                }
                var i = 0
                while i < sorted.count {
                    let srcPos = posInCol[slotGraph.segSrc[sorted[i]]]
                    var j = i
                    while j < sorted.count && posInCol[slotGraph.segSrc[sorted[j]]] == srcPos {
                        let si = sorted[j]
                        let d = posInCol[slotGraph.segDst[si]] + 1
                        let w = max(1.0, slotGraph.segWeight[si])
                        total += w * (totalWeight - prefixSum(d))
                        j += 1
                    }
                    for k in i..<j {
                        let si = sorted[k]
                        let d = posInCol[slotGraph.segDst[si]] + 1
                        let w = max(1.0, slotGraph.segWeight[si])
                        add(d, w)
                        totalWeight += w
                    }
                    i = j
                }
            }
            return total
        }

        var bestColumns = columns
        var bestScore = weightedCrossings(columns)

        for _ in 0..<sweeps {
            for c in 1..<slotGraph.numCols {
                syncPositions(columns)
                let prevCount = Double(max(1, columns[c - 1].count))
                let ownCount = Double(max(1, columns[c].count))
                let keys = columns[c].map { slot in
                    (slot, barycenter(slot, segs: slotGraph.inSegs[slot], other: slotGraph.segSrc, weights: slotGraph.segWeight, pos: posInCol, denom: prevCount, ownDenom: ownCount))
                }
                columns[c] = keys.sorted { a, b in
                    if a.1 != b.1 { return a.1 < b.1 }
                    return posInCol[a.0] < posInCol[b.0]
                }.map(\.0)
            }
            let fwdScore = weightedCrossings(columns)
            if fwdScore < bestScore { bestScore = fwdScore; bestColumns = columns }

            if slotGraph.numCols >= 2 {
                for c in (0..<(slotGraph.numCols - 1)).reversed() {
                    syncPositions(columns)
                    let nextCount = Double(max(1, columns[c + 1].count))
                    let ownCount = Double(max(1, columns[c].count))
                    let keys = columns[c].map { slot in
                        (slot, barycenter(slot, segs: slotGraph.outSegs[slot], other: slotGraph.segDst, weights: slotGraph.segWeight, pos: posInCol, denom: nextCount, ownDenom: ownCount))
                    }
                    columns[c] = keys.sorted { a, b in
                        if a.1 != b.1 { return a.1 < b.1 }
                        return posInCol[a.0] < posInCol[b.0]
                    }.map(\.0)
                }
                let bwdScore = weightedCrossings(columns)
                if bwdScore < bestScore { bestScore = bwdScore; bestColumns = columns }
            }
        }
        syncPositions(bestColumns)
        return (bestColumns, posInCol)
    }
    static func barycenter(
        _ slot: Int,
        segs: [Int],
        other: [Int],
        weights: [Double],
        pos: [Int],
        denom: Double,
        ownDenom: Double
    ) -> Double {
        var weighted = 0.0
        var total = 0.0
        for si in segs {
            let v = other[si]
            let w = max(0.001, weights[si])
            weighted += (Double(pos[v]) + 0.5) / denom * w
            total += w
        }
        guard total > 0 else {
            return (Double(pos[slot]) + 0.5) / ownDenom
        }
        return weighted / total
    }
    // MARK: - Positions pass

    /// Starting side for each label: above in the top half of an inner column, below in the bottom half.
    static func defaultLabelSides(slotGraph: SlotGraph, columns: [[Int]], posInCol: [Int]) -> [LabelSide] {
        (0..<slotGraph.realCount).map { u in
            let c = slotGraph.slotCol[u]
            guard c > 0 && c < slotGraph.numCols - 1 else { return .above }
            let count = columns[c].count
            if posInCol[u] == 0 { return .above }
            if posInCol[u] == count - 1 { return .below }
            return posInCol[u] * 2 < count ? .above : .below
        }
    }

    static func placeNodes(
        nodeIDs: [String],
        graph: Graph,
        slotGraph: SlotGraph,
        columns: [[Int]],
        posInCol: [Int],
        peaks: PeakData,
        labels: LabelInfo,
        sides: [LabelSide],
        extraAbove: [Double],
        extraBelow: [Double]
    ) -> (nodes: [NodeLayout], slotY: [Double], slotPeakH: [Double], colXs: [Double], scale: Double) {
        let colPeaks = columns.map { $0.reduce(0.0) { $0 + slotGraph.slotPeak[$1] } }
        let maxColSum = colPeaks.max() ?? 0
        let maxRealInCol = columns.map { col in col.filter { $0 < slotGraph.realCount }.count }.max() ?? 1
        let targetFlowH = max(160.0, min(320.0, 120.0 + Double(maxRealInCol) * 24.0))
        let scale = maxColSum > 0 ? targetFlowH / maxColSum : 1.0

        let numCols = slotGraph.numCols
        let colGap: Double
        if numCols <= 2 { colGap = 200 }
        else if numCols == 3 { colGap = 160 }
        else if numCols == 4 { colGap = 140 }
        else { colGap = max(100, 560.0 / Double(numCols - 1)) }
        let colXs = (0..<numCols).map { Double($0) * colGap }

        let slotPeakH = slotGraph.slotPeak.map { $0 * scale }

        var nodes: [NodeLayout] = (0..<graph.nodeCount).map { u in
            let c = slotGraph.slotCol[u]
            return NodeLayout(
                id: nodeIDs[u],
                itemIndex: graph.nodeItemIdx[u],
                col: c,
                x: colXs[c],
                y: 0,
                peakH: slotPeakH[u],
                hasTag: peaks.nodeHasTag[u],
                labelSide: sides[u]
            )
        }

        var slotY = Array(repeating: 0.0, count: slotGraph.slotCount)
        for c in 0..<numCols {
            let list = columns[c]
            let isOuter = c == 0 || c == numCols - 1
            var topRes = list.map { _ in 0.0 }
            var botRes = list.map { _ in 0.0 }
            if !isOuter {
                for (i, s) in list.enumerated() where s < slotGraph.realCount {
                    let reserve = labels.heights[s] + labelBarPad + bandClearPad
                    topRes[i] = extraAbove[s] + (nodes[s].labelSide == .above ? reserve : 0)
                    botRes[i] = extraBelow[s] + (nodes[s].labelSide == .below ? reserve : 0)
                }
            }
            func gap(_ i: Int) -> Double {
                let prev = list[i - 1], s = list[i]
                if isOuter { return edgeNodeGap }
                if prev >= slotGraph.realCount && s >= slotGraph.realCount { return dummySlotGap }
                return innerNodeGap
            }
            // The first slot's top reserve and the last slot's bottom reserve sit outside the stack.
            var totalH = topRes[0] + botRes[list.count - 1]
            for (i, s) in list.enumerated() {
                if i > 0 { totalH += max(gap(i), botRes[i - 1] + topRes[i]) }
                totalH += slotPeakH[s]
            }
            var cy = -totalH / 2 + topRes[0]
            for (i, s) in list.enumerated() {
                if i > 0 { cy += max(gap(i), botRes[i - 1] + topRes[i]) }
                slotY[s] = cy
                if s < slotGraph.realCount { nodes[s].y = cy }
                cy += slotPeakH[s]
            }
        }
        return (nodes, slotY, slotPeakH, colXs, scale)
    }

    // MARK: - Band ordering pass

    /// Orders bands at every slot by the adjacent slot's vertical order so bands
    /// leaving the same bar never cross each other unless forced by later columns.
    static func orderBands(
        slotGraph: SlotGraph,
        posInCol: [Int]
    ) -> (inSegs: [[Int]], outSegs: [[Int]]) {
        var inSegs = slotGraph.inSegs
        var outSegs = slotGraph.outSegs
        for s in 0..<slotGraph.slotCount {
            outSegs[s].sort { a, b in
                let pa = posInCol[slotGraph.segDst[a]], pb = posInCol[slotGraph.segDst[b]]
                if pa != pb { return pa < pb }
                return slotGraph.segEdge[a] < slotGraph.segEdge[b]
            }
            inSegs[s].sort { a, b in
                let pa = posInCol[slotGraph.segSrc[a]], pb = posInCol[slotGraph.segSrc[b]]
                if pa != pb { return pa < pb }
                return slotGraph.segEdge[a] < slotGraph.segEdge[b]
            }
        }
        return (inSegs, outSegs)
    }

    /// Top of every segment's band at its source and at its target. Bands leaving a slot
    /// stack in `orderedOutSegs` order and bands entering it in `orderedInSegs` order.
    /// Placement and emission both use these positions, so they agree.
    static func segmentEnds(
        slotGraph: SlotGraph,
        slotY: [Double],
        slotPeakH: [Double],
        orderedOutSegs: [[Int]],
        orderedInSegs: [[Int]],
        thickness: [Double]
    ) -> (startY: [Double], endY: [Double]) {
        var startY = Array(repeating: 0.0, count: slotGraph.segSrc.count)
        var endY = startY
        for s in 0..<slotGraph.slotCount {
            if slotGraph.slotEdge[s] >= 0 {
                // A dummy slot carries one band, centered in the slot as the emitted path is.
                for si in orderedOutSegs[s] {
                    startY[si] = slotY[s] + (slotPeakH[s] - thickness[si]) / 2
                }
                for si in orderedInSegs[s] {
                    endY[si] = slotY[s] + (slotPeakH[s] - thickness[si]) / 2
                }
                continue
            }
            var cursor = slotY[s]
            for si in orderedOutSegs[s] {
                startY[si] = cursor
                cursor += thickness[si]
            }
            cursor = slotY[s]
            for si in orderedInSegs[s] {
                endY[si] = cursor
                cursor += thickness[si]
            }
        }
        return (startY, endY)
    }
    static func stepBands(
        slotGraph: SlotGraph,
        placed: (nodes: [NodeLayout], slotY: [Double], slotPeakH: [Double], colXs: [Double], scale: Double),
        stepValues: [[Double]],
        orderedInSegs: [[Int]],
        orderedOutSegs: [[Int]]
    ) -> [StepBands] {
        stepValues.map { vals in
            let thickness = slotGraph.segEdge.map { vals[$0] * placed.scale }
            let ends = segmentEnds(
                slotGraph: slotGraph, slotY: placed.slotY, slotPeakH: placed.slotPeakH,
                orderedOutSegs: orderedOutSegs, orderedInSegs: orderedInSegs, thickness: thickness
            )
            return StepBands(startY: ends.startY, endY: ends.endY, thickness: thickness)
        }
    }

    static func labelReaches(slotGraph: SlotGraph, colXs: [Double], labels: LabelInfo) -> [[LabelReach]] {
        (0..<slotGraph.realCount).map { u in
            guard isInner(u, numCols: slotGraph.numCols, slotGraph: slotGraph) else { return [] }
            let lx = colXs[slotGraph.slotCol[u]] + barWidth / 2
            let w = labels.maxWidths[u]
            let x1 = lx - w / 2, x2 = lx + w / 2
            var reaches: [LabelReach] = []
            for si in 0..<slotGraph.segSrc.count {
                let sx1 = colXs[slotGraph.slotCol[slotGraph.segSrc[si]]] + barWidth
                let sx2 = colXs[slotGraph.slotCol[slotGraph.segDst[si]]]
                guard sx2 > sx1 else { continue }
                let loX = max(sx1, x1 - labelClearPad), hiX = min(sx2, x2 + labelClearPad)
                guard hiX >= loX else { continue }
                reaches.append(LabelReach(
                    seg: si,
                    tLo: bandParameter(x1: sx1, x2: sx2, x: loX),
                    tHi: bandParameter(x1: sx1, x2: sx2, x: hiX)
                ))
            }
            return reaches
        }
    }

    /// Deepest overlap of inner label `u`'s box with any band, over all steps.
    /// Along a band x rises with t and both edges rise or fall with t, so the band's extent
    /// over a label's x range is bounded by its two end cross-sections. Sampling misses a
    /// steep band that clips a box corner between two samples, so this checks the ends.
    static func labelDepth(
        _ u: Int,
        side: LabelSide,
        offset: Double,
        labels: LabelInfo,
        node n: NodeLayout,
        reaches: [[LabelReach]],
        bands: [StepBands]
    ) -> Double {
        let b = innerLabelBox(n, side: side, height: labels.heights[u], offset: offset)
        var depth = 0.0
        for st in bands {
            for r in reaches[u] {
                let h = st.thickness[r.seg]
                guard h > 0 else { continue }
                let (top0, bottom0) = bandEdges(y1a: st.startY[r.seg], y1b: st.startY[r.seg] + h, y2a: st.endY[r.seg], y2b: st.endY[r.seg] + h, t: r.tLo)
                let (top1, bottom1) = bandEdges(y1a: st.startY[r.seg], y1b: st.startY[r.seg] + h, y2a: st.endY[r.seg], y2b: st.endY[r.seg] + h, t: r.tHi)
                let overlap = min(b.y2 + labelClearPad, max(bottom0, bottom1)) - max(b.y1 - labelClearPad, min(top0, top1))
                depth = max(depth, overlap)
            }
        }
        return depth
    }

    /// How far each inner label must move straight away from its bar to clear every band,
    /// every bar and every label placed before it. Used only where making room did not clear it.
    static func labelOffsets(
        slotGraph: SlotGraph,
        labels: LabelInfo,
        placed: (nodes: [NodeLayout], slotY: [Double], slotPeakH: [Double], colXs: [Double], scale: Double),
        reaches: [[LabelReach]],
        bands: [StepBands]
    ) -> [Double] {
        var offsets = Array(repeating: 0.0, count: slotGraph.slotCount)
        var boxes: [Box] = []
        for s in 0..<slotGraph.slotCount where placed.slotPeakH[s] > 0 {
            let x = placed.colXs[slotGraph.slotCol[s]]
            boxes.append(Box(x1: x, y1: placed.slotY[s], x2: x + barWidth, y2: placed.slotY[s] + placed.slotPeakH[s]))
        }
        for u in 0..<slotGraph.realCount where isInner(u, numCols: slotGraph.numCols, slotGraph: slotGraph) {
            let n = placed.nodes[u]
            let lx = n.x + barWidth / 2
            let w = labels.maxWidths[u]
            let x1 = lx - w / 2, x2 = lx + w / 2
            var off = 0.0
            for _ in 0..<20 {
                var d = labelDepth(u, side: n.labelSide, offset: off, labels: labels, node: n, reaches: reaches, bands: bands)
                let b = innerLabelBox(n, side: n.labelSide, height: labels.heights[u], offset: off)
                for o in boxes where x2 + labelClearPad > o.x1 && x1 - labelClearPad < o.x2 {
                    d = max(d, min(b.y2 + labelClearPad, o.y2) - max(b.y1 - labelClearPad, o.y1))
                }
                guard d > 0.1 else { break }
                off += d
            }
            offsets[u] = off
            let b = innerLabelBox(n, side: n.labelSide, height: labels.heights[u], offset: off)
            boxes.append(Box(x1: x1, y1: b.y1, x2: x2, y2: b.y2))
        }
        return offsets
    }

    /// For each inner bar, how far a label above and a label below would have to move to clear
    /// every band in every step, measured from the current layout. Zero is clear.
    static func innerLabelDepths(
        slotGraph: SlotGraph,
        labels: LabelInfo,
        nodes: [NodeLayout],
        reaches: [[LabelReach]],
        bands: [StepBands]
    ) -> [(above: Double, below: Double)] {
        var depths = Array(repeating: (above: 0.0, below: 0.0), count: slotGraph.slotCount)
        for u in 0..<slotGraph.realCount where isInner(u, numCols: slotGraph.numCols, slotGraph: slotGraph) {
            let above = labelDepth(u, side: .above, offset: 0, labels: labels, node: nodes[u], reaches: reaches, bands: bands)
            let below = labelDepth(u, side: .below, offset: 0, labels: labels, node: nodes[u], reaches: reaches, bands: bands)
            depths[u] = (above > 0.1 ? above : 0, below > 0.1 ? below : 0)
        }
        return depths
    }

    /// Top and bottom edge of a band at curve parameter `t`, using the same smoothstep as the path.
    static func bandEdges(y1a: Double, y1b: Double, y2a: Double, y2b: Double, t: Double) -> (top: Double, bottom: Double) {
        let s = t * t * (3 - 2 * t)
        return (y1a + (y2a - y1a) * s, y1b + (y2b - y1b) * s)
    }

    /// Curve parameter where a band from x1 to x2 is at horizontal position `x` (bisection; x is monotone in t).
    static func bandParameter(x1: Double, x2: Double, x: Double) -> Double {
        let span = x2 - x1
        var lo = 0.0, hi = 1.0
        for _ in 0..<40 {
            let mid = (lo + hi) / 2
            let sx = x1 + span * (1.5 * mid * (1 - mid) + mid * mid * mid)
            if sx < x { lo = mid } else { hi = mid }
        }
        return (lo + hi) / 2
    }
}
