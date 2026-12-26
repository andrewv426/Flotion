import Foundation

/// A Sankey diagram: band thickness means amount on one fixed scale across all steps.
///
///     flow sankey
///     unit MW
///     Coal -> Plant = 60
///     Gas -> Plant = 40
///     Plant -> Power = 38
///     Plant -> Heat = 62
///     mark Power: accent
public let flowSankeyForm = FlowForm(
    name: "flow sankey",
    use: "amounts flowing between stages where band thickness equals value",
    example: "flow sankey; Coal -> Plant = 60; Gas -> Plant = 40; Plant -> Power = 38",
    guide: """
        flow sankey
        unit <text>                 optional unit shown after every total
        a -> b = <number>           a band (0 or more); arrows create nodes on first use
        a -> b, c = 5               fan-out or chain (a -> b -> c = 5); the number applies to each arrow
        id: Longer label            give a node a label (before or after its first arrow)
        mark id: accent|good|warn|bad|muted|none   colors node and bands into it (or out if none in)
        mark a -> b: accent         colors one band (focus, hide, show also accept a -> b)
        step "Title": caption       optional steps; set a -> b = <number>, set id: Label, hide, show
        Limits: 40 nodes, 100 arrows. No cycles, self-arrows, or duplicate a -> b arrows (sum them).

        Example:
        flow sankey
        unit MW
        Coal -> Plant = 60
        Gas -> Plant = 40
        Plant -> Power = 38
        Plant -> Heat = 62
        mark Power: accent
        """,
    scene: { body in
        FlowSankey.build(body)
    },
    summary: { scene in
        [
            "nodes": scene.marks.filter { $0.role == .dot }.count,
            "bands": scene.marks.filter { $0.role == .band }.count,
        ]
    }
)

private enum FlowSankey {
    static let maxNodes = 40
    static let maxEdges = 100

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

    struct Edge {
        var id: String // "\(from)->\(to)"
        var from: String
        var to: String
        var itemIndex: Int
        var line: Int
        var enter: Int
    }

