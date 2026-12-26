import Foundation

/// Shared arrow and node-declaration reading for `flow mind` and `flow sankey`,
/// where arrows declare their endpoints on first use and labels may appear before or after.
enum FlowArrowItems {
    struct ArrowSpec: Sendable, Equatable {
        var from: String
        var to: String
        var number: Double?
        var line: Int
    }

    static let reservedWords: Set<String> = [
        "unit", "step", "group", "send", "show", "hide", "set", "tag", "mark", "focus",
    ]

    /// Expands `a -> b -> c` and comma fan-out `a -> b, c` into directed `(from, to)` pairs.
    /// Reports quoted endpoints, invalid arrows, and non-id tokens with line numbers.
    static func parseArrows(
        _ rawHead: String,
        line: Int,
        example: String
    ) -> (pairs: [(from: String, to: String)], issues: [FlowIssue]) {
        if FlowSyntax.hasInvalidArrow(rawHead) {
            return ([], [FlowIssue(line: line, message: "write arrows with `->`, such as `\(example)`")])
        }
        let segments = rawHead.components(separatedBy: "->").map { $0.trimmingCharacters(in: .whitespaces) }
        guard segments.count >= 2 else {
            return ([], [FlowIssue(line: line, message: "write arrows with `->`, such as `\(example)`")])
        }

        var issues: [FlowIssue] = []
        var groups: [[String]] = []
        var quotedSeen = false

        for segment in segments {
            let parts = FlowSyntax.parseList(segment, dropEmpty: false)
            if parts.isEmpty || parts.contains(where: \.isEmpty) {
                issues.append(FlowIssue(line: line, message: "missing node name on arrow. Write `\(example)`"))
                return ([], issues)
            }
            var ids: [String] = []
            for part in parts {
                if part.hasPrefix("\"") || part.hasSuffix("\"") {
                    quotedSeen = true
                    let clean = FlowSyntax.unquote(part)
                    let hintID = suggestedID(from: clean)
                    issues.append(FlowIssue(
                        line: line,
                        message: "quoted names are not supported on arrows (`\(part)`). Declare `\(hintID): \(clean)` on its own line and use `\(hintID)` on the arrow"
                    ))
                    continue
                }
                guard FlowSyntax.isID(part) else {
                    let hintID = suggestedID(from: part)
                    issues.append(FlowIssue(
                        line: line,
                        message: "`\(part)` is not a valid node id. Use letters, digits, `_` or `-`. Declare `\(hintID): \(part)` on its own line and use `\(hintID)` on the arrow"
                    ))
                    continue
                }
                if reservedWords.contains(part) {
                    issues.append(FlowIssue(line: line, message: "`\(part)` is a reserved word and cannot be a node id"))
                    continue
                }
                ids.append(part)
            }
            groups.append(ids)
        }

        guard issues.isEmpty || (!quotedSeen && groups.allSatisfy { !$0.isEmpty }) else {
            return ([], issues)
        }
        guard issues.isEmpty else { return ([], issues) }

        var pairs: [(from: String, to: String)] = []
        for i in 0..<(groups.count - 1) {
            for from in groups[i] {
                for to in groups[i + 1] {
                    pairs.append((from, to))
                }
            }
        }
        return (pairs, issues)
    }

    /// Parses a node declaration (`id: Label` or bare `id`) and checks duplicate label declarations.
    /// Allows a label declaration to come before or after an arrow first used the id.
    static func registerNode(
        id: String,
        label: String?,
        line: Int,
        step: Int,
        maxNodes: Int,
        doc: inout FlowItemDoc,
        nodeIDs: inout [String],
        nodeSet: inout Set<String>,
        labeledAt: inout [String: Int],
        isExplicitDeclaration: Bool
    ) {
        if let label, !label.isEmpty {
            if let earlier = labeledAt[id] {
                doc.fail(line, "`\(id)` already has a label declared on line \(earlier)")
                return
            }
            labeledAt[id] = line
            if nodeSet.contains(id), let idx = doc.itemIndex(id) {
                doc.items[idx].label = label
                doc.items[idx].labels = [label]
                return
            }
        } else if isExplicitDeclaration {
            if let earlier = labeledAt[id] {
                doc.fail(line, "`\(id)` is already declared on line \(earlier)")
                return
            }
        }

        if nodeSet.contains(id) {
            return
        }
        if nodeIDs.count >= maxNodes {
            doc.fail(line, "this figure can have at most \(maxNodes) nodes")
            return
        }
        let shown = (label?.isEmpty == false ? label! : id)
        if doc.addItem(FlowItem(id: id, label: shown, enter: step, line: line)) != nil {
            nodeIDs.append(id)
            nodeSet.insert(id)
        }
    }

    static func sendUnsupportedIssue(line: Int, formName: String) -> FlowIssue {
        FlowIssue(line: line, message: "`send` is not supported in `\(formName)`; it only works in `flow right`, `flow down` and `sequence`")
    }

    static func suggestedID(from label: String) -> String {
        let ascii = label.lowercased().compactMap { c -> Character? in
            if c.isASCII && (c.isLetter || c.isNumber) { return c }
            if c == " " || c == "-" || c == "_" { return "_" }
            return nil
        }
        var out = String(ascii)
        while out.contains("__") { out = out.replacingOccurrences(of: "__", with: "_") }
        out = out.trimmingCharacters(in: CharacterSet(charactersIn: "_"))
        guard let first = out.first else { return "node" }
        return first.isNumber ? "n_\(out)" : out
    }
}
