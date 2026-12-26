import Foundation

/// Layout for `flow sankey`. The passes live in two more files: FlowSankeyPlace.swift
/// (ordering, positions, band order, label clearance) and FlowSankeyScene.swift (label
/// placement and scene emission). This file holds the entry point, the graph, columns,
/// skipping slots and label measurement.
enum FlowSankeyLayout {
    static let barWidth = 8.0
    static let labelSize = 14.0
    static let tagSize = 12.0
    static let tagHeight = 15.0
    static let labelLineHeight = 17.0
    static let labelGap = 8.0
    static let labelBarPad = 5.0
    /// Room a column keeps past an inner label, so the next bar is clearly farther than the label's own.
    static let labelRoomPad = 9.0
    static let edgeNodeGap = 16.0
    static let innerNodeGap = 18.0
    static let dummySlotGap = 10.0
    static let margin = 18.0
    static let sweeps = 6
    static let innerLabelPasses = 8
    static let labelClearPad = 4.0

    enum LabelSide { case above, below }

    struct Graph {
        var nodeCount: Int
        var edgeCount: Int
        var nodeItemIdx: [Int]
        var edgeSrc: [Int]
        var edgeDst: [Int]
        var inEdges: [[Int]]
        var outEdges: [[Int]]
    }

    struct PeakData {
        var edgePeak: [Double]
        var nodePeak: [Double]
        var nodeHasTag: [Bool]
    }

    /// Expanded graph where skipping edges get one dummy slot per intermediate column,
    /// so every segment connects strictly adjacent columns `c` and `c + 1`.
    struct SlotGraph {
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

    struct NodeLayout {
        var id: String
        var itemIndex: Int
        var col: Int
        var x: Double
        var y: Double
        var peakH: Double
        var labelX: Double = 0
        var anchor: String = "start"
        var hasTag: Bool = false
        var inner: Bool = false
        var labelSide: LabelSide = .above
        var labelHeight: Double = 0
    }

    struct LabelInfo {
        var widths: [Double]
        var tagWidths: [Double]
        var maxWidths: [Double]
        var heights: [Double]
    }

    /// Everything the emission pass reads. Positions are fixed across steps.
    struct Plan {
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
    struct StepFlow {
        var edgeVisible: [Bool]
        var edgeVal: [Double]
        var inSum: [Double]
        var outSum: [Double]
        var hasVisibleIn: [Bool]
    }

    /// Bounds of everything drawn, across all steps.
    struct Extent {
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

        // Each inner label sits directly above or below its bar, a few points away. Where a band
        // crosses the label on its side, the label switches to the other side if that one is
        // clear. If neither side is clear, it stays on its side and may lie over a band.
        var sides = defaultLabelSides(slotGraph: slotGraph, columns: columns, posInCol: posInCol)
        var switched = Array(repeating: false, count: slotGraph.slotCount)
        var extraAbove = Array(repeating: 0.0, count: slotGraph.slotCount)
        var placed = placeNodes(
            nodeIDs: nodeIDs, graph: graph, slotGraph: slotGraph, columns: columns,
            posInCol: posInCol, peaks: peaks, labels: labels, sides: sides, extraAbove: extraAbove
        )
        let stepValues = states.map { edgeValues(graph: graph, edges: edges, st: $0) }
        let barHeights = nodeBarHeights(graph: graph, stepValues: stepValues, scale: placed.scale)
        let reaches = labelReaches(slotGraph: slotGraph, colXs: placed.colXs, labels: labels)
        for _ in 0..<innerLabelPasses {
            let bands = stepBands(slotGraph: slotGraph, placed: placed, stepValues: stepValues, orderedInSegs: orderedInSegs, orderedOutSegs: orderedOutSegs)
            let depths = innerLabelDepths(slotGraph: slotGraph, nodes: placed.nodes, reaches: reaches, bands: bands, barHeights: barHeights)
            var changed = false
            for u in 0..<graph.nodeCount where isInner(u, numCols: slotGraph.numCols, slotGraph: slotGraph) {
                let aboveBlocked = sides[u] == .above
                let blocked = aboveBlocked ? depths[u].above : depths[u].below
                let other = aboveBlocked ? depths[u].below : depths[u].above
                guard blocked > 0 else { continue }
                if other == 0 && !switched[u] {
                    sides[u] = aboveBlocked ? .below : .above
                    switched[u] = true
                } else if aboveBlocked {
                    // Room above the bar moves the bar, and its band ends, down, which lifts the band off the label.
                    extraAbove[u] += blocked
                } else {
                    continue
                }
                changed = true
            }
            guard changed else { break }
            placed = placeNodes(
                nodeIDs: nodeIDs, graph: graph, slotGraph: slotGraph, columns: columns,
                posInCol: posInCol, peaks: peaks, labels: labels, sides: sides, extraAbove: extraAbove
            )
        }

        var nodes = placed.nodes
        placeLabels(slotGraph: slotGraph, labels: labels, nodes: &nodes)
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

    static func makeGraph(doc: FlowItemDoc, nodeIDs: [String], edges: [FlowSankey.Edge]) -> Graph {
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
    static func assignColumns(graph: Graph) -> (col: [Int], numCols: Int) {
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

    static func measurePeaks(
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
    static func expandSkippingSlots(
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
    // MARK: - Label measurement

    static func measureLabels(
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
    static func edgeValues(graph: Graph, edges: [FlowSankey.Edge], st: FlowItemState) -> [Double] {
        (0..<graph.edgeCount).map { ei in
            let u = graph.edgeSrc[ei], v = graph.edgeDst[ei]
            let eItem = st.items[edges[ei].itemIndex]
            let vis = eItem.visible && st.items[graph.nodeItemIdx[u]].visible && st.items[graph.nodeItemIdx[v]].visible
            return vis ? max(0, eItem.numbers.first ?? 0) : 0
        }
    }

    /// Height of every real node's bar in each step: the larger of its in and out sums.
    static func nodeBarHeights(graph: Graph, stepValues: [[Double]], scale: Double) -> [[Double]] {
        stepValues.map { vals in
            var inSum = Array(repeating: 0.0, count: graph.nodeCount)
            var outSum = inSum
            for ei in 0..<graph.edgeCount {
                inSum[graph.edgeDst[ei]] += vals[ei]
                outSum[graph.edgeSrc[ei]] += vals[ei]
            }
            return (0..<graph.nodeCount).map { max(inSum[$0], outSum[$0]) * scale }
        }
    }

    /// Where every segment sits in one step: its top at each end, and its thickness.
    struct StepBands {
        var startY: [Double]
        var endY: [Double]
        var thickness: [Double]
    }

    /// A segment that can reach an inner label's x range, with the curve parameters at the range's edges.
    /// Columns do not move between passes, so these are computed once.
    struct LabelReach {
        var seg: Int
        var tLo: Double
        var tHi: Double
    }
}
