import Foundation

/// A mind map: distance from the center means detail.
///
///     flow mind
///     Memory -> Paging, Segments
///     Paging -> TLB, Faults
///     mark Paging: accent
public let flowMindForm = FlowForm(
    name: "flow mind",
    use: "tree of ideas branching left and right from one center node",
    example: "flow mind; Memory -> Paging, Segments; Paging -> TLB, Faults",
    guide: """
        flow mind
        Parent -> Child1, Child2    arrows create nodes on first use (chains a -> b -> c also work)
        id: Longer label            give a node a label (before or after its first arrow)
        mark id: accent|good|warn|bad|muted|none
        focus id, ...               dim all other nodes for this step
        tag id: status              short note under the node label
        step "Title": caption       optional steps; set id: Label, hide id, show id
        Limits: 80 nodes, 8 levels. First node named is the root; one parent per node, no cycles.

        Example:
        flow mind
        Memory -> Paging, Segments
        Memory -> Allocation, Eviction
        Paging -> TLB, Faults
        Segments -> Base, Limit
        Allocation -> Buddy, Lists
        Eviction -> LRU, Clock
        TLB: Translation buffer
        mark Paging: accent
        """,
    scene: { body in
        FlowMind.build(body)
    },
    summary: { scene in
        // Each non-root node owns one branch line mark; total nodes = branches + 1 (when non-empty).
        let branches = scene.marks.filter { $0.role == .line }.count
        return ["nodes": scene.marks.isEmpty ? 0 : branches + 1]
    }
)

private enum FlowMind {
    static let maxNodes = 80
    static let maxLevels = 8 // root is level 0, deepest allowed is level 7
    static let wrapChars = 22
    static let wrapMaxLines = 3

    static let mainSize = 14.0
    static let subSize = 12.0
    static let mainLineHeight = 17.0
    static let subLineHeight = 15.0
    static let tagHeight = 15.0
    static let textPad = 6.0
    /// Between a label and the line that touches it, at both ends. Measured from the text's own width.
    static let lineGap = 8.0
    static let rootGap = 32.0
    static let levelGap = 28.0
    static let siblingGap = 12.0
    static let rootPad = 16.0
    static let margin = 16.0

    struct Edge {
        var parent: String
        var child: String
        var enter: Int
        var line: Int
    }

    private struct ParsedTree {
        var doc: FlowItemDoc
        var nodeIDs: [String]
        var parentOf: [String: String]
        var childrenOf: [String: [String]]
        var edges: [Edge]
        var issues: [FlowIssue]
    }

    static func build(_ body: FlowBody) -> (scene: FlowScene?, issues: [FlowIssue]) {
        let parsed = readDocument(body)
        guard parsed.issues.isEmpty, let root = parsed.nodeIDs.first else {
            return (nil, parsed.issues)
        }
        let scene = layout(
            doc: parsed.doc,
            root: root,
            nodeIDs: parsed.nodeIDs,
            parentOf: parsed.parentOf,
            childrenOf: parsed.childrenOf,
            edges: parsed.edges
        )
        return (scene, [])
    }

    private struct ReaderState {
        var nodeIDs: [String] = []
        var nodeSet = Set<String>()
        var labeledAt: [String: Int] = [:]
        var edges: [Edge] = []
        var parentOf: [String: (parent: String, line: Int)] = [:]
        var childrenOf: [String: [String]] = [:]

        mutating func addEdge(from parent: String, to child: String, line: Int, step: Int, doc: inout FlowItemDoc) {
            FlowArrowItems.registerNode(
                id: parent, label: nil, line: line, step: step, maxNodes: maxNodes,
                doc: &doc, nodeIDs: &nodeIDs, nodeSet: &nodeSet, labeledAt: &labeledAt, isExplicitDeclaration: false
            )
            FlowArrowItems.registerNode(
                id: child, label: nil, line: line, step: step, maxNodes: maxNodes,
                doc: &doc, nodeIDs: &nodeIDs, nodeSet: &nodeSet, labeledAt: &labeledAt, isExplicitDeclaration: false
            )

            if parent == child {
                doc.fail(line, "`\(parent) -> \(child)` creates a cycle")
                return
            }
            // Check whether `child` is already an ancestor of `parent` (bounded walk).
            var cursor: String? = parent
            var steps = 0
            while let current = cursor, steps <= maxNodes + 1 {
                if current == child {
                    doc.fail(line, "`\(parent) -> \(child)` creates a cycle")
                    return
                }
                cursor = parentOf[current]?.parent
                steps += 1
            }
            if let existing = parentOf[child] {
                doc.fail(line, "`\(child)` already has parent `\(existing.parent)` (line \(existing.line)); a mind map node can have only one parent")
                return
            }
            parentOf[child] = (parent, line)
            childrenOf[parent, default: []].append(child)
            edges.append(Edge(parent: parent, child: child, enter: step, line: line))
        }
    }

