import Foundation

/// Reads Flow source, one statement per line:
///
///     flow right | down
///     id: Label {shape: box | pill | circle | diamond | database}
///     a -> b: label {type: forward | backward | bidirectional | undirected, style: dashed}
///     group id "Title" {  ...nodes...  }
///     step "Title": caption
///       send a -> b: label    focus a, b    tag a: status    mark a: good    mark a -> b: good
///       set a: New label      hide a        show a           x: New node
///
/// The language is closed on purpose: no coordinates, colours or sizes, so every diagram comes out in one
/// visual system. Anything it cannot read is an issue with a line number and, where it can guess, the fix.
public enum FlowParser {
    public static let maxNodes = 80
    public static let maxEdges = 200
    public static let maxSteps = 60
    public static let maxSelfEdgesPerNode = 3
    public static let maxTableRows = 24

    private static let directionAliases = ["lr": "right", "tb": "down", "td": "down", "horizontal": "right", "vertical": "down"]

    public static func parse(_ source: String) -> (diagram: FlowDiagram, issues: [FlowIssue]) {
        var reader = Reader()
        for (index, line) in source.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated() {
            reader.read(String(line), line: index + 1)
        }
        reader.finish()
        return (reader.diagram, reader.issues)
    }

    static func directionIssue(
        for rest: String,
        line: Int,
        flowFormNames: [String] = FlowForms.all.map(\.name).filter { $0.hasPrefix("flow ") }
    ) -> FlowIssue {
        let value = rest.lowercased()
        if flowFormNames.isEmpty {
            let alias = directionAliases[value]
            return FlowIssue(line: line, message: "direction must be `right` or `down`" + (alias.map { ", did you mean `flow \($0)`?" } ?? ""))
        }
        let subforms = flowFormNames.map { String($0.dropFirst("flow ".count)) }
        let options = ["right", "down"] + subforms
        let word = value.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? value
        let guess = directionAliases[value] ?? directionAliases[word] ?? FlowSyntax.closest(word, in: options)
        let listed = options.map { "`flow \($0)`" }.joined(separator: ", ")
        let lead = rest.isEmpty ? "missing `flow` direction or form" : "unknown form `flow \(rest)`"
        let guessText = guess.map { ", did you mean `flow \($0)`?" } ?? ""
        return FlowIssue(line: line, message: "\(lead). Expected one of \(listed)" + guessText)
    }
}

private struct Reader {
    var diagram = FlowDiagram()
    var issues: [FlowIssue] = []
    private var nodeAt: [String: Int] = [:]
    private var groupAt: [String: Int] = [:]
    private var openGroup: Int?
    private var openTable: Int?
    private var stepSendEdges: Set<Int> = []

    private static let verbs: Set<String> = ["show", "hide", "set", "tag", "mark", "send", "focus"]
    private static let reserved = verbs.union(["flow", "group", "step"])
    private static let shapeAliases = ["cylinder": "database", "db": "database", "rect": "box", "rectangle": "box", "square": "box",
                                       "rounded": "box", "oval": "pill", "ellipse": "pill", "stadium": "pill", "rhombus": "diamond",
                                       "decision": "diamond"]
    private static let tones = FlowSyntax.tones
    private static let shapes = FlowShape.allCases.map(\.rawValue)
    private static let edgeKinds = FlowEdgeKind.allCases.map(\.rawValue)
    private static let edgeKindAliases = [
        "fwd": "forward", "bwd": "backward", "back": "backward", "reverse": "backward",
        "bi": "bidirectional", "both": "bidirectional", "two-way": "bidirectional", "twoway": "bidirectional",
        "none": "undirected", "plain": "undirected", "line": "undirected", "link": "undirected",
    ]

    private mutating func fail(_ line: Int, _ message: String) { issues.append(FlowIssue(line: line, message: message)) }

    // MARK: Lines

    private static func isStepHeader(word: String, rest: String) -> Bool {
        guard word == "step", rest.hasPrefix("\"") else { return false }
        guard let close = rest.dropFirst().firstIndex(of: "\"") else { return false }
        let after = rest[rest.index(after: close)...].trimmingCharacters(in: .whitespaces)
        return after.isEmpty || after.hasPrefix(":")
    }

