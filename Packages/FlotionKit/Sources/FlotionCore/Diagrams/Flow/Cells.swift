import Foundation

/// Ordered strips of cells (arrays, page tables, memory layouts, packet headers, stacks, matrices)
/// with optional index/address labels, moving pointers, and arrows between cells.
public let cellsForm = FlowForm(
    name: "cells",
    use: "arrays, memory layouts, page tables, stacks, packets, and matrices",
    example: "cells; row mem \"Memory\": 4, 8, _, 15; index mem = 0; pointer head \"head\" at mem[1]",
    guide: """
        cells
        row id "Title": a, b, _, c          horizontal strip (`_` is empty; `""` hides title)
        row id "Packet": A = 4, B = 12      `= size` makes cell widths proportional
        column id "Title": a, b, c          vertical strip
        index id = 0 [by 4]                 decimal or hex (`0x1000 by 4`) labels under rows / left of columns
        pointer id "Label" at mem[1]        marker pointing at a cell (id works in mark/hide/show/focus)
        mem[0] -> mem[3]: next              arrow between cells (same or different strips; works in steps)
        unit <text>                         optional unit shown after `= size` values
        Targets: `mem`, `mem[2]`, `mem[1..3]` in focus/tag/mark/hide/show; `set mem[2]: val` sets text.
        step "Title": caption               `move head to mem[2]` slides a pointer across steps.

        Example:
        cells
        row buf "Ring buffer": A, B, C, _
        index buf = 0
        pointer head "head" at buf[0]
        pointer tail "tail" at buf[3]
        step "Enqueue D": Write D at tail and advance tail.
          set buf[3]: D
          mark buf[3]: accent
          move tail to buf[0]
        """,
    scene: { body in
        Cells.build(body)
    },
    summary: { scene in
        [
            "cells": scene.marks.filter { $0.role == .title }.count,
            "arrows": scene.marks.filter { $0.role == .dot }.count,
        ]
    }
)

private enum Cells {
    static let maxStrips = 24
    static let maxCellsPerStrip = 64
    static let maxTotalCells = 256
    static let maxPointers = 16
    static let maxArrows = 40
    static let maxSceneMarks = 22_000
    static let maxIndexMagnitude = 1e12

    static let margin = 16.0
    static let minRowCellW = 40.0
    static let minColCellW = 54.0
    static let rowCellH = 34.0
    static let rowCellTaggedH = 48.0
    static let rowCellSizedH = 48.0
    static let colCellH = 32.0
    static let colCellTaggedH = 46.0
    static let colCellSizedH = 44.0
    static let cellPadX = 11.0
    static let stripTitleGap = 12.0
    static let colTitleH = 22.0
    static let indexH = 18.0
    static let indexGap = 5.0
    static let ptrArrowLen = 14.0
    static let ptrRowH = 16.0
    static let ptrGap = 5.0
    static let arcBase = 16.0
    static let arcStep = 20.0
    static let arcLabelGap = 11.0
    static let rowGap = 24.0
    static let colGap = 32.0
    static let matrixRowGap = 0.0
    static let blockGap = 32.0
    static let minProportionalW = 340.0
    static let maxProportionalW = 580.0
    static let headLen = 6.0
    static let headHalf = 2.8

    static let reservedKeywords: Set<String> = ["row", "column", "col", "index", "pointer", "move", "at", "to", "by"]

    enum StripKind { case row, column }

    struct CellSpec {
        let itemId: String
        let index: Int
        let text: String
        let isEmpty: Bool
        let size: Double?
        let line: Int
    }

    struct IndexSpec {
        let stripId: String
        let start: Double
        let step: Double
        let isHex: Bool
        let line: Int

        func label(at i: Int) -> String {
            let value = start + Double(i) * step
            if isHex && value.isFinite && abs(value) <= maxIndexMagnitude && value == value.rounded() {
                let intVal = Int64(value)
                if intVal < 0 {
                    return "-0x" + String(intVal.magnitude, radix: 16)
                }
                return "0x" + String(intVal, radix: 16)
            }
            return FlowSyntax.formatNumber(value)
        }
    }

    struct Strip {
        let id: String
        let title: String
        let kind: StripKind
        let isProportional: Bool
        let cells: [CellSpec]
        let enter: Int
        let line: Int
        var indexSpec: IndexSpec?
    }

    struct CellRef: Equatable, Hashable {
        let stripIndex: Int
        let cellIndex: Int
    }

    struct PointerSpec {
        let id: String
        let itemId: String
        let label: String
        let initialTarget: CellRef
        let enter: Int
        let line: Int
    }

    struct ArrowSpec {
        let from: CellRef
        let to: CellRef
        let label: String
        let enter: Int
        let line: Int
    }

    struct MoveOp {
        let step: Int
        let pointerIndex: Int
        let target: CellRef
        let line: Int
    }

    struct Model {
        var strips: [Strip] = []
        var stripAt: [String: Int] = [:]
        var pointers: [PointerSpec] = []
        var pointerAt: [String: Int] = [:]
        var arrows: [ArrowSpec] = []
        var moves: [MoveOp] = []
        var totalCells = 0
        var cellItemToRef: [String: CellRef] = [:]
        var pointerItemIds: Set<String> = []
    }

    static func cellItemId(strip: String, index: Int) -> String {
        "#cell:\(strip)[\(index)]"
    }

    static func pointerItemId(_ id: String) -> String {
        "#ptr:\(id)"
    }

    // MARK: - Build & Parse

    static func build(_ body: FlowBody) -> (scene: FlowScene?, issues: [FlowIssue]) {
        var headerIssues: [FlowIssue] = []
        if !body.args.isEmpty {
            let guess = FlowSyntax.closest("cells \(body.args)", in: ["cells treemap"])
            headerIssues.append(FlowIssue(
                line: body.headerLine,
                message: "`cells` takes no extra words after the header, got `\(body.args)`" + FlowSyntax.didYouMean(guess)
            ))
        }

        var model = Model()

        let doc = FlowItems.parse(
            body,
            maxItems: maxTotalCells + maxPointers,
            allowNumbers: false,
            allowGroups: false,
            extraKeywords: reservedKeywords,
            readLine: { line, step, doc in
                readLine(line, step: step, model: &model, doc: &doc)
            },
            resolveTarget: { token, line, _ in
                resolveTarget(token, line: line, model: model)
            },
            finish: { doc in
                if model.strips.isEmpty {
                    let line = body.headerLine > 0 ? body.headerLine : 1
                    doc.fail(line, "`cells` needs at least one `row` or `column`, write `row mem \"Memory\": 4, 8, _, 15`")
                }
            }
        )

        let allIssues = headerIssues + doc.issues
        guard allIssues.isEmpty else { return (nil, allIssues) }

        let scene = layout(doc: doc, model: model)
        let totalMarks = scene.marks.count * max(1, scene.steps.count)
        if totalMarks > maxSceneMarks {
            let line = body.headerLine > 0 ? body.headerLine : 1
            return (nil, [FlowIssue(
                line: line,
                message: "this figure is too large (\(scene.marks.count) marks across \(max(1, scene.steps.count)) steps, limit \(maxSceneMarks)). Reduce cells, index labels, or steps"
            )])
        }
        return (scene, [])
    }

