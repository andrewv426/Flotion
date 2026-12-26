import Foundation

/// Venn and Euler diagrams of two or three sets.
///
///     sets
///     a: Even
///     b: Prime
///     a & b: 2
///     a only: 4, 6, 8
///     outside: 1, 9
///     mark a & b: accent
public let setsForm = FlowForm(
    name: "sets",
    use: "Venn diagrams of two or three sets, including probability and logic",
    example: "sets; a: Even; b: Prime; a & b: 2; a only: 4, 6, 8; outside: 1, 9",
    guide: """
        sets
        a: Name                     declare 2 or 3 sets (a..c or any id)
        universe: Ω                 optional surrounding box and label (implied by `outside`)
        a apart b                   mutually exclusive (no overlap)
        a in b                      subset (a drawn inside b)
        <region>: text              contents; plain text, numbers, or P(A) = 0.3
        regions: a, a & b, a | b, a only, a & b only, a & b & c, outside, outside <expr>
        mark <region>: accent|good|warn|bad|muted|none   later mark wins, no double shading
        focus, tag, set, hide, show, step "Title": caption

        Notes:
        - Order does not matter: `b & a` is `a & b`. `outside a | b` is the complement of `a | b`.
        - In three sets, `a & b: text` means the whole overlap (both `a & b only` and `a & b & c`),
          so it is shown outside with its region name. Use `a & b only: text` for just that part.
        - `a only` is inside `a` and outside every other set, except sets that contain `a`: with `a in b`, `a only` is `a` without the rest.
        - Circle areas are not drawn to scale. All circles grow together when contents need the room.

        Example:
        sets
        universe: Ω
        a: Even
        b: Prime
        a & b: 2
        a only: 4, 6, 8
        b only: 3, 5, 7
        outside: 1, 9
        mark a & b: accent
        """,
    scene: { body in
        SetsForm.build(body)
    },
    summary: { scene in
        let setCount = scene.marks.filter { $0.role == .frame && $0.anchor == "middle" }.count
        let regionCount = scene.marks.filter { $0.role == .area }.count
        return ["sets": setCount, "regions": regionCount]
    }
)

struct SetsSetDecl: Sendable {
    var index: Int
    var id: String
    var syntheticID: String
    var label: String
    var enter: Int
    var line: Int
}

struct SetsRegionDecl: Sendable {
    var index: Int
    var syntheticID: String
    /// Original user expression normalized (e.g. `a & b`).
    var rawExpr: String
    /// Realizable atomic masks covered by this region.
    var masks: Set<Int>
    /// True when the region covers only one atomic mask.
    var isAtomic: Bool
    /// Set indices explicitly referenced (used for display names of composite regions).
    var mentionedBits: Int
    var isComplement: Bool
    var initialText: String
    /// The step where the item is declared (a tag or the contents, whichever comes first).
    var enter: Int
    var line: Int
    /// True while no contents have been written: the region only holds a `tag`.
    var tagOnly: Bool
    /// The first step where the contents show; `Int.max` while there are none.
    var contentStep: Int
    /// True when the FlowItem was declared with an empty label as a placeholder for a tag.
    var declaredEmpty: Bool
}

struct SetsConstraint: Sendable {
    enum Kind: Sendable { case apart, subset }
    var kind: Kind
    var left: Int
    var right: Int
    var line: Int
}

struct SetsModel: Sendable {
    var sets: [SetsSetDecl]
    var regions: [SetsRegionDecl]
    var circles: [SetsCircle]
    var possibleMasks: Set<Int>
    var universeLabel: String?
    var showBox: Bool
    var doc: FlowItemDoc
    /// Maps each step index (0..<max(1, steps.count)) to exact ordered mark operations
    /// so overlapping marks always obey "later mark wins" accurately.
    var stepMaskTones: [[Int: String]]
    /// The FlowItems picture at every step, computed once and shared with the layout.
    var states: [FlowItemState]
}