    private static func isBlockHeader(keyword: String, word: String, rest: String) -> Bool {
        guard word == keyword, rest.hasSuffix("{") else { return false }
        let body = rest.dropLast().trimmingCharacters(in: .whitespaces)
        guard !FlowSyntax.leadingWord(body).isEmpty else { return false }
        return FlowSyntax.splitFirst(body, on: ":") == nil
    }

    mutating func read(_ raw: String, line: Int) {
        let s = FlowSyntax.stripComment(raw).trimmingCharacters(in: .whitespaces)
        if s.isEmpty { return }
        if s == "}" {
            if let table = openTable {
                if diagram.nodes[table].rows.isEmpty {
                    fail(diagram.nodes[table].line, "table `\(diagram.nodes[table].id)` has no rows")
                }
                openTable = nil
                return
            }
            if openGroup == nil { fail(line, "`}` without an open group") }
            openGroup = nil
            return
        }
        let word = FlowSyntax.leadingWord(s)
        let rest = s.dropFirst(word.count).trimmingCharacters(in: .whitespaces)
        let isTableHeader = word == "table" && rest.hasSuffix("{") && !FlowSyntax.leadingWord(String(rest.dropLast())).isEmpty
        if let table = openTable {
            let closesWithHeader = Self.isStepHeader(word: word, rest: rest)
                || Self.isBlockHeader(keyword: "group", word: word, rest: rest)
                || Self.isBlockHeader(keyword: "table", word: word, rest: rest)
            if closesWithHeader {
                fail(line, "close table `\(diagram.nodes[table].id)` with `}` before `\(word)`")
                openTable = nil
            } else {
                readTableRow(s, into: table, line: line)
                return
            }
        }
        if isTableHeader {
            readTable(rest, line)
            return
        }
        guard Self.reserved.contains(word) else { return readDeclaration(s, line) }
        if rest.hasPrefix(":") { return fail(line, "`\(word)` is a reserved word and cannot be a node id") }
        switch word {
        case "flow": readDirection(rest, line)
        case "group": readGroup(rest, line)
        case "step": readStep(rest, line)
        default: readVerb(word, rest, line)
        }
    }

    mutating func finish() {
        if let table = openTable { fail(diagram.nodes[table].line, "table `\(diagram.nodes[table].id)` is never closed with `}`") }
        if let open = openGroup { fail(diagram.groups[open].line, "group `\(diagram.groups[open].id)` is never closed with `}`") }
        if diagram.nodes.isEmpty && issues.isEmpty { fail(1, "the diagram has no nodes") }
    }

    private mutating func readDirection(_ rest: String, _ line: Int) {
        let value = rest.lowercased()
        if let direction = FlowDiagram.Direction(rawValue: value) { diagram.direction = direction; return }
        issues.append(FlowParser.directionIssue(for: rest, line: line))
    }

    private mutating func readTable(_ rest: String, _ line: Int) {
        let parsed = FlowSyntax.parseGroupHeader(rest, line: line)
        if let issue = parsed.issue { return issues.append(issue) }
        let id = parsed.id
        if let earlier = nodeAt[id].map({ diagram.nodes[$0].line }) ?? groupAt[id].map({ diagram.groups[$0].line }) {
            return fail(line, "`\(id)` is already declared on line \(earlier)")
        }
        if diagram.nodes.count >= FlowParser.maxNodes { return fail(line, "a diagram can have at most \(FlowParser.maxNodes) nodes") }
        let enter = diagram.steps.count - 1
        let nodeIndex = diagram.nodes.count
        nodeAt[id] = nodeIndex
        diagram.nodes.append(FlowNode(id: id, label: parsed.title, shape: .table, group: openGroup.map { diagram.groups[$0].id },
                                      enter: enter, line: line, labels: [parsed.title]))
        if let open = openGroup { diagram.groups[open].members.append(id) }
        openTable = nodeIndex
    }

