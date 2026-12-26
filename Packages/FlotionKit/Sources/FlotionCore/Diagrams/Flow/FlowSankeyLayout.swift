import Foundation

/// Layout passes for `flow sankey`: columns, dummy slots for skipping bands,
/// crossing-reduced ordering, positions with reserved inner label space,
/// adjacent band ordering, label placement, and morph-compatible band emission.
enum FlowSankeyLayout {
    static let barWidth = 8.0
    static let labelSize = 14.0
    static let tagSize = 12.0
    static let tagHeight = 15.0
    static let labelLineHeight = 17.0
    static let labelGap = 8.0
    static let labelBarPad = 5.0
    static let bandClearPad = 6.0
    static let edgeNodeGap = 16.0
    static let innerNodeGap = 18.0
    static let dummySlotGap = 10.0
    static let margin = 18.0
    static let sweeps = 6
    static let innerLabelPasses = 8
    static let labelClearPad = 4.0

    private enum LabelSide { case above, below }

    private struct Graph {
        var nodeCount: Int
        var edgeCount: Int
        var nodeItemIdx: [Int]
        var edgeSrc: [Int]
        var edgeDst: [Int]
        var inEdges: [[Int]]
        var outEdges: [[Int]]
    }

    private struct PeakData {
        var edgePeak: [Double]
        var nodePeak: [Double]
        var nodeHasTag: [Bool]
    }

    /// Expanded graph where skipping edges get one dummy slot per intermediate column,
    /// so every segment connects strictly adjacent columns `c` and `c + 1`.
    private struct SlotGraph {
        var realCount: Int
        var slotCount: Int
        var numCols: Int
        var slotCol: [Int]
        var slotPeak: [Double]
        var slotEdge: [Int] // -1 for real nodes, edge index for dummy slots
        var edgeSlots: [[Int]] // [src, dummy..., dst]
        var segSrc: [Int]
        var segDst: [Int]
        var segEdge: [Int]
        var segWeight: [Double]
        var inSegs: [[Int]]
        var outSegs: [[Int]]
    }

    private struct NodeLayout {
        var id: String
        var itemIndex: Int
        var col: Int
        var x: Double
        var y: Double
        var peakH: Double
        var labelX: Double = 0
        var labelY: Double = 0
        var anchor: String = "start"
        var hasTag: Bool = false
        var labelSide: LabelSide = .above
    }

    private struct BandSegment {
        var x1: Double
        var y1a: Double
        var y1b: Double
        var x2: Double
        var y2a: Double
        var y2b: Double
    }

    private struct LabelInfo {
        var widths: [Double]
        var tagWidths: [Double]
        var maxWidths: [Double]
        var heights: [Double]
    }

    /// A reserved rectangle for an inner label, used to keep later labels apart.
    private struct Box {
        var x1: Double
        var y1: Double
        var x2: Double
        var y2: Double
    }

    /// Everything the emission pass reads. Positions are fixed across steps.
    private struct Plan {
        var doc: FlowItemDoc
        var edges: [FlowSankey.Edge]
        var unitSuffix: String
        var graph: Graph
        var slotGraph: SlotGraph
        var nodes: [NodeLayout]
        var slotY: [Double]
        var slotPeakH: [Double]
        var colXs: [Double]
        var scale: Double
        var orderedInSegs: [[Int]]
        var orderedOutSegs: [[Int]]
    }

    /// One step's values: which edges show, how much flows on each, and node sums.
    private struct StepFlow {
        var edgeVisible: [Bool]
        var edgeVal: [Double]
        var inSum: [Double]
        var outSum: [Double]
        var hasVisibleIn: [Bool]
    }

    /// Bounds of everything drawn, across all steps.
    private struct Extent {
        var minX: Double
        var maxX: Double
        var minY: Double
        var maxY: Double
    }