    private static func readDocument(_ body: FlowBody) -> ParsedTree {
        var headerIssues: [FlowIssue] = []
        if !body.args.isEmpty {
            headerIssues.append(FlowIssue(line: body.headerLine, message: "`flow mind` takes no extra words after the header, got `\(body.args)`"))
        }

        var state = ReaderState()
        let doc = FlowItems.parse(
            body,
            maxItems: maxNodes,
            allowNumbers: false,
            allowGroups: false,
            handlesSend: true,
            handlesUnit: false,
            readLine: { line, step, doc in
                readStatement(line: line, step: step, doc: &doc, state: &state)
            },
            finish: { doc in
                validateTree(body: body, nodeIDs: state.nodeIDs, parentOf: state.parentOf, childrenOf: state.childrenOf, doc: &doc)
            }
        )

        return ParsedTree(
            doc: doc,
            nodeIDs: state.nodeIDs,
            parentOf: Dictionary(uniqueKeysWithValues: state.parentOf.map { ($0.key, $0.value.parent) }),
            childrenOf: state.childrenOf,
            edges: state.edges,
            issues: headerIssues + doc.issues
        )
    }

    private static func readStatement(
        line: FlowLine,
        step: Int,
        doc: inout FlowItemDoc,
        state: inout ReaderState
    ) -> Bool {
        let s = line.text
        let word = FlowSyntax.leadingWord(s)
        let rest = word.isEmpty ? s : s.dropFirst(word.count).trimmingCharacters(in: .whitespaces)

        if word == "send", !rest.hasPrefix(":") {
            doc.issues.append(FlowArrowItems.sendUnsupportedIssue(line: line.number, formName: "flow mind"))
            return true
        }
        if word == "unit", !rest.hasPrefix(":") {
            doc.fail(line.number, "`unit` is not used in `flow mind`")
            return true
        }
        if word == "group", !rest.hasPrefix(":") {
            doc.fail(line.number, "groups are not used in `flow mind`")
            return true
        }
        if s == "}" {
            doc.fail(line.number, "groups are not used in `flow mind`")
            return true
        }

        let unquotedCheck = stripQuoted(s)
        if unquotedCheck.contains("->") || FlowSyntax.hasInvalidArrow(unquotedCheck) {
            var body = s
            if let block = FlowSyntax.attributeBlock(body) {
                doc.fail(line.number, "unexpected attributes `{\(block.inner)}`")
                body = block.rest
            }
            if let colon = FlowSyntax.splitFirst(body, on: ":") {
                doc.fail(line.number, "give labels on their own line (`id: Label`), not on arrows")
                body = colon.head
            }
            let parsed = FlowArrowItems.parseArrows(body, line: line.number, example: "Memory -> Paging, Segments")
            doc.issues.append(contentsOf: parsed.issues)
            for pair in parsed.pairs {
                state.addEdge(from: pair.from, to: pair.to, line: line.number, step: step, doc: &doc)
            }
            return true
        }

        var body = s
        if let block = FlowSyntax.attributeBlock(body) {
            doc.fail(line.number, "unexpected attributes `{\(block.inner)}`")
            body = block.rest
        }
        if let colon = FlowSyntax.splitFirst(body, on: ":") {
            let head = colon.head
            let label = FlowSyntax.unquote(colon.tail)
            guard FlowSyntax.isID(head) else {
                doc.fail(line.number, "cannot read this line. Write `Parent -> Child1, Child2` or `id: Label`")
                return true
            }
            if FlowArrowItems.reservedWords.contains(head) {
                doc.fail(line.number, "`\(head)` is a reserved word and cannot be a node id")
                return true
            }
            if label.isEmpty {
                doc.fail(line.number, "write a label after `:`, such as `\(head): Longer label`")
                return true
            }
            FlowArrowItems.registerNode(
                id: head, label: label, line: line.number, step: step, maxNodes: maxNodes,
                doc: &doc, nodeIDs: &state.nodeIDs, nodeSet: &state.nodeSet, labeledAt: &state.labeledAt, isExplicitDeclaration: true
            )
            return true
        }
        if FlowSyntax.isID(body), !FlowArrowItems.reservedWords.contains(body) {
            FlowArrowItems.registerNode(
                id: body, label: nil, line: line.number, step: step, maxNodes: maxNodes,
                doc: &doc, nodeIDs: &state.nodeIDs, nodeSet: &state.nodeSet, labeledAt: &state.labeledAt, isExplicitDeclaration: true
            )
            return true
        }
        if let eq = FlowSyntax.splitFirst(body, on: "="), FlowSyntax.isID(eq.head) {
            doc.fail(line.number, "`flow mind` nodes do not take numbers. Write `\(eq.head): Label` instead")
            return true
        }
        return false
    }