    /// Splits a table row at the first `:` outside quotes, parentheses, and braces.
    /// Rows with no top-level `:` put all text on the left with an empty type on the right.
    private mutating func readTableRow(_ s: String, into tableIndex: Int, line: Int) {
        if diagram.nodes[tableIndex].rows.count >= FlowParser.maxTableRows {
            return fail(line, "table `\(diagram.nodes[tableIndex].id)` can have at most \(FlowParser.maxTableRows) rows")
        }
        if let split = FlowSyntax.splitFirst(s, on: ":") {
            diagram.nodes[tableIndex].rows.append(FlowTableRow(name: split.head, type: split.tail))
        } else {
            diagram.nodes[tableIndex].rows.append(FlowTableRow(name: s, type: ""))
        }
    }

    private mutating func readGroup(_ rest: String, _ line: Int) {
        let parsed = FlowSyntax.parseGroupHeader(rest, line: line)
        if let issue = parsed.issue { return issues.append(issue) }
        let id = parsed.id
        if openGroup != nil { return fail(line, "groups cannot be nested") }
        if !diagram.steps.isEmpty { return fail(line, "declare groups before the first step") }
        if groupAt[id] != nil || nodeAt[id] != nil { return fail(line, "`\(id)` is already declared") }
        groupAt[id] = diagram.groups.count
        openGroup = diagram.groups.count
        diagram.groups.append(FlowGroup(id: id, title: parsed.title, line: line))
    }

    private mutating func readStep(_ rest: String, _ line: Int) {
        if let open = openGroup {
            fail(line, "close group `\(diagram.groups[open].id)` with `}` before the first step")
            openGroup = nil
        }
        let parsed = FlowSyntax.parseStepHeader(rest, line: line)
        issues.append(contentsOf: parsed.issues)
        //clear before the maxSteps guard so oversized steps don't bleed prior sends into later lines
        stepSendEdges.removeAll(keepingCapacity: true)
        if diagram.steps.count >= FlowParser.maxSteps { return fail(line, "a diagram can have at most \(FlowParser.maxSteps) steps") }
        diagram.steps.append(FlowStep(title: parsed.title, caption: parsed.caption, line: line))
    }

    // MARK: Step verbs

    private mutating func readVerb(_ verb: String, _ body: String, _ line: Int) {
        // `mark`, `tag` and `focus` before the first step describe the starting picture, as in every other form.
        guard !diagram.steps.isEmpty || ["mark", "tag", "focus"].contains(verb) else { return fail(line, "`\(verb)` only works inside a step") }
        // A marked arrow may carry its label (`mark a -> b: ack: good`), so the tone follows the last colon.
        let split = verb == "mark" ? FlowSyntax.splitLast(body, on: ":") : FlowSyntax.splitFirst(body, on: ":")
        let head = split?.head ?? body.trimmingCharacters(in: .whitespaces)
        let value = split.map { FlowSyntax.unquote($0.tail) }
        func record(_ op: FlowOp) {
            if diagram.steps.isEmpty { diagram.start.append(op) } else { diagram.steps[diagram.steps.count - 1].ops.append(op) }
        }

        switch verb {
        case "show": record(.show(targets(body, line)))
        case "hide": record(.hide(targets(body, line)))
        case "focus": record(.focus(targets(body, line)))
        case "set":
            guard let value, !value.isEmpty else { return fail(line, "write `set id: New label`") }
            guard let index = knownNode(head, line) else { return }
            diagram.nodes[index].labels.append(value)
            record(.set(node: head, label: value))
        case "tag":
            let found = targets(head, line, allowEdges: false)
            for id in nodeIDs(found) { if let index = nodeAt[id] { diagram.nodes[index].tags.append(value ?? "") } }
            record(.tag(found, value ?? ""))
        case "mark":
            let parsed = FlowSyntax.parseTone(value ?? "", line: line)
            if let issue = parsed.issue { return issues.append(issue) }
            record(.mark(targets(head, line, allowRows: true), parsed.tone))
        case "send":
            guard let pair = FlowSyntax.pair(head) else { return fail(line, "write `send a -> b: label`") }
            guard knownNode(pair.0, line) != nil, knownNode(pair.1, line) != nil else { return }
            let label = value.flatMap { $0.isEmpty ? nil : $0 }
            guard let found = edge(from: pair.0, to: pair.1, label: label) else {
                return fail(line, "no edge between `\(pair.0)` and `\(pair.1)`. Declare `\(pair.0) -> \(pair.1)` first")
            }
            if stepSendEdges.contains(found.index) {
                let existing = diagram.edges[found.index]
                let type = existing.kind == .forward ? "" : " {type: \(existing.kind.rawValue)}"
                let suffix = existing.label.isEmpty ? "" : ": \(existing.label)"
                return fail(line, "edge `\(existing.from) -> \(existing.to)\(suffix)\(type)` already has a `send` in this step; an edge can only carry one `send` per step. Use separate steps for sequential messages")
            }
            stepSendEdges.insert(found.index)
            if let label { diagram.edges[found.index].labels.append(label) }
            record(.send(edge: found.index, against: found.against, label: label, to: pair.1))
        default: break
        }
    }