    static func layout(doc: FlowItemDoc, nodeIDs: [String], edges: [FlowSankey.Edge]) -> FlowScene {
        let states = doc.states()
        let unitSuffix = doc.unit.map { " \($0)" } ?? ""
        let graph = makeGraph(doc: doc, nodeIDs: nodeIDs, edges: edges)
        let (col, numCols) = assignColumns(graph: graph)
        let peaks = measurePeaks(graph: graph, edges: edges, states: states)
        let slotGraph = expandSkippingSlots(graph: graph, col: col, numCols: numCols, peaks: peaks)
        let (columns, posInCol) = orderColumns(slotGraph: slotGraph)
        let labels = measureLabels(doc: doc, states: states, unitSuffix: unitSuffix, graph: graph, peaks: peaks)
        let (orderedInSegs, orderedOutSegs) = orderBands(slotGraph: slotGraph, posInCol: posInCol)

        // Each inner label sits directly above or below its bar. Where a band crosses the
        // label on its side, the label switches to the other side if that one is clear;
        // if both are blocked, the space on this side grows and the column is laid out again.
        var sides = defaultLabelSides(slotGraph: slotGraph, columns: columns, posInCol: posInCol)
        var switched = Array(repeating: false, count: slotGraph.slotCount)
        var extraAbove = Array(repeating: 0.0, count: slotGraph.slotCount)
        var extraBelow = Array(repeating: 0.0, count: slotGraph.slotCount)
        var placed = placeNodes(
            nodeIDs: nodeIDs, graph: graph, slotGraph: slotGraph, columns: columns,
            posInCol: posInCol, peaks: peaks, labels: labels, sides: sides,
            extraAbove: extraAbove, extraBelow: extraBelow
        )
        let stepValues = states.map { edgeValues(graph: graph, edges: edges, st: $0) }
        for _ in 0..<innerLabelPasses {
            let stepSegs = stepBandSegments(
                slotGraph: slotGraph, placed: placed, stepValues: stepValues,
                orderedInSegs: orderedInSegs, orderedOutSegs: orderedOutSegs
            )
            let depths = innerLabelDepths(slotGraph: slotGraph, labels: labels, placed: placed, stepSegs: stepSegs)
            var changed = false
            for u in 0..<graph.nodeCount where isInner(u, numCols: slotGraph.numCols, slotGraph: slotGraph) {
                let aboveBlocked = sides[u] == .above
                let blocked = aboveBlocked ? depths[u].above : depths[u].below
                let other = aboveBlocked ? depths[u].below : depths[u].above
                guard blocked > 0 else { continue }
                changed = true
                if other == 0 && !switched[u] {
                    sides[u] = aboveBlocked ? .below : .above
                    switched[u] = true
                } else if aboveBlocked {
                    // Space on the far side moves the bar toward the band's other end, which flattens the band.
                    extraBelow[u] += blocked
                } else {
                    extraAbove[u] += blocked
                }
            }
            guard changed else { break }
            placed = placeNodes(
                nodeIDs: nodeIDs, graph: graph, slotGraph: slotGraph, columns: columns,
                posInCol: posInCol, peaks: peaks, labels: labels, sides: sides,
                extraAbove: extraAbove, extraBelow: extraBelow
            )
        }

        var nodes = placed.nodes
        let finalSegs = stepBandSegments(
            slotGraph: slotGraph, placed: placed, stepValues: stepValues,
            orderedInSegs: orderedInSegs, orderedOutSegs: orderedOutSegs
        )
        let offsets = labelOffsets(slotGraph: slotGraph, labels: labels, placed: placed, stepSegs: finalSegs)
        placeLabels(slotGraph: slotGraph, columns: columns, labels: labels, offsets: offsets, nodes: &nodes)
        let plan = Plan(
            doc: doc,
            edges: edges,
            unitSuffix: unitSuffix,
            graph: graph,
            slotGraph: slotGraph,
            nodes: nodes,
            slotY: placed.slotY,
            slotPeakH: placed.slotPeakH,
            colXs: placed.colXs,
            scale: placed.scale,
            orderedInSegs: orderedInSegs,
            orderedOutSegs: orderedOutSegs
        )
        return buildScene(plan: plan, states: states)
    }

