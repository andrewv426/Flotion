import Foundation

/// Reads Flow source, one statement per line:
///
///     flow right | down
///     id: Label {shape: box | pill | circle | diamond | database}
///     a -> b: label {type: forward | backward | bidirectional | undirected, style: dashed}
///     group id "Title" {  ...nodes...  }
///     step "Title": caption
///       send a -> b: label    focus a, b    tag a: status    mark a: good
///       set a: New label      hide a        show a           x: New node
///
/// The language is closed on purpose: no coordinates, colours or sizes, so every diagram comes out in one
/// visual system. Anything it cannot read is an issue with a line number and, where it can guess, the fix.
public enum FlowParser {
    public static let maxNodes = 80
    public static let maxEdges = 200
    public static let maxSteps = 60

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

    mutating func read(_ raw: String, line: Int) {
        let s = FlowSyntax.stripComment(raw).trimmingCharacters(in: .whitespaces)
        if s.isEmpty { return }
        if s == "}" {
            if openGroup == nil { fail(line, "`}` without an open group") }
            openGroup = nil
            return
        }
        let word = FlowSyntax.leadingWord(s)
        guard Self.reserved.contains(word) else { return readDeclaration(s, line) }
        let rest = s.dropFirst(word.count).trimmingCharacters(in: .whitespaces)
        if rest.hasPrefix(":") { return fail(line, "`\(word)` is a reserved word and cannot be a node id") }
        switch word {
        case "flow": readDirection(rest, line)
        case "group": readGroup(rest, line)
        case "step": readStep(rest, line)
        default: readVerb(word, rest, line)
        }
    }

    mutating func finish() {
        if let open = openGroup { fail(diagram.groups[open].line, "group `\(diagram.groups[open].id)` is never closed with `}`") }
        if diagram.nodes.isEmpty && issues.isEmpty { fail(1, "the diagram has no nodes") }
    }

    private mutating func readDirection(_ rest: String, _ line: Int) {
        let value = rest.lowercased()
        if let direction = FlowDiagram.Direction(rawValue: value) { diagram.direction = direction; return }
        issues.append(FlowParser.directionIssue(for: rest, line: line))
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
        guard !diagram.steps.isEmpty else { return fail(line, "`\(verb)` only works inside a step") }
        let colon = body.firstIndex(of: ":")
        let head = (colon.map { String(body[..<$0]) } ?? body).trimmingCharacters(in: .whitespaces)
        let value = colon.map { FlowSyntax.unquote(String(body[body.index(after: $0)...])) }
        let step = diagram.steps.count - 1

        switch verb {
        case "show": diagram.steps[step].ops.append(.show(targets(body, line, allowEdges: true)))
        case "hide": diagram.steps[step].ops.append(.hide(targets(body, line, allowEdges: true)))
        case "focus": diagram.steps[step].ops.append(.focus(targets(body, line, allowEdges: false)))
        case "set":
            guard let value, !value.isEmpty else { return fail(line, "write `set id: New label`") }
            guard let index = knownNode(head, line) else { return }
            diagram.nodes[index].labels.append(value)
            diagram.steps[step].ops.append(.set(node: head, label: value))
        case "tag":
            let found = targets(head, line, allowEdges: false)
            for id in nodeIDs(found) { if let index = nodeAt[id] { diagram.nodes[index].tags.append(value ?? "") } }
            diagram.steps[step].ops.append(.tag(found, value ?? ""))
        case "mark":
            let parsed = FlowSyntax.parseTone(value ?? "", line: line)
            if let issue = parsed.issue { return issues.append(issue) }
            diagram.steps[step].ops.append(.mark(targets(head, line, allowEdges: false), parsed.tone))
        case "send":
            guard let pair = FlowSyntax.pair(head) else { return fail(line, "write `send a -> b: label`") }
            guard knownNode(pair.0, line) != nil, knownNode(pair.1, line) != nil else { return }
            guard let found = edge(from: pair.0, to: pair.1) else {
                return fail(line, "no edge between `\(pair.0)` and `\(pair.1)`. Declare `\(pair.0) -> \(pair.1)` first")
            }
            if stepSendEdges.contains(found.index) {
                let existing = diagram.edges[found.index]
                let type = existing.kind == .forward ? "" : " {type: \(existing.kind.rawValue)}"
                return fail(line, "edge `\(existing.from) -> \(existing.to)\(type)` already has a `send` in this step; an edge can only carry one `send` per step. Use separate steps for sequential messages")
            }
            stepSendEdges.insert(found.index)
            let label = value.flatMap { $0.isEmpty ? nil : $0 }
            if let label { diagram.edges[found.index].labels.append(label) }
            diagram.steps[step].ops.append(.send(edge: found.index, against: found.against, label: label, to: pair.1))
        default: break
        }
    }

