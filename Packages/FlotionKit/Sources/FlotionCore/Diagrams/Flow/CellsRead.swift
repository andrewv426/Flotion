import Foundation

extension Cells {
    static func readLine(_ line: FlowLine, step: Int, model: inout Model, doc: inout FlowItemDoc) -> Bool {
        let s = line.text
        let word = FlowSyntax.leadingWord(s)
        let rest = word.isEmpty ? s : s.dropFirst(word.count).trimmingCharacters(in: .whitespaces)

        if word == "row" || word == "column", !rest.hasPrefix(":"), !rest.hasPrefix("=") {
            readStrip(kind: word == "row" ? .row : .column, rest: rest, line: line.number, step: step, model: &model, doc: &doc)
            return true
        }
        if word == "col", !rest.hasPrefix(":"), !rest.hasPrefix("=") {
            doc.fail(line.number, "unknown keyword `col`, did you mean `column`?")
            return true
        }
        if word == "index", !rest.hasPrefix(":"), !rest.hasPrefix("=") {
            readIndex(rest: rest, line: line.number, step: step, model: &model, doc: &doc)
            return true
        }
        if word == "pointer", !rest.hasPrefix(":"), !rest.hasPrefix("=") {
            readPointer(rest: rest, line: line.number, step: step, model: &model, doc: &doc)
            return true
        }
        if word == "move", !rest.hasPrefix(":"), !rest.hasPrefix("=") {
            readMove(rest: rest, line: line.number, step: step, model: &model, doc: &doc)
            return true
        }
        // Arrows: `mem[0] -> mem[3]: next` (check outside quotes before falling back to item declaration).
        if let arrowIdx = firstUnquotedArrow(in: s) {
            _ = arrowIdx
            readArrow(s, line: line.number, step: step, model: &model, doc: &doc)
            return true
        }
        if FlowSyntax.hasInvalidArrow(s) && s.contains("[") {
            doc.fail(line.number, "write arrows between cells as `a[0] -> b[1]: label`")
            return true
        }
        return false
    }