    private static func validateTree(
        body: FlowBody,
        nodeIDs: [String],
        parentOf: [String: (parent: String, line: Int)],
        childrenOf: [String: [String]],
        doc: inout FlowItemDoc
    ) {
        guard !nodeIDs.isEmpty else {
            if doc.issues.isEmpty {
                doc.fail(body.headerLine > 0 ? body.headerLine : 1, "`flow mind` has no nodes. Write `Topic -> Branch1, Branch2`")
            }
            return
        }
        let root = nodeIDs[0]
        for id in nodeIDs.dropFirst() where parentOf[id] == nil {
            let line = doc.itemIndex(id).map { doc.items[$0].line } ?? 1
            let guess = FlowSyntax.closest(id, in: nodeIDs.filter { $0 != id })
            doc.fail(line, "`\(id)` has no parent, so it would be a second root. Only `\(root)` (the first node) can be the root. Attach it with an arrow, as in `\(root) -> \(id)`" + FlowSyntax.didYouMean(guess))
        }
        // Check depth of every node from root (bounded BFS).
        var depthOf: [String: Int] = [root: 0]
        var queue = [root]
        var qi = 0
        while qi < queue.count {
            let u = queue[qi]
            qi += 1
            let d = depthOf[u] ?? 0
            for v in childrenOf[u] ?? [] where depthOf[v] == nil {
                depthOf[v] = d + 1
                if d + 1 >= maxLevels {
                    let line = parentOf[v]?.line ?? doc.itemIndex(v).map { doc.items[$0].line } ?? 1
                    doc.fail(line, "`\(v)` is at level \(d + 2); `flow mind` supports at most \(maxLevels) levels")
                }
                queue.append(v)
            }
        }
    }

    private struct NodeBox {
        let id: String
        let itemIndex: Int
        let depth: Int
        let side: Int // 0 root, +1 right, -1 left
        let isMain: Bool
        let lineCount: Int
        let hasTag: Bool
        let textW: Double
        let textH: Double
        let pillW: Double
        let pillH: Double
        var anchorX: Double = 0
        var outerX: Double = 0
        var y: Double = 0
        var subtreeH: Double = 0
    }

    private struct MeasuredTree {
        var order: [String]
        var rightBranches: [String]
        var leftBranches: [String]
        var boxes: [String: NodeBox]
        var wrappedLabels: [[String: [String]]]
        var middleAdvances: [[String: Double]]
    }

    private struct MarkSlots {
        var marks: [FlowScene.Mark]
        var lineMarkIndex: [String: Int]
        var textMarkRange: [String: Range<Int>]
        var tagMarkIndex: [String: Int]
    }