    private mutating func targets(_ list: String, _ line: Int, allowEdges: Bool = true, allowRows: Bool = false) -> [FlowTarget] {
        let parts = FlowSyntax.parseList(list)
        if parts.isEmpty { fail(line, allowEdges ? "name at least one node, group or edge" : "name at least one node or group") }
        var out: [FlowTarget] = []
        for part in parts {
            let block = FlowSyntax.attributeBlock(part)
            let target = block?.rest ?? part
            let splitLabel = FlowSyntax.splitFirst(target, on: ":")
            let pairCandidate = splitLabel?.head ?? target
            if let pair = FlowSyntax.pair(pairCandidate) {
                guard allowEdges else { fail(line, "`tag` takes nodes or groups, not edges"); continue }
                var labelFilter: String?
                if let splitLabel {
                    let unquoted = FlowSyntax.unquote(splitLabel.tail)
                    if unquoted.isEmpty { fail(line, "edge label cannot be empty"); continue }
                    labelFilter = unquoted
                }
                var kind: FlowEdgeKind?
                if let block {
                    let parsed = parseEdgeTargetKind(block.inner, line)
                    guard parsed.valid else { continue }
                    kind = parsed.kind
                }
                guard knownNode(pair.0, line) != nil, knownNode(pair.1, line) != nil else { continue }
                if let index = edge(matching: pair.0, kind: kind, label: labelFilter, to: pair.1) {
                    out.append(.edge(index))
                } else {
                    let labelPart = labelFilter.map { ": \($0)" } ?? ""
                    let typePart = kind.map { " {type: \($0.rawValue)}" } ?? ""
                    fail(line, "no edge `\(pair.0) -> \(pair.1)\(labelPart)\(typePart)`")
                }
            } else if let hint = FlowSyntax.legacyEdgeHint(target) {
                if allowEdges { fail(line, "cannot read edge `\(part)`.\(hint)") }
                else { fail(line, "`tag` takes nodes or groups, not edges") }
            } else if block != nil {
                fail(line, "only edge targets take `{type: ...}`")
            } else if let dot = part.firstIndex(of: ".") {
                guard allowRows else { fail(line, "row targets only work with `mark`"); continue }
                let tableID = String(part[..<dot]).trimmingCharacters(in: .whitespaces)
                let rowKey = String(part[part.index(after: dot)...]).trimmingCharacters(in: .whitespaces)
                guard let nodeIdx = knownNode(tableID, line) else { continue }
                let node = diagram.nodes[nodeIdx]
                guard node.shape == .table else { fail(line, "`\(tableID)` is not a table"); continue }
                if let rowIdx = node.rows.firstIndex(where: { $0.name == rowKey }) {
                    out.append(.row(node: tableID, row: rowIdx))
                } else {
                    let guess = FlowSyntax.closest(rowKey, in: node.rows.map(\.name))
                    fail(line, "unknown row `\(rowKey)` in table `\(tableID)`" + FlowSyntax.didYouMean(guess))
                }
            } else if nodeAt[part] != nil {
                out.append(.node(part))
            } else if groupAt[part] != nil {
                out.append(.group(part))
            } else {
                fail(line, "unknown node or group `\(part)`" + FlowSyntax.didYouMean(FlowSyntax.closest(part, in: Array(nodeAt.keys) + Array(groupAt.keys))))
            }
        }
        return out
    }