    static func readStrip(
        kind: StripKind,
        rest: String,
        line: Int,
        step: Int,
        model: inout Model,
        doc: inout FlowItemDoc
    ) {
        let keyword = kind == .row ? "row" : "column"
        let usage = "write `\(keyword) id \"Title\": a, b, c`"
        guard let colon = FlowSyntax.splitFirst(rest, on: ":") else {
            doc.fail(line, usage)
            return
        }
        let header = colon.head
        let id = FlowSyntax.leadingWord(header)
        guard !id.isEmpty else {
            doc.fail(line, "strip needs an id: \(usage)")
            return
        }
        if reservedKeywords.contains(id) {
            doc.fail(line, "`\(id)` is a reserved word and cannot be a strip id")
            return
        }
        if let earlier = model.stripAt[id].map({ model.strips[$0].line }) ?? model.pointerAt[id].map({ model.pointers[$0].line }) {
            doc.fail(line, "`\(id)` is already declared on line \(earlier)")
            return
        }
        if model.strips.count >= maxStrips {
            doc.fail(line, "this figure can have at most \(maxStrips) strips")
            return
        }

        let afterId = header.dropFirst(id.count).trimmingCharacters(in: .whitespaces)
        let title: String
        if afterId.isEmpty {
            title = id
        } else if afterId.hasPrefix("\"") && afterId.hasSuffix("\"") && afterId.count >= 2 {
            title = FlowSyntax.unquote(afterId)
        } else {
            doc.fail(line, "put the strip title in quotes: `\(keyword) \(id) \"\(afterId)\": ...`")
            return
        }

        let rawCells = FlowSyntax.parseList(colon.tail, dropEmpty: false)
        if rawCells.isEmpty || (rawCells.count == 1 && rawCells[0].isEmpty) {
            doc.fail(line, "strip `\(id)` needs at least one cell after `:`")
            return
        }
        if rawCells.count > maxCellsPerStrip {
            doc.fail(line, "strip `\(id)` can have at most \(maxCellsPerStrip) cells (got \(rawCells.count))")
            return
        }
        if model.totalCells + rawCells.count > maxTotalCells {
            doc.fail(line, "this figure can have at most \(maxTotalCells) cells in total")
            return
        }

        let hasEquals = rawCells.contains { FlowSyntax.splitFirst($0, on: "=") != nil }
        var specs: [CellSpec] = []
        var stripIssues = false

        for (i, raw) in rawCells.enumerated() {
            if raw.isEmpty {
                doc.fail(line, "cell \(i) in `\(id)` is empty; write `_` for an empty cell")
                stripIssues = true
                continue
            }
            if hasEquals {
                guard let eq = FlowSyntax.splitFirst(raw, on: "=") else {
                    if raw == "_" {
                        doc.fail(line, "empty cell `_` in sized strip `\(id)` needs a size, write `_ = 4`")
                    } else {
                        doc.fail(line, "every cell in sized strip `\(id)` needs `= size`, got `\(raw)`")
                    }
                    stripIssues = true
                    continue
                }
                let label = FlowSyntax.unquote(eq.head)
                guard !label.isEmpty else {
                    doc.fail(line, "cell \(i) in `\(id)` needs a label before `=`")
                    stripIssues = true
                    continue
                }
                switch FlowSyntax.parseNumber(eq.tail) {
                case .value(let v) where v > 0:
                    let itemId = cellItemId(strip: id, index: i)
                    let isEmpty = label == "_"
                    specs.append(CellSpec(itemId: itemId, index: i, text: isEmpty ? "" : label, isEmpty: isEmpty, size: v, line: line))
                case .value(let v):
                    doc.fail(line, "size for `\(label)` in `\(id)` must be positive (got \(FlowSyntax.formatNumber(v)))")
                    stripIssues = true
                case .invalid(let msg):
                    doc.fail(line, "size for `\(label)` in `\(id)`: \(msg)")
                    stripIssues = true
                }
            } else {
                let text = FlowSyntax.unquote(raw)
                let isEmpty = (raw == "_")
                let itemId = cellItemId(strip: id, index: i)
                specs.append(CellSpec(itemId: itemId, index: i, text: isEmpty ? "" : text, isEmpty: isEmpty, size: nil, line: line))
            }
        }

        guard !stripIssues, !specs.isEmpty else { return }

        let stripIndex = model.strips.count
        model.stripAt[id] = stripIndex
        for spec in specs {
            let item = FlowItem(id: spec.itemId, label: spec.isEmpty ? "_" : spec.text, enter: step, line: line)
            doc.addItem(item)
            model.cellItemToRef[spec.itemId] = CellRef(stripIndex: stripIndex, cellIndex: spec.index)
        }
        model.totalCells += specs.count
        model.strips.append(Strip(
            id: id, title: title, kind: kind, isProportional: hasEquals,
            cells: specs, enter: step, line: line, indexSpec: nil
        ))
    }

