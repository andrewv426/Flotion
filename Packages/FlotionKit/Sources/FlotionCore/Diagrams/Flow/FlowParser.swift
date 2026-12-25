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

    public static func parse(_ source: String) -> (diagram: FlowDiagram, issues: [FlowIssue]) {
        var reader = Reader()
        for (index, line) in source.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated() {
            reader.read(String(line), line: index + 1)
        }
        reader.finish()
        return (reader.diagram, reader.issues)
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
    private static let toneAliases = ["green": "good", "success": "good", "ok": "good", "red": "bad", "error": "bad", "danger": "bad",
                                      "yellow": "warn", "orange": "warn", "warning": "warn", "blue": "accent", "highlight": "accent",
                                      "gray": "muted", "grey": "muted", "clear": "none"]
    private static let tones = FlowTone.allCases.map(\.rawValue) + ["none"]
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
        let s = Self.stripComment(raw).trimmingCharacters(in: .whitespaces)
        if s.isEmpty { return }
        if s == "}" {
            if openGroup == nil { fail(line, "`}` without an open group") }
            openGroup = nil
            return
        }
        let word = Self.leadingWord(s)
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
        let alias = ["lr": "right", "tb": "down", "td": "down", "horizontal": "right", "vertical": "down"][value]
        fail(line, "direction must be `right` or `down`" + (alias.map { ", did you mean `flow \($0)`?" } ?? ""))
    }

    private mutating func readGroup(_ rest: String, _ line: Int) {
        let help = "write a group as `group id \"Title\" {` and close it with `}` on its own line"
        guard rest.hasSuffix("{") else { return fail(line, help) }
        let body = rest.dropLast().trimmingCharacters(in: .whitespaces)
        let id = Self.leadingWord(body)
        guard !id.isEmpty else { return fail(line, help) }
        var title = body.dropFirst(id.count).trimmingCharacters(in: .whitespaces)
        if title.hasPrefix(":") { title = title.dropFirst().trimmingCharacters(in: .whitespaces) }
        if openGroup != nil { return fail(line, "groups cannot be nested") }
        if !diagram.steps.isEmpty { return fail(line, "declare groups before the first step") }
        if groupAt[id] != nil || nodeAt[id] != nil { return fail(line, "`\(id)` is already declared") }
        let unquoted = Self.unquote(title)
        groupAt[id] = diagram.groups.count
        openGroup = diagram.groups.count
        diagram.groups.append(FlowGroup(id: id, title: unquoted.isEmpty ? id : unquoted, line: line))
    }

    private mutating func readStep(_ rest: String, _ line: Int) {
        if let open = openGroup {
            fail(line, "close group `\(diagram.groups[open].id)` with `}` before the first step")
            openGroup = nil
        }
        var title = rest, caption = ""
        if rest.hasPrefix("\""), let close = rest.dropFirst().firstIndex(of: "\"") {
            title = String(rest[rest.index(after: rest.startIndex)..<close])
            let after = rest[rest.index(after: close)...].trimmingCharacters(in: .whitespaces)
            if after.hasPrefix(":") { caption = String(after.dropFirst()) }
            else if !after.isEmpty { fail(line, "a step is written `step \"Title\": caption`") }
        } else if let split = rest.range(of: ": ") {
            title = String(rest[..<split.lowerBound])
            caption = String(rest[split.upperBound...])
        } else if rest.hasSuffix(":") {
            title = String(rest.dropLast())
        }
        title = title.trimmingCharacters(in: .whitespaces)
        if title.isEmpty { fail(line, "a step needs a title: `step \"Title\": caption`") }
        //clear before the maxSteps guard so oversized steps don't bleed prior sends into later lines
        stepSendEdges.removeAll(keepingCapacity: true)
        if diagram.steps.count >= FlowParser.maxSteps { return fail(line, "a diagram can have at most \(FlowParser.maxSteps) steps") }
        diagram.steps.append(FlowStep(title: title, caption: caption.trimmingCharacters(in: .whitespaces), line: line))
    }

    // MARK: Step verbs

    private mutating func readVerb(_ verb: String, _ body: String, _ line: Int) {
        guard !diagram.steps.isEmpty else { return fail(line, "`\(verb)` only works inside a step") }
        let colon = body.firstIndex(of: ":")
        let head = (colon.map { String(body[..<$0]) } ?? body).trimmingCharacters(in: .whitespaces)
        let value = colon.map { Self.unquote(String(body[body.index(after: $0)...])) }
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
            let name = (value ?? "").lowercased()
            guard Self.tones.contains(name) else {
                let guess = Self.toneAliases[name] ?? Self.closest(name, in: Self.tones)
                return fail(line, "tone must be one of \(Self.tones.joined(separator: ", "))" + Self.didYouMean(guess))
            }
            diagram.steps[step].ops.append(.mark(targets(head, line, allowEdges: false), FlowTone(rawValue: name)))
        case "send":
            guard let pair = Self.pair(head) else { return fail(line, "write `send a -> b: label`") }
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
        let parts = Self.splitTopLevel(list, by: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if parts.isEmpty { fail(line, "name at least one node") }
        var out: [FlowTarget] = []
        for part in parts {
            let block = Self.attributeBlock(part)
            let target = block?.rest ?? part
            if let pair = Self.pair(target) {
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
            } else if let hint = Self.legacyEdgeHint(target) {
                if allowEdges { fail(line, "cannot read edge `\(part)`.\(hint)") }
                else { fail(line, "this takes nodes or groups, not edges") }
            } else if block != nil {
                fail(line, "only edge targets take `{type: ...}`")
            } else if nodeAt[part] != nil {
                out.append(.node(part))
            } else if groupAt[part] != nil {
                out.append(.group(part))
            } else {
                fail(line, "unknown node or group `\(part)`" + Self.didYouMean(Self.closest(part, in: Array(nodeAt.keys) + Array(groupAt.keys))))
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
        let guess = Self.closest(id, in: Array(nodeAt.keys))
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
        guard let kind else {
            // plain `a -> b` matches an edge pointing a -> b first, then a symmetric edge
            if let index = diagram.edges.firstIndex(where: { $0.points(from: a, to: b) }) { return index }
            return diagram.edges.firstIndex { $0.kind.isSymmetric && $0.connects(a, b) }
        }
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
        var out: [(key: String, value: String)] = []
        var valid = true
        for part in inner.split(whereSeparator: { $0 == "," || $0 == ";" }).map({ $0.trimmingCharacters(in: .whitespaces) }) where !part.isEmpty {
            let pieces = part.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if pieces.count == 2, !pieces[0].isEmpty, pieces[0].allSatisfy(\.isLetter), !pieces[1].isEmpty {
                out.append((pieces[0].lowercased(), pieces[1].lowercased()))
            } else {
                fail(line, "attributes are written `{key: value}`, got `\(part)`")
                valid = false
            }
        }
        return (out, valid)
    }

    private mutating func parseEdgeKind(_ value: String, _ line: Int) -> FlowEdgeKind? {
        if let kind = FlowEdgeKind(rawValue: value) { return kind }
        let guess = Self.edgeKindAliases[value] ?? Self.closest(value, in: Self.edgeKinds)
        fail(line, "type must be one of \(Self.edgeKinds.joined(separator: ", "))" + Self.didYouMean(guess))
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
        if let block = Self.attributeBlock(s) {
            s = block.rest
            attributes = parseAttributes(block.inner, line).attrs
        }
        let colon = s.firstIndex(of: ":")
        let head = (colon.map { String(s[..<$0]) } ?? s).trimmingCharacters(in: .whitespaces)
        let label = colon.map { Self.unquote(String(s[s.index(after: $0)...])) } ?? ""
        let enter = diagram.steps.count - 1

        if let ids = Self.arrowChain(head) {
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
        } else if Self.isID(head) {
            if let earlier = nodeAt[head].map({ diagram.nodes[$0].line }) ?? groupAt[head].map({ diagram.groups[$0].line }) {
                return fail(line, "`\(head)` is already declared on line \(earlier)")
            }
            var shape = FlowShape.box
            for (key, value) in attributes {
                if key != "shape" { fail(line, "nodes take `shape`, got `\(key)`") }
                else if let known = FlowShape(rawValue: value) { shape = known }
                else {
                    let guess = Self.shapeAliases[value] ?? Self.closest(value, in: Self.shapes)
                    fail(line, "shape must be one of \(Self.shapes.joined(separator: ", "))" + Self.didYouMean(guess))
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
        } else if let edgeHint = Self.legacyEdgeHint(head) {
            hint = edgeHint
        } else if statement.contains("[") || statement.contains("(") {
            hint = " Nodes are written `id: Label {shape: box}`."
        }
        fail(line, "cannot read this line." + hint)
    }

    // MARK: Text helpers

    private static func isIDStart(_ c: Character) -> Bool { c.isASCII && (c.isLetter || c == "_") }
    private static func isIDPart(_ c: Character) -> Bool { c.isASCII && (c.isLetter || c.isNumber || c == "_" || c == "-") }

    static func isID(_ s: String) -> Bool {
        guard let first = s.first, isIDStart(first) else { return false }
        return s.allSatisfy(isIDPart)
    }

    private static func leadingWord(_ s: String) -> String {
        guard let first = s.first, isIDStart(first) else { return "" }
        return String(s.prefix(while: isIDPart))
    }

    private static func hasInvalidArrow(_ s: String) -> Bool {
        s.contains("-->") || s.contains("<--") || s.contains("-.->") || s.contains("<->")
    }

    private static func legacyEdgeHint(_ s: String) -> String? {
        if s.contains("<->") { return " Use `a -> b {type: bidirectional}` for a two-way edge." }
        if s.contains("<-") && !s.contains("<--") { return " Use `a -> b {type: backward}` for a backward edge." }
        if s.contains(" -- ") || s.hasSuffix(" --") { return " Use `a -> b {type: undirected}` for an undirected edge." }
        return nil
    }

    /// `a -> b -> c` where every segment is a valid id.
    private static func arrowChain(_ s: String) -> [String]? {
        guard s.contains("->"), !hasInvalidArrow(s) else { return nil }
        let ids = s.components(separatedBy: "->").map { $0.trimmingCharacters(in: .whitespaces) }
        guard ids.count >= 2, ids.allSatisfy(isID) else { return nil }
        return ids
    }

    /// `a -> b` with both sides valid ids.
    private static func pair(_ s: String) -> (String, String)? {
        guard let ids = arrowChain(s), ids.count == 2 else { return nil }
        return (ids[0], ids[1])
    }

    /// Splits by `separator` outside `{...}` so comma-separated attributes inside an edge target stay together.
    private static func splitTopLevel(_ s: String, by separator: Character) -> [String] {
        var out: [String] = []
        var start = s.startIndex
        var depth = 0
        for index in s.indices {
            let c = s[index]
            if c == "{" { depth += 1 }
            else if c == "}", depth > 0 { depth -= 1 }
            else if c == separator, depth == 0 {
                out.append(String(s[start..<index]))
                start = s.index(after: index)
            }
        }
        out.append(String(s[start...]))
        return out
    }

    /// `#` starts a comment when it begins the line or follows a space, outside quotes.
    private static func stripComment(_ s: String) -> String {
        var quoted = false
        var previous: Character = " "
        for index in s.indices {
            let c = s[index]
            if c == "\"" { quoted.toggle() }
            else if c == "#", !quoted, previous.isWhitespace { return String(s[..<index]) }
            previous = c
        }
        return s
    }

    private static func unquote(_ s: String) -> String {
        let t = s.trimmingCharacters(in: .whitespaces)
        return t.count >= 2 && t.hasPrefix("\"") && t.hasSuffix("\"") ? String(t.dropFirst().dropLast()) : t
    }

    /// A trailing `{...}` that is not inside a quoted label.
    private static func attributeBlock(_ s: String) -> (rest: String, inner: String)? {
        guard s.hasSuffix("}"), let open = s.lastIndex(of: "{") else { return nil }
        let inner = s[s.index(after: open)..<s.index(before: s.endIndex)]
        guard !inner.contains("}"), s[..<open].filter({ $0 == "\"" }).count % 2 == 0 else { return nil }
        return (s[..<open].trimmingCharacters(in: .whitespaces), String(inner))
    }

    private static func didYouMean(_ guess: String?) -> String { guess.map { ", did you mean `\($0)`?" } ?? "" }

    /// The option within two edits of `word`, if there is one. Short words get less leeway, and one- or
    /// two-letter words none: every other short id is "close" to them, which would only mislead.
    private static func closest(_ word: String, in options: [String]) -> String? {
        let a = Array(word.lowercased())
        var best: String?
        var bestDistance = a.count <= 2 ? 1 : a.count <= 4 ? 2 : 3
        for option in options.sorted() {
            let b = Array(option.lowercased())
            var row = Array(0...b.count)
            for i in 0..<a.count {
                var previous = row[0]
                row[0] = i + 1
                for j in 0..<b.count {
                    let current = row[j + 1]
                    row[j + 1] = min(row[j + 1] + 1, row[j] + 1, previous + (a[i] == b[j] ? 0 : 1))
                    previous = current
                }
            }
            if row[b.count] < bestDistance { bestDistance = row[b.count]; best = option }
        }
        return best
    }
}