    private static func layout(
        doc: FlowItemDoc,
        root: String,
        nodeIDs: [String],
        parentOf: [String: String],
        childrenOf: [String: [String]],
        edges: [Edge]
    ) -> FlowScene {
        let states = doc.states()
        let edgeEnterByChild = Dictionary(uniqueKeysWithValues: edges.map { ($0.child, $0.enter) })
        let itemIndexByID = Dictionary(uniqueKeysWithValues: nodeIDs.compactMap { id in doc.itemIndex(id).map { (id, $0) } })

        var measured = measureNodes(
            root: root,
            childrenOf: childrenOf,
            states: states,
            itemIndexByID: itemIndexByID
        )
        let bounds = placeSubtrees(
            root: root,
            order: measured.order,
            rightBranches: measured.rightBranches,
            leftBranches: measured.leftBranches,
            childrenOf: childrenOf,
            boxes: &measured.boxes
        )
        let slots = buildMarkSlots(order: measured.order, boxes: measured.boxes)
        let steps = buildSteps(
            doc: doc,
            root: root,
            parentOf: parentOf,
            edgeEnterByChild: edgeEnterByChild,
            states: states,
            measured: measured,
            slots: slots
        )

        let bx = (bounds.minX - margin).rounded(.down)
        let by = (bounds.minY - margin).rounded(.down)
        let bw = ((bounds.maxX + margin) - bx).rounded(.up)
        let bh = ((bounds.maxY + margin) - by).rounded(.up)
        let titleWidth = doc.steps.map { FlowText.width($0.title, size: 12, medium: true) }.max() ?? 0

        return FlowScene(
            x: bx, y: by, w: bw, h: bh,
            stepped: !doc.steps.isEmpty,
            titleWidth: titleWidth,
            marks: slots.marks,
            steps: steps
        )
    }

    private static func measureNodes(
        root: String,
        childrenOf: [String: [String]],
        states: [FlowItemState],
        itemIndexByID: [String: Int]
    ) -> MeasuredTree {
        var depthOf: [String: Int] = [root: 0]
        var order: [String] = [root]
        var qi = 0
        while qi < order.count {
            let u = order[qi]
            qi += 1
            let d = depthOf[u] ?? 0
            for v in childrenOf[u] ?? [] where depthOf[v] == nil {
                depthOf[v] = d + 1
                order.append(v)
            }
        }

        // Balance root's direct children between right and left in source order by leaf count.
        var leafCount: [String: Int] = [:]
        for id in order.reversed() {
            let kids = childrenOf[id] ?? []
            leafCount[id] = kids.isEmpty ? 1 : kids.reduce(0) { $0 + (leafCount[$1] ?? 1) }
        }
        let mainBranches = childrenOf[root] ?? []
        let split = splitBranches(mainBranches, leafCount: leafCount)
        let rightBranches = Array(mainBranches[..<split])
        let leftBranches = Array(mainBranches[split...])

        var sideOf: [String: Int] = [root: 0]
        func assignSide(_ id: String, _ side: Int) {
            sideOf[id] = side
            for c in childrenOf[id] ?? [] { assignSide(c, side) }
        }
        for b in rightBranches { assignSide(b, 1) }
        for b in leftBranches { assignSide(b, -1) }

        var maxLineCount: [String: Int] = [:]
        var hasTagMap: [String: Bool] = [:]
        var wrappedLabels: [[String: [String]]] = Array(repeating: [:], count: states.count)
        var middleAdvances: [[String: Double]] = Array(repeating: [:], count: states.count)
        var textWidths: [String: Double] = [:]
        var advanceWidths: [String: Double] = [:]

        for id in order {
            guard let itemIdx = itemIndexByID[id] else { continue }
            let depth = depthOf[id] ?? 0
            let isMain = depth <= 1
            let size = isMain ? mainSize : subSize
            var bestLines = 1
            var maxAdvance = 0.0
            var tagged = false
            for (sIdx, st) in states.enumerated() {
                let item = st.items[itemIdx]
                let lines = wrapLabel(item.label, maxChars: wrapChars, maxLines: wrapMaxLines)
                wrappedLabels[sIdx][id] = lines
                bestLines = max(bestLines, lines.count)
                var widths: [Double] = []
                for l in lines {
                    widths.append(FlowText.advance(l, size: size, medium: isMain))
                }
                maxAdvance = max(maxAdvance, widths.max() ?? 0)
                middleAdvances[sIdx][id] = widths.isEmpty ? 0 : widths[(widths.count - 1) / 2]
                if !item.tag.isEmpty {
                    tagged = true
                    maxAdvance = max(maxAdvance, FlowText.advance(item.tag, size: subSize, medium: false))
                }
            }
            maxLineCount[id] = bestLines
            hasTagMap[id] = tagged
            textWidths[id] = FlowText.slacked(maxAdvance)
            advanceWidths[id] = maxAdvance
        }

        var boxes: [String: NodeBox] = [:]
        for id in order {
            let depth = depthOf[id] ?? 0
            let isMain = depth <= 1
            let lc = maxLineCount[id] ?? 1
            let tagged = hasTagMap[id] ?? false
            let lh = isMain ? mainLineHeight : subLineHeight
            let tw = textWidths[id] ?? 0
            let th = Double(lc) * lh + (tagged ? tagHeight : 0)
            // The root's lines leave the pill's outline, so the pill keeps `lineGap` beside its widest line.
            let pillW = depth == 0 ? max(72, (advanceWidths[id] ?? 0) + 2 * rootPad) : 0
            let pillH = depth == 0 ? max(32, th + 14) : 0
            boxes[id] = NodeBox(
                id: id,
                itemIndex: itemIndexByID[id] ?? 0,
                depth: depth,
                side: sideOf[id] ?? 1,
                isMain: isMain,
                lineCount: lc,
                hasTag: tagged,
                textW: tw,
                textH: th,
                pillW: pillW,
                pillH: pillH
            )
        }
        return MeasuredTree(
            order: order, rightBranches: rightBranches, leftBranches: leftBranches, boxes: boxes,
            wrappedLabels: wrappedLabels, middleAdvances: middleAdvances
        )
    }