    static func readIndex(rest: String, line: Int, step: Int, model: inout Model, doc: inout FlowItemDoc) {
        if step >= 0 {
            doc.fail(line, "write `index` before the first step")
            return
        }
        guard let eq = FlowSyntax.splitFirst(rest, on: "=") else {
            doc.fail(line, "write `index mem = 0` or `index mem = 0x1000 by 4`")
            return
        }
        let stripId = eq.head
        guard let stripIdx = model.stripAt[stripId] else {
            let guess = FlowSyntax.closest(stripId, in: model.strips.map(\.id))
            doc.fail(line, "unknown strip `\(stripId)`" + FlowSyntax.didYouMean(guess))
            return
        }
        if let earlier = model.strips[stripIdx].indexSpec {
            doc.fail(line, "strip `\(stripId)` already has an index on line \(earlier.line)")
            return
        }

        let rhs = eq.tail
        let startRaw: String
        let stepRaw: String?
        if let byRange = rhs.range(of: #"\s+by\s+"#, options: .regularExpression) {
            startRaw = String(rhs[..<byRange.lowerBound]).trimmingCharacters(in: .whitespaces)
            stepRaw = String(rhs[byRange.upperBound...]).trimmingCharacters(in: .whitespaces)
        } else {
            startRaw = rhs
            stepRaw = nil
        }

        guard let startParsed = parseIndexNumber(startRaw) else {
            doc.fail(line, "invalid index start `\(startRaw)`. Use a number or hex address like `0x1000`")
            return
        }
        var stepVal = 1.0
        if let stepRaw {
            guard let parsedStep = parseIndexNumber(stepRaw) else {
                doc.fail(line, "invalid index step `\(stepRaw)` after `by`")
                return
            }
            if parsedStep.value == 0 {
                doc.fail(line, "index step after `by` cannot be 0")
                return
            }
            stepVal = parsedStep.value
        }

        let isHex = startParsed.isHex && stepVal == stepVal.rounded()
        model.strips[stripIdx].indexSpec = IndexSpec(
            stripId: stripId, start: startParsed.value, step: stepVal, isHex: isHex, line: line
        )
    }