    private mutating func targets(_ list: String, _ line: Int, allowEdges: Bool) -> [FlowTarget] {
        let parts = FlowSyntax.parseList(list)
        if parts.isEmpty { fail(line, allowEdges ? "name at least one node, group or edge" : "name at least one node or group") }
        var out: [FlowTarget] = []
        for part in parts {
            let block = FlowSyntax.attributeBlock(part)
            let target = block?.rest ?? part
            if let pair = FlowSyntax.pair(target) {
                guard allowEdges else { fail(line, "this takes nodes or groups, not edges"); continue }
                var kind: FlowEdgeKind?
                if let block {
                    let parsed = parseEdgeTargetKind(block.inner, line)
                    guard parsed.valid else { continue }
                    kind = parsed.kind
                }
                guard knownNode(pair.0, line) != nil, knownNode(pair.1, line) != nil else { continue }
                if let index = edge(matching: pair.0, kind: kind, to: pair.1) {
                    out.append(.edge(index))
                } else if let kind {
                    fail(line, "no edge `\(pair.0) -> \(pair.1) {type: \(kind.rawValue)}`")
                } else {
                    fail(line, "no edge `\(pair.0) -> \(pair.1)`")
                }
            } else if let hint = FlowSyntax.legacyEdgeHint(target) {
                if allowEdges { fail(line, "cannot read edge `\(part)`.\(hint)") }
                else { fail(line, "this takes nodes or groups, not edges") }
            } else if block != nil {
                fail(line, "only edge targets take `{type: ...}`")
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
            case .edge: []
            }
        }
    }

    private mutating func knownNode(_ id: String, _ line: Int) -> Int? {
        if let index = nodeAt[id] { return index }
        let guess = FlowSyntax.closest(id, in: Array(nodeAt.keys))
        fail(line, "unknown node `\(id)`" + (guess.map { ", did you mean `\($0)`?" } ?? ". Declare it first: `\(id): Label`"))
        return nil
    }

    private func edge(from x: String, to y: String) -> (index: Int, against: Bool)? {
        // Prefer an edge whose natural direction is x -> y.
        if let index = diagram.edges.firstIndex(where: { $0.points(from: x, to: y) }) {
            return (index, diagram.edges[index].from != x)
        }
        // Then a symmetric (<-> or --) edge connecting x and y.
        if let index = diagram.edges.firstIndex(where: { $0.kind.isSymmetric && $0.connects(x, y) }) {
            return (index, diagram.edges[index].from != x)
        }
        // Finally, an opposite-direction edge connecting x and y.
        if let index = diagram.edges.firstIndex(where: { $0.connects(x, y) }) {
            return (index, diagram.edges[index].from != x)
        }
        return nil
    }

    private func edge(matching a: String, kind: FlowEdgeKind?, to b: String) -> Int? {
        // plain `a -> b` resolves like `send`, so old notes that name an edge backwards still read
        guard let kind else { return edge(from: a, to: b)?.index }
        if kind.isSymmetric {
            return diagram.edges.firstIndex { $0.kind == kind && $0.connects(a, b) }
        }
        let (src, dst) = kind == .forward ? (a, b) : (b, a)
        return diagram.edges.firstIndex { $0.points(from: src, to: dst) }
    }

    private func duplicateEdgeMessage(from a: String, kind: FlowEdgeKind, to b: String) -> String? {
        if kind.isSymmetric {
            guard let existing = diagram.edges.first(where: { $0.kind.isSymmetric && $0.connects(a, b) }) else { return nil }
            if existing.kind == kind {
                let article = kind == .undirected ? "an" : "a"
                return "\(article) \(kind.rawValue) edge between `\(a)` and `\(b)` is already declared on line \(existing.line)"
            }
            return "a symmetric (`\(existing.kind.rawValue)`) edge between `\(a)` and `\(b)` is already declared on line \(existing.line)"
        }
        let (src, dst) = kind == .forward ? (a, b) : (b, a)
        guard let existing = diagram.edges.first(where: { $0.points(from: src, to: dst) }) else { return nil }
        if existing.from == a && existing.to == b && existing.kind == kind {
            let suffix = kind == .forward ? "" : " {type: \(kind.rawValue)}"
            return "`\(a) -> \(b)\(suffix)` is already declared on line \(existing.line)"
        }
        return "an edge pointing from `\(src)` to `\(dst)` is already declared on line \(existing.line)"
    }