    private static func placeSubtrees(
        root: String,
        order: [String],
        rightBranches: [String],
        leftBranches: [String],
        childrenOf: [String: [String]],
        boxes: inout [String: NodeBox]
    ) -> (minX: Double, maxX: Double, minY: Double, maxY: Double) {
        func computeSubtreeHeight(_ id: String) -> Double {
            let kids = childrenOf[id] ?? []
            guard var box = boxes[id] else { return 0 }
            if kids.isEmpty {
                box.subtreeH = box.textH
                boxes[id] = box
                return box.subtreeH
            }
            let totalKids = kids.reduce(0.0) { $0 + computeSubtreeHeight($1) }
                + siblingGap * Double(max(0, kids.count - 1))
            box.subtreeH = max(box.textH, totalKids)
            boxes[id] = box
            return box.subtreeH
        }
        for b in rightBranches { _ = computeSubtreeHeight(b) }
        for b in leftBranches { _ = computeSubtreeHeight(b) }

        func totalHeight(_ ids: [String]) -> Double {
            ids.reduce(0.0) { $0 + (boxes[$1]?.subtreeH ?? 0) } + siblingGap * Double(max(0, ids.count - 1))
        }
        /// The gap before a column of children: wider when one sits far above or below, so its line bends gently.
        func columnGap(_ base: Double, _ kids: [String]) -> Double {
            let half = totalHeight(kids) / 2
            let reach = max(half - (kids.first.flatMap { boxes[$0]?.subtreeH } ?? 0) / 2,
                            half - (kids.last.flatMap { boxes[$0]?.subtreeH } ?? 0) / 2)
            return base + min(28, max(0, reach - 36) * 0.4)
        }

        func placeSubtree(_ id: String, side: Int, parentExitX: Double, topY: Double, gap: Double) {
            guard var box = boxes[id] else { return }
            let s = Double(side)
            box.anchorX = parentExitX + s * gap
            box.outerX = box.anchorX + s * (textPad + box.textW)
            box.y = topY + box.subtreeH / 2
            boxes[id] = box

            let kids = childrenOf[id] ?? []
            guard !kids.isEmpty else { return }
            var cursorY = box.y - totalHeight(kids) / 2
            let gap = columnGap(levelGap, kids)
            let childExitX = box.outerX + s * textPad
            for c in kids {
                let ch = boxes[c]?.subtreeH ?? 0
                placeSubtree(c, side: side, parentExitX: childExitX, topY: cursorY, gap: gap)
                cursorY += ch + siblingGap
            }
        }

        let rootPillW = boxes[root]?.pillW ?? 72
        let rootPillH = boxes[root]?.pillH ?? 32

        let rightGap = columnGap(rootGap, rightBranches), leftGap = columnGap(rootGap, leftBranches)
        var ry = -totalHeight(rightBranches) / 2
        for b in rightBranches {
            let bh = boxes[b]?.subtreeH ?? 0
            placeSubtree(b, side: 1, parentExitX: rootPillW / 2, topY: ry, gap: rightGap)
            ry += bh + siblingGap
        }

        var ly = -totalHeight(leftBranches) / 2
        for b in leftBranches {
            let bh = boxes[b]?.subtreeH ?? 0
            placeSubtree(b, side: -1, parentExitX: -rootPillW / 2, topY: ly, gap: leftGap)
            ly += bh + siblingGap
        }

        var minX = -rootPillW / 2
        var maxX = rootPillW / 2
        var minY = -rootPillH / 2
        var maxY = rootPillH / 2
        for id in order {
            guard let b = boxes[id] else { continue }
            if b.depth == 0 {
                minX = min(minX, -b.pillW / 2)
                maxX = max(maxX, b.pillW / 2)
                minY = min(minY, -b.pillH / 2)
                maxY = max(maxY, b.pillH / 2)
            } else {
                let left = b.side > 0 ? b.anchorX : b.outerX
                let right = b.side > 0 ? b.outerX : b.anchorX
                minX = min(minX, left)
                maxX = max(maxX, right)
                minY = min(minY, b.y - b.textH / 2)
                maxY = max(maxY, b.y + b.textH / 2)
            }
        }
        return (minX, maxX, minY, maxY)
    }