    static func build(_ body: FlowBody) -> (scene: FlowScene?, issues: [FlowIssue]) {
        var headerIssues: [FlowIssue] = []
        if !body.args.isEmpty {
            headerIssues.append(FlowIssue(line: body.headerLine, message: "`flow sankey` takes no extra words after the header, got `\(body.args)`"))
        }

        var nodeIDs: [String] = []
        var nodeSet = Set<String>()
        var labeledAt: [String: Int] = [:]
        var edges: [Edge] = []
        var edgeAt: [String: Int] = [:] // "\(from)->\(to)" -> index in edges

        func addEdge(from: String, to: String, value: Double, line: Int, step: Int, doc: inout FlowItemDoc) {
            FlowArrowItems.registerNode(
                id: from, label: nil, line: line, step: step, maxNodes: maxNodes,
                doc: &doc, nodeIDs: &nodeIDs, nodeSet: &nodeSet, labeledAt: &labeledAt, isExplicitDeclaration: false
            )
            FlowArrowItems.registerNode(
                id: to, label: nil, line: line, step: step, maxNodes: maxNodes,
                doc: &doc, nodeIDs: &nodeIDs, nodeSet: &nodeSet, labeledAt: &labeledAt, isExplicitDeclaration: false
            )

            if from == to {
                doc.fail(line, "`\(from) -> \(to)` cannot point at itself")
                return
            }
            if value < 0 {
                doc.fail(line, "band `\(from) -> \(to)` cannot be negative (\(FlowSyntax.formatNumber(value)))")
                return
            }
            let key = "\(from)->\(to)"
            if let existing = edgeAt[key] {
                let earlierLine = edges[existing].line
                doc.fail(line, "`\(from) -> \(to)` is already declared on line \(earlierLine); add the amounts up into one arrow")
                return
            }
            if edges.count >= maxEdges {
                doc.fail(line, "`flow sankey` can have at most \(maxEdges) arrows")
                return
            }
            let item = FlowItem(id: key, label: "\(from) -> \(to)", numbers: [value], enter: step, line: line)
            if let itemIndex = doc.addItem(item, maxItems: maxNodes + maxEdges) {
                edgeAt[key] = edges.count
                edges.append(Edge(id: key, from: from, to: to, itemIndex: itemIndex, line: line, enter: step))
            }
        }

        let doc = FlowItems.parse(
            body,
            maxItems: maxNodes + maxEdges,
            allowNumbers: true,
            allowGroups: false,
            handlesSend: true,
            handlesUnit: true,
            readLine: { line, step, doc in
                let s = line.text
                let word = FlowSyntax.leadingWord(s)
                let rest = word.isEmpty ? s : s.dropFirst(word.count).trimmingCharacters(in: .whitespaces)

                if word == "send", !rest.hasPrefix(":"), !rest.hasPrefix("=") {
                    doc.issues.append(FlowArrowItems.sendUnsupportedIssue(line: line.number, formName: "flow sankey"))
                    return true
                }
                if word == "group", !rest.hasPrefix(":"), !rest.hasPrefix("=") {
                    doc.fail(line.number, "groups are not used in `flow sankey`")
                    return true
                }
                if s == "}" {
                    doc.fail(line.number, "groups are not used in `flow sankey`")
                    return true
                }

                let unquoted = stripQuoted(s)
                if unquoted.contains("->") || FlowSyntax.hasInvalidArrow(unquoted) {
                    var body = s
                    if let block = FlowSyntax.attributeBlock(body) {
                        doc.fail(line.number, "unexpected attributes `{\(block.inner)}`")
                        body = block.rest
                    }
                    if let colon = FlowSyntax.splitFirst(body, on: ":") {
                        doc.fail(line.number, "put node labels on their own line (`id: Label`) and band values after `=` (`a -> b = 5`)")
                        body = colon.head
                    }
                    guard let eq = FlowSyntax.splitFirst(body, on: "=") else {
                        doc.fail(line.number, "every Sankey arrow needs an amount: write `a -> b = 10`")
                        // Still parse endpoints to report quoted names or bad ids together.
                        let parsed = FlowArrowItems.parseArrows(body, line: line.number, example: "Coal -> Plant = 60")
                        doc.issues.append(contentsOf: parsed.issues)
                        return true
                    }
                    let amountResult = FlowSyntax.parseNumber(eq.tail)
                    let parsed = FlowArrowItems.parseArrows(eq.head, line: line.number, example: "Coal -> Plant = 60")
                    doc.issues.append(contentsOf: parsed.issues)
                    let value: Double
                    switch amountResult {
                    case .value(let v):
                        value = v
                    case .invalid(let msg):
                        doc.fail(line.number, msg)
                        return true
                    }
                    for pair in parsed.pairs {
                        addEdge(from: pair.from, to: pair.to, value: value, line: line.number, step: step, doc: &doc)
                    }
                    return true
                }

                // Node label declaration (`id: Label` or bare `id`).
                var body = s
                if let block = FlowSyntax.attributeBlock(body) {
                    doc.fail(line.number, "unexpected attributes `{\(block.inner)}`")
                    body = block.rest
                }
                if let colon = FlowSyntax.splitFirst(body, on: ":") {
                    let head = colon.head
                    guard FlowSyntax.isID(head) else {
                        doc.fail(line.number, "cannot read this line. Write `Coal -> Plant = 60` or `id: Label`")
                        return true
                    }
                    if FlowArrowItems.reservedWords.contains(head) {
                        doc.fail(line.number, "`\(head)` is a reserved word and cannot be a node id")
                        return true
                    }
                    if let eq = FlowSyntax.splitFirst(colon.tail, on: "=") {
                        doc.fail(line.number, "numbers belong on arrows (`a -> b = \(eq.tail)`), not on nodes")
                        return true
                    }
                    let label = FlowSyntax.unquote(colon.tail)
                    if label.isEmpty {
                        doc.fail(line.number, "write a label after `:`, such as `\(head): Longer label`")
                        return true
                    }
                    FlowArrowItems.registerNode(
                        id: head, label: label, line: line.number, step: step, maxNodes: maxNodes,
                        doc: &doc, nodeIDs: &nodeIDs, nodeSet: &nodeSet, labeledAt: &labeledAt, isExplicitDeclaration: true
                    )
                    return true
                }
                if let eq = FlowSyntax.splitFirst(body, on: "="), FlowSyntax.isID(eq.head) {
                    doc.fail(line.number, "numbers belong on arrows (`a -> b = \(eq.tail)`), not on nodes")
                    return true
                }
                if FlowSyntax.isID(body), !FlowArrowItems.reservedWords.contains(body) {
                    FlowArrowItems.registerNode(
                        id: body, label: nil, line: line.number, step: step, maxNodes: maxNodes,
                        doc: &doc, nodeIDs: &nodeIDs, nodeSet: &nodeSet, labeledAt: &labeledAt, isExplicitDeclaration: true
                    )
                    return true
                }
                return false
            },
            resolveTarget: { token, line, _ in
                if token.contains("->") || FlowSyntax.hasInvalidArrow(token) {
                    guard let pair = FlowSyntax.pair(token) else {
                        return ([], [FlowIssue(line: line, message: "write a band target as `a -> b`")])
                    }
                    let key = "\(pair.0)->\(pair.1)"
                    if edgeAt[key] != nil {
                        return ([key], [])
                    }
                    let edgeLabels = edges.map { "\($0.from) -> \($0.to)" }
                    let guess = FlowSyntax.closest("\(pair.0) -> \(pair.1)", in: edgeLabels)
                    return ([], [FlowIssue(line: line, message: "unknown band `\(pair.0) -> \(pair.1)`" + FlowSyntax.didYouMean(guess))])
                }
                if nodeSet.contains(token) {
                    return ([token], [])
                }
                let guess = FlowSyntax.closest(token, in: nodeIDs)
                return ([], [FlowIssue(line: line, message: "unknown node `\(token)`" + FlowSyntax.didYouMean(guess))])
            },
            validateNumbers: { id, nums, line, _ in
                guard id.contains("->") else {
                    return [FlowIssue(line: line, message: "only arrows take numbers in `flow sankey`; write `set a -> b = 50`")]
                }
                if nums.count != 1 {
                    return [FlowIssue(line: line, message: "a band takes one number")]
                }
                if nums[0] < 0 {
                    return [FlowIssue(line: line, message: "band amount cannot be negative (\(FlowSyntax.formatNumber(nums[0])))")]
                }
                return []
            },
            finish: { doc in
                guard !edges.isEmpty else {
                    if doc.issues.isEmpty {
                        doc.fail(body.headerLine > 0 ? body.headerLine : 1, "`flow sankey` needs at least one arrow, write `Coal -> Plant = 60`")
                    }
                    return
                }
                // Reject setting a label on a band target.
                for step in doc.steps {
                    for op in step.ops {
                        switch op {
                        case .setLabel(let id, _) where id.contains("->"),
                             .setBoth(let id, _, _) where id.contains("->"):
                            doc.fail(step.line, "bands do not have labels in `flow sankey`; write `set a -> b = 50`")
                        default: break
                        }
                    }
                }
                // Check for cycles with Kahn's algorithm.
                let nodeIndex = Dictionary(uniqueKeysWithValues: nodeIDs.enumerated().map { ($1, $0) })
                let n = nodeIDs.count
                var inDeg = Array(repeating: 0, count: n)
                var adj = Array(repeating: [Int](), count: n)
                for e in edges {
                    guard let u = nodeIndex[e.from], let v = nodeIndex[e.to] else { continue }
                    adj[u].append(v)
                    inDeg[v] += 1
                }
                var queue = (0..<n).filter { inDeg[$0] == 0 }
                var qi = 0
                while qi < queue.count {
                    let u = queue[qi]
                    qi += 1
                    for v in adj[u] {
                        inDeg[v] -= 1
                        if inDeg[v] == 0 { queue.append(v) }
                    }
                }
                if queue.count < n {
                    let remaining = Set((0..<n).filter { inDeg[$0] > 0 })
                    let cycleEdge = edges.first { e in
                        if let u = nodeIndex[e.from], let v = nodeIndex[e.to] {
                            return remaining.contains(u) && remaining.contains(v)
                        }
                        return false
                    }
                    let line = cycleEdge?.line ?? (body.headerLine > 0 ? body.headerLine : 1)
                    if let ce = cycleEdge {
                        doc.fail(line, "`\(ce.from) -> \(ce.to)` is part of a cycle; `flow sankey` cannot have cycles")
                    } else {
                        doc.fail(line, "`flow sankey` cannot have cycles")
                    }
                }
            }
        )

        let allIssues = headerIssues + doc.issues
        guard allIssues.isEmpty, !edges.isEmpty else {
            return (nil, allIssues)
        }

        let scene = layout(doc: doc, nodeIDs: nodeIDs, edges: edges)
        return (scene, [])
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

    private static func layout(doc: FlowItemDoc, nodeIDs: [String], edges: [Edge]) -> FlowScene {
        let states = doc.states()
        let unitSuffix = doc.unit.map { " \($0)" } ?? ""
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

        // Longest-path columns from sources; align sinks to the rightmost column.
        var inDeg = inEdges.map(\.count)
        var col = Array(repeating: 0, count: nodeCount)
        var queue = (0..<nodeCount).filter { inDeg[$0] == 0 }
        var qi = 0
        while qi < queue.count {
            let u = queue[qi]
            qi += 1
            for ei in outEdges[u] {
                let v = edgeDst[ei]
                col[v] = max(col[v], col[u] + 1)
                inDeg[v] -= 1
                if inDeg[v] == 0 { queue.append(v) }
            }
        }
        let maxCol = col.max() ?? 0
        if maxCol >= 1 {
            for u in 0..<nodeCount where outEdges[u].isEmpty && !inEdges[u].isEmpty {
                col[u] = maxCol
            }
        }
        let numCols = maxCol + 1

        // Peak values across every step for fixed scale and slot heights.
        var edgePeak = Array(repeating: 0.0, count: edgeCount)
        var nodePeak = Array(repeating: 0.0, count: nodeCount)
        var nodeHasTag = Array(repeating: false, count: nodeCount)

        for st in states {
            var inSum = Array(repeating: 0.0, count: nodeCount)
            var outSum = Array(repeating: 0.0, count: nodeCount)
            for u in 0..<nodeCount where !st.items[nodeItemIdx[u]].tag.isEmpty {
                nodeHasTag[u] = true
            }
            for ei in 0..<edgeCount {
                let u = edgeSrc[ei], v = edgeDst[ei]
                let eItem = st.items[edges[ei].itemIndex]
                guard eItem.visible, st.items[nodeItemIdx[u]].visible, st.items[nodeItemIdx[v]].visible else { continue }
                let val = max(0, eItem.numbers.first ?? 0)
                edgePeak[ei] = max(edgePeak[ei], val)
                outSum[u] += val
                inSum[v] += val
            }
            for u in 0..<nodeCount {
                nodePeak[u] = max(nodePeak[u], max(inSum[u], outSum[u]))
            }
        }

        // Order nodes in each column to reduce crossings via deterministic weighted barycenter sweeps.
        var columns = Array(repeating: [Int](), count: numCols)
        for u in 0..<nodeCount { columns[col[u]].append(u) }
        var posInCol = Array(repeating: 0, count: nodeCount)
        func syncPositions(_ cols: [[Int]]) {
            for c in cols {
                for (i, u) in c.enumerated() { posInCol[u] = i }
            }
        }
        func weightedCrossings(_ cols: [[Int]]) -> Double {
            syncPositions(cols)
            var total = 0.0
            for i in 0..<edgeCount {
                for j in (i + 1)..<edgeCount {
                    let ui = edgeSrc[i], vi = edgeDst[i]
                    let uj = edgeSrc[j], vj = edgeDst[j]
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
            // Forward pass
            for c in 1..<numCols {
                syncPositions(columns)
                let current = columns[c]
                columns[c] = current.sorted { a, b in
                    let ka = barycenter(a, edges: inEdges[a], other: edgeSrc, weights: edgePeak, pos: posInCol, cols: columns, col: col)
                    let kb = barycenter(b, edges: inEdges[b], other: edgeSrc, weights: edgePeak, pos: posInCol, cols: columns, col: col)
                    if ka != kb { return ka < kb }
                    return posInCol[a] < posInCol[b]
                }
            }
            let fwdScore = weightedCrossings(columns)
            if fwdScore < bestScore { bestScore = fwdScore; bestColumns = columns }

            // Backward pass
            if numCols >= 2 {
                for c in (0..<(numCols - 1)).reversed() {
                    syncPositions(columns)
                    let current = columns[c]
                    columns[c] = current.sorted { a, b in
                        let ka = barycenter(a, edges: outEdges[a], other: edgeDst, weights: edgePeak, pos: posInCol, cols: columns, col: col)
                        let kb = barycenter(b, edges: outEdges[b], other: edgeDst, weights: edgePeak, pos: posInCol, cols: columns, col: col)
                        if ka != kb { return ka < kb }
                        return posInCol[a] < posInCol[b]
                    }
                }
                let bwdScore = weightedCrossings(columns)
                if bwdScore < bestScore { bestScore = bwdScore; bestColumns = columns }
            }
        }
        columns = bestColumns
        syncPositions(columns)

        // Fixed scale across all steps and columns.
        let colPeaks = columns.map { $0.reduce(0.0) { $0 + nodePeak[$1] } }
        let maxColSum = colPeaks.max() ?? 0
        let maxNodesInCol = columns.map(\.count).max() ?? 1
        let targetFlowH = max(160.0, min(320.0, 120.0 + Double(maxNodesInCol) * 24.0))
        let scale = maxColSum > 0 ? targetFlowH / maxColSum : 1.0

        // Horizontal spacing for columns.
        let colGap: Double
        if numCols <= 2 { colGap = 200 }
        else if numCols == 3 { colGap = 152 }
        else if numCols == 4 { colGap = 132 }
        else { colGap = max(84, 520.0 / Double(numCols - 1)) }

        let colXs = (0..<numCols).map { Double($0) * colGap }

        // Vertical placement centered at y = 0 for each column.
        var nodes: [NodeLayout] = (0..<nodeCount).map { u in
            NodeLayout(
                id: nodeIDs[u],
                itemIndex: nodeItemIdx[u],
                col: col[u],
                order: posInCol[u],
                peakVal: nodePeak[u],
                x: colXs[col[u]],
                y: 0,
                peakH: nodePeak[u] * scale,
                hasTag: nodeHasTag[u]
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

        // Sort bands at each node's ends by the other endpoint's actual vertical center so
        // bands skipping a column never cross unnecessarily.
        func nodeCenterY(_ u: Int) -> Double { nodes[u].y + nodes[u].peakH / 2 }
        for u in 0..<nodeCount {
            outEdges[u].sort { a, b in
                let ya = nodeCenterY(edgeDst[a]), yb = nodeCenterY(edgeDst[b])
                if ya != yb { return ya < yb }
                if col[edgeDst[a]] != col[edgeDst[b]] { return col[edgeDst[a]] < col[edgeDst[b]] }
                return a < b
            }
            inEdges[u].sort { a, b in
                let ya = nodeCenterY(edgeSrc[a]), yb = nodeCenterY(edgeSrc[b])
                if ya != yb { return ya < yb }
                if col[edgeSrc[a]] != col[edgeSrc[b]] { return col[edgeSrc[a]] < col[edgeSrc[b]] }
                return a < b
            }
        }

        // Precompute peak label text per node to pick clean non-overlapping anchors once.
        func nodeLabelText(u: Int, label: String, val: Double) -> String {
            "\(label) \(FlowSyntax.formatNumber(val))\(unitSuffix)"
        }
        let peakLabelTexts: [String] = (0..<nodeCount).map { u in
            let widestLabel = states.map { $0.items[nodeItemIdx[u]].label }.max(by: { $0.count < $1.count }) ?? doc.items[nodeItemIdx[u]].label
            return nodeLabelText(u: u, label: widestLabel, val: nodePeak[u])
        }
        let peakLabelWidths = peakLabelTexts.map { FlowText.width($0, size: labelSize, medium: true) }
        let peakTagWidths: [Double] = (0..<nodeCount).map { u in
            states.map { FlowText.width($0.items[nodeItemIdx[u]].tag, size: tagSize, medium: false) }.max() ?? 0
        }
        let peakMaxWidths = (0..<nodeCount).map { max(peakLabelWidths[$0], peakTagWidths[$0]) }

        // Assign fixed label positions per node.
        var placedBoxes: [(x1: Double, y1: Double, x2: Double, y2: Double)] = []
        // First place outer columns (left of first column, right of last column) with vertical collision nudge.
        for c in [0, numCols - 1].uniqued() {
            let sideIsLeft = (c == 0)
            var ys: [Double] = columns[c].map { u in
                let h = nodes[u].peakH
                return nodes[u].y + h / 2
            }
            let heights: [Double] = columns[c].map { u in
                nodes[u].hasTag ? labelLineHeight + tagHeight + 2 : labelLineHeight + 2
            }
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
        var peakOutCursor = Array(repeating: 0.0, count: nodeCount)
        var peakInCursor = Array(repeating: 0.0, count: nodeCount)
        for u in 0..<nodeCount {
            peakOutCursor[u] = nodes[u].y
            peakInCursor[u] = nodes[u].y
        }
        for u in 0..<nodeCount {
            for ei in outEdges[u] {
                let v = edgeDst[ei]
                let h = edgePeak[ei] * scale
                let y1a = peakOutCursor[u]
                let y2a = peakInCursor[v]
                peakBandPolys.append((nodes[u].x + barWidth, y1a, y1a + h, nodes[v].x, y2a, y2a + h))
                peakOutCursor[u] += h
                peakInCursor[v] += h
            }
        }

        // Place inner column labels where they avoid bars, bands, and other labels.
        for c in 1..<(numCols - 1) {
            for u in columns[c] {
                let n = nodes[u]
                let w = peakMaxWidths[u]
                let h = labelLineHeight + (n.hasTag ? tagHeight : 0)
                let extraUp = n.hasTag ? tagHeight : 0
                let candidates: [LabelCandidate] = [
                    // Above bar centered
                    LabelCandidate(x: n.x + barWidth / 2, y: n.y - 10 - extraUp, anchor: "middle", penalty: 0),
                    // Below bar centered
                    LabelCandidate(x: n.x + barWidth / 2, y: n.y + n.peakH + 12, anchor: "middle", penalty: 2),
                    // Right of bar
                    LabelCandidate(x: n.x + barWidth + labelGap, y: n.y + n.peakH / 2 - extraUp / 2, anchor: "start", penalty: 4),
                    // Left of bar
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
                    // Heavy penalty for overlapping any already placed label.
                    for b in placedBoxes {
                        let ox = max(0, min(x2, b.x2) - max(x1, b.x1) + 4)
                        let oy = max(0, min(y2, b.y2) - max(y1, b.y1) + 2)
                        cost += ox * oy * 10
                    }
                    // Heavy penalty for overlapping any node bar.
                    for other in nodes where other.peakH > 0 {
                        let ox = max(0, min(x2, other.x + barWidth) - max(x1, other.x) + 3)
                        let oy = max(0, min(y2, other.y + other.peakH) - max(y1, other.y) + 2)
                        cost += ox * oy * 8
                    }
                    // Moderate penalty for sitting over bands (sample left, middle, right across the label box).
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

        // Compute marks layout:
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

        // Track full bounds covering bars and every step's text.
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
                let u = edgeSrc[ei], v = edgeDst[ei]
                let eItem = st.items[edges[ei].itemIndex]
                let vis = eItem.visible && st.items[nodeItemIdx[u]].visible && st.items[nodeItemIdx[v]].visible
                edgeVisible[ei] = vis
                let val = vis ? max(0, eItem.numbers.first ?? 0) : 0
                edgeVal[ei] = val
                if vis {
                    outSum[u] += val
                    inSum[v] += val
                    hasVisibleIn[v] = true
                }
            }

            // Detect whether any focus filter is active in this step.
            let hasFocus = st.items.contains { $0.dim }

            var outCursor = nodes.map(\.y)
            var inCursor = nodes.map(\.y)
            var bandStartY = Array(repeating: 0.0, count: edgeCount)
            var bandEndY = Array(repeating: 0.0, count: edgeCount)

            for u in 0..<nodeCount {
                for ei in outEdges[u] {
                    bandStartY[ei] = outCursor[u]
                    outCursor[u] += edgeVal[ei] * scale
                }
                for ei in inEdges[u] {
                    bandEndY[ei] = inCursor[u]
                    inCursor[u] += edgeVal[ei] * scale
                }
            }

            // Bands
            for ei in 0..<edgeCount {
                let u = edgeSrc[ei], v = edgeDst[ei]
                let eItem = st.items[edges[ei].itemIndex]
                let uItem = st.items[nodeItemIdx[u]]
                let vItem = st.items[nodeItemIdx[v]]
                let h = edgeVal[ei] * scale
                let x1 = nodes[u].x + barWidth
                let x2 = nodes[v].x
                let y1 = bandStartY[ei]
                let y2 = bandEndY[ei]
                let d = bandPath(x1: x1, y1: y1, x2: x2, y2: y2, h: h)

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

                // Focus dim rule: keep bands into a focused node (or out of a focused source) bright.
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

            // Node bars, labels, and optional tags
            for u in 0..<nodeCount {
                let n = nodes[u]
                let uItem = st.items[n.itemIndex]
                let total = max(inSum[u], outSum[u])
                let barH = total * scale
                let barD = rectPath(x: n.x, y: n.y, w: barWidth, h: barH)

                let touchingBandFocused = hasFocus && (
                    inEdges[u].contains { !st.items[edges[$0].itemIndex].dim }
                        || outEdges[u].contains { !st.items[edges[$0].itemIndex].dim }
                )
                let dim = hasFocus && uItem.dim && !touchingBandFocused
                let nodeActive = uItem.active || touchingBandFocused

                let barIdx = edgeCount + u
                ms[barIdx] = FlowScene.MarkState(
                    on: uItem.visible && barH > 0,
                    dim: dim,
                    d: barD,
                    text: "",
                    x: 0, y: 0,
                    tone: uItem.tone?.rawValue,
                    active: nodeActive
                )

                let text = nodeLabelText(u: u, label: uItem.label, val: total)
                let lblIdx = edgeCount + nodeCount + u
                ms[lblIdx] = FlowScene.MarkState(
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
                let x2 = x1 + w
                minX = min(minX, x1, n.x)
                maxX = max(maxX, x2, n.x + barWidth)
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

    private static func stripQuoted(_ s: String) -> String {
        var out = ""
        var quoted = false
        for c in s {
            if c == "\"" { quoted.toggle(); continue }
            if !quoted { out.append(c) }
        }
        return out
    }
}

private extension Array where Element: Hashable {
    func uniqued() -> [Element] {
        var seen = Set<Element>()
        return filter { seen.insert($0).inserted }
    }
}
