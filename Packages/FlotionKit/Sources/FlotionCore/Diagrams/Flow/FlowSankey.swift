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

enum FlowSankey {
    static let maxNodes = 40
    static let maxEdges = 100

    struct Edge {
        var id: String // "\(from)->\(to)"
        var from: String
        var to: String
        var itemIndex: Int
        var line: Int
        var enter: Int
    }

    struct ParsedGraph {
        var doc: FlowItemDoc
        var nodeIDs: [String]
        var edges: [Edge]
        var issues: [FlowIssue]
    }

    static func build(_ body: FlowBody) -> (scene: FlowScene?, issues: [FlowIssue]) {
        let parsed = readDocument(body)
        guard parsed.issues.isEmpty, !parsed.edges.isEmpty else {
            return (nil, parsed.issues)
        }
        let scene = FlowSankeyLayout.layout(doc: parsed.doc, nodeIDs: parsed.nodeIDs, edges: parsed.edges)
        return (scene, [])
    }

    // MARK: - Reading pass

    private struct ReaderState {
        var nodeIDs: [String] = []
        var nodeSet = Set<String>()
        var labeledAt: [String: Int] = [:]
        var edges: [Edge] = []
        var edgeAt: [String: Int] = [:] // "\(from)->\(to)" -> index in edges

        mutating func addEdge(from: String, to: String, value: Double, line: Int, step: Int, doc: inout FlowItemDoc) {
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
    }

    private static func readDocument(_ body: FlowBody) -> ParsedGraph {
        var headerIssues: [FlowIssue] = []
        if !body.args.isEmpty {
            headerIssues.append(FlowIssue(line: body.headerLine, message: "`flow sankey` takes no extra words after the header, got `\(body.args)`"))
        }

        var state = ReaderState()
        let doc = FlowItems.parse(
            body,
            maxItems: maxNodes + maxEdges,
            allowNumbers: true,
            allowGroups: false,
            handlesSend: true,
            handlesUnit: true,
            readLine: { line, step, doc in
                readStatement(line: line, step: step, doc: &doc, state: &state)
            },
            resolveTarget: { token, line, _ in
                resolveTarget(token: token, line: line, state: state)
            },
            validateNumbers: { id, nums, line, _ in
                validateBandNumbers(id: id, nums: nums, line: line)
            },
            finish: { doc in
                validateGraph(body: body, nodeIDs: state.nodeIDs, edges: state.edges, doc: &doc)
            }
        )

        return ParsedGraph(doc: doc, nodeIDs: state.nodeIDs, edges: state.edges, issues: headerIssues + doc.issues)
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
                if case .value = FlowSyntax.parseNumber(colon.tail) {
                    doc.fail(line.number, "write the amount after `=`, as in `\(colon.head) = \(colon.tail)`")
                } else {
                    doc.fail(line.number, "bands take an amount and no label, as in `a -> b = 5`. Label a node on its own line: `id: Label`")
                }
                return true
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
                state.addEdge(from: pair.from, to: pair.to, value: value, line: line.number, step: step, doc: &doc)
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
                doc: &doc, nodeIDs: &state.nodeIDs, nodeSet: &state.nodeSet, labeledAt: &state.labeledAt, isExplicitDeclaration: true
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
                doc: &doc, nodeIDs: &state.nodeIDs, nodeSet: &state.nodeSet, labeledAt: &state.labeledAt, isExplicitDeclaration: true
            )
            return true
        }
        return false
    }

    private static func resolveTarget(
        token: String,
        line: Int,
        state: ReaderState
    ) -> (ids: [String], issues: [FlowIssue]) {
        if token.contains("->") || FlowSyntax.hasInvalidArrow(token) {
            guard let pair = FlowSyntax.pair(token) else {
                return ([], [FlowIssue(line: line, message: "write a band target as `a -> b`")])
            }
            let key = "\(pair.0)->\(pair.1)"
            if state.edgeAt[key] != nil {
                return ([key], [])
            }
            let edgeLabels = state.edges.map { "\($0.from) -> \($0.to)" }
            let guess = FlowSyntax.closest("\(pair.0) -> \(pair.1)", in: edgeLabels)
            return ([], [FlowIssue(line: line, message: "unknown band `\(pair.0) -> \(pair.1)`" + FlowSyntax.didYouMean(guess))])
        }
        if state.nodeSet.contains(token) {
            return ([token], [])
        }
        let guess = FlowSyntax.closest(token, in: state.nodeIDs)
        return ([], [FlowIssue(line: line, message: "unknown node `\(token)`" + FlowSyntax.didYouMean(guess))])
    }

    private static func validateBandNumbers(id: String, nums: [Double], line: Int) -> [FlowIssue] {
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
    }

    private static func validateGraph(body: FlowBody, nodeIDs: [String], edges: [Edge], doc: inout FlowItemDoc) {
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