    private static func buildMarkSlots(order: [String], boxes: [String: NodeBox]) -> MarkSlots {
        var marks: [FlowScene.Mark] = []
        marks.append(.init(role: .frame, layer: .back, anchor: "middle"))
        var lineMarkIndex: [String: Int] = [:]
        for id in order.dropFirst() {
            lineMarkIndex[id] = marks.count
            marks.append(.init(role: .line, layer: .back, anchor: "start"))
        }
        var textMarkRange: [String: Range<Int>] = [:]
        for id in order {
            guard let b = boxes[id] else { continue }
            let role: FlowScene.Mark.Role = b.isMain ? .title : .note
            let anchor = b.depth == 0 ? "middle" : (b.side > 0 ? "start" : "end")
            let start = marks.count
            for _ in 0..<b.lineCount {
                marks.append(.init(role: role, layer: .front, anchor: anchor))
            }
            textMarkRange[id] = start..<marks.count
        }
        var tagMarkIndex: [String: Int] = [:]
        for id in order {
            guard let b = boxes[id], b.hasTag else { continue }
            let anchor = b.depth == 0 ? "middle" : (b.side > 0 ? "start" : "end")
            tagMarkIndex[id] = marks.count
            marks.append(.init(role: .note, layer: .front, anchor: anchor))
        }
        return MarkSlots(marks: marks, lineMarkIndex: lineMarkIndex, textMarkRange: textMarkRange, tagMarkIndex: tagMarkIndex)
    }