    private func nodeIDs(_ targets: [FlowTarget]) -> [String] {
        targets.flatMap { target -> [String] in
            switch target {
            case .node(let id): [id]
            case .group(let id): groupAt[id].map { diagram.groups[$0].members } ?? []
            case .edge, .row: []
            }
        }
    }

    private mutating func knownNode(_ id: String, _ line: Int) -> Int? {
        if let index = nodeAt[id] { return index }
        let guess = FlowSyntax.closest(id, in: Array(nodeAt.keys))
        fail(line, "unknown node `\(id)`" + (guess.map { ", did you mean `\($0)`?" } ?? ". Declare it first: `\(id): Label`"))
        return nil
    }

    private func edge(from x: String, to y: String, label: String? = nil) -> (index: Int, against: Bool)? {
        func first(where predicate: (FlowEdge) -> Bool) -> Int? {
            if let label, let exact = diagram.edges.firstIndex(where: { predicate($0) && $0.label == label }) {
                return exact
            }
            return diagram.edges.firstIndex(where: predicate)
        }
        // Prefer an edge pointing x -> y, then a symmetric one, then one pointing back.
        // Within each tier, a matching declared label beats the first edge in that tier.
        if let index = first(where: { $0.points(from: x, to: y) }) {
            return (index, diagram.edges[index].from != x)
        }
        if let index = first(where: { $0.kind.isSymmetric && $0.connects(x, y) }) {
            return (index, diagram.edges[index].from != x)
        }
        if let index = first(where: { $0.connects(x, y) }) {
            return (index, diagram.edges[index].from != x)
        }
        return nil
    }

    private func edge(matching a: String, kind: FlowEdgeKind?, label: String?, to b: String) -> Int? {
        guard let kind else {
            if let label {
                if let i = diagram.edges.firstIndex(where: { $0.points(from: a, to: b) && $0.label == label }) { return i }
                if let i = diagram.edges.firstIndex(where: { $0.kind.isSymmetric && $0.connects(a, b) && $0.label == label }) { return i }
                return diagram.edges.firstIndex(where: { $0.connects(a, b) && $0.label == label })
            }
            // plain `a -> b` resolves like `send`, so old notes that name an edge backwards still read
            return edge(from: a, to: b)?.index
        }
        let matchesLabel: (FlowEdge) -> Bool = { label == nil || $0.label == label }
        if kind.isSymmetric {
            return diagram.edges.firstIndex { $0.kind == kind && $0.connects(a, b) && matchesLabel($0) }
        }
        let (src, dst) = kind == .forward ? (a, b) : (b, a)
        return diagram.edges.firstIndex { $0.points(from: src, to: dst) && matchesLabel($0) }
    }