    private static func readLine(_ line: FlowLine, step: Int, model: inout Model, doc: inout FlowItemDoc) -> Bool {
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

    private static func readStrip(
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

        // Detect proportional strip: any cell contains an unquoted `=`.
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

    private static func readIndex(rest: String, line: Int, step: Int, model: inout Model, doc: inout FlowItemDoc) {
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

    private static func parseIndexNumber(_ raw: String) -> (value: Double, isHex: Bool)? {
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

    private static func readPointer(rest: String, line: Int, step: Int, model: inout Model, doc: inout FlowItemDoc) {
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

    private static func readMove(rest: String, line: Int, step: Int, model: inout Model, doc: inout FlowItemDoc) {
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

    private static func readArrow(_ s: String, line: Int, step: Int, model: inout Model, doc: inout FlowItemDoc) {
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

    private static func firstUnquotedArrow(in s: String) -> String.Index? {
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

    private static func resolveTarget(_ token: String, line: Int, model: Model) -> (ids: [String], issues: [FlowIssue])? {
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
        // Unknown plain identifier: offer closest strip/pointer guess cleanly.
        let allNames = model.strips.map(\.id) + model.pointers.map(\.id)
        let guess = FlowSyntax.closest(token, in: allNames)
        return ([], [FlowIssue(line: line, message: "unknown strip or pointer `\(token)`" + FlowSyntax.didYouMean(guess))])
    }

    /// Parses `mem[2]` or `mem[1..3]`. Returns single/multiple `CellRef`s or clear errors.
    private static func parseCellRef(_ raw: String, line: Int, model: Model) -> ([CellRef], [FlowIssue]) {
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

    // MARK: - Layout

    private struct Box {
        var x: Double
        var y: Double
        var w: Double
        var h: Double
        var midX: Double { x + w / 2 }
        var midY: Double { y + h / 2 }
        var right: Double { x + w }
        var bottom: Double { y + h }
    }

    private struct PlacedLabel {
        let cellIndex: Int
        let text: String
        let subtext: String
        let isAbove: Bool
        let anchorX: Double
        let anchorY: Double
        var x: Double
        var y: Double
        let w: Double
        let h: Double
    }

    private struct WidthCache {
        private var cache: [String: Double] = [:]
        mutating func width(_ text: String, size: Double, medium: Bool) -> Double {
            if text.isEmpty { return 0 }
            let key = "\(medium ? "m" : "r")\(Int(size)):\(text)"
            if let hit = cache[key] { return hit }
            let w = FlowText.width(text, size: size, medium: medium)
            cache[key] = w
            return w
        }
    }

    private struct PointerStates {
        let positionsByStep: [[CellRef]]
        let movedInStep: [Set<Int>]
    }

    private struct StripSizes {
        let unitSuffix: String
        let maxPtrStack: [Int]
        let maxPtrLabelW: [Double]
        let stripHasTag: [Bool]
        let cellEverMarked: Set<CellRef>
        let cellEverFocused: Set<CellRef>
        let cellEverNonEmpty: Set<CellRef>
        let stripEverEmpty: [Bool]
        let stripMaxTextW: [Double]
        let stripMaxIndexW: [Double]
        let rowIndices: [Int]
        let colIndices: [Int]
        let stripIsMatrixFollower: Set<Int>
        let rowTotalW: [Int: Double]
        let rowCellW: [Int: Double]
        let arrowTrack: [Int]
        let maxArcTracks: [Int]
        let propRowOverflowTop: [Int: Double]
        let propRowOverflowBottom: [Int: Double]
        let propRowLabels: [Int: [PlacedLabel]]
    }

    private struct StripPositions {
        let cellBoxes: [[Box]]
        let stripTitlePos: [(x: Double, y: Double, anchor: String)]
        let placedOverflowByRef: [CellRef: PlacedLabel]
        var minX: Double
        var maxX: Double
        var minY: Double
        var maxY: Double
    }

    private struct MarkSlots {
        var stripEmptyBandIdx: [Int: Int] = [:]
        var stripGridFrameIdx: [Int: Int] = [:]
        var stripTitleMarkIdx: [Int: Int] = [:]
        var cellBandIdx: [CellRef: Int] = [:]
        var cellFrameIdx: [CellRef: Int] = [:]
        var cellValueIdx: [CellRef: Int] = [:]
        var cellSubIdx: [CellRef: Int] = [:]
        var cellTagIdx: [CellRef: Int] = [:]
        var cellIndexMarkIdx: [CellRef: Int] = [:]
        var propOverflowLeaderIdx: [CellRef: Int] = [:]
        var propOverflowTitleIdx: [CellRef: Int] = [:]
        var propOverflowSubIdx: [CellRef: Int] = [:]
        var ptrShaftIdx: [Int] = []
        var ptrHeadIdx: [Int] = []
        var ptrLabelIdx: [Int] = []
        var arrowLineIdx: [Int] = []
        var arrowHeadIdx: [Int] = []
        var arrowLabelIdx: [Int?] = []
    }

    private static func layout(doc: FlowItemDoc, model: Model) -> FlowScene {
        var measurer = WidthCache()
        let states = doc.states()
        let pointerStates = computePointerStates(model: model, stepCount: states.count)
        let sizes = measureStripSizes(doc: doc, model: model, states: states, pointerStates: pointerStates, measurer: &measurer)
        var positions = placeStrips(model: model, sizes: sizes, measurer: &measurer)
        let arrowRoutes = routeArrows(
            model: model, cellBoxes: positions.cellBoxes, arrowTrack: sizes.arrowTrack,
            maxPtrStack: sizes.maxPtrStack, maxArcTracks: sizes.maxArcTracks,
            measurer: &measurer
        )
        var (marks, slots) = allocateMarks(
            doc: doc, model: model, states: states, sizes: sizes, positions: positions
        )
        for route in arrowRoutes {
            for pt in route.points {
                positions.minX = min(positions.minX, pt.x); positions.maxX = max(positions.maxX, pt.x)
                positions.minY = min(positions.minY, pt.y); positions.maxY = max(positions.maxY, pt.y)
            }
            if !route.label.isEmpty {
                let lw = measurer.width(route.label, size: 12, medium: false)
                let lx = route.labelAnchor == "end" ? route.labelX - lw : (route.labelAnchor == "start" ? route.labelX : route.labelX - lw / 2)
                let rx = lx + lw
                positions.minX = min(positions.minX, lx); positions.maxX = max(positions.maxX, rx)
                positions.minY = min(positions.minY, route.labelY - 8); positions.maxY = max(positions.maxY, route.labelY + 8)
            }
        }
        for (ai, labelMark) in slots.arrowLabelIdx.enumerated() {
            if let lm = labelMark {
                marks[lm].anchor = arrowRoutes[ai].labelAnchor
            }
        }
        let steps = buildSteps(
            doc: doc, model: model, states: states, pointerStates: pointerStates,
            sizes: sizes, positions: &positions, arrowRoutes: arrowRoutes,
            slots: slots, marks: marks, measurer: &measurer
        )

        let bx = (positions.minX - margin).rounded(.down)
        let by = (positions.minY - margin).rounded(.down)
        let bw = ((positions.maxX + margin) - bx).rounded(.up)
        let bh = ((positions.maxY + margin) - by).rounded(.up)
        let titleWidth = doc.steps.map { FlowText.width($0.title, size: 12, medium: true) }.max() ?? 0
        return FlowScene(
            x: bx, y: by, w: bw, h: bh,
            stepped: !doc.steps.isEmpty,
            titleWidth: titleWidth,
            marks: marks,
            steps: steps
        )
    }

    // Pass 1: track pointer positions and moves across all steps.
    private static func computePointerStates(model: Model, stepCount: Int) -> PointerStates {
        var pointerPosByStep: [[CellRef]] = []
        var currentPtrs = model.pointers.map(\.initialTarget)
        var ptrMovedInStep = Array(repeating: Set<Int>(), count: stepCount)
        var movesByStep: [[MoveOp]] = Array(repeating: [], count: stepCount)
        for mv in model.moves where mv.step >= 0 && mv.step < stepCount {
            movesByStep[mv.step].append(mv)
        }
        for s in 0..<stepCount {
            for mv in movesByStep[s] {
                if currentPtrs[mv.pointerIndex] != mv.target {
                    currentPtrs[mv.pointerIndex] = mv.target
                    ptrMovedInStep[s].insert(mv.pointerIndex)
                }
            }
            pointerPosByStep.append(currentPtrs)
        }
        return PointerStates(positionsByStep: pointerPosByStep, movedInStep: ptrMovedInStep)
    }

    // Pass 2: measure text, index, pointer stacks, strip widths, arc tracks, and proportional overflow labels.
    private static func measureStripSizes(
        doc: FlowItemDoc,
        model: Model,
        states: [FlowItemState],
        pointerStates: PointerStates,
        measurer: inout WidthCache
    ) -> StripSizes {
        let stepCount = states.count
        let unitSuffix = doc.unit.map { " \($0)" } ?? ""

        var maxPtrStack = Array(repeating: 0, count: model.strips.count)
        var maxPtrLabelW = Array(repeating: 0.0, count: model.strips.count)
        for s in 0..<stepCount {
            var counts: [CellRef: Int] = [:]
            for pIdx in model.pointers.indices {
                let itemIdx = doc.itemIndex(model.pointers[pIdx].itemId) ?? -1
                guard itemIdx >= 0, states[s].items[itemIdx].visible else { continue }
                let ref = pointerStates.positionsByStep[s][pIdx]
                counts[ref, default: 0] += 1
                let labelW = measurer.width(states[s].items[itemIdx].label, size: 12, medium: true)
                maxPtrLabelW[ref.stripIndex] = max(maxPtrLabelW[ref.stripIndex], labelW)
            }
            for (ref, cnt) in counts {
                maxPtrStack[ref.stripIndex] = max(maxPtrStack[ref.stripIndex], cnt)
            }
        }

        var stripHasTag = Array(repeating: false, count: model.strips.count)
        var cellEverMarked = Set<CellRef>()
        var cellEverFocused = Set<CellRef>()
        var cellEverNonEmpty = Set<CellRef>()
        var stripEverEmpty = Array(repeating: false, count: model.strips.count)
        var stripMaxTextW = Array(repeating: 0.0, count: model.strips.count)
        var stripMaxIndexW = Array(repeating: 0.0, count: model.strips.count)

        for (si, strip) in model.strips.enumerated() {
            if let idxSpec = strip.indexSpec {
                for ci in 0..<strip.cells.count {
                    stripMaxIndexW[si] = max(stripMaxIndexW[si], measurer.width(idxSpec.label(at: ci), size: 12, medium: false))
                }
            }
            for (ci, cell) in strip.cells.enumerated() {
                let ref = CellRef(stripIndex: si, cellIndex: ci)
                guard let itemIdx = doc.itemIndex(cell.itemId) else { continue }
                for state in states {
                    let st = state.items[itemIdx]
                    if !st.tag.isEmpty { stripHasTag[si] = true }
                    if st.tone != nil { cellEverMarked.insert(ref) }
                    if st.visible && !st.dim && state.items.contains(where: { $0.visible && $0.dim }) {
                        cellEverFocused.insert(ref)
                    }
                    let shown = st.label == "_" ? "" : st.label
                    if shown.isEmpty {
                        stripEverEmpty[si] = true
                        if !st.tag.isEmpty {
                            stripMaxTextW[si] = max(stripMaxTextW[si], measurer.width(st.tag, size: 12, medium: false))
                        }
                    } else {
                        cellEverNonEmpty.insert(ref)
                        let w = max(
                            measurer.width(shown, size: 14, medium: true),
                            measurer.width(st.tag, size: 12, medium: false)
                        )
                        stripMaxTextW[si] = max(stripMaxTextW[si], w)
                    }
                }
            }
        }

        let rowIndices = model.strips.indices.filter { model.strips[$0].kind == .row }
        let colIndices = model.strips.indices.filter { model.strips[$0].kind == .column }

        // Group consecutive non-proportional rows with equal cell counts so they align as matrices.
        var matrixGroups: [[Int]] = []
        for si in rowIndices {
            let strip = model.strips[si]
            if !strip.isProportional, let last = matrixGroups.last, let prev = last.last,
               !model.strips[prev].isProportional,
               model.strips[prev].cells.count == strip.cells.count,
               model.strips[prev].indexSpec == nil && strip.indexSpec == nil,
               maxPtrStack[prev] == 0 && maxPtrStack[si] == 0,
               prev == si - 1 {
                matrixGroups[matrixGroups.count - 1].append(si)
            } else {
                matrixGroups.append([si])
            }
        }
        var stripIsMatrixFollower = Set<Int>()
        for group in matrixGroups where group.count > 1 {
            for si in group.dropFirst() { stripIsMatrixFollower.insert(si) }
        }

        var rawRowTotalW: [Int: Double] = [:]
        var baseRowCellW: [Int: Double] = [:]
        for si in rowIndices {
            let strip = model.strips[si]
            if strip.isProportional {
                let sumSizes = strip.cells.reduce(0.0) { $0 + max(0.001, $1.size ?? 1) }
                let neededWidths = strip.cells.compactMap { c -> Double? in
                    guard !c.isEmpty else { return nil }
                    let lw = measurer.width(c.text, size: 14, medium: true)
                    let sw = c.size.map { measurer.width(FlowSyntax.formatNumber($0) + unitSuffix, size: 12, medium: false) } ?? 0
                    return (max(lw, sw) + 8.5) / (max(0.001, c.size ?? 1) / sumSizes)
                }
                // Pick the smallest width within the cap that fits the maximum number of labels inside.
                let fitWithinCap = neededWidths.filter { $0 <= maxProportionalW }.max() ?? minProportionalW
                let natural = min(maxProportionalW, max(minProportionalW, fitWithinCap))
                let idxNeed = strip.indexSpec != nil ? Double(strip.cells.count) * (stripMaxIndexW[si] + 10) : 0
                rawRowTotalW[si] = max(natural, idxNeed)
            } else {
                let w = max(minRowCellW, stripMaxTextW[si] + 2 * cellPadX, stripMaxIndexW[si] + 10)
                baseRowCellW[si] = w
                rawRowTotalW[si] = w * Double(strip.cells.count)
            }
        }
        for group in matrixGroups where group.count > 1 {
            let shared = group.compactMap { baseRowCellW[$0] }.max() ?? minRowCellW
            for si in group {
                baseRowCellW[si] = shared
                rawRowTotalW[si] = shared * Double(model.strips[si].cells.count)
            }
        }

        let maxRowTotalW = rowIndices.compactMap { rawRowTotalW[$0] }.max() ?? 0
        let hasProportionalRow = rowIndices.contains { model.strips[$0].isProportional }
        var rowTotalW: [Int: Double] = [:]
        var rowCellW: [Int: Double] = [:]
        for si in rowIndices {
            let strip = model.strips[si]
            let natural = rawRowTotalW[si] ?? minRowCellW
            if strip.isProportional {
                rowTotalW[si] = hasProportionalRow ? max(natural, maxRowTotalW) : natural
            } else if hasProportionalRow && maxRowTotalW / Double(strip.cells.count) <= 130 {
                let stretched = max(baseRowCellW[si] ?? minRowCellW, maxRowTotalW / Double(strip.cells.count))
                rowCellW[si] = stretched
                rowTotalW[si] = stretched * Double(strip.cells.count)
            } else {
                rowCellW[si] = baseRowCellW[si] ?? minRowCellW
                rowTotalW[si] = natural
            }
        }

        var sameStripArrows: [Int: [Int]] = [:]
        for (ai, arrow) in model.arrows.enumerated() where arrow.from.stripIndex == arrow.to.stripIndex {
            sameStripArrows[arrow.from.stripIndex, default: []].append(ai)
        }
        var arrowTrack = Array(repeating: 0, count: model.arrows.count)
        var maxArcTracks = Array(repeating: 0, count: model.strips.count)
        for (si, aIndices) in sameStripArrows {
            let sorted = aIndices.sorted { a, b in
                let sa = abs(model.arrows[a].to.cellIndex - model.arrows[a].from.cellIndex)
                let sb = abs(model.arrows[b].to.cellIndex - model.arrows[b].from.cellIndex)
                return sa != sb ? sa < sb : a < b
            }
            var trackSpans: [[(Int, Int)]] = []
            for ai in sorted {
                let lo = min(model.arrows[ai].from.cellIndex, model.arrows[ai].to.cellIndex)
                let hi = max(model.arrows[ai].from.cellIndex, model.arrows[ai].to.cellIndex)
                var chosen = 0
                while chosen < trackSpans.count {
                    let overlaps = trackSpans[chosen].contains { span in !(hi < span.0 || lo > span.1) }
                    if !overlaps { break }
                    chosen += 1
                }
                if chosen == trackSpans.count { trackSpans.append([]) }
                trackSpans[chosen].append((lo, hi))
                arrowTrack[ai] = chosen
            }
            maxArcTracks[si] = trackSpans.count
        }

        var propRowOverflowTop: [Int: Double] = [:]
        var propRowOverflowBottom: [Int: Double] = [:]
        var propRowLabels: [Int: [PlacedLabel]] = [:]
        for si in rowIndices where model.strips[si].isProportional {
            let strip = model.strips[si]
            let totalW = rowTotalW[si] ?? minProportionalW
            let h = rowCellSizedH
            let sumSizes = strip.cells.reduce(0.0) { $0 + max(0.001, $1.size ?? 1) }
            var cx = 0.0
            var topItems: [PlacedLabel] = []
            var bottomItems: [PlacedLabel] = []
            let hasIndices = strip.indexSpec != nil
            for (ci, cell) in strip.cells.enumerated() {
                let cw = totalW * max(0.001, cell.size ?? 1) / sumSizes
                let lw = measurer.width(cell.text, size: 14, medium: true)
                let sub = cell.size.map { FlowSyntax.formatNumber($0) + unitSuffix } ?? ""
                let sw = measurer.width(sub, size: 12, medium: false)
                let fits = cell.isEmpty || (max(lw, sw) + 8 <= cw)
                if !fits {
                    let placeAbove = hasIndices || (topItems.count <= bottomItems.count)
                    let label = PlacedLabel(
                        cellIndex: ci, text: cell.text, subtext: sub, isAbove: placeAbove,
                        anchorX: cx + cw / 2, anchorY: placeAbove ? 0 : h,
                        x: cx + cw / 2, y: 0, w: max(lw, sw), h: sub.isEmpty ? 16 : 29
                    )
                    if placeAbove { topItems.append(label) } else { bottomItems.append(label) }
                }
                cx += cw
            }
            propRowOverflowTop[si] = packOverflowLabels(&topItems, totalW: totalW, isAbove: true)
            propRowOverflowBottom[si] = packOverflowLabels(&bottomItems, totalW: totalW, isAbove: false)
            propRowLabels[si] = topItems + bottomItems
        }

        return StripSizes(
            unitSuffix: unitSuffix,
            maxPtrStack: maxPtrStack,
            maxPtrLabelW: maxPtrLabelW,
            stripHasTag: stripHasTag,
            cellEverMarked: cellEverMarked,
            cellEverFocused: cellEverFocused,
            cellEverNonEmpty: cellEverNonEmpty,
            stripEverEmpty: stripEverEmpty,
            stripMaxTextW: stripMaxTextW,
            stripMaxIndexW: stripMaxIndexW,
            rowIndices: rowIndices,
            colIndices: colIndices,
            stripIsMatrixFollower: stripIsMatrixFollower,
            rowTotalW: rowTotalW,
            rowCellW: rowCellW,
            arrowTrack: arrowTrack,
            maxArcTracks: maxArcTracks,
            propRowOverflowTop: propRowOverflowTop,
            propRowOverflowBottom: propRowOverflowBottom,
            propRowLabels: propRowLabels
        )
    }

    // Pass 3: compute final cell boxes, strip title anchors, overflow positions, and base bounds.
    private static func placeStrips(
        model: Model,
        sizes: StripSizes,
        measurer: inout WidthCache
    ) -> StripPositions {
        let crossStripArrows = model.arrows.indices.filter {
            model.arrows[$0].from.stripIndex != model.arrows[$0].to.stripIndex
        }
        var cellBoxes: [[Box]] = Array(repeating: [], count: model.strips.count)
        var stripTitlePos: [(x: Double, y: Double, anchor: String)] = Array(repeating: (0, 0, "end"), count: model.strips.count)
        var stripHasBottomArrow = Array(repeating: false, count: model.strips.count)
        for ai in crossStripArrows {
            let a = model.arrows[ai]
            if model.strips[a.from.stripIndex].kind == .row { stripHasBottomArrow[a.from.stripIndex] = true }
            if model.strips[a.to.stripIndex].kind == .row { stripHasBottomArrow[a.to.stripIndex] = true }
        }

        var cursorY = 0.0
        for (idxPos, si) in sizes.rowIndices.enumerated() {
            let strip = model.strips[si]
            if idxPos > 0 {
                let prevSi = sizes.rowIndices[idxPos - 1]
                if sizes.stripIsMatrixFollower.contains(si) {
                    cursorY += matrixRowGap
                } else {
                    let extraArrowGap = stripHasBottomArrow[prevSi] || stripHasBottomArrow[si] ? 22.0 : 0.0
                    cursorY += rowGap + extraArrowGap
                }
            }

            let ptrNeed = sizes.maxPtrStack[si] > 0 ? (ptrArrowLen + Double(sizes.maxPtrStack[si]) * ptrRowH + ptrGap) : 0
            cursorY += ptrNeed + (sizes.propRowOverflowTop[si] ?? 0)

            let h = strip.isProportional ? rowCellSizedH : (sizes.stripHasTag[si] ? rowCellTaggedH : rowCellH)
            var boxes: [Box] = []
            if strip.isProportional {
                let totalW = sizes.rowTotalW[si] ?? minProportionalW
                let sumSizes = strip.cells.reduce(0.0) { $0 + max(0.001, $1.size ?? 1) }
                var cx = 0.0
                for cell in strip.cells {
                    let cw = totalW * max(0.001, cell.size ?? 1) / sumSizes
                    boxes.append(Box(x: cx, y: cursorY, w: cw, h: h))
                    cx += cw
                }
            } else {
                let cw = sizes.rowCellW[si] ?? minRowCellW
                for ci in strip.cells.indices {
                    boxes.append(Box(x: Double(ci) * cw, y: cursorY, w: cw, h: h))
                }
            }
            cellBoxes[si] = boxes
            stripTitlePos[si] = (-stripTitleGap, cursorY + h / 2, "end")

            let idxNeed = strip.indexSpec != nil ? (indexH + indexGap) : 0
            let arcNeed = sizes.maxArcTracks[si] > 0 ? (arcBase + Double(sizes.maxArcTracks[si] - 1) * arcStep + 18) : 0
            let ovBot = sizes.propRowOverflowBottom[si] ?? 0
            cursorY += h + idxNeed + max(arcNeed, ovBot)
        }

        let rowColArrowCount = crossStripArrows.filter {
            model.strips[model.arrows[$0].from.stripIndex].kind == .row && model.strips[model.arrows[$0].to.stripIndex].kind == .column
                || model.strips[model.arrows[$0].from.stripIndex].kind == .column && model.strips[model.arrows[$0].to.stripIndex].kind == .row
        }.count
        let colsTopY = sizes.rowIndices.isEmpty ? 0.0 : (cursorY + blockGap + (rowColArrowCount > 0 ? Double(rowColArrowCount) * 18.0 + 10 : 0))
        var colCursorX = 0.0
        for (pos, si) in sizes.colIndices.enumerated() {
            let strip = model.strips[si]
            let idxLeftW = strip.indexSpec != nil ? (sizes.stripMaxIndexW[si] + 10) : 0
            if pos > 0 { colCursorX += colGap }
            colCursorX += idxLeftW

            let h = strip.isProportional ? colCellSizedH : (sizes.stripHasTag[si] ? colCellTaggedH : colCellH)
            let w = max(minColCellW, sizes.stripMaxTextW[si] + 2 * cellPadX)
            let titleTop = colsTopY + (strip.title.isEmpty ? 0 : colTitleH)
            var boxes: [Box] = []
            if strip.isProportional {
                let sumSizes = strip.cells.reduce(0.0) { $0 + max(0.001, $1.size ?? 1) }
                let minTotalH = max(140.0, Double(strip.cells.count) * 28.0)
                var cy = titleTop
                for cell in strip.cells {
                    let ch = minTotalH * max(0.001, cell.size ?? 1) / sumSizes
                    boxes.append(Box(x: colCursorX, y: cy, w: w, h: ch))
                    cy += ch
                }
            } else {
                for ci in strip.cells.indices {
                    boxes.append(Box(x: colCursorX, y: titleTop + Double(ci) * h, w: w, h: h))
                }
            }
            cellBoxes[si] = boxes
            stripTitlePos[si] = (colCursorX + w / 2, colsTopY + 10, "middle")

            let ptrRightW = sizes.maxPtrStack[si] > 0 ? (ptrArrowLen + sizes.maxPtrLabelW[si] + 14) : 0
            let arcRightW = sizes.maxArcTracks[si] > 0 ? (arcBase + Double(sizes.maxArcTracks[si] - 1) * arcStep + 34) : 0
            colCursorX += w + max(ptrRightW, arcRightW)
        }

        var minX = 0.0, maxX = 0.0, minY = 0.0, maxY = 0.0
        for (si, strip) in model.strips.enumerated() {
            if !strip.title.isEmpty {
                let tw = measurer.width(strip.title, size: 12, medium: false)
                let pos = stripTitlePos[si]
                let lx = pos.anchor == "end" ? pos.x - tw : pos.x - tw / 2
                let rx = pos.anchor == "end" ? pos.x : pos.x + tw / 2
                minX = min(minX, lx); maxX = max(maxX, rx)
                minY = min(minY, pos.y - 8); maxY = max(maxY, pos.y + 8)
            }
            for box in cellBoxes[si] {
                minX = min(minX, box.x); maxX = max(maxX, box.right)
                minY = min(minY, box.y); maxY = max(maxY, box.bottom)
            }
            if let idxSpec = strip.indexSpec {
                for ci in strip.cells.indices {
                    let iw = measurer.width(idxSpec.label(at: ci), size: 12, medium: false)
                    let box = cellBoxes[si][ci]
                    if strip.kind == .row {
                        minX = min(minX, box.midX - iw / 2); maxX = max(maxX, box.midX + iw / 2)
                        maxY = max(maxY, box.bottom + indexGap + indexH)
                    } else {
                        minX = min(minX, box.x - 8 - iw)
                    }
                }
            }
        }

        var placedOverflowByRef: [CellRef: PlacedLabel] = [:]
        for (si, labels) in sizes.propRowLabels {
            let box0 = cellBoxes[si][0]
            for lbl in labels {
                let box = cellBoxes[si][lbl.cellIndex]
                let ref = CellRef(stripIndex: si, cellIndex: lbl.cellIndex)
                var placed = lbl
                if lbl.isAbove {
                    placed.y = box0.y - 20 - lbl.y
                } else {
                    let idxOffset = model.strips[si].indexSpec != nil ? (indexH + indexGap) : 0
                    placed.y = box0.bottom + idxOffset + 16 + lbl.y
                }
                placedOverflowByRef[ref] = placed
                minX = min(minX, placed.x - placed.w / 2); maxX = max(maxX, placed.x + placed.w / 2)
                minY = min(minY, placed.y - 10, box.y); maxY = max(maxY, placed.y + (placed.subtext.isEmpty ? 10 : 22), box.bottom)
            }
        }

        return StripPositions(
            cellBoxes: cellBoxes, stripTitlePos: stripTitlePos,
            placedOverflowByRef: placedOverflowByRef,
            minX: minX, maxX: maxX, minY: minY, maxY: maxY
        )
    }

    // Pass 4: allocate mark slots in back-to-front draw order.
    private static func allocateMarks(
        doc: FlowItemDoc,
        model: Model,
        states: [FlowItemState],
        sizes: StripSizes,
        positions: StripPositions
    ) -> ([FlowScene.Mark], MarkSlots) {
        var marks: [FlowScene.Mark] = []
        var slots = MarkSlots()

        for (si, strip) in model.strips.enumerated() {
            if sizes.stripEverEmpty[si] {
                slots.stripEmptyBandIdx[si] = marks.count
                marks.append(.init(role: .band, layer: .back, anchor: "start"))
            }
            for ci in strip.cells.indices {
                let ref = CellRef(stripIndex: si, cellIndex: ci)
                if sizes.cellEverMarked.contains(ref) {
                    slots.cellBandIdx[ref] = marks.count
                    marks.append(.init(role: .band, layer: .back, anchor: "start"))
                }
            }
        }

        for si in model.strips.indices {
            slots.stripGridFrameIdx[si] = marks.count
            marks.append(.init(role: .frame, layer: .back, anchor: "start"))
        }

        for ref in sizes.cellEverMarked.union(sizes.cellEverFocused).sorted(by: { ($0.stripIndex, $0.cellIndex) < ($1.stripIndex, $1.cellIndex) }) {
            slots.cellFrameIdx[ref] = marks.count
            marks.append(.init(role: .frame, layer: .front, anchor: "start"))
        }

        for (si, strip) in model.strips.enumerated() {
            if !strip.title.isEmpty {
                slots.stripTitleMarkIdx[si] = marks.count
                let pos = positions.stripTitlePos[si]
                marks.append(.init(role: .note, layer: .front, x: pos.x, y: pos.y, anchor: pos.anchor))
            }
            let overflowSet = Set((sizes.propRowLabels[si] ?? []).map(\.cellIndex))
            for (ci, cell) in strip.cells.enumerated() {
                let ref = CellRef(stripIndex: si, cellIndex: ci)
                let box = positions.cellBoxes[si][ci]
                if overflowSet.contains(ci) {
                    slots.propOverflowLeaderIdx[ref] = marks.count
                    marks.append(.init(role: .leader, layer: .front, anchor: "start"))
                    slots.propOverflowTitleIdx[ref] = marks.count
                    marks.append(.init(role: .title, layer: .front, x: box.midX, y: box.y, anchor: "middle"))
                    if cell.size != nil {
                        slots.propOverflowSubIdx[ref] = marks.count
                        marks.append(.init(role: .value, layer: .front, x: box.midX, y: box.y, anchor: "middle"))
                    }
                } else {
                    if sizes.cellEverNonEmpty.contains(ref) {
                        slots.cellValueIdx[ref] = marks.count
                        marks.append(.init(role: .title, layer: .front, x: box.midX, y: box.midY, anchor: "middle"))
                    }
                    if cell.size != nil && !cell.isEmpty {
                        slots.cellSubIdx[ref] = marks.count
                        marks.append(.init(role: .value, layer: .front, x: box.midX, y: box.midY + 8, anchor: "middle"))
                    }
                }
                if let itemIdx = doc.itemIndex(cell.itemId), states.contains(where: { !$0.items[itemIdx].tag.isEmpty }) {
                    slots.cellTagIdx[ref] = marks.count
                    marks.append(.init(role: .note, layer: .front, x: box.midX, y: box.midY + 10, anchor: "middle"))
                }
                if strip.indexSpec != nil {
                    slots.cellIndexMarkIdx[ref] = marks.count
                    let ix = strip.kind == .row ? box.midX : box.x - 8
                    let iy = strip.kind == .row ? box.bottom + indexGap + 7 : box.midY
                    marks.append(.init(role: .note, layer: .front, x: ix, y: iy, anchor: strip.kind == .row ? "middle" : "end"))
                }
            }
        }

        for _ in model.pointers {
            slots.ptrShaftIdx.append(marks.count)
            marks.append(.init(role: .line, layer: .front, anchor: "start"))
            slots.ptrHeadIdx.append(marks.count)
            marks.append(.init(role: .line, layer: .front, anchor: "start"))
            slots.ptrLabelIdx.append(marks.count)
            marks.append(.init(role: .note, layer: .front, anchor: "middle"))
        }

        for arrow in model.arrows {
            slots.arrowLineIdx.append(marks.count)
            marks.append(.init(role: .line, layer: .front, anchor: "start"))
            slots.arrowHeadIdx.append(marks.count)
            marks.append(.init(role: .dot, layer: .front, anchor: "start"))
            if !arrow.label.isEmpty {
                slots.arrowLabelIdx.append(marks.count)
                marks.append(.init(role: .note, layer: .front, anchor: "middle"))
            } else {
                slots.arrowLabelIdx.append(nil)
            }
        }

        return (marks, slots)
    }

    // Pass 5: build full MarkState arrays for every step and expand bounds for pointers.
    private static func buildSteps(
        doc: FlowItemDoc,
        model: Model,
        states: [FlowItemState],
        pointerStates: PointerStates,
        sizes: StripSizes,
        positions: inout StripPositions,
        arrowRoutes: [ArrowRoute],
        slots: MarkSlots,
        marks: [FlowScene.Mark],
        measurer: inout WidthCache
    ) -> [FlowScene.Step] {
        let stepCount = states.count
        var steps: [FlowScene.Step] = []
        steps.reserveCapacity(stepCount)

        for (stepIdx, state) in states.enumerated() {
            var ms = Array(repeating: FlowScene.MarkState(on: false), count: marks.count)
            let anyFocus = state.items.contains { $0.visible && $0.dim }

            for (si, strip) in model.strips.enumerated() {
                let boxes = positions.cellBoxes[si]
                let visibleFlags = strip.cells.map { cell -> Bool in
                    guard let itemIdx = doc.itemIndex(cell.itemId) else { return false }
                    return state.items[itemIdx].visible
                }
                let stripVisible = visibleFlags.contains(true)
                let allVisibleDim = anyFocus && strip.cells.indices.allSatisfy { ci in
                    !visibleFlags[ci] || (doc.itemIndex(strip.cells[ci].itemId).map { state.items[$0].dim } ?? true)
                }

                if let gIdx = slots.stripGridFrameIdx[si], stripVisible {
                    let gridD = sharedGridPath(boxes: boxes, visible: visibleFlags, kind: strip.kind)
                    ms[gIdx] = FlowScene.MarkState(on: true, dim: allVisibleDim, d: gridD, active: !anyFocus)
                }

                if let eIdx = slots.stripEmptyBandIdx[si], stripVisible {
                    var emptyD = ""
                    for (ci, cell) in strip.cells.enumerated() where visibleFlags[ci] {
                        let ref = CellRef(stripIndex: si, cellIndex: ci)
                        guard !sizes.cellEverMarked.contains(ref),
                              let itemIdx = doc.itemIndex(cell.itemId) else { continue }
                        let st = state.items[itemIdx]
                        let isEmptyNow = st.label == "_" || st.label.isEmpty
                        if isEmptyNow && st.tone == nil {
                            emptyD += rectPath(boxes[ci])
                        }
                    }
                    if !emptyD.isEmpty {
                        ms[eIdx] = FlowScene.MarkState(on: true, dim: allVisibleDim, d: emptyD, tone: "n3", active: false)
                    }
                }

                if let tIdx = slots.stripTitleMarkIdx[si], stripVisible {
                    let pos = positions.stripTitlePos[si]
                    ms[tIdx] = FlowScene.MarkState(
                        on: true, dim: allVisibleDim, text: strip.title,
                        x: pos.x, y: pos.y, tone: nil, active: !anyFocus
                    )
                }

                for (ci, cell) in strip.cells.enumerated() {
                    let ref = CellRef(stripIndex: si, cellIndex: ci)
                    guard let itemIdx = doc.itemIndex(cell.itemId) else { continue }
                    let st = state.items[itemIdx]
                    let box = boxes[ci]
                    let isEmptyNow = st.label == "_" || st.label.isEmpty
                    let tone = st.tone?.rawValue

                    if let bIdx = slots.cellBandIdx[ref] {
                        let fillTone = tone ?? (isEmptyNow ? "n3" : nil)
                        if st.visible, let fillTone {
                            ms[bIdx] = FlowScene.MarkState(on: true, dim: st.dim, d: rectPath(box), tone: fillTone, active: st.active)
                        }
                    }
                    if let fIdx = slots.cellFrameIdx[ref], st.visible, (tone != nil || (anyFocus && !st.dim)) {
                        ms[fIdx] = FlowScene.MarkState(on: true, dim: st.dim, d: rectPath(box), tone: tone, active: st.active)
                    }

                    if let ov = positions.placedOverflowByRef[ref] {
                        if st.visible {
                            if let lIdx = slots.propOverflowLeaderIdx[ref] {
                                let startY = ov.isAbove ? box.y : box.bottom
                                let endY = ov.isAbove ? ov.y + (ov.subtext.isEmpty ? 8 : 20) : ov.y - 8
                                // Keep the leader vertical whenever it can stay on the cell edge without hitting a neighbor label.
                                let clampedX = min(max(ov.x, box.x + 2), box.right - 2)
                                let verticalHitsNeighbor = positions.placedOverflowByRef.contains { otherRef, other in
                                    otherRef.stripIndex == ref.stripIndex
                                        && otherRef.cellIndex != ref.cellIndex
                                        && other.isAbove == ov.isAbove
                                        && (ov.isAbove ? other.y > ov.y : other.y < ov.y)
                                        && clampedX >= other.x - other.w / 2 - 2
                                        && clampedX <= other.x + other.w / 2 + 2
                                }
                                let leaderStartX = verticalHitsNeighbor ? box.midX : clampedX
                                let leaderEndX = verticalHitsNeighbor ? ov.x : clampedX
                                let ld = "M\(FlowScene.n(leaderStartX)),\(FlowScene.n(startY))L\(FlowScene.n(leaderEndX)),\(FlowScene.n(endY))"
                                ms[lIdx] = FlowScene.MarkState(on: true, dim: st.dim, d: ld, tone: tone, active: st.active)
                            }
                            if let tIdx = slots.propOverflowTitleIdx[ref], !isEmptyNow {
                                ms[tIdx] = FlowScene.MarkState(
                                    on: true, dim: st.dim, text: st.label,
                                    x: ov.x, y: ov.y, tone: tone, active: st.active
                                )
                            }
                            if let sIdx = slots.propOverflowSubIdx[ref], !ov.subtext.isEmpty {
                                ms[sIdx] = FlowScene.MarkState(
                                    on: true, dim: st.dim, text: ov.subtext,
                                    x: ov.x, y: ov.y + 14, tone: tone, active: st.active
                                )
                            }
                        }
                    } else {
                        let hasSub = slots.cellSubIdx[ref] != nil && !isEmptyNow
                        let hasTag = !st.tag.isEmpty
                        let valueY: Double
                        if hasTag && hasSub { valueY = box.midY - 9 }
                        else if hasTag || hasSub { valueY = box.midY - 7 }
                        else { valueY = box.midY }

                        if let vIdx = slots.cellValueIdx[ref], st.visible, !isEmptyNow {
                            ms[vIdx] = FlowScene.MarkState(
                                on: true, dim: st.dim, text: st.label,
                                x: box.midX, y: valueY, tone: tone, active: st.active
                            )
                        }
                        if let sIdx = slots.cellSubIdx[ref], st.visible, !isEmptyNow, let sz = cell.size {
                            let sub = FlowSyntax.formatNumber(sz) + sizes.unitSuffix
                            ms[sIdx] = FlowScene.MarkState(
                                on: true, dim: st.dim, text: sub,
                                x: box.midX, y: valueY + 14, tone: tone, active: st.active
                            )
                        }
                        if let gIdx = slots.cellTagIdx[ref], st.visible, hasTag {
                            ms[gIdx] = FlowScene.MarkState(
                                on: true, dim: st.dim, text: st.tag,
                                x: box.midX, y: box.midY + (hasSub ? 15 : 9), tone: tone, active: st.active
                            )
                        }
                    }

                    if let iIdx = slots.cellIndexMarkIdx[ref], st.visible, let idxSpec = strip.indexSpec {
                        let ix = strip.kind == .row ? box.midX : box.x - 8
                        let iy = strip.kind == .row ? box.bottom + indexGap + 7 : box.midY
                        ms[iIdx] = FlowScene.MarkState(
                            on: true, dim: st.dim, text: idxSpec.label(at: ci),
                            x: ix, y: iy, tone: nil, active: false
                        )
                    }
                }
            }

            var stackByCell: [CellRef: [Int]] = [:]
            for pIdx in model.pointers.indices {
                let itemIdx = doc.itemIndex(model.pointers[pIdx].itemId) ?? -1
                guard itemIdx >= 0, state.items[itemIdx].visible else { continue }
                stackByCell[pointerStates.positionsByStep[stepIdx][pIdx], default: []].append(pIdx)
            }
            for (ref, pIndices) in stackByCell {
                let strip = model.strips[ref.stripIndex]
                let box = positions.cellBoxes[ref.stripIndex][ref.cellIndex]
                let ovTop = positions.placedOverflowByRef[ref].flatMap { $0.isAbove ? ($0.h + 14) : nil } ?? 0
                for (slot, pIdx) in pIndices.enumerated() {
                    let itemIdx = doc.itemIndex(model.pointers[pIdx].itemId)!
                    let st = state.items[itemIdx]
                    let tone = st.tone?.rawValue
                    let active = st.active || pointerStates.movedInStep[stepIdx].contains(pIdx)
                    let lw = measurer.width(st.label, size: 12, medium: true)

                    if strip.kind == .row {
                        let tipY = box.y - 2 - ovTop
                        let baseArrowY = tipY - ptrArrowLen
                        let labelY = baseArrowY - 6 - Double(slot) * ptrRowH
                        let shaftStartY = slot == 0 ? labelY + 7 : labelY + 6
                        let shaftEndY = slot == 0 ? tipY - 1 : labelY + 7
                        let shaftD = "M\(FlowScene.n(box.midX)),\(FlowScene.n(shaftStartY))L\(FlowScene.n(box.midX)),\(FlowScene.n(shaftEndY))"
                        let headY = slot == 0 ? tipY : shaftEndY
                        let headSpan = slot == 0 ? 3.5 : 0.0
                        let headD = "M\(FlowScene.n(box.midX - headSpan)),\(FlowScene.n(headY - headSpan * 1.15))L\(FlowScene.n(box.midX)),\(FlowScene.n(headY))L\(FlowScene.n(box.midX + headSpan)),\(FlowScene.n(headY - headSpan * 1.15))"
                        ms[slots.ptrShaftIdx[pIdx]] = FlowScene.MarkState(on: slot == 0, dim: st.dim, d: shaftD, tone: tone, active: active)
                        ms[slots.ptrHeadIdx[pIdx]] = FlowScene.MarkState(on: slot == 0, dim: st.dim, d: headD, tone: tone, active: active)
                        ms[slots.ptrLabelIdx[pIdx]] = FlowScene.MarkState(on: true, dim: st.dim, text: st.label, x: box.midX, y: labelY, tone: tone, active: active)
                        positions.minX = min(positions.minX, box.midX - lw / 2); positions.maxX = max(positions.maxX, box.midX + lw / 2)
                        positions.minY = min(positions.minY, labelY - 9)
                    } else {
                        let tipX = box.right + 2
                        let baseArrowX = tipX + ptrArrowLen
                        var lx = baseArrowX + 5 + lw / 2
                        if slot > 0 {
                            let prevLabelWidths = pIndices.prefix(slot).reduce(0.0) { acc, pi in
                                let piIdx = doc.itemIndex(model.pointers[pi].itemId)!
                                return acc + measurer.width(state.items[piIdx].label, size: 12, medium: true) + 10
                            }
                            lx += prevLabelWidths
                        }
                        let shaftStartX = slot == 0 ? lx - lw / 2 - 4 : lx - lw / 2 - 2
                        let shaftEndX = slot == 0 ? tipX + 1 : lx - lw / 2 - 2
                        let shaftD = "M\(FlowScene.n(shaftStartX)),\(FlowScene.n(box.midY))L\(FlowScene.n(shaftEndX)),\(FlowScene.n(box.midY))"
                        let headSpan = slot == 0 ? 3.5 : 0.0
                        let headD = "M\(FlowScene.n(tipX + headSpan * 1.15)),\(FlowScene.n(box.midY - headSpan))L\(FlowScene.n(tipX)),\(FlowScene.n(box.midY))L\(FlowScene.n(tipX + headSpan * 1.15)),\(FlowScene.n(box.midY + headSpan))"
                        ms[slots.ptrShaftIdx[pIdx]] = FlowScene.MarkState(on: slot == 0, dim: st.dim, d: shaftD, tone: tone, active: active)
                        ms[slots.ptrHeadIdx[pIdx]] = FlowScene.MarkState(on: slot == 0, dim: st.dim, d: headD, tone: tone, active: active)
                        ms[slots.ptrLabelIdx[pIdx]] = FlowScene.MarkState(on: true, dim: st.dim, text: st.label, x: lx, y: box.midY, tone: tone, active: active)
                        positions.maxX = max(positions.maxX, lx + lw / 2)
                        positions.minY = min(positions.minY, box.midY - 9); positions.maxY = max(positions.maxY, box.midY + 9)
                    }
                }
            }

            for (ai, arrow) in model.arrows.enumerated() {
                guard arrow.enter <= stepIdx else { continue }
                let fromItem = doc.itemIndex(model.strips[arrow.from.stripIndex].cells[arrow.from.cellIndex].itemId)
                let toItem = doc.itemIndex(model.strips[arrow.to.stripIndex].cells[arrow.to.cellIndex].itemId)
                let fromOn = fromItem.map { state.items[$0].visible } ?? false
                let toOn = toItem.map { state.items[$0].visible } ?? false
                guard fromOn && toOn else { continue }
                let dim = anyFocus && ((fromItem.map { state.items[$0].dim } ?? true) && (toItem.map { state.items[$0].dim } ?? true))
                let active = arrow.enter == stepIdx || (!anyFocus && stepCount == 1)
                let route = arrowRoutes[ai]
                ms[slots.arrowLineIdx[ai]] = FlowScene.MarkState(on: true, dim: dim, d: route.lineD, tone: nil, active: active)
                ms[slots.arrowHeadIdx[ai]] = FlowScene.MarkState(on: true, dim: dim, d: route.headD, tone: nil, active: active)
                if let lIdx = slots.arrowLabelIdx[ai] {
                    ms[lIdx] = FlowScene.MarkState(on: true, dim: dim, text: route.label, x: route.labelX, y: route.labelY, tone: nil, active: active)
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

    // MARK: - Helpers

    private static func packOverflowLabels(_ labels: inout [PlacedLabel], totalW: Double, isAbove: Bool) -> Double {
        guard !labels.isEmpty else { return 0 }
        labels.sort { $0.anchorX < $1.anchorX }
        // Greedy shelf packing so no two overflow labels overlap horizontally or vertically.
        var shelfEnds: [Double] = []
        var shelfHeights: [Double] = []
        var assignments: [Int] = []
        let gapX = 10.0

        for i in labels.indices {
            let lbl = labels[i]
            let left = max(0, min(totalW - lbl.w, lbl.anchorX - lbl.w / 2))
            let right = left + lbl.w
            var placedShelf = -1
            for s in shelfEnds.indices {
                if left >= shelfEnds[s] + gapX {
                    placedShelf = s
                    break
                }
            }
            if placedShelf < 0 {
                placedShelf = shelfEnds.count
                shelfEnds.append(right)
                shelfHeights.append(lbl.h)
            } else {
                shelfEnds[placedShelf] = right
                shelfHeights[placedShelf] = max(shelfHeights[placedShelf], lbl.h)
            }
            labels[i].x = left + lbl.w / 2
            assignments.append(placedShelf)
        }

        var offsets: [Double] = []
        var y = 0.0
        for h in shelfHeights {
            offsets.append(y)
            y += h + 6
        }
        for i in labels.indices {
            let s = assignments[i]
            labels[i].y = offsets[s] + (isAbove && !labels[i].subtext.isEmpty ? 12 : 0)
        }
        return y + 12
    }

    private static func rectPath(_ b: Box) -> String {
        "M\(FlowScene.n(b.x)),\(FlowScene.n(b.y))L\(FlowScene.n(b.right)),\(FlowScene.n(b.y))L\(FlowScene.n(b.right)),\(FlowScene.n(b.bottom))L\(FlowScene.n(b.x)),\(FlowScene.n(b.bottom))Z"
    }

    /// Draws the neutral borders of all visible cells in a strip with ZERO doubled shared lines.
    private static func sharedGridPath(boxes: [Box], visible: [Bool], kind: StripKind) -> String {
        var d = ""
        if kind == .row {
            // Merge contiguous visible horizontal runs for top and bottom borders.
            var i = 0
            while i < boxes.count {
                if !visible[i] { i += 1; continue }
                var j = i
                while j + 1 < boxes.count && visible[j + 1] { j += 1 }
                let x0 = FlowScene.n(boxes[i].x), x1 = FlowScene.n(boxes[j].right)
                let y0 = FlowScene.n(boxes[i].y), y1 = FlowScene.n(boxes[i].bottom)
                d += "M\(x0),\(y0)H\(x1)M\(x0),\(y1)H\(x1)"
                for k in i...j {
                    let xk = FlowScene.n(boxes[k].x)
                    d += "M\(xk),\(y0)V\(y1)"
                }
                let xEnd = FlowScene.n(boxes[j].right)
                d += "M\(xEnd),\(y0)V\(y1)"
                i = j + 1
            }
        } else {
            var i = 0
            while i < boxes.count {
                if !visible[i] { i += 1; continue }
                var j = i
                while j + 1 < boxes.count && visible[j + 1] { j += 1 }
                let y0 = FlowScene.n(boxes[i].y), y1 = FlowScene.n(boxes[j].bottom)
                let x0 = FlowScene.n(boxes[i].x), x1 = FlowScene.n(boxes[i].right)
                d += "M\(x0),\(y0)V\(y1)M\(x1),\(y0)V\(y1)"
                for k in i...j {
                    let yk = FlowScene.n(boxes[k].y)
                    d += "M\(x0),\(yk)H\(x1)"
                }
                let yEnd = FlowScene.n(boxes[j].bottom)
                d += "M\(x0),\(yEnd)H\(x1)"
                i = j + 1
            }
        }
        return d
    }

    private struct ArrowRoute {
        let points: [FlowPoint]
        let lineD: String
        let headD: String
        let label: String
        let labelX: Double
        let labelY: Double
        let labelAnchor: String
    }

    /// Computes clean orthogonal routes for every arrow, avoiding all cell interiors, index labels, and pointers.
    private static func routeArrows(
        model: Model,
        cellBoxes: [[Box]],
        arrowTrack: [Int],
        maxPtrStack: [Int],
        maxArcTracks: [Int],
        measurer: inout WidthCache
    ) -> [ArrowRoute] {
        var rightGutter = 0.0
        for (si, boxes) in cellBoxes.enumerated() where model.strips[si].kind == .row {
            rightGutter = max(rightGutter, boxes.last?.right ?? 0)
        }
        var colRightMax = 0.0
        for (si, boxes) in cellBoxes.enumerated() where model.strips[si].kind == .column {
            let ptrW = maxPtrStack[si] > 0 ? (ptrArrowLen + 80) : 0
            colRightMax = max(colRightMax, (boxes.first?.right ?? 0) + ptrW)
        }
        let outerRightX = max(rightGutter, colRightMax) + 22
        var crossChannelIndex = 0
        var routes: [ArrowRoute] = []

        // Track horizontal gutter Y below rows (above columns) for row -> column arrows.
        let maxRowBottom = model.strips.indices
            .filter { model.strips[$0].kind == .row }
            .compactMap { si -> Double? in
                guard let b = cellBoxes[si].first else { return nil }
                let idxOff = model.strips[si].indexSpec != nil ? (indexH + indexGap) : 0
                let arcOff = maxArcTracks[si] > 0 ? (arcBase + Double(maxArcTracks[si] - 1) * arcStep + 18) : 0
                return b.bottom + idxOff + arcOff
            }.max() ?? 0
        // Order row->column arrows by target Y so vertical entry lanes on a column never cross unnecessarily,
        // and by source X for horizontal gutter order.
        let rowColIndices = model.arrows.indices.filter {
            model.strips[model.arrows[$0].from.stripIndex].kind == .row
                && model.strips[model.arrows[$0].to.stripIndex].kind == .column
        }
        let sortedByTargetY = rowColIndices.sorted { a, b in
            let ya = cellBoxes[model.arrows[a].to.stripIndex][model.arrows[a].to.cellIndex].midY
            let yb = cellBoxes[model.arrows[b].to.stripIndex][model.arrows[b].to.cellIndex].midY
            return ya != yb ? ya < yb : a < b
        }
        var rowColLaneX: [Int: Int] = [:]
        for (rank, ai) in sortedByTargetY.enumerated() { rowColLaneX[ai] = rank }

        let sortedBySourceX = rowColIndices.sorted { a, b in
            let xa = cellBoxes[model.arrows[a].from.stripIndex][model.arrows[a].from.cellIndex].midX
            let xb = cellBoxes[model.arrows[b].from.stripIndex][model.arrows[b].from.cellIndex].midX
            return xa != xb ? xa > xb : a < b
        }
        var rowColLaneY: [Int: Int] = [:]
        for (rank, ai) in sortedBySourceX.enumerated() { rowColLaneY[ai] = rank }

        var colRowLaneY = sortedBySourceX.count

        for (ai, arrow) in model.arrows.enumerated() {
            let sFrom = model.strips[arrow.from.stripIndex]
            let sTo = model.strips[arrow.to.stripIndex]
            let bFrom = cellBoxes[arrow.from.stripIndex][arrow.from.cellIndex]
            let bTo = cellBoxes[arrow.to.stripIndex][arrow.to.cellIndex]
            let track = arrowTrack[ai]
            let pts: [FlowPoint]
            let lx: Double
            let ly: Double
            var anchor = "middle"

            if arrow.from.stripIndex == arrow.to.stripIndex {
                if sFrom.kind == .row {
                    let idxOff = sFrom.indexSpec != nil ? (indexH + indexGap) : 0
                    let arcY = bFrom.bottom + idxOff + arcBase + Double(track) * arcStep
                    if arrow.from.cellIndex == arrow.to.cellIndex {
                        let x1 = bFrom.midX - 8
                        let x2 = bFrom.midX + 8
                        pts = [
                            FlowPoint(x: x1, y: bFrom.bottom),
                            FlowPoint(x: x1, y: arcY),
                            FlowPoint(x: x2, y: arcY),
                            FlowPoint(x: x2, y: bTo.bottom),
                        ]
                        lx = bFrom.midX
                        ly = arcY + arcLabelGap
                    } else {
                        let sx = clearBottomStubX(box: bFrom, strip: sFrom, cellIndex: arrow.from.cellIndex, measurer: &measurer)
                        let tx = clearBottomStubX(box: bTo, strip: sTo, cellIndex: arrow.to.cellIndex, measurer: &measurer)
                        pts = [
                            FlowPoint(x: sx, y: bFrom.bottom),
                            FlowPoint(x: sx, y: arcY),
                            FlowPoint(x: tx, y: arcY),
                            FlowPoint(x: tx, y: bTo.bottom),
                        ]
                        lx = (sx + tx) / 2
                        ly = arcY + arcLabelGap
                    }
                } else {
                    let ptrOff = maxPtrStack[arrow.from.stripIndex] > 0 ? 50.0 : 0.0
                    let arcX = bFrom.right + ptrOff + arcBase + Double(track) * arcStep
                    if arrow.from.cellIndex == arrow.to.cellIndex {
                        pts = [
                            FlowPoint(x: bFrom.right, y: bFrom.midY - 6),
                            FlowPoint(x: arcX, y: bFrom.midY - 6),
                            FlowPoint(x: arcX, y: bTo.midY + 6),
                            FlowPoint(x: bTo.right, y: bTo.midY + 6),
                        ]
                    } else {
                        pts = [
                            FlowPoint(x: bFrom.right, y: bFrom.midY),
                            FlowPoint(x: arcX, y: bFrom.midY),
                            FlowPoint(x: arcX, y: bTo.midY),
                            FlowPoint(x: bTo.right, y: bTo.midY),
                        ]
                    }
                    lx = arcX + 6
                    ly = (bFrom.midY + bTo.midY) / 2
                    anchor = "start"
                }
            } else {
                // Cross-strip routing along outer channels to avoid crossing any cell or label.
                let chOffset = Double(crossChannelIndex) * 14.0
                crossChannelIndex += 1

                if sFrom.kind == .row && sTo.kind == .column {
                    let sx = clearBottomStubX(box: bFrom, strip: sFrom, cellIndex: arrow.from.cellIndex, measurer: &measurer)
                    let laneY = rowColLaneY[ai] ?? 0
                    let laneX = rowColLaneX[ai] ?? 0
                    let gy = maxRowBottom + 14 + Double(laneY) * 18
                    let colHasPtrs = maxPtrStack[arrow.to.stripIndex] > 0
                    let colHasIdx = sTo.indexSpec != nil
                    if !colHasPtrs && colHasIdx {
                        // Enter target column from its clean right edge.
                        let ex = bTo.right + 16 + Double(laneX) * 14
                        pts = [
                            FlowPoint(x: sx, y: bFrom.bottom),
                            FlowPoint(x: sx, y: gy),
                            FlowPoint(x: ex, y: gy),
                            FlowPoint(x: ex, y: bTo.midY),
                            FlowPoint(x: bTo.right, y: bTo.midY),
                        ]
                        // Place label just left of the departure stub (or above horizontal run before other drops).
                        lx = sx - 6
                        ly = gy - 8
                        anchor = "end"
                    } else {
                        // Enter target column from its left edge gutter.
                        let ex = bTo.x - 16 - Double(laneX) * 14
                        pts = [
                            FlowPoint(x: sx, y: bFrom.bottom),
                            FlowPoint(x: sx, y: gy),
                            FlowPoint(x: ex, y: gy),
                            FlowPoint(x: ex, y: bTo.midY),
                            FlowPoint(x: bTo.x, y: bTo.midY),
                        ]
                        lx = sx + 6
                        ly = gy - 8
                        anchor = "start"
                    }
                } else if sFrom.kind == .column && sTo.kind == .row {
                    let gy = maxRowBottom + 14 + Double(colRowLaneY) * 18
                    colRowLaneY += 1
                    let tx = clearBottomStubX(box: bTo, strip: sTo, cellIndex: arrow.to.cellIndex, measurer: &measurer)
                    let ex = bFrom.right + 16 + chOffset * 0.5
                    pts = [
                        FlowPoint(x: bFrom.right, y: bFrom.midY),
                        FlowPoint(x: ex, y: bFrom.midY),
                        FlowPoint(x: ex, y: gy),
                        FlowPoint(x: tx, y: gy),
                        FlowPoint(x: tx, y: bTo.bottom),
                    ]
                    lx = (ex + tx) / 2
                    ly = gy - 8
                } else if sFrom.kind == .column && sTo.kind == .column {
                    let goRight = bTo.x >= bFrom.x
                    let startX = goRight ? bFrom.right : bFrom.x
                    let endX = goRight ? bTo.x : bTo.right
                    let midX = (startX + endX) / 2 + (chOffset * 0.35 - 4)
                    pts = [
                        FlowPoint(x: startX, y: bFrom.midY),
                        FlowPoint(x: midX, y: bFrom.midY),
                        FlowPoint(x: midX, y: bTo.midY),
                        FlowPoint(x: endX, y: bTo.midY),
                    ]
                    lx = midX + (goRight ? 6 : -6)
                    ly = (bFrom.midY + bTo.midY) / 2
                    anchor = goRight ? "start" : "end"
                } else {
                    // Row -> Row: drop out of source bottom into inter-row gutter, detour right if non-adjacent.
                    let rx = outerRightX + chOffset
                    let syGap = bFrom.bottom + (sFrom.indexSpec != nil ? indexH + indexGap : 0) + 10
                    let tyGap = bTo.y - (maxPtrStack[arrow.to.stripIndex] > 0 ? ptrArrowLen + 6 : 10)
                    let sx = clearBottomStubX(box: bFrom, strip: sFrom, cellIndex: arrow.from.cellIndex, measurer: &measurer)
                    if abs(arrow.to.stripIndex - arrow.from.stripIndex) == 1 && bTo.y > bFrom.bottom {
                        let midY = (syGap + tyGap) / 2
                        pts = [
                            FlowPoint(x: sx, y: bFrom.bottom),
                            FlowPoint(x: sx, y: midY),
                            FlowPoint(x: bTo.midX, y: midY),
                            FlowPoint(x: bTo.midX, y: bTo.y),
                        ]
                        lx = (sx + bTo.midX) / 2
                        ly = midY - 8
                    } else {
                        pts = [
                            FlowPoint(x: sx, y: bFrom.bottom),
                            FlowPoint(x: sx, y: syGap),
                            FlowPoint(x: rx, y: syGap),
                            FlowPoint(x: rx, y: bTo.midY),
                            FlowPoint(x: bTo.right, y: bTo.midY),
                        ]
                        lx = rx + 6
                        ly = (syGap + bTo.midY) / 2
                        anchor = "start"
                    }
                }
            }

            let lineD = roundedLine(pts, trimEnd: true)
            let headD = arrowHead(pts)
            routes.append(ArrowRoute(points: pts, lineD: lineD, headD: headD, label: arrow.label, labelX: lx, labelY: ly, labelAnchor: anchor))
        }
        return routes
    }

    /// Shifts a bottom-edge departure stub off the centered index label when a row has indices.
    private static func clearBottomStubX(box: Box, strip: Strip, cellIndex: Int, measurer: inout WidthCache) -> Double {
        guard let idxSpec = strip.indexSpec else { return box.midX }
        let iw = measurer.width(idxSpec.label(at: cellIndex), size: 12, medium: false)
        let candidate = box.midX + iw / 2 + 5
        if candidate <= box.right - 5 { return candidate }
        let leftCand = box.midX - iw / 2 - 5
        if leftCand >= box.x + 5 { return leftCand }
        return box.right - 4
    }

    private static func roundedLine(_ points: [FlowPoint], trimEnd: Bool) -> String {
        guard points.count >= 2 else { return "" }
        func dist(_ a: FlowPoint, _ b: FlowPoint) -> Double {
            ((b.x - a.x) * (b.x - a.x) + (b.y - a.y) * (b.y - a.y)).squareRoot()
        }
        func toward(_ a: FlowPoint, _ b: FlowPoint, _ d: Double) -> FlowPoint {
            let l = dist(a, b)
            return l > 0 ? FlowPoint(x: a.x + (b.x - a.x) / l * d, y: a.y + (b.y - a.y) / l * d) : a
        }
        var p = points
        if trimEnd {
            let cut = headLen + 1.0
            p[p.count - 1] = toward(p[p.count - 1], p[p.count - 2], cut)
        }
        var d = "M\(FlowScene.n(p[0].x)),\(FlowScene.n(p[0].y))"
        for i in 1..<(p.count - 1) {
            let r = min(6.0, dist(p[i - 1], p[i]) / 2, dist(p[i], p[i + 1]) / 2)
            let a = toward(p[i], p[i - 1], r)
            let b = toward(p[i], p[i + 1], r)
            d += "L\(FlowScene.n(a.x)),\(FlowScene.n(a.y))Q\(FlowScene.n(p[i].x)),\(FlowScene.n(p[i].y)) \(FlowScene.n(b.x)),\(FlowScene.n(b.y))"
        }
        let last = p[p.count - 1]
        return d + "L\(FlowScene.n(last.x)),\(FlowScene.n(last.y))"
    }

    private static func arrowHead(_ points: [FlowPoint]) -> String {
        guard points.count >= 2 else { return "" }
        let q = points[points.count - 1]
        let from = points[points.count - 2]
        let dx = q.x - from.x, dy = q.y - from.y
        let len = max((dx * dx + dy * dy).squareRoot(), 0.001)
        let ux = dx / len, uy = dy / len
        let tip = FlowPoint(x: q.x - ux * 2.0, y: q.y - uy * 2.0)
        let base = FlowPoint(x: tip.x - ux * headLen, y: tip.y - uy * headLen)
        return "M\(FlowScene.n(tip.x)),\(FlowScene.n(tip.y))L\(FlowScene.n(base.x - uy * headHalf)),\(FlowScene.n(base.y + ux * headHalf))L\(FlowScene.n(base.x + uy * headHalf)),\(FlowScene.n(base.y - ux * headHalf))Z"
    }
}