    private static func makeGraph(doc: FlowItemDoc, nodeIDs: [String], edges: [FlowSankey.Edge]) -> Graph {
        let nodeCount = nodeIDs.count
        let edgeCount = edges.count
        let nodeIndex = Dictionary(uniqueKeysWithValues: nodeIDs.enumerated().map { ($1, $0) })
        let nodeItemIdx = nodeIDs.map { doc.itemIndex($0) ?? 0 }

        var inEdges = Array(repeating: [Int](), count: nodeCount)
        var outEdges = Array(repeating: [Int](), count: nodeCount)
        var edgeSrc = Array(repeating: 0, count: edgeCount)
        var edgeDst = Array(repeating: 0, count: edgeCount)
        for (ei, e) in edges.enumerated() {
            let u = nodeIndex[e.from] ?? 0
            let v = nodeIndex[e.to] ?? 0
            edgeSrc[ei] = u
            edgeDst[ei] = v
            outEdges[u].append(ei)
            inEdges[v].append(ei)
        }
        return Graph(
            nodeCount: nodeCount,
            edgeCount: edgeCount,
            nodeItemIdx: nodeItemIdx,
            edgeSrc: edgeSrc,
            edgeDst: edgeDst,
            inEdges: inEdges,
            outEdges: outEdges
        )
    }

    // MARK: - Columns pass

    /// Longest-path columns from sources; align sinks to the rightmost column.
    private static func assignColumns(graph: Graph) -> (col: [Int], numCols: Int) {
        var inDeg = graph.inEdges.map(\.count)
        var col = Array(repeating: 0, count: graph.nodeCount)
        var queue = (0..<graph.nodeCount).filter { inDeg[$0] == 0 }
        var qi = 0
        while qi < queue.count {
            let u = queue[qi]
            qi += 1
            for ei in graph.outEdges[u] {
                let v = graph.edgeDst[ei]
                col[v] = max(col[v], col[u] + 1)
                inDeg[v] -= 1
                if inDeg[v] == 0 { queue.append(v) }
            }
        }
        let maxCol = col.max() ?? 0
        if maxCol >= 1 {
            for u in 0..<graph.nodeCount where graph.outEdges[u].isEmpty && !graph.inEdges[u].isEmpty {
                col[u] = maxCol
            }
        }
        return (col, maxCol + 1)
    }

    private static func measurePeaks(
        graph: Graph,
        edges: [FlowSankey.Edge],
        states: [FlowItemState]
    ) -> PeakData {
        var edgePeak = Array(repeating: 0.0, count: graph.edgeCount)
        var nodePeak = Array(repeating: 0.0, count: graph.nodeCount)
        var nodeHasTag = Array(repeating: false, count: graph.nodeCount)

        for st in states {
            var inSum = Array(repeating: 0.0, count: graph.nodeCount)
            var outSum = Array(repeating: 0.0, count: graph.nodeCount)
            for u in 0..<graph.nodeCount where !st.items[graph.nodeItemIdx[u]].tag.isEmpty {
                nodeHasTag[u] = true
            }
            for ei in 0..<graph.edgeCount {
                let u = graph.edgeSrc[ei], v = graph.edgeDst[ei]
                let eItem = st.items[edges[ei].itemIndex]
                guard eItem.visible, st.items[graph.nodeItemIdx[u]].visible, st.items[graph.nodeItemIdx[v]].visible else { continue }
                let val = max(0, eItem.numbers.first ?? 0)
                edgePeak[ei] = max(edgePeak[ei], val)
                outSum[u] += val
                inSum[v] += val
            }
            for u in 0..<graph.nodeCount {
                nodePeak[u] = max(nodePeak[u], max(inSum[u], outSum[u]))
            }
        }
        return PeakData(edgePeak: edgePeak, nodePeak: nodePeak, nodeHasTag: nodeHasTag)
    }