    private mutating func parseAttributes(_ inner: String, _ line: Int) -> (attrs: [(key: String, value: String)], valid: Bool) {
        let parsed = FlowSyntax.parseAttributes(inner, line: line)
        issues.append(contentsOf: parsed.issues)
        return (parsed.attrs, parsed.issues.isEmpty)
    }

    private mutating func parseEdgeKind(_ value: String, _ line: Int) -> FlowEdgeKind? {
        if let kind = FlowEdgeKind(rawValue: value) { return kind }
        let guess = Self.edgeKindAliases[value] ?? FlowSyntax.closest(value, in: Self.edgeKinds)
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
            attributes = parseAttributes(block.inner, line).attrs
        }
        let colon = s.firstIndex(of: ":")
        let head = (colon.map { String(s[..<$0]) } ?? s).trimmingCharacters(in: .whitespaces)
        let label = colon.map { FlowSyntax.unquote(String(s[s.index(after: $0)...])) } ?? ""
        let enter = diagram.steps.count - 1

        if let ids = FlowSyntax.arrowChain(head) {
            var kind = FlowEdgeKind.forward
            var typeIsValid = true
            var dashed = false
            for (key, value) in attributes {
                if key == "type" {
                    if let parsed = parseEdgeKind(value, line) { kind = parsed } else { typeIsValid = false }
                } else if key == "style" {
                    if value == "dashed" || value == "solid" { dashed = value == "dashed" }
                    else { fail(line, "style must be `dashed` or `solid`") }
                } else {
                    fail(line, "edges take `type` or `style`, got `\(key)`")
                }
            }
            for (a, b) in zip(ids, ids.dropFirst()) {
                guard knownNode(a, line) != nil, knownNode(b, line) != nil else { continue }
                if a == b { fail(line, "`\(a)` cannot point at itself"); continue }
                if let conflict = duplicateEdgeMessage(from: a, kind: kind, to: b) {
                    //an unreadable type is already reported, and the existing edge still serves later sends
                    if typeIsValid { fail(line, conflict) }
                    continue
                }
                if diagram.edges.count >= FlowParser.maxEdges { fail(line, "a diagram can have at most \(FlowParser.maxEdges) edges"); continue }
                diagram.edges.append(FlowEdge(from: a, to: b, kind: kind, label: label, dashed: dashed, enter: enter, line: line,
                                              labels: label.isEmpty ? [] : [label]))
            }
            return
        } else if FlowSyntax.isID(head) {
            if let earlier = nodeAt[head].map({ diagram.nodes[$0].line }) ?? groupAt[head].map({ diagram.groups[$0].line }) {
                return fail(line, "`\(head)` is already declared on line \(earlier)")
            }
            var shape = FlowShape.box
            for (key, value) in attributes {
                if key != "shape" { fail(line, "nodes take `shape`, got `\(key)`") }
                else if let known = FlowShape(rawValue: value) { shape = known }
                else {
                    let guess = Self.shapeAliases[value] ?? FlowSyntax.closest(value, in: Self.shapes)
                    fail(line, "shape must be one of \(Self.shapes.joined(separator: ", "))" + FlowSyntax.didYouMean(guess))
                }
            }
            if diagram.nodes.count >= FlowParser.maxNodes { return fail(line, "a diagram can have at most \(FlowParser.maxNodes) nodes") }
            let shown = label.isEmpty ? head : label
            nodeAt[head] = diagram.nodes.count
            diagram.nodes.append(FlowNode(id: head, label: shown, shape: shape, group: openGroup.map { diagram.groups[$0].id },
                                          enter: enter, line: line, labels: [shown]))
            if let open = openGroup { diagram.groups[open].members.append(head) }
            return
        }

        var hint = ""
        if statement.contains("-->") || statement.contains("<--") || statement.contains("==>") || statement.contains("-.->") || statement.contains("---") {
            hint = " Edges are written `a -> b: label`."
        } else if let edgeHint = FlowSyntax.legacyEdgeHint(head) {
            hint = edgeHint
        } else if statement.contains("[") || statement.contains("(") {
            hint = " Nodes are written `id: Label {shape: box}`."
        }
        fail(line, "cannot read this line." + hint)
    }
}
