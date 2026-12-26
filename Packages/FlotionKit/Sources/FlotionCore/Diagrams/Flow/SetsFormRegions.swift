import Foundation

/// Region expressions for `sets`: `a & b`, `a | b`, `a only`, `outside`, and parentheses.
extension SetsForm {
    // MARK: Region Expression Parsing

    static func isRegionHead(_ head: String) -> Bool {
        if head == "outside" || head.hasPrefix("outside ") || head.hasSuffix(" only") { return true }
        return head.contains { "&|\u{2229}\u{222A}()".contains($0) }
    }

    struct ParsedRegion {
        var raw: String
        var masks: Set<Int>
        var mentionedBits: Int
        var isComplement: Bool
        var hasOnly: Bool
        var hasOperator: Bool
        var singleSetIndex: Int?
    }

    static func parseRegion(
        _ raw: String,
        line: Int,
        setIndexByID: [String: Int],
        sets: [SetsSetDecl],
        constraints: [SetsConstraint],
        possibleMasks: Set<Int>,
        showBox: inout Bool,
        issues: inout [FlowIssue]
    ) -> ParsedRegion? {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else {
            issues.append(FlowIssue(line: line, message: "expected a set or region name"))
            return nil
        }
        guard trimmed.count <= maxExprLength else {
            issues.append(FlowIssue(line: line, message: "region expression is too long (max \(maxExprLength) characters)"))
            return nil
        }

        if trimmed == "outside" {
            showBox = true
            return ParsedRegion(
                raw: "outside",
                masks: [0],
                mentionedBits: 0,
                isComplement: true,
                hasOnly: false,
                hasOperator: false,
                singleSetIndex: nil
            )
        }

        var working = trimmed
        var isComplement = false
        if working.hasPrefix("outside ") {
            isComplement = true
            showBox = true
            working = String(working.dropFirst("outside ".count)).trimmingCharacters(in: .whitespaces)
            if working.isEmpty {
                issues.append(FlowIssue(line: line, message: "write a region after `outside`, such as `outside a` or `outside a | b`"))
                return nil
            }
        }

        var hasOnly = false
        if working.hasSuffix(" only") {
            if isComplement {
                issues.append(FlowIssue(line: line, message: "do not combine `outside` with `only`; write `outside a` or `outside`"))
                return nil
            }
            hasOnly = true
            working = String(working.dropLast(" only".count)).trimmingCharacters(in: .whitespaces)
            if working.isEmpty {
                issues.append(FlowIssue(line: line, message: "write a set or region before `only`, such as `a only`"))
                return nil
            }
        }

        let tokens = tokenize(working)
        guard let tokens else {
            issues.append(FlowIssue(line: line, message: "cannot read region `\(trimmed)`"))
            return nil
        }
        if tokens.isEmpty {
            issues.append(FlowIssue(line: line, message: "cannot read region `\(trimmed)`"))
            return nil
        }
        if tokens.count > maxExprTokens {
            issues.append(FlowIssue(line: line, message: "region expression `\(trimmed)` is too complex"))
            return nil
        }

        var parser = RegionExprParser(tokens: tokens, setIndexByID: setIndexByID, allSetIDs: sets.map(\.id), setCount: sets.count, line: line)
        guard let result = parser.parse() else {
            issues.append(contentsOf: parser.issues)
            return nil
        }

        var masks = result.masks
        if hasOnly {
            masks = onlyMasks(masks, mentioned: result.mentionedBits, possibleMasks: possibleMasks, setCount: sets.count)
        }
        if isComplement {
            let universe = Set(0..<(1 << sets.count))
            masks = universe.subtracting(masks)
        }

        let realizable = masks.intersection(possibleMasks)
        if realizable.isEmpty {
            let reason = emptyRegionReason(raw: trimmed, rawMasks: masks, sets: sets, constraints: constraints)
            issues.append(FlowIssue(line: line, message: reason))
            return nil
        }

        let hasOp = tokens.contains { $0 == .and || $0 == .or }
        let singleIdx: Int? = (tokens.count == 1 && !hasOnly && !isComplement) ? parser.firstSetIndex : nil
        return ParsedRegion(
            raw: trimmed,
            masks: realizable,
            mentionedBits: result.mentionedBits,
            isComplement: isComplement,
            hasOnly: hasOnly,
            hasOperator: hasOp,
            singleSetIndex: singleIdx
        )
    }

    /// `X only`: inside X and outside every other set, except sets that contain all of X.
    /// So `z only` with `z in q` is Z without N, and the strict reading is never what anyone means.
    static func onlyMasks(_ masks: Set<Int>, mentioned: Int, possibleMasks: Set<Int>, setCount: Int) -> Set<Int> {
        let base = masks.intersection(possibleMasks)
        var excluded = 0
        for i in 0..<setCount where mentioned & (1 << i) == 0 {
            let bit = 1 << i
            let containsAll = !base.isEmpty && base.allSatisfy { $0 & bit != 0 }
            if !containsAll { excluded |= bit }
        }
        return masks.filter { $0 & excluded == 0 }
    }