    /// Reserves a dummy slot in every intermediate column a skipping edge passes through.
    private static func expandSkippingSlots(
        graph: Graph,
        col: [Int],
        numCols: Int,
        peaks: PeakData
    ) -> SlotGraph {
        var slotCol = col
        var slotPeak = peaks.nodePeak
        var slotEdge = Array(repeating: -1, count: graph.nodeCount)
        var edgeSlots: [[Int]] = []
        edgeSlots.reserveCapacity(graph.edgeCount)

        var segSrc: [Int] = []
        var segDst: [Int] = []
        var segEdge: [Int] = []
        var segWeight: [Double] = []

        for ei in 0..<graph.edgeCount {
            let u = graph.edgeSrc[ei], v = graph.edgeDst[ei]
            var chain = [u]
            if col[v] - col[u] > 1 {
                for c in (col[u] + 1)..<col[v] {
                    let dummy = slotCol.count
                    slotCol.append(c)
                    slotPeak.append(peaks.edgePeak[ei])
                    slotEdge.append(ei)
                    chain.append(dummy)
                }
            }
            chain.append(v)
            edgeSlots.append(chain)

            let w = peaks.edgePeak[ei]
            for k in 0..<(chain.count - 1) {
                segSrc.append(chain[k])
                segDst.append(chain[k + 1])
                segEdge.append(ei)
                segWeight.append(w)
            }
        }

        let slotCount = slotCol.count
        var inSegs = Array(repeating: [Int](), count: slotCount)
        var outSegs = Array(repeating: [Int](), count: slotCount)
        for si in 0..<segSrc.count {
            outSegs[segSrc[si]].append(si)
            inSegs[segDst[si]].append(si)
        }

        return SlotGraph(
            realCount: graph.nodeCount,
            slotCount: slotCount,
            numCols: numCols,
            slotCol: slotCol,
            slotPeak: slotPeak,
            slotEdge: slotEdge,
            edgeSlots: edgeSlots,
            segSrc: segSrc,
            segDst: segDst,
            segEdge: segEdge,
            segWeight: segWeight,
            inSegs: inSegs,
            outSegs: outSegs
        )
    }

    // MARK: - Ordering pass