    private func duplicateEdgeMessage(from a: String, kind: FlowEdgeKind, label: String, to b: String) -> String? {
        if a == b {
            let existingSelf = diagram.edges.filter { $0.from == a && $0.to == a }
            guard !existingSelf.isEmpty else { return nil }
            if existingSelf.count >= FlowParser.maxSelfEdgesPerNode {
                return "node `\(a)` can have at most \(FlowParser.maxSelfEdgesPerNode) self arrows"
            }
            if let same = existingSelf.first(where: { $0.label == label }) {
                return label.isEmpty
                    ? "`\(a) -> \(a)` is already declared on line \(same.line). Give each self arrow a different label"
                    : "a self arrow `\(a) -> \(a): \(label)` is already declared on line \(same.line)"
            }
            if label.isEmpty {
                return "give each self arrow on `\(a)` a distinct label"
            }
            if let unlabeled = existingSelf.first(where: { $0.label.isEmpty }) {
                return "line \(unlabeled.line) already has an unlabeled self arrow on `\(a)`; give each self arrow a distinct label"
            }
            return nil
        }
        if kind.isSymmetric {
            let matching = diagram.edges.filter { $0.kind.isSymmetric && $0.connects(a, b) }
            guard let existing = matching.first else { return nil }
            if !label.isEmpty && matching.allSatisfy({ !$0.label.isEmpty && $0.label != label }) { return nil }
            if !label.isEmpty, let same = matching.first(where: { $0.label == label }) {
                return "a symmetric edge between `\(a)` and `\(b)` with label `\(label)` is already declared on line \(same.line)"
            }
            if existing.kind == kind {
                let article = kind == .undirected ? "an" : "a"
                return "\(article) \(kind.rawValue) edge between `\(a)` and `\(b)` is already declared on line \(existing.line)"
            }
            return "a symmetric (`\(existing.kind.rawValue)`) edge between `\(a)` and `\(b)` is already declared on line \(existing.line)"
        }
        let (src, dst) = kind == .forward ? (a, b) : (b, a)
        let matching = diagram.edges.filter { $0.points(from: src, to: dst) }
        guard let existing = matching.first else { return nil }
        if !label.isEmpty && matching.allSatisfy({ !$0.label.isEmpty && $0.label != label }) { return nil }
        if !label.isEmpty, let same = matching.first(where: { $0.label == label }) {
            return "an edge from `\(src)` to `\(dst)` with label `\(label)` is already declared on line \(same.line)"
        }
        if existing.from == a && existing.to == b && existing.kind == kind {
            let suffix = kind == .forward ? "" : " {type: \(kind.rawValue)}"
            return "`\(a) -> \(b)\(suffix)` is already declared on line \(existing.line)"
        }
        return "an edge pointing from `\(src)` to `\(dst)` is already declared on line \(existing.line)"
    }

    private mutating func parseAttributes(_ inner: String, _ line: Int, lowercaseValues: Bool = true) -> (attrs: [(key: String, value: String)], valid: Bool) {
        let parsed = FlowSyntax.parseAttributes(inner, line: line, lowercaseValues: lowercaseValues)
        issues.append(contentsOf: parsed.issues)
        return (parsed.attrs, parsed.issues.isEmpty)
    }

    private mutating func parseEdgeKind(_ value: String, _ line: Int) -> FlowEdgeKind? {
        let lower = value.lowercased()
        if let kind = FlowEdgeKind(rawValue: lower) { return kind }
        let guess = Self.edgeKindAliases[lower] ?? FlowSyntax.closest(lower, in: Self.edgeKinds)
        fail(line, "type must be one of \(Self.edgeKinds.joined(separator: ", "))" + FlowSyntax.didYouMean(guess))
        return nil
    }

    private mutating func parseEdgeTargetKind(_ inner: String, _ line: Int) -> (kind: FlowEdgeKind?, valid: Bool) {
        let parsed = parseAttributes(inner, line)
        var valid = parsed.valid
        var kind: FlowEdgeKind?
        for (key, value) in parsed.attrs {
            if key != "type" {
                fail(line, "edge targets take `type`, got `\(key)`")
                valid = false
            } else if let found = parseEdgeKind(value, line) {
                kind = found
            } else {
                valid = false
            }
        }
        return (kind, valid)
    }

    // MARK: Declarations