    private static func buildSteps(
        doc: FlowItemDoc,
        root: String,
        parentOf: [String: String],
        edgeEnterByChild: [String: Int],
        states: [FlowItemState],
        measured: MeasuredTree,
        slots: MarkSlots
    ) -> [FlowScene.Step] {
        let rootPillW = measured.boxes[root]?.pillW ?? 72
        let rootPillH = measured.boxes[root]?.pillH ?? 32
        let pillPath = FlowScene.outline(.pill, w: rootPillW, h: rootPillH)

        var steps: [FlowScene.Step] = []
        steps.reserveCapacity(states.count)

        for (stepIdx, st) in states.enumerated() {
            // A branch leaves its parent's label from the middle line, at that line's width in this step.
            var branchPaths: [String: String] = [:]
            for id in measured.order.dropFirst() {
                guard let child = measured.boxes[id], let pid = parentOf[id], let parent = measured.boxes[pid] else { continue }
                let s = Double(child.side)
                let middle: Double = measured.middleAdvances[stepIdx][pid] ?? 0
                let x1 = parent.depth == 0 ? s * rootPillW / 2 : parent.anchorX + s * (textPad + middle + lineGap)
                let y1 = parent.y
                // The child's text starts `textPad` past its anchor, so the line ends `lineGap` short of it.
                let x2 = child.anchorX + s * (textPad - lineGap)
                let y2 = child.y
                let mx = (x1 + x2) / 2
                branchPaths[id] = "M\(FlowScene.n(x1)),\(FlowScene.n(y1))C\(FlowScene.n(mx)),\(FlowScene.n(y1)) \(FlowScene.n(mx)),\(FlowScene.n(y2)) \(FlowScene.n(x2)),\(FlowScene.n(y2))"
            }

            var visible: [String: Bool] = [:]
            var effectiveTone: [String: FlowTone] = [:]
            for id in measured.order {
                guard let b = measured.boxes[id] else { continue }
                let item = st.items[b.itemIndex]
                if id == root {
                    visible[id] = item.visible
                    if let t = item.tone { effectiveTone[id] = t }
                } else {
                    let pid = parentOf[id] ?? root
                    let edgeEntered = (edgeEnterByChild[id] ?? -1) <= stepIdx
                    visible[id] = (visible[pid] == true) && item.visible && edgeEntered
                    if let t = item.tone ?? effectiveTone[pid] { effectiveTone[id] = t }
                }
            }

            var ms = Array(repeating: FlowScene.MarkState(on: false), count: slots.marks.count)
            if let rootBox = measured.boxes[root] {
                let rootItem = st.items[rootBox.itemIndex]
                ms[0] = FlowScene.MarkState(
                    on: visible[root] == true,
                    dim: rootItem.dim,
                    d: pillPath,
                    text: "",
                    x: 0, y: 0,
                    tone: effectiveTone[root]?.rawValue,
                    active: rootItem.active
                )
            }

            for id in measured.order {
                guard let b = measured.boxes[id] else { continue }
                let item = st.items[b.itemIndex]
                let on = visible[id] == true
                let tone = effectiveTone[id]?.rawValue

                if let li = slots.lineMarkIndex[id], let d = branchPaths[id] {
                    ms[li] = FlowScene.MarkState(
                        on: on,
                        dim: item.dim,
                        d: d,
                        text: "",
                        x: 0, y: 0,
                        tone: tone,
                        active: item.active
                    )
                }

                let lines = measured.wrappedLabels[stepIdx][id] ?? [item.label]
                let lh = b.isMain ? mainLineHeight : subLineHeight
                let startY = b.y - b.textH / 2 + lh / 2
                let textX = b.depth == 0 ? 0 : b.anchorX + Double(b.side) * textPad

                if let range = slots.textMarkRange[id] {
                    for (offset, mi) in range.enumerated() {
                        if offset < lines.count {
                            ms[mi] = FlowScene.MarkState(
                                on: on,
                                dim: item.dim,
                                d: "",
                                text: lines[offset],
                                x: textX,
                                y: startY + Double(offset) * lh,
                                tone: tone,
                                active: item.active
                            )
                        } else {
                            ms[mi] = FlowScene.MarkState(on: false, dim: item.dim, d: "", text: "", x: textX, y: startY, tone: tone, active: item.active)
                        }
                    }
                }
                if let ti = slots.tagMarkIndex[id] {
                    let tagY = startY + Double(lines.count) * lh - (lh - tagHeight) / 2
                    ms[ti] = FlowScene.MarkState(
                        on: on && !item.tag.isEmpty,
                        dim: item.dim,
                        d: "",
                        text: item.tag,
                        x: textX,
                        y: tagY,
                        tone: tone,
                        active: item.active
                    )
                }
            }

            steps.append(FlowScene.Step(
                title: stepIdx < doc.steps.count ? doc.steps[stepIdx].title : "",
                caption: stepIdx < doc.steps.count ? doc.steps[stepIdx].caption : "",
                marks: ms
            ))
        }
        return steps
    }