    /// Orders real nodes and dummy slots in each column using weighted barycenter sweeps
    /// and an O(S log S) Fenwick-tree crossing counter across adjacent column pairs.
    private static func orderColumns(slotGraph: SlotGraph) -> (columns: [[Int]], posInCol: [Int]) {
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

    private static func barycenter(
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

    // MARK: - Label measurement

    private static func measureLabels(
        doc: FlowItemDoc,
        states: [FlowItemState],
        unitSuffix: String,
        graph: Graph,
        peaks: PeakData
    ) -> LabelInfo {
        let texts: [String] = (0..<graph.nodeCount).map { u in
            let widestLabel = states.map { $0.items[graph.nodeItemIdx[u]].label }.max(by: { $0.count < $1.count }) ?? doc.items[graph.nodeItemIdx[u]].label
            return nodeLabelText(label: widestLabel, val: peaks.nodePeak[u], unitSuffix: unitSuffix)
        }
        let widths = texts.map { FlowText.width($0, size: labelSize, medium: true) }
        let tagWidths: [Double] = (0..<graph.nodeCount).map { u in
            states.map { FlowText.width($0.items[graph.nodeItemIdx[u]].tag, size: tagSize, medium: false) }.max() ?? 0
        }
        let maxWidths = (0..<graph.nodeCount).map { max(widths[$0], tagWidths[$0]) }
        let heights = (0..<graph.nodeCount).map { labelLineHeight + (peaks.nodeHasTag[$0] ? tagHeight : 0) }
        return LabelInfo(widths: widths, tagWidths: tagWidths, maxWidths: maxWidths, heights: heights)
    }

    // MARK: - Positions pass

    /// Starting side for each label: above in the top half of an inner column, below in the bottom half.
    private static func defaultLabelSides(slotGraph: SlotGraph, columns: [[Int]], posInCol: [Int]) -> [LabelSide] {
        (0..<slotGraph.realCount).map { u in
            let c = slotGraph.slotCol[u]
            guard c > 0 && c < slotGraph.numCols - 1 else { return .above }
            let count = columns[c].count
            if posInCol[u] == 0 { return .above }
            if posInCol[u] == count - 1 { return .below }
            return posInCol[u] * 2 < count ? .above : .below
        }
    }

    private static func placeNodes(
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
    private static func orderBands(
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
    private static func segmentEnds(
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

    // MARK: - Labels pass

    private static func placeLabels(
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

    private static func isInner(_ u: Int, numCols: Int, slotGraph: SlotGraph) -> Bool {
        let c = slotGraph.slotCol[u]
        return c > 0 && c < numCols - 1
    }

    /// Box of an inner label, touching its own side of the bar at `labelBarPad`.
    private static func innerLabelBox(
        _ n: NodeLayout, side: LabelSide, height h: Double, offset: Double = 0
    ) -> (yCenter: Double, y1: Double, y2: Double) {
        if side == .above {
            let y2 = n.y - labelBarPad - offset
            return (y2 - h + labelLineHeight / 2, y2 - h, y2)
        }
        let y1 = n.y + n.peakH + labelBarPad + offset
        return (y1 + labelLineHeight / 2, y1, y1 + h)
    }

    /// Band rectangles for every step, at each step's real thickness.
    private static func stepBandSegments(
        slotGraph: SlotGraph,
        placed: (nodes: [NodeLayout], slotY: [Double], slotPeakH: [Double], colXs: [Double], scale: Double),
        stepValues: [[Double]],
        orderedInSegs: [[Int]],
        orderedOutSegs: [[Int]]
    ) -> [[BandSegment]] {
        stepValues.map { vals in
            bandSegments(
                slotGraph: slotGraph, colXs: placed.colXs, orderedInSegs: orderedInSegs,
                orderedOutSegs: orderedOutSegs, slotY: placed.slotY, slotPeakH: placed.slotPeakH,
                thickness: slotGraph.segEdge.map { vals[$0] * placed.scale }
            )
        }
    }

    /// Largest vertical overlap of inner label `u` with any band, over all steps.
    private static func labelDepth(
        _ u: Int, side: LabelSide, offset: Double, slotGraph: SlotGraph, labels: LabelInfo,
        node n: NodeLayout, stepSegs: [[BandSegment]]
    ) -> Double {
        let lx = n.x + barWidth / 2
        let w = labels.maxWidths[u]
        let x1 = lx - w / 2, x2 = lx + w / 2
        let b = innerLabelBox(n, side: side, height: labels.heights[u], offset: offset)
        var depth = 0.0
        for segs in stepSegs {
            for seg in segs where x2 > seg.x1 && x1 < seg.x2 {
                depth = max(depth, maxBandVerticalOverlap(seg: seg, x1: x1, x2: x2, y1: b.y1, y2: b.y2, pad: labelClearPad))
            }
        }
        return depth
    }

    /// How far each inner label must move straight away from its bar to clear every band,
    /// every bar and every label placed before it. Used only where making room did not clear it.
    private static func labelOffsets(
        slotGraph: SlotGraph,
        labels: LabelInfo,
        placed: (nodes: [NodeLayout], slotY: [Double], slotPeakH: [Double], colXs: [Double], scale: Double),
        stepSegs: [[BandSegment]]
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
                var d = labelDepth(u, side: n.labelSide, offset: off, slotGraph: slotGraph, labels: labels, node: n, stepSegs: stepSegs)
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

    /// Value of every edge in one step; zero when the edge or either end is hidden.
    private static func edgeValues(graph: Graph, edges: [FlowSankey.Edge], st: FlowItemState) -> [Double] {
        (0..<graph.edgeCount).map { ei in
            let u = graph.edgeSrc[ei], v = graph.edgeDst[ei]
            let eItem = st.items[edges[ei].itemIndex]
            let vis = eItem.visible && st.items[graph.nodeItemIdx[u]].visible && st.items[graph.nodeItemIdx[v]].visible
            return vis ? max(0, eItem.numbers.first ?? 0) : 0
        }
    }

    /// For each inner bar, how far a label above and a label below would have to move to clear
    /// every band in every step, measured from the current layout. Zero is clear.
    private static func innerLabelDepths(
        slotGraph: SlotGraph,
        labels: LabelInfo,
        placed: (nodes: [NodeLayout], slotY: [Double], slotPeakH: [Double], colXs: [Double], scale: Double),
        stepSegs: [[BandSegment]]
    ) -> [(above: Double, below: Double)] {
        var depths = Array(repeating: (above: 0.0, below: 0.0), count: slotGraph.slotCount)
        for u in 0..<slotGraph.realCount where isInner(u, numCols: slotGraph.numCols, slotGraph: slotGraph) {
            let n = placed.nodes[u]
            let above = labelDepth(u, side: .above, offset: 0, slotGraph: slotGraph, labels: labels, node: n, stepSegs: stepSegs)
            let below = labelDepth(u, side: .below, offset: 0, slotGraph: slotGraph, labels: labels, node: n, stepSegs: stepSegs)
            depths[u] = (above > 0.1 ? above : 0, below > 0.1 ? below : 0)
        }
        return depths
    }

    /// Band rectangles for the given thickness of every segment, placed by `segmentEnds`.
    private static func bandSegments(
        slotGraph: SlotGraph,
        colXs: [Double],
        orderedInSegs: [[Int]],
        orderedOutSegs: [[Int]],
        slotY: [Double],
        slotPeakH: [Double],
        thickness: [Double]
    ) -> [BandSegment] {
        let ends = segmentEnds(
            slotGraph: slotGraph, slotY: slotY, slotPeakH: slotPeakH,
            orderedOutSegs: orderedOutSegs, orderedInSegs: orderedInSegs, thickness: thickness
        )
        var segs: [BandSegment] = []
        segs.reserveCapacity(slotGraph.segSrc.count)
        for si in 0..<slotGraph.segSrc.count where thickness[si] > 0 {
            let h = thickness[si]
            segs.append(BandSegment(
                x1: colXs[slotGraph.slotCol[slotGraph.segSrc[si]]] + barWidth,
                y1a: ends.startY[si], y1b: ends.startY[si] + h,
                x2: colXs[slotGraph.slotCol[slotGraph.segDst[si]]],
                y2a: ends.endY[si], y2b: ends.endY[si] + h
            ))
        }
        return segs
    }

    /// Vertical overlap between a band and a box over the box's x range.
    /// Along the curve x rises with t and both edges rise or fall with t, so the band's
    /// extent over an x range is bounded by its two end cross-sections. Sampling misses
    /// a steep band that clips a box corner between two samples, so this checks the ends.
    private static func maxBandVerticalOverlap(
        seg: BandSegment,
        x1: Double,
        x2: Double,
        y1: Double,
        y2: Double,
        pad: Double
    ) -> Double {
        let span = seg.x2 - seg.x1
        guard span > 0 else { return 0 }
        let loX = max(seg.x1, x1 - pad)
        let hiX = min(seg.x2, x2 + pad)
        guard hiX >= loX else { return 0 }
        let (tops0, bottoms0) = bandEdges(seg: seg, t: bandParameter(seg: seg, x: loX))
        let (tops1, bottoms1) = bandEdges(seg: seg, t: bandParameter(seg: seg, x: hiX))
        let top = min(tops0, tops1)
        let bottom = max(bottoms0, bottoms1)
        return max(0, min(y2 + pad, bottom) - max(y1 - pad, top))
    }

    /// Top and bottom edge of a band at curve parameter `t`, using the same smoothstep as the path.
    private static func bandEdges(seg: BandSegment, t: Double) -> (top: Double, bottom: Double) {
        let s = t * t * (3 - 2 * t)
        return (seg.y1a + (seg.y2a - seg.y1a) * s, seg.y1b + (seg.y2b - seg.y1b) * s)
    }

    /// Curve parameter where the band is at horizontal position `x` (bisection; x is monotone in t).
    private static func bandParameter(seg: BandSegment, x: Double) -> Double {
        let span = seg.x2 - seg.x1
        var lo = 0.0, hi = 1.0
        for _ in 0..<40 {
            let mid = (lo + hi) / 2
            let sx = seg.x1 + span * (1.5 * mid * (1 - mid) + mid * mid * mid)
            if sx < x { lo = mid } else { hi = mid }
        }
        return (lo + hi) / 2
    }

    // MARK: - Scene emission pass

    private static func buildScene(plan: Plan, states: [FlowItemState]) -> FlowScene {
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
    private static func makeMarks(_ plan: Plan) -> (marks: [FlowScene.Mark], tagMarkIdx: [Int: Int]) {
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

    private static func stepFlow(plan: Plan, st: FlowItemState) -> StepFlow {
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

    private static func emitBands(plan: Plan, flow: StepFlow, st: FlowItemState, ms: inout [FlowScene.MarkState]) {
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

    private static func emitNodes(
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

    private static func nodeLabelText(label: String, val: Double, unitSuffix: String) -> String {
        "\(label) \(FlowSyntax.formatNumber(val))\(unitSuffix)"
    }

    private static func resolveVerticalOverlap(_ ys: inout [Double], heights: [Double]) {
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
    private static func bandPath(xs: [Double], ys: [Double], h: Double) -> String {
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
    private static func rectPath(x: Double, y: Double, w: Double, h: Double) -> String {
        "M\(FlowScene.n(x)),\(FlowScene.n(y))H\(FlowScene.n(x + w))V\(FlowScene.n(y + h))H\(FlowScene.n(x))Z"
    }
}

private extension Array where Element: Hashable {
    func uniqued() -> [Element] {
        var seen = Set<Element>()
        return filter { seen.insert($0).inserted }
    }
}