    private mutating func readDeclaration(_ statement: String, _ line: Int) {
        var s = statement
        var attributes: [(key: String, value: String)] = []
        if let block = FlowSyntax.attributeBlock(s) {
            s = block.rest
            attributes = parseAttributes(block.inner, line, lowercaseValues: false).attrs
        }
        let colon = s.firstIndex(of: ":")
        let head = (colon.map { String(s[..<$0]) } ?? s).trimmingCharacters(in: .whitespaces)
        let label = colon.map { FlowSyntax.unquote(String(s[s.index(after: $0)...])) } ?? ""
        let enter = diagram.steps.count - 1

        if let fan = FlowSyntax.arrowFanOut(head) {
            var kind = FlowEdgeKind.forward
            var typeIsValid = true
            var dashed = false
            var fromText = ""
            var toText = ""
            for (key, value) in attributes {
                if key == "type" {
                    if let parsed = parseEdgeKind(value, line) { kind = parsed } else { typeIsValid = false }
                } else if key == "style" {
                    let lower = value.lowercased()
                    if lower == "dashed" || lower == "solid" { dashed = lower == "dashed" }
                    else { fail(line, "style must be `dashed` or `solid`") }
                } else if key == "from" {
                    fromText = FlowSyntax.unquote(value)
                } else if key == "to" {
                    toText = FlowSyntax.unquote(value)
                } else {
                    fail(line, "edges take `type`, `style`, `from` or `to`, got `\(key)`")
                }
            }
            let pairs = Array(zip(fan.chain, fan.chain.dropFirst())) + fan.targets.map { (fan.chain[fan.chain.count - 1], $0) }
            for (a, b) in pairs {
                guard knownNode(a, line) != nil, knownNode(b, line) != nil else { continue }
                if let conflict = duplicateEdgeMessage(from: a, kind: kind, label: label, to: b) {
                    //an unreadable type is already reported, and the existing edge still serves later sends
                    if typeIsValid { fail(line, conflict) }
                    continue
                }
                if diagram.edges.count >= FlowParser.maxEdges { fail(line, "a diagram can have at most \(FlowParser.maxEdges) edges"); continue }
                diagram.edges.append(FlowEdge(from: a, to: b, kind: kind, label: label, dashed: dashed, enter: enter, line: line,
                                              labels: label.isEmpty ? [] : [label], fromText: fromText, toText: toText))
            }
            return
        } else if FlowSyntax.isID(head) {
            if let earlier = nodeAt[head].map({ diagram.nodes[$0].line }) ?? groupAt[head].map({ diagram.groups[$0].line }) {
                return fail(line, "`\(head)` is already declared on line \(earlier)")
            }
            var shape = FlowShape.box
            for (key, value) in attributes {
                let lower = value.lowercased()
                if key != "shape" { fail(line, "nodes take `shape`, got `\(key)`") }
                else if lower == "table" { fail(line, "declare a table as `table \(head) \"Title\" { ... }`") }
                else if let known = FlowShape(rawValue: lower) { shape = known }
                else {
                    let allowed = Self.shapes.filter { $0 != "table" }
                    let guess = Self.shapeAliases[lower] ?? FlowSyntax.closest(lower, in: allowed)
                    fail(line, "shape must be one of \(allowed.joined(separator: ", "))" + FlowSyntax.didYouMean(guess))
                }
            }
            if diagram.nodes.count >= FlowParser.maxNodes { return fail(line, "a diagram can have at most \(FlowParser.maxNodes) nodes") }
            let shown = (shape == .start || shape == .end) ? label : (label.isEmpty ? head : label)
            nodeAt[head] = diagram.nodes.count
            diagram.nodes.append(FlowNode(id: head, label: shown, shape: shape, group: openGroup.map { diagram.groups[$0].id },
                                          enter: enter, line: line, labels: shown.isEmpty ? [] : [shown]))
            if let open = openGroup { diagram.groups[open].members.append(head) }
            return
        }

        if !diagram.steps.isEmpty, let problem = FlowSyntax.unknownVerb(statement, verbs: ["send", "focus", "tag", "mark", "set", "hide", "show"]) {
            return fail(line, problem)
        }
        var hint = ""
        if statement.contains("-->") || statement.contains("<--") || statement.contains("==>") || statement.contains("-.->") || statement.contains("---") {
            hint = " Edges are written `a -> b: label`. Add `{style: dashed}` after it for a dashed line."
        } else if let edgeHint = FlowSyntax.legacyEdgeHint(head) {
            hint = edgeHint
        } else if statement.contains("[") || statement.contains("(") {
            hint = " Nodes are written `id: Label {shape: box}`."
        }
        fail(line, "cannot read this line." + hint)
    }
}