    /// Splits `branches` into a prefix (right side) and suffix (left side) minimizing leaf imbalance.
    /// Keeps source order on each side, breaking ties so the right side gets the extra branch.
    static func splitBranches(_ branches: [String], leafCount: [String: Int]) -> Int {
        let n = branches.count
        if n <= 1 { return n }
        let weights = branches.map { leafCount[$0] ?? 1 }
        let total = weights.reduce(0, +)
        var bestSplit = 1
        var bestDiff = Int.max
        var prefix = 0
        for k in 1..<n {
            prefix += weights[k - 1]
            let rightSum = prefix
            let leftSum = total - prefix
            let diff = abs(rightSum - leftSum)
            if diff < bestDiff || (diff == bestDiff && rightSum >= leftSum && (weights[..<(bestSplit)].reduce(0, +) < total - weights[..<(bestSplit)].reduce(0, +))) {
                bestDiff = diff
                bestSplit = k
            }
        }
        return bestSplit
    }

    /// Wraps a label cleanly into at most `maxLines` balanced lines near `maxChars` characters.
    static func wrapLabel(_ text: String, maxChars: Int = 22, maxLines: Int = 3) -> [String] {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard trimmed.count > maxChars else { return [trimmed] }
        let words = trimmed.split(whereSeparator: \.isWhitespace).map(String.init)
        guard words.count > 1 else { return [trimmed] }

        // Choose how many lines greedy wrapping needs at `maxChars`, capped at `maxLines`.
        var greedy = 1
        var cur = words[0].count
        for w in words.dropFirst() {
            if cur + 1 + w.count <= maxChars {
                cur += 1 + w.count
            } else {
                greedy += 1
                cur = w.count
            }
        }
        let targetLines = min(maxLines, greedy)
        guard targetLines > 1 else { return [trimmed] }

        // Try splitting evenly across `targetLines`.
        if targetLines == 2 {
            var bestIdx = 1
            var bestMax = Int.max
            var bestDiff = Int.max
            for i in 1..<words.count {
                let l1 = words[..<i].joined(separator: " ").count
                let l2 = words[i...].joined(separator: " ").count
                let mx = max(l1, l2)
                let df = abs(l1 - l2)
                if mx < bestMax || (mx == bestMax && df < bestDiff) {
                    bestMax = mx; bestDiff = df; bestIdx = i
                }
            }
            return [words[..<bestIdx].joined(separator: " "), words[bestIdx...].joined(separator: " ")]
        }

        // targetLines == 3
        guard words.count >= 3 else {
            return words
        }
        // Guard against adversarial inputs with hundreds of tiny words by falling back to greedy balanced fill.
        if words.count > 48 {
            var lines: [String] = []
            var line = words[0]
            var remainingChars = trimmed.count
            for w in words.dropFirst() {
                let leftLines = maxLines - lines.count
                let budget = max(maxChars, remainingChars / max(1, leftLines))
                if lines.count + 1 < maxLines && line.count + 1 + w.count > budget {
                    lines.append(line)
                    remainingChars -= line.count + 1
                    line = w
                } else {
                    line += " " + w
                }
            }
            lines.append(line)
            return lines
        }
        var best = (1, 2)
        var bestMax = Int.max
        var bestSpread = Int.max
        var prefix = [0]
        for w in words { prefix.append(prefix.last! + w.count) }
        func spanLen(_ a: Int, _ b: Int) -> Int {
            (prefix[b] - prefix[a]) + max(0, b - a - 1)
        }
        for i in 1..<(words.count - 1) {
            let l1 = spanLen(0, i)
            if l1 > bestMax { break }
            for j in (i + 1)..<words.count {
                let l2 = spanLen(i, j)
                let l3 = spanLen(j, words.count)
                let mx = max(l1, max(l2, l3))
                let mn = min(l1, min(l2, l3))
                if mx < bestMax || (mx == bestMax && (mx - mn) < bestSpread) {
                    bestMax = mx; bestSpread = mx - mn; best = (i, j)
                }
            }
        }
        return [
            words[..<best.0].joined(separator: " "),
            words[best.0..<best.1].joined(separator: " "),
            words[best.1...].joined(separator: " "),
        ]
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