enum SetsForm {
    static let minSets = 2
    static let maxSets = 3
    static let maxContentRegions = 20
    static let maxExprLength = 200
    static let maxTextLength = 200
    static let maxExprDepth = 16
    static let maxExprTokens = 24
    static let reservedWords: Set<String> = [
        "only", "outside", "universe", "apart", "in",
        "unit", "step", "group", "send", "show", "hide", "set", "tag", "mark", "focus",
    ]
    static let sharedVerbs: Set<String> = ["show", "hide", "set", "tag", "mark", "focus"]
    static let preStepVerbs: Set<String> = ["mark", "focus", "tag"]

    static func build(_ body: FlowBody) -> (scene: FlowScene?, issues: [FlowIssue]) {
        var issues: [FlowIssue] = []
        if !body.args.isEmpty {
            issues.append(FlowIssue(line: body.headerLine, message: "`sets` takes no extra words after the header, got `\(body.args)`"))
        }

        if body.lines.isEmpty {
            let line = body.headerLine > 0 ? body.headerLine : 1
            issues.append(FlowIssue(line: line, message: "`sets` needs 2 or 3 sets, write `a: Name` on each line"))
            return (nil, issues)
        }

        // Pass 1: discover set declarations, universe label, step boundaries, and simple line checks.
        var sets: [SetsSetDecl] = []
        var setIndexByID: [String: Int] = [:]
        var universeLabel: String?
        var universeLine: Int?
        var showBox = false
        var stepCount = 0

        for line in body.lines {
            let s = line.text
            let word = FlowSyntax.leadingWord(s)
            let rest = word.isEmpty ? s : s.dropFirst(word.count).trimmingCharacters(in: .whitespaces)
            let currentStep = stepCount - 1

            if word == "step", !rest.hasPrefix(":"), !rest.hasPrefix("=") {
                stepCount += 1
                continue
            }
            if word == "group", !rest.hasPrefix(":"), !rest.hasPrefix("=") {
                issues.append(FlowIssue(line: line.number, message: "`group` is not used in `sets`; declare sets directly with `a: Name`"))
                continue
            }
            if s == "}" {
                continue
            }
            if word == "unit", !rest.hasPrefix(":"), !rest.hasPrefix("=") {
                issues.append(FlowIssue(line: line.number, message: "`unit` is not used in `sets`; write units in region text such as `a only: 30%`"))
                continue
            }
            if word == "send", !rest.hasPrefix(":"), !rest.hasPrefix("=") {
                continue // FlowItems reports the standard `send` error.
            }
            if sharedVerbs.contains(word), !rest.hasPrefix(":"), !rest.hasPrefix("=") {
                continue // Handled in pass 2.
            }
            if word == "universe", rest.hasPrefix(":") {
                if currentStep >= 0 {
                    issues.append(FlowIssue(line: line.number, message: "write `universe:` before the first step"))
                } else if let prev = universeLine {
                    issues.append(FlowIssue(line: line.number, message: "`universe` is already set on line \(prev)"))
                } else {
                    let label = FlowSyntax.unquote(String(rest.dropFirst()))
                    if label.isEmpty {
                        issues.append(FlowIssue(line: line.number, message: "write a label after `universe:`, such as `universe: Ω`"))
                    } else {
                        universeLabel = label
                        universeLine = line.number
                        showBox = true
                    }
                }
                continue
            }
            if word == "universe", rest.isEmpty {
                issues.append(FlowIssue(line: line.number, message: "write `universe: Ω` to name the surrounding box"))
                continue
            }
            if isConstraintLine(s) {
                continue // Validated in pass 2 after all set ids are known.
            }

            if let colon = FlowSyntax.splitFirst(s, on: ":") {
                let head = colon.head
                if isRegionHead(head) {
                    continue // Validated in pass 2.
                }
                if reservedWords.contains(head) {
                    issues.append(FlowIssue(line: line.number, message: "`\(head)` is a reserved word and cannot be a set id; pick another id such as `s1: \(head)`"))
                    continue
                }
                guard FlowSyntax.isID(head) else {
                    issues.append(FlowIssue(line: line.number, message: "cannot read `\(head)`. Write a set as `a: Name` or region contents as `a & b: 2`"))
                    continue
                }
                if let prev = setIndexByID[head].map({ sets[$0].line }) {
                    let contents = colon.tail.trimmingCharacters(in: .whitespaces)
                    issues.append(FlowIssue(line: line.number, message: "`\(head)` is already declared on line \(prev). To write inside it, use `\(head) only: \(contents)`"))
                    continue
                }
                if sets.count >= maxSets {
                    issues.append(FlowIssue(line: line.number, message: "`sets` can have at most \(maxSets) sets"))
                    continue
                }
                let rawLabel = FlowSyntax.unquote(colon.tail)
                guard withinTextLimit(rawLabel, line: line.number, issues: &issues) else { continue }
                let label = rawLabel.isEmpty ? head : rawLabel
                let idx = sets.count
                sets.append(SetsSetDecl(index: idx, id: head, syntheticID: "fls_set_\(idx)", label: label, enter: currentStep, line: line.number))
                setIndexByID[head] = idx
                continue
            }

            if let eq = FlowSyntax.splitFirst(s, on: "=") {
                if isRegionHead(eq.head) {
                    issues.append(FlowIssue(line: line.number, message: "`sets` uses `:` for contents, write `\(eq.head): \(eq.tail)`"))
                } else {
                    issues.append(FlowIssue(line: line.number, message: "`sets` does not take numbers with `=`; write `\(eq.head): \(eq.tail)`"))
                }
                continue
            }

            // Bare set id (e.g. `a`) or invalid reserved word.
            if reservedWords.contains(s) {
                issues.append(FlowIssue(line: line.number, message: "`\(s)` is a reserved word and cannot be a set id; pick another id such as `s1: \(s)`"))
                continue
            }
            guard FlowSyntax.isID(s) else {
                issues.append(FlowIssue(line: line.number, message: "cannot read this line. Write a set as `a: Name`, a relation as `a apart b`, or contents as `a & b: 2`"))
                continue
            }
            if let prev = setIndexByID[s].map({ sets[$0].line }) {
                issues.append(FlowIssue(line: line.number, message: "`\(s)` is already declared on line \(prev)"))
                continue
            }
            if sets.count >= maxSets {
                issues.append(FlowIssue(line: line.number, message: "`sets` can have at most \(maxSets) sets"))
                continue
            }
            let idx = sets.count
            sets.append(SetsSetDecl(index: idx, id: s, syntheticID: "fls_set_\(idx)", label: s, enter: currentStep, line: line.number))
            setIndexByID[s] = idx
        }

        if sets.count < minSets {
            let line = sets.last?.line ?? (body.headerLine > 0 ? body.headerLine : 1)
            issues.append(FlowIssue(line: line, message: "`sets` needs 2 or 3 sets (found \(sets.count))"))
            return (nil, issues)
        }

        // Pass 2: validate constraints (`apart` / `in`) and build realizable mask set.
        var constraints: [SetsConstraint] = []
        var apartPairs = Set<Int>()
        var subsetPairs = Set<Int>()
        var seenStepsForConstraints = false

        for line in body.lines {
            let s = line.text
            let word = FlowSyntax.leadingWord(s)
            let rest = word.isEmpty ? s : s.dropFirst(word.count).trimmingCharacters(in: .whitespaces)
            if word == "step", !rest.hasPrefix(":"), !rest.hasPrefix("=") {
                seenStepsForConstraints = true
                continue
            }
            guard let parsed = parseConstraint(s) else { continue }
            if seenStepsForConstraints {
                issues.append(FlowIssue(line: line.number, message: "write `\(parsed.kind == .apart ? "apart" : "in")` constraints before the first step"))
                continue
            }
            let setIDs = sets.map(\.id)
            guard let li = setIndexByID[parsed.left] else {
                issues.append(FlowIssue(line: line.number, message: "unknown set `\(parsed.left)`" + FlowSyntax.didYouMean(FlowSyntax.closest(parsed.left, in: setIDs))))
                continue
            }
            guard let ri = setIndexByID[parsed.right] else {
                issues.append(FlowIssue(line: line.number, message: "unknown set `\(parsed.right)`" + FlowSyntax.didYouMean(FlowSyntax.closest(parsed.right, in: setIDs))))
                continue
            }
            if li == ri {
                issues.append(FlowIssue(line: line.number, message: "`\(parsed.left)` cannot be `\(parsed.kind == .apart ? "apart" : "in")` itself"))
                continue
            }
            constraints.append(SetsConstraint(kind: parsed.kind, left: li, right: ri, line: line.number))
            if parsed.kind == .apart {
                apartPairs.insert(SetsGeometry.pairKey(li, ri))
            } else {
                subsetPairs.insert(SetsGeometry.dirKey(li, ri))
            }
        }

        // Reject mutual subsets (`a in b` and `b in a`).
        for c in constraints where c.kind == .subset {
            if subsetPairs.contains(SetsGeometry.dirKey(c.right, c.left)) {
                issues.append(FlowIssue(line: c.line, message: "contradictory constraints: `\(sets[c.left].id)` and `\(sets[c.right].id)` cannot each be inside the other"))
            }
        }

        var possibleMasks = Set(0..<(1 << sets.count))
        for c in constraints {
            switch c.kind {
            case .apart:
                let b1 = 1 << c.left, b2 = 1 << c.right
                possibleMasks = possibleMasks.filter { ($0 & b1) == 0 || ($0 & b2) == 0 }
            case .subset:
                let inner = 1 << c.left, outer = 1 << c.right
                possibleMasks = possibleMasks.filter { ($0 & inner) == 0 || ($0 & outer) != 0 }
            }
        }

        for st in sets {
            let bit = 1 << st.index
            if !possibleMasks.contains(where: { ($0 & bit) != 0 }) {
                let errLine = constraints.last(where: { $0.left == st.index || $0.right == st.index })?.line ?? st.line
                issues.append(FlowIssue(line: errLine, message: "contradictory constraints: set `\(st.id)` would have to be empty"))
            }
        }

        let placedCircles = SetsGeometry.placeCircles(
            count: sets.count,
            apart: apartPairs,
            subset: subsetPairs,
            possibleMasks: possibleMasks
        )
        guard let circles = placedCircles else {
            if issues.isEmpty {
                issues.append(FlowIssue(line: constraints.first?.line ?? 1, message: "these `apart` and `in` constraints cannot be drawn cleanly as circles"))
            }
            return (nil, issues)
        }

        // Pass 3: parse region contents and step verbs, building rewritten lines for `FlowItems.parse`.
        var regions: [SetsRegionDecl] = []
        var regionIndexByKey: [String: Int] = [:]
        var rewrittenLines: [FlowLine] = []

        // Pre-declare every set item and atomic mask item so FlowItems tracks all state cleanly.
        for st in sets where st.enter < 0 {
            rewrittenLines.append(FlowLine(number: st.line, raw: st.label, text: "\(st.syntheticID): \(quoteIfNeeded(st.label))"))
        }
        for m in 0..<(1 << sets.count) where possibleMasks.contains(m) {
            rewrittenLines.append(FlowLine(number: body.headerLine, raw: "", text: "\(maskID(m)): m\(m)"))
        }

        var currentStep = -1

        /// Declares the contents of a region. Returns its index, and whether a tag had already declared it
        /// (then the contents arrive as a `set` rather than a new declaration).
        func addRegion(
            for parsed: ParsedRegion, text: String, line: Int, step: Int,
            regions: inout [SetsRegionDecl], regionIndexByKey: inout [String: Int], issues: inout [FlowIssue]
        ) -> (index: Int, declaredByTag: Bool)? {
            let key = maskKey(parsed.masks)
            if let existing = regionIndexByKey[key] {
                guard regions[existing].tagOnly else {
                    issues.append(FlowIssue(line: line, message: "`\(parsed.raw)` already has contents on line \(regions[existing].line); combine them or update in a step with `set`"))
                    return nil
                }
                regions[existing].tagOnly = false
                regions[existing].initialText = text
                regions[existing].line = line
                regions[existing].contentStep = step
                return (existing, true)
            }
            if regions.count >= maxContentRegions {
                issues.append(FlowIssue(line: line, message: "`sets` can have at most \(maxContentRegions) region declarations"))
                return nil
            }
            let idx = regions.count
            let decl = SetsRegionDecl(
                index: idx,
                syntheticID: "fls_reg_\(idx)",
                rawExpr: parsed.raw,
                masks: parsed.masks,
                isAtomic: parsed.masks.count == 1,
                mentionedBits: parsed.mentionedBits,
                isComplement: parsed.isComplement,
                initialText: text,
                enter: step,
                line: line,
                tagOnly: false,
                contentStep: step,
                declaredEmpty: false
            )
            regions.append(decl)
            regionIndexByKey[key] = idx
            return (idx, false)
        }

        for line in body.lines {
            let s = line.text
            let word = FlowSyntax.leadingWord(s)
            let rest = word.isEmpty ? s : s.dropFirst(word.count).trimmingCharacters(in: .whitespaces)

            if word == "step", !rest.hasPrefix(":"), !rest.hasPrefix("=") {
                currentStep += 1
                rewrittenLines.append(line)
                continue
            }
            if word == "group", !rest.hasPrefix(":"), !rest.hasPrefix("=") { continue }
            if s == "}" { continue }
            if word == "unit", !rest.hasPrefix(":"), !rest.hasPrefix("=") { continue }
            if word == "universe", (rest.hasPrefix(":") || rest.isEmpty) { continue }
            if isConstraintLine(s) { continue }

            if word == "send", !rest.hasPrefix(":"), !rest.hasPrefix("=") {
                rewrittenLines.append(line)
                continue
            }

            if sharedVerbs.contains(word), !rest.hasPrefix(":"), !rest.hasPrefix("=") {
                var declarations: [FlowLine] = []
                let mapped = rewriteVerb(
                    verb: word, body: rest, line: line.number, step: currentStep,
                    sets: sets, setIndexByID: setIndexByID, constraints: constraints,
                    possibleMasks: possibleMasks,
                    regions: &regions, regionIndexByKey: &regionIndexByKey,
                    declarations: &declarations, showBox: &showBox, issues: &issues
                )
                rewrittenLines.append(contentsOf: declarations)
                if let mapped {
                    rewrittenLines.append(FlowLine(number: line.number, raw: line.raw, text: mapped))
                }
                continue
            }

            if let colon = FlowSyntax.splitFirst(s, on: ":") {
                let head = colon.head
                if isRegionHead(head) {
                    guard let parsed = parseRegion(
                        head, line: line.number, setIndexByID: setIndexByID,
                        sets: sets, constraints: constraints, possibleMasks: possibleMasks,
                        showBox: &showBox, issues: &issues
                    ) else { continue }
                    let text = FlowSyntax.unquote(colon.tail)
                    guard withinTextLimit(text, line: line.number, issues: &issues) else { continue }
                    guard !text.isEmpty else {
                        issues.append(FlowIssue(line: line.number, message: "write contents after `\(head):`, such as `\(head): 2`"))
                        continue
                    }
                    if let added = addRegion(for: parsed, text: text, line: line.number, step: currentStep,
                                             regions: &regions, regionIndexByKey: &regionIndexByKey, issues: &issues) {
                        // A tag already declared the item, so the contents only change its label.
                        let id = regions[added.index].syntheticID
                        let statement = added.declaredByTag ? "set \(id): " : "\(id): "
                        rewrittenLines.append(FlowLine(number: line.number, raw: line.raw, text: statement + quoteIfNeeded(text)))
                    }
                    continue
                }
                if let stIdx = setIndexByID[head], sets[stIdx].enter == currentStep && currentStep >= 0 {
                    let st = sets[stIdx]
                    rewrittenLines.append(FlowLine(number: line.number, raw: line.raw, text: "\(st.syntheticID): \(quoteIfNeeded(st.label))"))
                }
                continue
            }

            if let stIdx = setIndexByID[s], sets[stIdx].enter == currentStep && currentStep >= 0 {
                let st = sets[stIdx]
                rewrittenLines.append(FlowLine(number: line.number, raw: line.raw, text: "\(st.syntheticID): \(quoteIfNeeded(st.label))"))
            }
        }

        let rewrittenBody = FlowBody(form: body.form, args: body.args, headerLine: body.headerLine, lines: rewrittenLines)
        let doc = FlowItems.parse(
            rewrittenBody,
            maxItems: maxSets + (1 << maxSets) + maxContentRegions,
            allowNumbers: false,
            allowGroups: false,
            handlesUnit: false
        )
        let allIssues = issues + doc.issues
        guard allIssues.isEmpty else { return (nil, allIssues) }

        // Compute authoritative per-step winning tone for every atomic mask from FlowItems states.
        let states = doc.states()
        var stepMaskTones: [[Int: String]] = []
        stepMaskTones.reserveCapacity(states.count)
        for state in states {
            var tones: [Int: String] = [:]
            for m in possibleMasks {
                if let itemIdx = doc.itemIndex(maskID(m)), state.items[itemIdx].visible,
                   let tone = state.items[itemIdx].tone {
                    tones[m] = tone.rawValue
                }
            }
            stepMaskTones.append(tones)
        }

        let model = SetsModel(
            sets: sets,
            regions: regions,
            circles: circles,
            possibleMasks: possibleMasks,
            universeLabel: universeLabel,
            showBox: showBox,
            doc: doc,
            stepMaskTones: stepMaskTones,
            states: states
        )
        return (SetsLayout.layout(model), [])
    }

