import Foundation

/// The step verbs of `sets` (`mark`, `focus`, `tag`, `set`, `hide`, `show`), rewritten into FlowItems lines.
extension SetsForm {
    /// What a verb can name: the declared sets, the constraints, and the realizable regions.
    struct VerbScope {
        var sets: [SetsSetDecl]
        var setIndexByID: [String: Int]
        var constraints: [SetsConstraint]
        var possibleMasks: Set<Int>
        var line: Int
        /// The step the verb is in, or -1 before the first step.
        var step: Int
    }

    static func rewriteVerb(
        verb: String,
        body: String,
        line: Int,
        step: Int,
        sets: [SetsSetDecl],
        setIndexByID: [String: Int],
        constraints: [SetsConstraint],
        possibleMasks: Set<Int>,
        regions: inout [SetsRegionDecl],
        regionIndexByKey: inout [String: Int],
        declarations: inout [FlowLine],
        showBox: inout Bool,
        issues: inout [FlowIssue]
    ) -> String? {
        if step < 0 && !preStepVerbs.contains(verb) {
            issues.append(FlowIssue(line: line, message: "`\(verb)` only works inside a step"))
            return nil
        }
        let scope = VerbScope(
            sets: sets, setIndexByID: setIndexByID, constraints: constraints,
            possibleMasks: possibleMasks, line: line, step: step
        )

        switch verb {
        case "mark":
            guard let split = FlowSyntax.splitFirst(body, on: ":") else {
                issues.append(FlowIssue(line: line, message: "write `mark region: accent|good|warn|bad|muted|none`"))
                return nil
            }
            let tone = FlowSyntax.parseTone(split.tail, line: line)
            if let issue = tone.issue {
                issues.append(issue)
                return nil
            }
            guard let ids = targets(verb: "mark", rawList: split.head, scope: scope, regions: &regions, regionIndexByKey: &regionIndexByKey, declarations: &declarations, showBox: &showBox, issues: &issues) else { return nil }
            return "mark \(ids.joined(separator: ", ")): \(split.tail)"

        case "focus", "hide", "show":
            guard let ids = targets(verb: verb, rawList: body, scope: scope, regions: &regions, regionIndexByKey: &regionIndexByKey, declarations: &declarations, showBox: &showBox, issues: &issues) else { return nil }
            return "\(verb) \(ids.joined(separator: ", "))"

        case "tag":
            let split = FlowSyntax.splitFirst(body, on: ":")
            if let split, !withinTextLimit(split.tail, line: line, issues: &issues) { return nil }
            let head = split?.head ?? body.trimmingCharacters(in: .whitespaces)
            guard let ids = targets(verb: "tag", rawList: head, scope: scope, regions: &regions, regionIndexByKey: &regionIndexByKey, declarations: &declarations, showBox: &showBox, issues: &issues) else { return nil }
            if let split {
                return "tag \(ids.joined(separator: ", ")): \(split.tail)"
            }
            return "tag \(ids.joined(separator: ", "))"

        case "set":
            return setVerb(body: body, scope: scope, regions: regions, regionIndexByKey: regionIndexByKey, showBox: &showBox, issues: &issues)

        default:
            return nil
        }
    }

    /// Expands a verb's target list into FlowItems ids: circles, region masks and regions, per verb.
    static func targets(
        verb: String,
        rawList: String,
        scope: VerbScope,
        regions: inout [SetsRegionDecl],
        regionIndexByKey: inout [String: Int],
        declarations: inout [FlowLine],
        showBox: inout Bool,
        issues: inout [FlowIssue]
    ) -> [String]? {
        let parts = FlowSyntax.parseList(rawList)
        if parts.isEmpty {
            issues.append(FlowIssue(line: scope.line, message: "name at least one set or region after `\(verb)`"))
            return nil
        }
        var out: [String] = []
        for part in parts {
            if part == "universe" {
                issues.append(FlowIssue(line: scope.line, message: "use `outside` to target the region outside all sets (`universe` only names the box)"))
                return nil
            }
            guard let parsed = parseRegion(
                part, line: scope.line, setIndexByID: scope.setIndexByID,
                sets: scope.sets, constraints: scope.constraints, possibleMasks: scope.possibleMasks,
                showBox: &showBox, issues: &issues
            ) else { return nil }

            let singleSetIdx = (!parsed.isComplement && !parsed.hasOnly && !parsed.hasOperator) ? parsed.singleSetIndex : nil
            if verb == "tag" {
                guard let ids = tagTarget(parsed: parsed, singleSetIdx: singleSetIdx, scope: scope, regions: &regions, regionIndexByKey: &regionIndexByKey, declarations: &declarations, issues: &issues) else { return nil }
                out += ids
            } else {
                out += regionTargets(verb: verb, parsed: parsed, singleSetIdx: singleSetIdx, sets: scope.sets, regions: regions)
            }
        }
        let unique = dedupe(out)
        return unique.isEmpty ? nil : unique
    }