    enum ExprToken: Equatable {
        case id(String)
        case and
        case or
        case lParen
        case rParen
    }

    static func tokenize(_ s: String) -> [ExprToken]? {
        var out: [ExprToken] = []
        var i = s.startIndex
        while i < s.endIndex {
            let c = s[i]
            if c.isWhitespace {
                i = s.index(after: i)
            } else if c == "&" || c == "\u{2229}" {
                out.append(.and)
                i = s.index(after: i)
            } else if c == "|" || c == "\u{222A}" {
                out.append(.or)
                i = s.index(after: i)
            } else if c == "(" {
                out.append(.lParen)
                i = s.index(after: i)
            } else if c == ")" {
                out.append(.rParen)
                i = s.index(after: i)
            } else if FlowSyntax.isIDStart(c) {
                var end = s.index(after: i)
                while end < s.endIndex && FlowSyntax.isIDPart(s[end]) {
                    end = s.index(after: end)
                }
                out.append(.id(String(s[i..<end])))
                i = end
            } else {
                return nil
            }
        }
        return out
    }

    struct RegionExprParser {
        let tokens: [ExprToken]
        let setIndexByID: [String: Int]
        let allSetIDs: [String]
        let setCount: Int
        let line: Int
        var pos = 0
        var depth = 0
        var issues: [FlowIssue] = []
        var firstSetIndex: Int?

        mutating func parse() -> (masks: Set<Int>, mentionedBits: Int)? {
            guard let res = parseOr() else { return nil }
            if pos < tokens.count {
                issues.append(FlowIssue(line: line, message: "unexpected token in region expression"))
                return nil
            }
            return res
        }

        private mutating func parseOr() -> (masks: Set<Int>, mentionedBits: Int)? {
            guard var acc = parseAnd() else { return nil }
            while pos < tokens.count, tokens[pos] == .or {
                pos += 1
                guard let rhs = parseAnd() else { return nil }
                acc = (acc.masks.union(rhs.masks), acc.mentionedBits | rhs.mentionedBits)
            }
            return acc
        }

        private mutating func parseAnd() -> (masks: Set<Int>, mentionedBits: Int)? {
            guard var acc = parseFactor() else { return nil }
            while pos < tokens.count, tokens[pos] == .and {
                pos += 1
                guard let rhs = parseFactor() else { return nil }
                acc = (acc.masks.intersection(rhs.masks), acc.mentionedBits | rhs.mentionedBits)
            }
            return acc
        }

        private mutating func parseFactor() -> (masks: Set<Int>, mentionedBits: Int)? {
            guard pos < tokens.count else {
                issues.append(FlowIssue(line: line, message: "expected a set name in region expression"))
                return nil
            }
            switch tokens[pos] {
            case .id(let name):
                pos += 1
                if reservedWords.contains(name) {
                    issues.append(FlowIssue(line: line, message: "`\(name)` is a reserved word and cannot be used as a set name in a region"))
                    return nil
                }
                guard let idx = setIndexByID[name] else {
                    issues.append(FlowIssue(line: line, message: "unknown set `\(name)`" + FlowSyntax.didYouMean(FlowSyntax.closest(name, in: allSetIDs))))
                    return nil
                }
                if firstSetIndex == nil { firstSetIndex = idx }
                let bit = 1 << idx
                let masks = Set((0..<(1 << setCount)).filter { ($0 & bit) != 0 })
                return (masks, bit)
            case .lParen:
                depth += 1
                if depth > maxExprDepth {
                    issues.append(FlowIssue(line: line, message: "region expression is nested too deeply"))
                    return nil
                }
                pos += 1
                guard let inner = parseOr() else { return nil }
                guard pos < tokens.count, tokens[pos] == .rParen else {
                    issues.append(FlowIssue(line: line, message: "missing closing `)` in region expression"))
                    return nil
                }
                pos += 1
                depth -= 1
                return inner
            default:
                issues.append(FlowIssue(line: line, message: "expected a set name in region expression"))
                return nil
            }
        }
    }

    static func emptyRegionReason(raw: String, rawMasks: Set<Int>, sets: [SetsSetDecl], constraints: [SetsConstraint]) -> String {
        for c in constraints {
            switch c.kind {
            case .apart:
                let b1 = 1 << c.left, b2 = 1 << c.right
                if rawMasks.allSatisfy({ ($0 & b1) != 0 && ($0 & b2) != 0 }) {
                    return "`\(raw)` is empty because `\(sets[c.left].id)` and `\(sets[c.right].id)` are apart"
                }
            case .subset:
                let inner = 1 << c.left, outer = 1 << c.right
                if rawMasks.allSatisfy({ ($0 & inner) != 0 && ($0 & outer) == 0 }) {
                    return "`\(raw)` is empty because `\(sets[c.left].id)` is inside `\(sets[c.right].id)`"
                }
            }
        }
        return "`\(raw)` is empty under the declared `apart` and `in` constraints"
    }

    static func maskKey(_ masks: Set<Int>) -> String {
        masks.sorted().map(String.init).joined(separator: ",")
    }
}