    // MARK: Constraint Parsing

    static func isConstraintLine(_ s: String) -> Bool {
        if s.contains(":") || s.contains("=") || s.contains("&") || s.contains("|") { return false }
        return parseConstraint(s) != nil
    }

    static func parseConstraint(_ s: String) -> (kind: SetsConstraint.Kind, left: String, right: String)? {
        let words = s.split(whereSeparator: \.isWhitespace).map(String.init)
        guard words.count == 3 else { return nil }
        let op = words[1].lowercased()
        guard FlowSyntax.isID(words[0]), FlowSyntax.isID(words[2]) else { return nil }
        if op == "apart" { return (.apart, words[0], words[2]) }
        if op == "in" { return (.subset, words[0], words[2]) }
        return nil
    }

    static func dedupe(_ ids: [String]) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for id in ids where seen.insert(id).inserted { out.append(id) }
        return out
    }

    /// Reports text longer than `maxTextLength`. Returns true when the text is within the limit.
    static func withinTextLimit(_ text: String, line: Int, issues: inout [FlowIssue]) -> Bool {
        guard text.count > maxTextLength else { return true }
        issues.append(FlowIssue(line: line, message: "text is too long (max \(maxTextLength) characters)"))
        return false
    }

    static func quoteIfNeeded(_ s: String) -> String {
        let escaped = s.replacingOccurrences(of: "\"", with: "'")
        return "\"\(escaped)\""
    }
}