    static func parseIndexNumber(_ raw: String) -> (value: Double, isHex: Bool)? {
        var t = raw.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return nil }
        var sign = 1.0
        if t.hasPrefix("-") { sign = -1.0; t.removeFirst() }
        else if t.hasPrefix("+") { t.removeFirst() }
        let lower = t.lowercased()
        if lower.hasPrefix("0x") {
            let digits = String(lower.dropFirst(2))
            guard !digits.isEmpty, digits.count <= 12,
                  let parsed = UInt64(digits, radix: 16),
                  Double(parsed) <= maxIndexMagnitude else {
                return nil
            }
            return (sign * Double(parsed), true)
        }
        if case .value(let v) = FlowSyntax.parseNumber(raw), abs(v) <= maxIndexMagnitude {
            return (v, false)
        }
        return nil
    }

    static func readPointer(rest: String, line: Int, step: Int, model: inout Model, doc: inout FlowItemDoc) {
        let usage = "write `pointer head \"head\" at mem[1]`"
        let id = FlowSyntax.leadingWord(rest)
        guard !id.isEmpty else {
            doc.fail(line, usage)
            return
        }
        if reservedKeywords.contains(id) {
            doc.fail(line, "`\(id)` is a reserved word and cannot be a pointer id")
            return
        }
        if let earlier = model.pointerAt[id].map({ model.pointers[$0].line }) ?? model.stripAt[id].map({ model.strips[$0].line }) {
            doc.fail(line, "`\(id)` is already declared on line \(earlier)")
            return
        }
        if model.pointers.count >= maxPointers {
            doc.fail(line, "this figure can have at most \(maxPointers) pointers")
            return
        }

        let afterId = rest.dropFirst(id.count).trimmingCharacters(in: .whitespaces)
        let label: String
        let afterLabel: String
        if afterId.hasPrefix("\"") {
            guard let close = afterId.dropFirst().firstIndex(of: "\"") else {
                doc.fail(line, "unclosed quote in pointer label: \(usage)")
                return
            }
            label = String(afterId[afterId.index(after: afterId.startIndex)..<close])
            afterLabel = afterId[afterId.index(after: close)...].trimmingCharacters(in: .whitespaces)
        } else {
            label = id
            afterLabel = afterId
        }

        guard let atWord = FlowSyntax.leadingWord(afterLabel) as String?, atWord == "at" else {
            doc.fail(line, usage)
            return
        }
        let targetToken = afterLabel.dropFirst(2).trimmingCharacters(in: .whitespaces)
        let (refs, issues) = parseCellRef(targetToken, line: line, model: model)
        doc.issues.append(contentsOf: issues)
        guard issues.isEmpty, let ref = refs.first, refs.count == 1 else {
            if issues.isEmpty { doc.fail(line, "a pointer must target a single cell, such as `mem[1]`") }
            return
        }

        let itemId = pointerItemId(id)
        let ptrIndex = model.pointers.count
        model.pointerAt[id] = ptrIndex
        model.pointerItemIds.insert(itemId)
        model.pointers.append(PointerSpec(id: id, itemId: itemId, label: label.isEmpty ? id : label, initialTarget: ref, enter: step, line: line))
        doc.addItem(FlowItem(id: itemId, label: label.isEmpty ? id : label, enter: step, line: line))
    }

    static func readMove(rest: String, line: Int, step: Int, model: inout Model, doc: inout FlowItemDoc) {
        if step < 0 {
            doc.fail(line, "`move` only works inside a step")
            return
        }
        let usage = "write `move head to mem[2]`"
        let id = FlowSyntax.leadingWord(rest)
        guard !id.isEmpty else {
            doc.fail(line, usage)
            return
        }
        guard let ptrIdx = model.pointerAt[id] else {
            let guess = FlowSyntax.closest(id, in: model.pointers.map(\.id))
            doc.fail(line, "unknown pointer `\(id)`" + FlowSyntax.didYouMean(guess))
            return
        }
        let afterId = rest.dropFirst(id.count).trimmingCharacters(in: .whitespaces)
        guard FlowSyntax.leadingWord(afterId) == "to" else {
            doc.fail(line, usage)
            return
        }
        let targetToken = afterId.dropFirst(2).trimmingCharacters(in: .whitespaces)
        let (refs, issues) = parseCellRef(targetToken, line: line, model: model)
        doc.issues.append(contentsOf: issues)
        guard issues.isEmpty, let ref = refs.first, refs.count == 1 else {
            if issues.isEmpty { doc.fail(line, "move target must be a single cell, such as `mem[2]`") }
            return
        }
        model.moves.append(MoveOp(step: step, pointerIndex: ptrIdx, target: ref, line: line))
    }

    static func readArrow(_ s: String, line: Int, step: Int, model: inout Model, doc: inout FlowItemDoc) {
        if model.arrows.count >= maxArrows {
            doc.fail(line, "this figure can have at most \(maxArrows) arrows")
            return
        }
        var label = ""
        let arrowPart: String
        if let colon = FlowSyntax.splitFirst(s, on: ":") {
            arrowPart = colon.head
            label = FlowSyntax.unquote(colon.tail)
        } else {
            arrowPart = s
        }
        if FlowSyntax.hasInvalidArrow(arrowPart) {
            doc.fail(line, "write arrows as `mem[0] -> mem[3]: label`")
            return
        }
        let parts = arrowPart.components(separatedBy: "->").map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count == 2 else {
            doc.fail(line, "arrows take two single cells: `mem[0] -> mem[3]: label`")
            return
        }
        let (fromRefs, fromIssues) = parseCellRef(parts[0], line: line, model: model)
        let (toRefs, toIssues) = parseCellRef(parts[1], line: line, model: model)
        doc.issues.append(contentsOf: fromIssues)
        doc.issues.append(contentsOf: toIssues)
        guard fromIssues.isEmpty, toIssues.isEmpty else { return }
        guard fromRefs.count == 1, toRefs.count == 1 else {
            doc.fail(line, "arrows connect single cells, such as `mem[0] -> mem[3]`")
            return
        }
        model.arrows.append(ArrowSpec(from: fromRefs[0], to: toRefs[0], label: label, enter: step, line: line))
    }

    static func firstUnquotedArrow(in s: String) -> String.Index? {
        var quoted = false
        var prev: Character = "\0"
        var prevIdx: String.Index?
        for idx in s.indices {
            let c = s[idx]
            if c == "\"" { quoted.toggle() }
            else if !quoted && prev == "-" && c == ">" {
                return prevIdx
            }
            prev = c
            prevIdx = idx
        }
        return nil
    }

    static func resolveTarget(_ token: String, line: Int, model: Model) -> (ids: [String], issues: [FlowIssue])? {
        if let stripIdx = model.stripAt[token] {
            return (model.strips[stripIdx].cells.map(\.itemId), [])
        }
        if let ptrIdx = model.pointerAt[token] {
            return ([model.pointers[ptrIdx].itemId], [])
        }
        if token.contains("[") {
            let (refs, issues) = parseCellRef(token, line: line, model: model)
            let ids = refs.map { model.strips[$0.stripIndex].cells[$0.cellIndex].itemId }
            return (ids, issues)
        }
        let allNames = model.strips.map(\.id) + model.pointers.map(\.id)
        let guess = FlowSyntax.closest(token, in: allNames)
        return ([], [FlowIssue(line: line, message: "unknown strip or pointer `\(token)`" + FlowSyntax.didYouMean(guess))])
    }

    /// Parses `mem[2]` or `mem[1..3]`. Returns single/multiple `CellRef`s or clear errors.
    static func parseCellRef(_ raw: String, line: Int, model: Model) -> ([CellRef], [FlowIssue]) {
        let t = raw.trimmingCharacters(in: .whitespaces)
        guard let open = t.firstIndex(of: "[") else {
            if model.stripAt[t] != nil {
                return ([], [FlowIssue(line: line, message: "name a cell in `\(t)` with brackets, such as `\(t)[0]`")])
            }
            let guess = FlowSyntax.closest(t, in: model.strips.map(\.id))
            return ([], [FlowIssue(line: line, message: "expected a cell like `mem[2]`, got `\(t)`" + FlowSyntax.didYouMean(guess))])
        }
        guard t.hasSuffix("]"), open < t.index(before: t.endIndex) else {
            return ([], [FlowIssue(line: line, message: "expected closing `]` in `\(t)`")])
        }
        let stripId = String(t[..<open]).trimmingCharacters(in: .whitespaces)
        guard let stripIdx = model.stripAt[stripId] else {
            let guess = FlowSyntax.closest(stripId, in: model.strips.map(\.id))
            return ([], [FlowIssue(line: line, message: "unknown strip `\(stripId)`" + FlowSyntax.didYouMean(guess))])
        }
        let count = model.strips[stripIdx].cells.count
        let inner = String(t[t.index(after: open)..<t.index(before: t.endIndex)]).trimmingCharacters(in: .whitespaces)
        if let dots = inner.range(of: "..") {
            let loStr = String(inner[..<dots.lowerBound]).trimmingCharacters(in: .whitespaces)
            let hiStr = String(inner[dots.upperBound...]).trimmingCharacters(in: .whitespaces)
            guard let lo = Int(loStr), let hi = Int(hiStr) else {
                return ([], [FlowIssue(line: line, message: "cell range in `\(t)` must use integers, such as `\(stripId)[0..\(max(0, count - 1))]`")])
            }
            if lo < 0 || hi < 0 || lo >= count || hi >= count {
                return ([], [FlowIssue(line: line, message: "`\(t)` is out of range; `\(stripId)` has \(count) \(count == 1 ? "cell" : "cells") (0..\(count - 1))")])
            }
            if lo > hi {
                return ([], [FlowIssue(line: line, message: "range start \(lo) is greater than end \(hi) in `\(t)`")])
            }
            return ((lo...hi).map { CellRef(stripIndex: stripIdx, cellIndex: $0) }, [])
        }
        guard let idx = Int(inner) else {
            return ([], [FlowIssue(line: line, message: "cell index in `\(t)` must be an integer, such as `\(stripId)[0]`")])
        }
        if idx < 0 || idx >= count {
            return ([], [FlowIssue(line: line, message: "`\(t)` is out of range; `\(stripId)` has \(count) \(count == 1 ? "cell" : "cells") (0..\(count - 1))")])
        }
        return ([CellRef(stripIndex: stripIdx, cellIndex: idx)], [])
    }
}
