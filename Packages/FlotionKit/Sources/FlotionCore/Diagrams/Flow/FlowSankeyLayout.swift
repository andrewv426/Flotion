import Foundation

/// Layout passes for `flow sankey`: columns, ordering, positions, bands, and labels.
enum FlowSankeyLayout {
    static let barWidth = 8.0
    static let labelSize = 14.0
    static let tagSize = 12.0
    static let tagHeight = 15.0
    static let labelLineHeight = 17.0
    static let labelGap = 8.0
    static let edgeNodeGap = 16.0
    static let innerNodeGap = 32.0
    static let margin = 18.0
    static let sweeps = 6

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

    private struct NodeLayout {
        var id: String
        var itemIndex: Int
        var col: Int
        var order: Int
        var peakVal: Double
        var x: Double
        var y: Double
        var peakH: Double
        var labelX: Double = 0
        var labelY: Double = 0
        var anchor: String = "start"
        var hasTag: Bool = false
    }

    private struct LabelCandidate {
        var x: Double
        var y: Double
        var anchor: String
        var penalty: Double
    }

    static func layout(doc: FlowItemDoc, nodeIDs: [String], edges: [FlowSankey.Edge]) -> FlowScene {
        let states = doc.states()
        let unitSuffix = doc.unit.map { " \($0)" } ?? ""
        let graph = makeGraph(doc: doc, nodeIDs: nodeIDs, edges: edges)
        let (col, numCols) = assignColumns(graph: graph)
        let peaks = measurePeaks(graph: graph, edges: edges, states: states)
        let (columns, posInCol) = orderColumns(graph: graph, col: col, numCols: numCols, edgePeak: peaks.edgePeak)
        var (nodes, colXs, scale, maxColTotalH) = placeNodes(
            nodeIDs: nodeIDs,
            graph: graph,
            col: col,
            numCols: numCols,
            columns: columns,
            posInCol: posInCol,
            peaks: peaks
        )
        let (orderedIn, orderedOut) = orderBands(graph: graph, col: col, nodes: nodes)
        placeLabels(
            doc: doc,
            states: states,
            unitSuffix: unitSuffix,
            graph: graph,
            numCols: numCols,
            columns: columns,
            peaks: peaks,
            scale: scale,
            orderedOut: orderedOut,
            nodes: &nodes
        )
        return buildBandsAndSteps(
            doc: doc,
            edges: edges,
            states: states,
            unitSuffix: unitSuffix,
            graph: graph,
            nodes: nodes,
            colXs: colXs,
            scale: scale,
            maxColTotalH: maxColTotalH,
            orderedIn: orderedIn,
            orderedOut: orderedOut
        )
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

    // MARK: - Ordering pass

    /// Orders nodes in each column to reduce crossings via deterministic weighted barycenter sweeps.
    private static func orderColumns(
        graph: Graph,
        col: [Int],
        numCols: Int,
        edgePeak: [Double]
    ) -> (columns: [[Int]], posInCol: [Int]) {
        var columns = Array(repeating: [Int](), count: numCols)
        for u in 0..<graph.nodeCount { columns[col[u]].append(u) }
        var posInCol = Array(repeating: 0, count: graph.nodeCount)

        func syncPositions(_ cols: [[Int]]) {
            for c in cols {
                for (i, u) in c.enumerated() { posInCol[u] = i }
            }
        }
        func weightedCrossings(_ cols: [[Int]]) -> Double {
            syncPositions(cols)
            var total = 0.0
            for i in 0..<graph.edgeCount {
                for j in (i + 1)..<graph.edgeCount {
                    let ui = graph.edgeSrc[i], vi = graph.edgeDst[i]
                    let uj = graph.edgeSrc[j], vj = graph.edgeDst[j]
                    if col[ui] == col[uj], col[vi] == col[vj] {
                        let d1 = posInCol[ui] - posInCol[uj]
                        let d2 = posInCol[vi] - posInCol[vj]
                        if d1 * d2 < 0 {
                            total += max(1.0, edgePeak[i] * edgePeak[j])
                        }
                    } else if col[ui] < col[vj], col[uj] < col[vi] {
                        let s1 = Double(posInCol[ui]) / Double(max(1, cols[col[ui]].count))
                        let s2 = Double(posInCol[uj]) / Double(max(1, cols[col[uj]].count))
                        let t1 = Double(posInCol[vi]) / Double(max(1, cols[col[vi]].count))
                        let t2 = Double(posInCol[vj]) / Double(max(1, cols[col[vj]].count))
                        if (s1 - s2) * (t1 - t2) < 0 {
                            total += max(0.5, edgePeak[i] * edgePeak[j] * 0.5)
                        }
                    }
                }
            }
            return total
        }

        var bestColumns = columns
        var bestScore = weightedCrossings(columns)

        for _ in 0..<sweeps {
            for c in 1..<numCols {
                syncPositions(columns)
                let current = columns[c]
                columns[c] = current.sorted { a, b in
                    let ka = barycenter(a, edges: graph.inEdges[a], other: graph.edgeSrc, weights: edgePeak, pos: posInCol, cols: columns, col: col)
                    let kb = barycenter(b, edges: graph.inEdges[b], other: graph.edgeSrc, weights: edgePeak, pos: posInCol, cols: columns, col: col)
                    if ka != kb { return ka < kb }
                    return posInCol[a] < posInCol[b]
                }
            }
            let fwdScore = weightedCrossings(columns)
            if fwdScore < bestScore { bestScore = fwdScore; bestColumns = columns }

            if numCols >= 2 {
                for c in (0..<(numCols - 1)).reversed() {
                    syncPositions(columns)
                    let current = columns[c]
                    columns[c] = current.sorted { a, b in
                        let ka = barycenter(a, edges: graph.outEdges[a], other: graph.edgeDst, weights: edgePeak, pos: posInCol, cols: columns, col: col)
                        let kb = barycenter(b, edges: graph.outEdges[b], other: graph.edgeDst, weights: edgePeak, pos: posInCol, cols: columns, col: col)
                        if ka != kb { return ka < kb }
                        return posInCol[a] < posInCol[b]
                    }
                }
                let bwdScore = weightedCrossings(columns)
                if bwdScore < bestScore { bestScore = bwdScore; bestColumns = columns }
            }
        }
        syncPositions(bestColumns)
        return (bestColumns, posInCol)
    }

    private static func barycenter(
        _ u: Int,
        edges: [Int],
        other: [Int],
        weights: [Double],
        pos: [Int],
        cols: [[Int]],
        col: [Int]
    ) -> Double {
        var weighted = 0.0
        var total = 0.0
        for ei in edges {
            let v = other[ei]
            let w = max(0.001, weights[ei])
            let denom = Double(max(1, cols[col[v]].count))
            weighted += (Double(pos[v]) + 0.5) / denom * w
            total += w
        }
        guard total > 0 else {
            let denom = Double(max(1, cols[col[u]].count))
            return (Double(pos[u]) + 0.5) / denom
        }
        return weighted / total
    }

    // MARK: - Positions pass

    private static func placeNodes(
        nodeIDs: [String],
        graph: Graph,
        col: [Int],
        numCols: Int,
        columns: [[Int]],
        posInCol: [Int],
        peaks: PeakData
    ) -> (nodes: [NodeLayout], colXs: [Double], scale: Double, maxColTotalH: Double) {
        let colPeaks = columns.map { $0.reduce(0.0) { $0 + peaks.nodePeak[$1] } }
        let maxColSum = colPeaks.max() ?? 0
        let maxNodesInCol = columns.map(\.count).max() ?? 1
        let targetFlowH = max(160.0, min(320.0, 120.0 + Double(maxNodesInCol) * 24.0))
        let scale = maxColSum > 0 ? targetFlowH / maxColSum : 1.0

        let colGap: Double
        if numCols <= 2 { colGap = 200 }
        else if numCols == 3 { colGap = 152 }
        else if numCols == 4 { colGap = 132 }
        else { colGap = max(84, 520.0 / Double(numCols - 1)) }

        let colXs = (0..<numCols).map { Double($0) * colGap }

        var nodes: [NodeLayout] = (0..<graph.nodeCount).map { u in
            NodeLayout(
                id: nodeIDs[u],
                itemIndex: graph.nodeItemIdx[u],
                col: col[u],
                order: posInCol[u],
                peakVal: peaks.nodePeak[u],
                x: colXs[col[u]],
                y: 0,
                peakH: peaks.nodePeak[u] * scale,
                hasTag: peaks.nodeHasTag[u]
            )
        }
        var maxColTotalH = 0.0
        for c in 0..<numCols {
            let gap = (c == 0 || c == numCols - 1) ? edgeNodeGap : innerNodeGap
            let list = columns[c]
            let totalH = list.reduce(0.0) { $0 + nodes[$1].peakH } + gap * Double(max(0, list.count - 1))
            maxColTotalH = max(maxColTotalH, totalH)
            var cy = -totalH / 2
            for u in list {
                nodes[u].y = cy
                cy += nodes[u].peakH + gap
            }
        }
        return (nodes, colXs, scale, maxColTotalH)
    }

    // MARK: - Band ordering pass

    /// Sort bands at each node's ends by the other endpoint's vertical center so
    /// bands skipping a column never cross unnecessarily.
    private static func orderBands(
        graph: Graph,
        col: [Int],
        nodes: [NodeLayout]
    ) -> (inEdges: [[Int]], outEdges: [[Int]]) {
        func nodeCenterY(_ u: Int) -> Double { nodes[u].y + nodes[u].peakH / 2 }
        var inEdges = graph.inEdges
        var outEdges = graph.outEdges
        for u in 0..<graph.nodeCount {
            outEdges[u].sort { a, b in
                let ya = nodeCenterY(graph.edgeDst[a]), yb = nodeCenterY(graph.edgeDst[b])
                if ya != yb { return ya < yb }
                if col[graph.edgeDst[a]] != col[graph.edgeDst[b]] { return col[graph.edgeDst[a]] < col[graph.edgeDst[b]] }
                return a < b
            }
            inEdges[u].sort { a, b in
                let ya = nodeCenterY(graph.edgeSrc[a]), yb = nodeCenterY(graph.edgeSrc[b])
                if ya != yb { return ya < yb }
                if col[graph.edgeSrc[a]] != col[graph.edgeSrc[b]] { return col[graph.edgeSrc[a]] < col[graph.edgeSrc[b]] }
                return a < b
            }
        }
        return (inEdges, outEdges)
    }

    // MARK: - Labels pass

    private static func placeLabels(
        doc: FlowItemDoc,
        states: [FlowItemState],
        unitSuffix: String,
        graph: Graph,
        numCols: Int,
        columns: [[Int]],
        peaks: PeakData,
        scale: Double,
        orderedOut: [[Int]],
        nodes: inout [NodeLayout]
    ) {
        let peakLabelTexts: [String] = (0..<graph.nodeCount).map { u in
            let widestLabel = states.map { $0.items[graph.nodeItemIdx[u]].label }.max(by: { $0.count < $1.count }) ?? doc.items[graph.nodeItemIdx[u]].label
            return nodeLabelText(label: widestLabel, val: peaks.nodePeak[u], unitSuffix: unitSuffix)
        }
        let peakLabelWidths = peakLabelTexts.map { FlowText.width($0, size: labelSize, medium: true) }
        let peakTagWidths: [Double] = (0..<graph.nodeCount).map { u in
            states.map { FlowText.width($0.items[graph.nodeItemIdx[u]].tag, size: tagSize, medium: false) }.max() ?? 0
        }
        let peakMaxWidths = (0..<graph.nodeCount).map { max(peakLabelWidths[$0], peakTagWidths[$0]) }

        var placedBoxes: [(x1: Double, y1: Double, x2: Double, y2: Double)] = []
        for c in [0, numCols - 1].uniqued() {
            let sideIsLeft = (c == 0)
            var ys: [Double] = columns[c].map { nodes[$0].y + nodes[$0].peakH / 2 }
            let heights: [Double] = columns[c].map { nodes[$0].hasTag ? labelLineHeight + tagHeight + 2 : labelLineHeight + 2 }
            resolveVerticalOverlap(&ys, heights: heights)
            for (idx, u) in columns[c].enumerated() {
                let lx = sideIsLeft ? nodes[u].x - labelGap : nodes[u].x + barWidth + labelGap
                let anchor = sideIsLeft ? "end" : "start"
                let ly = ys[idx] - (nodes[u].hasTag ? tagHeight / 2 : 0)
                nodes[u].labelX = lx
                nodes[u].labelY = ly
                nodes[u].anchor = anchor
                let w = peakMaxWidths[u]
                let x1 = anchor == "end" ? lx - w : lx
                let x2 = anchor == "end" ? lx : lx + w
                let y1 = ly - labelLineHeight / 2
                let y2 = ly + labelLineHeight / 2 + (nodes[u].hasTag ? tagHeight : 0)
                placedBoxes.append((x1, y1, x2, y2))
            }
        }

        // Precompute peak band segments for inner label clearance scoring.
        var peakBandPolys: [(x1: Double, y1a: Double, y1b: Double, x2: Double, y2a: Double, y2b: Double)] = []
        var peakOutCursor = nodes.map(\.y)
        var peakInCursor = nodes.map(\.y)
        for u in 0..<graph.nodeCount {
            for ei in orderedOut[u] {
                let v = graph.edgeDst[ei]
                let h = peaks.edgePeak[ei] * scale
                let y1a = peakOutCursor[u]
                let y2a = peakInCursor[v]
                peakBandPolys.append((nodes[u].x + barWidth, y1a, y1a + h, nodes[v].x, y2a, y2a + h))
                peakOutCursor[u] += h
                peakInCursor[v] += h
            }
        }

        for c in 1..<(numCols - 1) {
            for u in columns[c] {
                let n = nodes[u]
                let w = peakMaxWidths[u]
                let h = labelLineHeight + (n.hasTag ? tagHeight : 0)
                let extraUp = n.hasTag ? tagHeight : 0
                let candidates: [LabelCandidate] = [
                    LabelCandidate(x: n.x + barWidth / 2, y: n.y - 10 - extraUp, anchor: "middle", penalty: 0),
                    LabelCandidate(x: n.x + barWidth / 2, y: n.y + n.peakH + 12, anchor: "middle", penalty: 2),
                    LabelCandidate(x: n.x + barWidth + labelGap, y: n.y + n.peakH / 2 - extraUp / 2, anchor: "start", penalty: 4),
                    LabelCandidate(x: n.x - labelGap, y: n.y + n.peakH / 2 - extraUp / 2, anchor: "end", penalty: 4),
                ]
                var best = candidates[0]
                var bestCost = Double.infinity
                for cand in candidates {
                    let x1 = cand.anchor == "middle" ? cand.x - w / 2 : (cand.anchor == "end" ? cand.x - w : cand.x)
                    let x2 = x1 + w
                    let y1 = cand.y - labelLineHeight / 2
                    let y2 = y1 + h
                    var cost = cand.penalty
                    for b in placedBoxes {
                        let ox = max(0, min(x2, b.x2) - max(x1, b.x1) + 4)
                        let oy = max(0, min(y2, b.y2) - max(y1, b.y1) + 2)
                        cost += ox * oy * 10
                    }
                    for other in nodes where other.peakH > 0 {
                        let ox = max(0, min(x2, other.x + barWidth) - max(x1, other.x) + 3)
                        let oy = max(0, min(y2, other.y + other.peakH) - max(y1, other.y) + 2)
                        cost += ox * oy * 8
                    }
                    for band in peakBandPolys {
                        if x2 <= band.x1 || x1 >= band.x2 { continue }
                        let loX = max(band.x1, x1)
                        let hiX = min(band.x2, x2)
                        var maxBandOverlap = 0.0
                        for f in [0.0, 0.5, 1.0] {
                            let sx = loX + (hiX - loX) * f
                            let t = band.x2 > band.x1 ? (sx - band.x1) / (band.x2 - band.x1) : 0.5
                            let s = t * t * (3 - 2 * t)
                            let by1 = band.y1a + (band.y2a - band.y1a) * s
                            let by2 = band.y1b + (band.y2b - band.y1b) * s
                            maxBandOverlap = max(maxBandOverlap, max(0, min(y2, by2) - max(y1, by1)))
                        }
                        cost += maxBandOverlap * 3.0
                    }
                    if cost < bestCost {
                        bestCost = cost
                        best = cand
                    }
                }
                nodes[u].labelX = best.x
                nodes[u].labelY = best.y
                nodes[u].anchor = best.anchor
                let x1 = best.anchor == "middle" ? best.x - w / 2 : (best.anchor == "end" ? best.x - w : best.x)
                let y1 = best.y - labelLineHeight / 2
                placedBoxes.append((x1, y1, x1 + w, y1 + h))
            }
        }
    }

    // MARK: - Bands and scene emission pass

    private static func buildBandsAndSteps(
        doc: FlowItemDoc,
        edges: [FlowSankey.Edge],
        states: [FlowItemState],
        unitSuffix: String,
        graph: Graph,
        nodes: [NodeLayout],
        colXs: [Double],
        scale: Double,
        maxColTotalH: Double,
        orderedIn: [[Int]],
        orderedOut: [[Int]]
    ) -> FlowScene {
        let nodeCount = graph.nodeCount
        let edgeCount = graph.edgeCount

        // Mark layout:
        //   0..<edgeCount                         : bands (.band, .back)
        //   edgeCount..<edgeCount+nodeCount       : node bars (.dot, .front)
        //   edgeCount+nodeCount..<+nodeCount      : node labels (.title, .front)
        //   optional node tags                    : (.note, .front)
        var marks: [FlowScene.Mark] = []
        for _ in 0..<edgeCount { marks.append(.init(role: .band, layer: .back, anchor: "middle")) }
        for _ in 0..<nodeCount { marks.append(.init(role: .dot, layer: .front, anchor: "middle")) }
        for u in 0..<nodeCount { marks.append(.init(role: .title, layer: .front, anchor: nodes[u].anchor)) }
        var tagMarkIdx: [Int: Int] = [:]
        for u in 0..<nodeCount where nodes[u].hasTag {
            tagMarkIdx[u] = marks.count
            marks.append(.init(role: .note, layer: .front, anchor: nodes[u].anchor))
        }

        var minX = 0.0
        var maxX = (colXs.last ?? 0) + barWidth
        var minY = -maxColTotalH / 2
        var maxY = maxColTotalH / 2

        var steps: [FlowScene.Step] = []
        steps.reserveCapacity(states.count)

        for (stepIdx, st) in states.enumerated() {
            var ms = Array(repeating: FlowScene.MarkState(on: false), count: marks.count)
            var edgeVisible = Array(repeating: false, count: edgeCount)
            var edgeVal = Array(repeating: 0.0, count: edgeCount)
            var inSum = Array(repeating: 0.0, count: nodeCount)
            var outSum = Array(repeating: 0.0, count: nodeCount)
            var hasVisibleIn = Array(repeating: false, count: nodeCount)

            for ei in 0..<edgeCount {
                let u = graph.edgeSrc[ei], v = graph.edgeDst[ei]
                let eItem = st.items[edges[ei].itemIndex]
                let vis = eItem.visible && st.items[graph.nodeItemIdx[u]].visible && st.items[graph.nodeItemIdx[v]].visible
                edgeVisible[ei] = vis
                let val = vis ? max(0, eItem.numbers.first ?? 0) : 0
                edgeVal[ei] = val
                if vis {
                    outSum[u] += val
                    inSum[v] += val
                    hasVisibleIn[v] = true
                }
            }

            let hasFocus = st.items.contains { $0.dim }
            var outCursor = nodes.map(\.y)
            var inCursor = nodes.map(\.y)
            var bandStartY = Array(repeating: 0.0, count: edgeCount)
            var bandEndY = Array(repeating: 0.0, count: edgeCount)
            for u in 0..<nodeCount {
                for ei in orderedOut[u] {
                    bandStartY[ei] = outCursor[u]
                    outCursor[u] += edgeVal[ei] * scale
                }
                for ei in orderedIn[u] {
                    bandEndY[ei] = inCursor[u]
                    inCursor[u] += edgeVal[ei] * scale
                }
            }

            for ei in 0..<edgeCount {
                let u = graph.edgeSrc[ei], v = graph.edgeDst[ei]
                let eItem = st.items[edges[ei].itemIndex]
                let uItem = st.items[graph.nodeItemIdx[u]]
                let vItem = st.items[graph.nodeItemIdx[v]]
                let h = edgeVal[ei] * scale
                let d = bandPath(x1: nodes[u].x + barWidth, y1: bandStartY[ei], x2: nodes[v].x, y2: bandEndY[ei], h: h)

                let neutral = ei % 2 == 0 ? "n2" : "n1"
                let effectiveTone: String
                if let explicit = eItem.tone {
                    effectiveTone = explicit.rawValue
                } else if let targetTone = vItem.tone {
                    effectiveTone = targetTone.rawValue
                } else if !hasVisibleIn[u], let srcTone = uItem.tone {
                    effectiveTone = srcTone.rawValue
                } else {
                    effectiveTone = neutral
                }

                let dim: Bool
                if !hasFocus {
                    dim = false
                } else if !eItem.dim {
                    dim = false
                } else if !vItem.dim || (!hasVisibleIn[u] && !uItem.dim) {
                    dim = false
                } else {
                    dim = true
                }

                let active = eItem.active || vItem.active || (!hasVisibleIn[u] && uItem.active)
                ms[ei] = FlowScene.MarkState(
                    on: edgeVisible[ei] && h > 0,
                    dim: dim,
                    d: d,
                    text: "",
                    x: 0, y: 0,
                    tone: effectiveTone,
                    active: active
                )
            }

            for u in 0..<nodeCount {
                let n = nodes[u]
                let uItem = st.items[n.itemIndex]
                let total = max(inSum[u], outSum[u])
                let barH = total * scale
                let barD = rectPath(x: n.x, y: n.y, w: barWidth, h: barH)

                let touchingBandFocused = hasFocus && (
                    orderedIn[u].contains { !st.items[edges[$0].itemIndex].dim }
                        || orderedOut[u].contains { !st.items[edges[$0].itemIndex].dim }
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

                let text = nodeLabelText(label: uItem.label, val: total, unitSuffix: unitSuffix)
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
                minX = min(minX, x1, n.x)
                maxX = max(maxX, x1 + w, n.x + barWidth)
                minY = min(minY, n.labelY - labelLineHeight / 2, n.y)
                maxY = max(maxY, n.labelY + labelLineHeight / 2, n.y + barH)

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
                        minX = min(minX, tx1)
                        maxX = max(maxX, tx1 + tw)
                        maxY = max(maxY, tagY + tagHeight / 2)
                    }
                }
            }

            steps.append(FlowScene.Step(
                title: stepIdx < doc.steps.count ? doc.steps[stepIdx].title : "",
                caption: stepIdx < doc.steps.count ? doc.steps[stepIdx].caption : "",
                marks: ms
            ))
        }

        let bx = (minX - margin).rounded(.down)
        let by = (minY - margin).rounded(.down)
        let bw = ((maxX + margin) - bx).rounded(.up)
        let bh = ((maxY + margin) - by).rounded(.up)
        let titleWidth = doc.steps.map { FlowText.width($0.title, size: 12, medium: true) }.max() ?? 0

        return FlowScene(
            x: bx, y: by, w: bw, h: bh,
            stepped: !doc.steps.isEmpty,
            titleWidth: titleWidth,
            marks: marks,
            steps: steps
        )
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

    /// Always emits the same SVG command structure (`M C V C Z`) so `flowPlayer` morphs smoothly between steps.
    private static func bandPath(x1: Double, y1: Double, x2: Double, y2: Double, h: Double) -> String {
        let mx = (x1 + x2) / 2
        let y1b = y1 + h
        let y2b = y2 + h
        return "M\(FlowScene.n(x1)),\(FlowScene.n(y1))"
            + "C\(FlowScene.n(mx)),\(FlowScene.n(y1)) \(FlowScene.n(mx)),\(FlowScene.n(y2)) \(FlowScene.n(x2)),\(FlowScene.n(y2))"
            + "V\(FlowScene.n(y2b))"
            + "C\(FlowScene.n(mx)),\(FlowScene.n(y2b)) \(FlowScene.n(mx)),\(FlowScene.n(y1b)) \(FlowScene.n(x1)),\(FlowScene.n(y1b))Z"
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