    /// The circle, or the region's mask items and every region inside it, for mark, focus, hide and show.
    static func regionTargets(
        verb: String,
        parsed: ParsedRegion,
        singleSetIdx: Int?,
        sets: [SetsSetDecl],
        regions: [SetsRegionDecl]
    ) -> [String] {
        var out: [String] = []
        switch verb {
        case "mark":
            out += parsed.masks.sorted().map(maskID)
            out += regions.filter { $0.masks.isSubset(of: parsed.masks) }.map(\.syntheticID)
        case "focus":
            out += parsed.masks.sorted().map(maskID)
            out += regions.filter { !$0.masks.isDisjoint(with: parsed.masks) }.map(\.syntheticID)
            if let idx = singleSetIdx {
                out.append(sets[idx].syntheticID)
            } else {
                // Keep a circle un-dimmed when any of its visible masks is focused.
                for st in sets where parsed.masks.contains(where: { ($0 & (1 << st.index)) != 0 }) {
                    out.append(st.syntheticID)
                }
            }
        case "hide", "show":
            if let idx = singleSetIdx {
                // Hiding a circle also hides the contents that belong to it alone.
                out.append(sets[idx].syntheticID)
                let onlyMask = Set([1 << idx])
                out += regions.filter { $0.masks == onlyMask }.map(\.syntheticID)
            } else {
                out += parsed.masks.sorted().map(maskID)
                out += regions.filter { $0.masks.isSubset(of: parsed.masks) }.map(\.syntheticID)
            }
        default:
            break
        }
        return out
    }

    /// A tag goes on a circle, or on the region's contents when it has some. A region without contents gets a tag-only entry.
    static func tagTarget(
        parsed: ParsedRegion,
        singleSetIdx: Int?,
        scope: VerbScope,
        regions: inout [SetsRegionDecl],
        regionIndexByKey: inout [String: Int],
        declarations: inout [FlowLine],
        issues: inout [FlowIssue]
    ) -> [String]? {
        if let idx = singleSetIdx {
            return [scope.sets[idx].syntheticID]
        }
        if let regIdx = regionIndexByKey[maskKey(parsed.masks)] {
            return [regions[regIdx].syntheticID]
        }
        guard regions.count < maxContentRegions else {
            issues.append(FlowIssue(line: scope.line, message: "`sets` can have at most \(maxContentRegions) region declarations"))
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
            initialText: "",
            enter: scope.step,
            line: scope.line,
            tagOnly: true,
            contentStep: Int.max,
            declaredEmpty: true
        )
        regions.append(decl)
        regionIndexByKey[maskKey(parsed.masks)] = idx
        // FlowItems must know the item before a verb can name it. The empty label is a placeholder;
        // the layout shows no contents until a later `set` gives them.
        declarations.append(FlowLine(number: scope.line, raw: "", text: "\(decl.syntheticID): \(SetsForm.quoteIfNeeded(""))"))
        return [decl.syntheticID]
    }

    /// `set id: New name` renames a circle; `set region: New contents` changes contents declared earlier.
    static func setVerb(
        body: String,
        scope: VerbScope,
        regions: [SetsRegionDecl],
        regionIndexByKey: [String: Int],
        showBox: inout Bool,
        issues: inout [FlowIssue]
    ) -> String? {
        guard let split = FlowSyntax.splitFirst(body, on: ":") else {
            if FlowSyntax.splitFirst(body, on: "=") != nil {
                issues.append(FlowIssue(line: scope.line, message: "`sets` uses `:` for labels and contents, write `set region: text`"))
            } else {
                issues.append(FlowIssue(line: scope.line, message: "write `set id: New name` or `set region: New contents`"))
            }
            return nil
        }
        guard withinTextLimit(split.tail, line: scope.line, issues: &issues) else { return nil }
        let head = split.head
        if head == "universe" {
            issues.append(FlowIssue(line: scope.line, message: "`universe` cannot be changed in a step; write `universe: Label` before the first step"))
            return nil
        }
        if let stIdx = scope.setIndexByID[head] {
            return "set \(scope.sets[stIdx].syntheticID): \(split.tail)"
        }
        guard let parsed = parseRegion(
            head, line: scope.line, setIndexByID: scope.setIndexByID,
            sets: scope.sets, constraints: scope.constraints, possibleMasks: scope.possibleMasks,
            showBox: &showBox, issues: &issues
        ) else { return nil }
        guard let regIdx = regionIndexByKey[maskKey(parsed.masks)], !regions[regIdx].tagOnly else {
            issues.append(FlowIssue(line: scope.line, message: "region `\(head)` has no contents yet; declare `\(head): text` first"))
            return nil
        }
        return "set \(regions[regIdx].syntheticID): \(split.tail)"
    }

    /// The FlowItems id of the atomic mask item for `m` (a bit per set).
    static func maskID(_ m: Int) -> String {
        "fls_mask_\(m)"
    }
}
