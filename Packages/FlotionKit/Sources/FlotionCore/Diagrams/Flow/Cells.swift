import CoreText
import Foundation
import Synchronization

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
            "arrows": scene.edges.count,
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
    static let arcBase = 20.0
    static let arcStep = 14.0
    static let laneStep = 14.0
    static let arcLabeledStep = 26.0
    static let portSpacing = 12.0
    static let stubPad = 16.0
    static let segClearGap = 8.0
    static let rowGap = 24.0
    static let colGap = 32.0
    static let matrixRowGap = 0.0
    static let blockGap = 32.0
    static let minProportionalW = 340.0
    static let maxProportionalW = 580.0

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
        // CoreText font lookup dominates cold layout time; cache the three immutable fonts once.
        private static let fonts = Mutex<[Int: CTFont]>([:])
        private var cache: [String: Double] = [:]

        private static func font(size: Double, medium: Bool) -> CTFont {
            let key = Int(size) * 2 + (medium ? 1 : 0)
            return fonts.withLock { table in
                if let hit = table[key] { return hit }
                var f = CTFontCreateUIFontForLanguage(.system, size, nil) ?? CTFontCreateWithName("Helvetica Neue" as CFString, size, nil)
                if medium {
                    let traits = [kCTFontTraitsAttribute: [kCTFontWeightTrait: 0.23]] as CFDictionary
                    f = CTFontCreateWithFontDescriptor(CTFontDescriptorCreateCopyWithAttributes(CTFontCopyFontDescriptor(f), traits), size, nil)
                }
                table[key] = f
                return f
            }
        }

        mutating func width(_ text: String, size: Double, medium: Bool) -> Double {
            if text.isEmpty { return 0 }
            let key = "\(medium ? "m" : "r")\(Int(size)):\(text)"
            if let hit = cache[key] { return hit }
            let font = Self.font(size: size, medium: medium)
            let string = NSAttributedString(string: text, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
            let w = ceil(CTLineGetTypographicBounds(CTLineCreateWithAttributedString(string), nil, nil, nil) * 1.03)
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

    private enum Side: Hashable { case top, bottom, left, right }

    private struct PortKey: Hashable {
        let cell: CellRef
        let side: Side
    }

    private enum ArrowTopology {
        case sameRow(rowPos: Int)
        case sameCol(colPos: Int)
        case adjRowDown(upperPos: Int)
        case adjRowUp(upperPos: Int)
        case nonAdjRow(fromPos: Int, toPos: Int)
        case adjColRight(leftPos: Int)
        case adjColLeft(leftPos: Int)
        case nonAdjCol(fromPos: Int, toPos: Int)
        case rowToCol(rowPos: Int, colPos: Int, enterRight: Bool)
        case colToRow(colPos: Int, rowPos: Int, exitRight: Bool)
    }

    private struct ArrowPlan {
        let topologies: [ArrowTopology]
        let exitSides: [Side]
        let enterSides: [Side]
        let rowPosOfStrip: [Int: Int]
        let colPosOfStrip: [Int: Int]
        let portsOnSide: [PortKey: Int]
        let stripIsMatrixFollower: Set<Int>
        let rowGapExtra: [Int: Double]       // gap below rowPos (for non-last rows)
        let rowGapCrossLanes: [Int: [Int]]   // arrows using horizontal corridor below rowPos
        let rowGapHasLabel: [Int: Bool]
        let topRowLanes: [Int]               // arrows entering rowPos == 0 from top
        let topRowHasLabel: Bool
        let rowColLanes: [Int]               // arrows using horizontal corridor below last row
        let rowColHasLabel: Bool
        let rowColGapNeed: Double
        let rightOuterLanes: [Int]           // arrows using vertical corridor right of all rows
        let colGapExtra: [Int: Double]       // gap right of colPos (for non-last cols)
        let colGapLanes: [Int: [Int]]        // arrows using vertical corridor right of colPos
        let colGapHasLabel: [Int: Bool]
        let leftColLanes: [Int]              // arrows using vertical corridor left of col 0
        let leftColHasLabel: Bool
        let rightColLanes: [Int]             // arrows using vertical corridor right of last col
        let rightColHasLabel: Bool
        let bottomOuterLanes: [Int]          // nonAdjCol arrows using bottom gutter
        let arrowTrack: [Int]
        let maxArcTracks: [Int]
        let sameRowHasLabel: [Int: Bool]
        let sameColHasLabel: [Int: Bool]
    }

    private struct StripPositions {
        let cellBoxes: [[Box]]
        let stripTitlePos: [(x: Double, y: Double, anchor: String)]
        let placedOverflowByRef: [CellRef: PlacedLabel]
        let topRowGutterTop: Double
        let rowGapTops: [Int: Double]      // top Y of corridor below rowPos (after indices/arcs)
        let rowGapBots: [Int: Double]      // bottom Y of corridor below rowPos (before next row's ptrs)
        let rowColGutterTop: Double
        let rowColGutterBot: Double
        let rightOuterStartX: Double
        let leftColGutterRight: Double
        let colGapLefts: [Int: Double]
        let colGapRights: [Int: Double]
        let rightColGutterLeft: Double
        let bottomOuterGutterTop: Double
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
    }

    private static func layout(doc: FlowItemDoc, model: Model) -> FlowScene {
        var measurer = WidthCache()
        let states = doc.states()
        let pointerStates = computePointerStates(model: model, stepCount: states.count)
        let sizes = measureStripSizes(doc: doc, model: model, states: states, pointerStates: pointerStates, measurer: &measurer)
        let plan = planArrowCorridors(model: model, sizes: sizes, measurer: &measurer)
        var positions = placeStrips(model: model, sizes: sizes, plan: plan, measurer: &measurer)
        let arrowRoutes = routeArrows(
            model: model, sizes: sizes, plan: plan, positions: positions,
            doc: doc, states: states, pointerStates: pointerStates,
            measurer: &measurer
        )
        let (marks, slots) = allocateMarks(
            doc: doc, model: model, states: states, sizes: sizes, positions: positions
        )
        var edges: [FlowScene.Edge] = []
        edges.reserveCapacity(arrowRoutes.count)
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
            edges.append(FlowScene.Edge(
                lineHi: route.lineD, lineLo: "", lineBoth: "", lineNone: "",
                headHi: route.headD, headLo: "",
                lx: route.labelX, ly: route.labelY, anchor: route.labelAnchor,
                solid: true, inGroup: false
            ))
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
        let titleWidth = doc.steps.map { measurer.width($0.title, size: 12, medium: true) }.max() ?? 0
        return FlowScene(
            x: bx, y: by, w: bw, h: bh,
            stepped: !doc.steps.isEmpty,
            titleWidth: titleWidth,
            edges: edges,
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

        let stepHasFocus = states.map { $0.items.contains { $0.visible && $0.dim } }
        for (si, strip) in model.strips.enumerated() {
            if let idxSpec = strip.indexSpec {
                for ci in 0..<strip.cells.count {
                    stripMaxIndexW[si] = max(stripMaxIndexW[si], measurer.width(idxSpec.label(at: ci), size: 12, medium: false))
                }
            }
            for (ci, cell) in strip.cells.enumerated() {
                let ref = CellRef(stripIndex: si, cellIndex: ci)
                guard let itemIdx = doc.itemIndex(cell.itemId) else { continue }
                for (stepIdx, state) in states.enumerated() {
                    let st = state.items[itemIdx]
                    if !st.tag.isEmpty { stripHasTag[si] = true }
                    if st.tone != nil { cellEverMarked.insert(ref) }
                    if st.visible && !st.dim && stepHasFocus[stepIdx] {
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

    // Pass 3a: classify arrows, plan corridor lanes, and size cells/gaps before placing boxes.
    private static func planArrowCorridors(
        model: Model,
        sizes: StripSizes,
        measurer: inout WidthCache
    ) -> ArrowPlan {
        var rowPosOfStrip: [Int: Int] = [:]
        for (pos, si) in sizes.rowIndices.enumerated() { rowPosOfStrip[si] = pos }
        var colPosOfStrip: [Int: Int] = [:]
        for (pos, si) in sizes.colIndices.enumerated() { colPosOfStrip[si] = pos }

        var topologies: [ArrowTopology] = []
        var exitSides: [Side] = []
        var enterSides: [Side] = []
        var portsOnSide: [PortKey: Int] = [:]
        var stripIsMatrixFollower = sizes.stripIsMatrixFollower

        var rowGapCrossLanes: [Int: [Int]] = [:]
        var rowGapHasLabel: [Int: Bool] = [:]
        var topRowLanes: [Int] = []
        var topRowHasLabel = false
        var rowColLanes: [Int] = []
        var rowColHasLabel = false
        var rightOuterLanes: [Int] = []
        var colGapLanes: [Int: [Int]] = [:]
        var colGapHasLabel: [Int: Bool] = [:]
        var leftColLanes: [Int] = []
        var leftColHasLabel = false
        var rightColLanes: [Int] = []
        var rightColHasLabel = false
        var bottomOuterLanes: [Int] = []
        var sameRowHasLabel: [Int: Bool] = [:]
        var sameColHasLabel: [Int: Bool] = [:]

        let lastRowPos = sizes.rowIndices.count - 1
        let lastColPos = sizes.colIndices.count - 1

        for (ai, arrow) in model.arrows.enumerated() {
            let sFrom = model.strips[arrow.from.stripIndex]
            let sTo = model.strips[arrow.to.stripIndex]
            let hasLbl = !arrow.label.isEmpty
            let topo: ArrowTopology
            let exitSide: Side
            let enterSide: Side

            if arrow.from.stripIndex == arrow.to.stripIndex {
                if sFrom.kind == .row {
                    let rp = rowPosOfStrip[arrow.from.stripIndex] ?? 0
                    topo = .sameRow(rowPos: rp)
                    exitSide = .bottom; enterSide = .bottom
                    if hasLbl { sameRowHasLabel[arrow.from.stripIndex] = true }
                    if rp < lastRowPos {
                        stripIsMatrixFollower.remove(sizes.rowIndices[rp + 1])
                    }
                } else {
                    let cp = colPosOfStrip[arrow.from.stripIndex] ?? 0
                    topo = .sameCol(colPos: cp)
                    exitSide = .right; enterSide = .right
                    if hasLbl { sameColHasLabel[arrow.from.stripIndex] = true }
                }
            } else if sFrom.kind == .row && sTo.kind == .row {
                let fp = rowPosOfStrip[arrow.from.stripIndex] ?? 0
                let tp = rowPosOfStrip[arrow.to.stripIndex] ?? 0
                if tp == fp + 1 {
                    topo = .adjRowDown(upperPos: fp)
                    exitSide = .bottom; enterSide = .top
                    rowGapCrossLanes[fp, default: []].append(ai)
                    if hasLbl { rowGapHasLabel[fp] = true }
                    stripIsMatrixFollower.remove(sizes.rowIndices[tp])
                } else if fp == tp + 1 {
                    topo = .adjRowUp(upperPos: tp)
                    exitSide = .top; enterSide = .bottom
                    rowGapCrossLanes[tp, default: []].append(ai)
                    if hasLbl { rowGapHasLabel[tp] = true }
                    stripIsMatrixFollower.remove(sizes.rowIndices[fp])
                } else {
                    topo = .nonAdjRow(fromPos: fp, toPos: tp)
                    exitSide = .bottom; enterSide = .top
                    rightOuterLanes.append(ai)
                    if fp < lastRowPos {
                        rowGapCrossLanes[fp, default: []].append(ai)
                        if hasLbl { rowGapHasLabel[fp] = true }
                        stripIsMatrixFollower.remove(sizes.rowIndices[fp + 1])
                    } else {
                        rowColLanes.append(ai)
                        if hasLbl { rowColHasLabel = true }
                    }
                    if tp == 0 {
                        topRowLanes.append(ai)
                        if hasLbl { topRowHasLabel = true }
                    } else {
                        rowGapCrossLanes[tp - 1, default: []].append(ai)
                        if hasLbl { rowGapHasLabel[tp - 1] = true }
                        stripIsMatrixFollower.remove(sizes.rowIndices[tp])
                    }
                }
            } else if sFrom.kind == .column && sTo.kind == .column {
                let fp = colPosOfStrip[arrow.from.stripIndex] ?? 0
                let tp = colPosOfStrip[arrow.to.stripIndex] ?? 0
                if tp == fp + 1 {
                    topo = .adjColRight(leftPos: fp)
                    exitSide = .right; enterSide = .left
                    colGapLanes[fp, default: []].append(ai)
                    if hasLbl { colGapHasLabel[fp] = true }
                } else if fp == tp + 1 {
                    topo = .adjColLeft(leftPos: tp)
                    exitSide = .left; enterSide = .right
                    colGapLanes[tp, default: []].append(ai)
                    if hasLbl { colGapHasLabel[tp] = true }
                } else {
                    topo = .nonAdjCol(fromPos: fp, toPos: tp)
                    exitSide = .right; enterSide = .left
                    bottomOuterLanes.append(ai)
                    if fp < lastColPos {
                        colGapLanes[fp, default: []].append(ai)
                        if hasLbl { colGapHasLabel[fp] = true }
                    } else {
                        rightColLanes.append(ai)
                        if hasLbl { rightColHasLabel = true }
                    }
                    if tp == 0 {
                        leftColLanes.append(ai)
                        if hasLbl { leftColHasLabel = true }
                    } else {
                        colGapLanes[tp - 1, default: []].append(ai)
                        if hasLbl { colGapHasLabel[tp - 1] = true }
                    }
                }
            } else if sFrom.kind == .row && sTo.kind == .column {
                let rp = rowPosOfStrip[arrow.from.stripIndex] ?? 0
                let cp = colPosOfStrip[arrow.to.stripIndex] ?? 0
                let enterRight = sTo.indexSpec != nil && sizes.maxPtrStack[arrow.to.stripIndex] == 0
                topo = .rowToCol(rowPos: rp, colPos: cp, enterRight: enterRight)
                exitSide = .bottom
                enterSide = enterRight ? .right : .left
                rowColLanes.append(ai)
                if hasLbl { rowColHasLabel = true }
                if rp < lastRowPos {
                    rowGapCrossLanes[rp, default: []].append(ai)
                    rightOuterLanes.append(ai)
                    stripIsMatrixFollower.remove(sizes.rowIndices[rp + 1])
                }
                if enterRight {
                    if cp < lastColPos {
                        colGapLanes[cp, default: []].append(ai)
                        if hasLbl { colGapHasLabel[cp] = true }
                    } else {
                        rightColLanes.append(ai)
                        if hasLbl { rightColHasLabel = true }
                    }
                } else {
                    if cp == 0 {
                        leftColLanes.append(ai)
                        if hasLbl { leftColHasLabel = true }
                    } else {
                        colGapLanes[cp - 1, default: []].append(ai)
                        if hasLbl { colGapHasLabel[cp - 1] = true }
                    }
                }
            } else {
                let cp = colPosOfStrip[arrow.from.stripIndex] ?? 0
                let rp = rowPosOfStrip[arrow.to.stripIndex] ?? 0
                let exitRight = sFrom.indexSpec != nil && sizes.maxPtrStack[arrow.from.stripIndex] == 0
                topo = .colToRow(colPos: cp, rowPos: rp, exitRight: exitRight)
                exitSide = exitRight ? .right : .left
                enterSide = .bottom
                rowColLanes.append(ai)
                if hasLbl { rowColHasLabel = true }
                if rp < lastRowPos {
                    rowGapCrossLanes[rp, default: []].append(ai)
                    rightOuterLanes.append(ai)
                    stripIsMatrixFollower.remove(sizes.rowIndices[rp + 1])
                }
                if exitRight {
                    if cp < lastColPos {
                        colGapLanes[cp, default: []].append(ai)
                        if hasLbl { colGapHasLabel[cp] = true }
                    } else {
                        rightColLanes.append(ai)
                        if hasLbl { rightColHasLabel = true }
                    }
                } else {
                    if cp == 0 {
                        leftColLanes.append(ai)
                        if hasLbl { leftColHasLabel = true }
                    } else {
                        colGapLanes[cp - 1, default: []].append(ai)
                        if hasLbl { colGapHasLabel[cp - 1] = true }
                    }
                }
            }

            topologies.append(topo)
            exitSides.append(exitSide)
            enterSides.append(enterSide)
            portsOnSide[PortKey(cell: arrow.from, side: exitSide), default: 0] += 1
            portsOnSide[PortKey(cell: arrow.to, side: enterSide), default: 0] += 1
        }

        // Compute horizontal gap sizes below each non-last row, and between rows and columns.
        var rowGapExtra: [Int: Double] = [:]
        for rp in 0..<max(0, lastRowPos) {
            let count = rowGapCrossLanes[rp]?.count ?? 0
            if count > 0 {
                let labeled = rowGapHasLabel[rp] ?? false
                let step = labeled ? arcLabeledStep : laneStep
                let labelRoom = labeled ? 14.0 : 0.0
                rowGapExtra[rp] = max(0, (2 * stubPad + Double(count - 1) * step + labelRoom) - rowGap)
            }
        }
        let rowColCount = rowColLanes.count
        let rowColGapNeed: Double
        if rowColCount > 0 {
            let step = rowColHasLabel ? arcLabeledStep : laneStep
            let labelRoom = rowColHasLabel ? 14.0 : 0.0
            rowColGapNeed = 2 * stubPad + Double(rowColCount - 1) * step + labelRoom
        } else {
            rowColGapNeed = 0
        }

        // Compute vertical gap sizes between consecutive columns.
        var colGapExtra: [Int: Double] = [:]
        for cp in 0..<max(0, lastColPos) {
            let count = colGapLanes[cp]?.count ?? 0
            if count > 0 {
                let labeled = colGapHasLabel[cp] ?? false
                let step = labeled ? 20.0 : laneStep
                let maxLblW = labeled ? (colGapLanes[cp]!.map { measurer.width(model.arrows[$0].label, size: 12, medium: false) }.max() ?? 0) : 0
                let need = max(2 * stubPad + Double(count - 1) * step, maxLblW + 2 * stubPad)
                colGapExtra[cp] = max(0, need - colGap)
            }
        }

        return ArrowPlan(
            topologies: topologies,
            exitSides: exitSides,
            enterSides: enterSides,
            rowPosOfStrip: rowPosOfStrip,
            colPosOfStrip: colPosOfStrip,
            portsOnSide: portsOnSide,
            stripIsMatrixFollower: stripIsMatrixFollower,
            rowGapExtra: rowGapExtra,
            rowGapCrossLanes: rowGapCrossLanes,
            rowGapHasLabel: rowGapHasLabel,
            topRowLanes: topRowLanes,
            topRowHasLabel: topRowHasLabel,
            rowColLanes: rowColLanes,
            rowColHasLabel: rowColHasLabel,
            rowColGapNeed: rowColGapNeed,
            rightOuterLanes: rightOuterLanes,
            colGapExtra: colGapExtra,
            colGapLanes: colGapLanes,
            colGapHasLabel: colGapHasLabel,
            leftColLanes: leftColLanes,
            leftColHasLabel: leftColHasLabel,
            rightColLanes: rightColLanes,
            rightColHasLabel: rightColHasLabel,
            bottomOuterLanes: bottomOuterLanes,
            arrowTrack: sizes.arrowTrack,
            maxArcTracks: sizes.maxArcTracks,
            sameRowHasLabel: sameRowHasLabel,
            sameColHasLabel: sameColHasLabel
        )
    }

    // Pass 3b: compute final cell boxes, strip title anchors, corridor bounds, and base bounds.
    private static func placeStrips(
        model: Model,
        sizes: StripSizes,
        plan: ArrowPlan,
        measurer: inout WidthCache
    ) -> StripPositions {
        var cellBoxes: [[Box]] = Array(repeating: [], count: model.strips.count)
        var stripTitlePos: [(x: Double, y: Double, anchor: String)] = Array(repeating: (0, 0, "end"), count: model.strips.count)

        // Compute minimum row cell width and column cell height to hold all ports cleanly.
        var minPortCellW: [Int: Double] = [:]
        var minPortCellH: [Int: Double] = [:]
        for (key, count) in plan.portsOnSide where count > 1 {
            let si = key.cell.stripIndex
            let strip = model.strips[si]
            if strip.kind == .row && !strip.isProportional {
                let idxClear = (key.side == .bottom && strip.indexSpec != nil) ? (sizes.stripMaxIndexW[si] + 6) : 0
                let need = idxClear + Double(count - 1) * portSpacing + 14
                minPortCellW[si] = max(minPortCellW[si] ?? 0, need)
            } else if strip.kind == .column && !strip.isProportional {
                let need = Double(count - 1) * portSpacing + 12
                minPortCellH[si] = max(minPortCellH[si] ?? 0, need)
            }
        }

        // Top gutter above row 0 when non-adjacent row arrows enter row 0's top.
        let topGutterNeed: Double
        if !plan.topRowLanes.isEmpty {
            let step = plan.topRowHasLabel ? arcLabeledStep : laneStep
            topGutterNeed = 2 * stubPad + Double(plan.topRowLanes.count - 1) * step + (plan.topRowHasLabel ? 14 : 0)
        } else {
            topGutterNeed = 0
        }
        let topRowGutterTop = 0.0
        var cursorY = topGutterNeed
        var rowGapTops: [Int: Double] = [:]
        var rowGapBots: [Int: Double] = [:]

        for (idxPos, si) in sizes.rowIndices.enumerated() {
            let strip = model.strips[si]
            if idxPos > 0 {
                let prevPos = idxPos - 1
                if plan.stripIsMatrixFollower.contains(si) {
                    cursorY += matrixRowGap
                } else {
                    rowGapTops[prevPos] = cursorY
                    cursorY += rowGap + (plan.rowGapExtra[prevPos] ?? 0)
                    rowGapBots[prevPos] = cursorY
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
                let cw = max(sizes.rowCellW[si] ?? minRowCellW, minPortCellW[si] ?? 0)
                for ci in strip.cells.indices {
                    boxes.append(Box(x: Double(ci) * cw, y: cursorY, w: cw, h: h))
                }
            }
            cellBoxes[si] = boxes
            stripTitlePos[si] = (-stripTitleGap, cursorY + h / 2, "end")

            let idxNeed = strip.indexSpec != nil ? (indexH + indexGap) : 0
            let arcTracks = plan.maxArcTracks[si]
            let arcStepNow = (plan.sameRowHasLabel[si] ?? false) ? arcLabeledStep : arcStep
            let arcNeed = arcTracks > 0 ? (arcBase + Double(arcTracks - 1) * arcStepNow + ((plan.sameRowHasLabel[si] ?? false) ? 20 : 12)) : 0
            let ovBot = sizes.propRowOverflowBottom[si] ?? 0
            cursorY += h + idxNeed + max(arcNeed, ovBot)
        }

        let rowColGutterTop = cursorY
        let rowColGutterBot = cursorY + plan.rowColGapNeed
        let colsTopY = sizes.rowIndices.isEmpty ? 0.0 : (rowColGutterBot + (plan.rowColGapNeed > 0 ? 10 : blockGap))

        var colCursorX = 0.0
        if !plan.leftColLanes.isEmpty {
            let step = plan.leftColHasLabel ? 20.0 : laneStep
            colCursorX += 2 * stubPad + Double(plan.leftColLanes.count - 1) * step
        }
        let leftColGutterRight = colCursorX
        var colGapLefts: [Int: Double] = [:]
        var colGapRights: [Int: Double] = [:]
        var maxColBottom = colsTopY

        for (pos, si) in sizes.colIndices.enumerated() {
            let strip = model.strips[si]
            let idxLeftW = strip.indexSpec != nil ? (sizes.stripMaxIndexW[si] + 10) : 0
            if pos > 0 {
                let prevPos = pos - 1
                colGapLefts[prevPos] = colCursorX
                colCursorX += colGap + (plan.colGapExtra[prevPos] ?? 0)
                colGapRights[prevPos] = colCursorX
            }
            colCursorX += idxLeftW

            let h = strip.isProportional ? colCellSizedH : max(sizes.stripHasTag[si] ? colCellTaggedH : colCellH, minPortCellH[si] ?? 0)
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
            if let lastB = boxes.last { maxColBottom = max(maxColBottom, lastB.bottom) }

            let ptrRightW = sizes.maxPtrStack[si] > 0 ? (ptrArrowLen + sizes.maxPtrLabelW[si] + 14) : 0
            let arcTracks = plan.maxArcTracks[si]
            let arcStepNow = (plan.sameColHasLabel[si] ?? false) ? 20.0 : arcStep
            let arcRightW = arcTracks > 0 ? (arcBase + Double(arcTracks - 1) * arcStepNow + 34) : 0
            colCursorX += w + max(ptrRightW, arcRightW)
        }
        let rightColGutterLeft = colCursorX

        // Compute right outer gutter X (clear of all rows and columns).
        var rightEdge = 0.0
        for (si, boxes) in cellBoxes.enumerated() {
            if model.strips[si].kind == .row {
                rightEdge = max(rightEdge, boxes.last?.right ?? 0)
            } else {
                let ptrW = sizes.maxPtrStack[si] > 0 ? (ptrArrowLen + sizes.maxPtrLabelW[si] + 14) : 0
                let arcTracks = plan.maxArcTracks[si]
                let arcW = arcTracks > 0 ? (arcBase + Double(arcTracks - 1) * 20.0 + 34) : 0
                rightEdge = max(rightEdge, (boxes.first?.right ?? 0) + max(ptrW, arcW))
            }
        }
        let rightOuterStartX = rightEdge + stubPad
        let bottomOuterGutterTop = maxColBottom + stubPad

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
            topRowGutterTop: topRowGutterTop,
            rowGapTops: rowGapTops, rowGapBots: rowGapBots,
            rowColGutterTop: rowColGutterTop, rowColGutterBot: rowColGutterBot,
            rightOuterStartX: rightOuterStartX,
            leftColGutterRight: leftColGutterRight,
            colGapLefts: colGapLefts, colGapRights: colGapRights,
            rightColGutterLeft: rightColGutterLeft,
            bottomOuterGutterTop: bottomOuterGutterTop,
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

        return (marks, slots)
    }

    // Pass 5: build full MarkState and EdgeState arrays for every step and expand bounds for pointers.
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

            var edgeStates: [FlowScene.EdgeState] = []
            edgeStates.reserveCapacity(model.arrows.count)
            for (ai, arrow) in model.arrows.enumerated() {
                let fromItem = doc.itemIndex(model.strips[arrow.from.stripIndex].cells[arrow.from.cellIndex].itemId)
                let toItem = doc.itemIndex(model.strips[arrow.to.stripIndex].cells[arrow.to.cellIndex].itemId)
                let fromOn = fromItem.map { state.items[$0].visible } ?? false
                let toOn = toItem.map { state.items[$0].visible } ?? false
                let on = arrow.enter <= stepIdx && fromOn && toOn
                let dim = anyFocus && ((fromItem.map { state.items[$0].dim } ?? true) && (toItem.map { state.items[$0].dim } ?? true))
                let route = arrowRoutes[ai]
                edgeStates.append(FlowScene.EdgeState(on: on, dim: dim, live: false, label: route.label, heads: "hi"))
            }

            steps.append(FlowScene.Step(
                title: stepIdx < doc.steps.count ? doc.steps[stepIdx].title : "",
                caption: stepIdx < doc.steps.count ? doc.steps[stepIdx].caption : "",
                edges: edgeStates,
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
        var points: [FlowPoint]
        let lineD: String
        let headD: String
        let label: String
        let labelX: Double
        let labelY: Double
        let labelAnchor: String
    }

    private struct Seg {
        let x1, y1, x2, y2: Double
        var isH: Bool { abs(y1 - y2) < 0.25 && abs(x1 - x2) > 0.25 }
        var isV: Bool { abs(x1 - x2) < 0.25 && abs(y1 - y2) > 0.25 }
        var minX: Double { min(x1, x2) }
        var maxX: Double { max(x1, x2) }
        var minY: Double { min(y1, y2) }
        var maxY: Double { max(y1, y2) }
    }

    /// Computes clean orthogonal routes with separate ports, unique lanes, crossing-minimizing order,
    /// FlowMetrics arrowheads, and unambiguous label placement.
    private static func routeArrows(
        model: Model,
        sizes: StripSizes,
        plan: ArrowPlan,
        positions: StripPositions,
        doc: FlowItemDoc,
        states: [FlowItemState],
        pointerStates: PointerStates,
        measurer: inout WidthCache
    ) -> [ArrowRoute] {
        let count = model.arrows.count
        guard count > 0 else { return [] }

        // 1. Order cross-strip lanes in each corridor to reduce crossings.
        let orderedTopRow = orderCorridor(plan.topRowLanes, model: model, cellBoxes: positions.cellBoxes, horizontal: true)
        var orderedRowGap: [Int: [Int]] = [:]
        for (rp, list) in plan.rowGapCrossLanes {
            orderedRowGap[rp] = orderCorridor(list, model: model, cellBoxes: positions.cellBoxes, horizontal: true)
        }
        let orderedRowCol = orderCorridor(plan.rowColLanes, model: model, cellBoxes: positions.cellBoxes, horizontal: true)
        let orderedRightOuter = orderVerticalCorridor(plan.rightOuterLanes, model: model, cellBoxes: positions.cellBoxes)
        var orderedColGap: [Int: [Int]] = [:]
        for (cp, list) in plan.colGapLanes {
            orderedColGap[cp] = orderVerticalCorridor(list, model: model, cellBoxes: positions.cellBoxes)
        }
        let orderedLeftCol = orderVerticalCorridor(plan.leftColLanes, model: model, cellBoxes: positions.cellBoxes)
        let orderedRightCol = orderVerticalCorridor(plan.rightColLanes, model: model, cellBoxes: positions.cellBoxes)
        let orderedBottomOuter = orderCorridor(plan.bottomOuterLanes, model: model, cellBoxes: positions.cellBoxes, horizontal: true)

        func laneYMap(_ list: [Int], top: Double, labeled: Bool) -> [Int: Double] {
            let step = labeled ? arcLabeledStep : laneStep
            var m: [Int: Double] = [:]
            for (rank, ai) in list.enumerated() {
                m[ai] = top + stubPad + Double(rank) * step
            }
            return m
        }
        func laneXMap(_ list: [Int], left: Double, labeled: Bool) -> [Int: Double] {
            let step = labeled ? 20.0 : laneStep
            var m: [Int: Double] = [:]
            for (rank, ai) in list.enumerated() {
                m[ai] = left + stubPad + Double(rank) * step
            }
            return m
        }

        let topRowY = laneYMap(orderedTopRow, top: positions.topRowGutterTop, labeled: plan.topRowHasLabel)
        var rowGapY: [Int: [Int: Double]] = [:]
        for (rp, list) in orderedRowGap {
            let top = positions.rowGapTops[rp] ?? 0
            rowGapY[rp] = laneYMap(list, top: top, labeled: plan.rowGapHasLabel[rp] ?? false)
        }
        let rowColY = laneYMap(orderedRowCol, top: positions.rowColGutterTop, labeled: plan.rowColHasLabel)
        var rightOuterX: [Int: Double] = [:]
        for (rank, ai) in orderedRightOuter.enumerated() {
            rightOuterX[ai] = positions.rightOuterStartX + Double(rank) * laneStep
        }
        var colGapX: [Int: [Int: Double]] = [:]
        for (cp, list) in orderedColGap {
            let left = positions.colGapLefts[cp] ?? 0
            colGapX[cp] = laneXMap(list, left: left, labeled: plan.colGapHasLabel[cp] ?? false)
        }
        var leftColX: [Int: Double] = [:]
        do {
            let step = plan.leftColHasLabel ? 20.0 : laneStep
            for (rank, ai) in orderedLeftCol.enumerated() {
                leftColX[ai] = positions.leftColGutterRight - stubPad - Double(rank) * step
            }
        }
        let rightColX = laneXMap(orderedRightCol, left: positions.rightColGutterLeft, labeled: plan.rightColHasLabel)
        var bottomOuterY: [Int: Double] = [:]
        for (rank, ai) in orderedBottomOuter.enumerated() {
            bottomOuterY[ai] = positions.bottomOuterGutterTop + Double(rank) * laneStep
        }

        // Helper: rough lane depth for crossing-aware port sorting on a cell edge.
        func approxDepth(_ ai: Int) -> Double {
            switch plan.topologies[ai] {
            case .sameRow: return Double(plan.arrowTrack[ai])
            case .sameCol: return Double(plan.arrowTrack[ai])
            case .adjRowDown(let u), .adjRowUp(let u): return rowGapY[u]?[ai] ?? 0
            case .adjColRight(let l), .adjColLeft(let l): return colGapX[l]?[ai] ?? 0
            case .nonAdjRow(let fp, _): return (rowGapY[fp]?[ai] ?? rowColY[ai] ?? 0)
            case .nonAdjCol(let fp, _): return (colGapX[fp]?[ai] ?? rightColX[ai] ?? 0)
            case .rowToCol: return rowColY[ai] ?? 0
            case .colToRow: return rowColY[ai] ?? 0
            }
        }

        // 2. Assign unique ports on every (cell, side), keeping in and out separate.
        struct PortReq { let arrowIndex: Int; let isOut: Bool; let otherCoord: Double; let depth: Double }
        var requests: [PortKey: [PortReq]] = [:]
        for (ai, arrow) in model.arrows.enumerated() {
            let bFrom = positions.cellBoxes[arrow.from.stripIndex][arrow.from.cellIndex]
            let bTo = positions.cellBoxes[arrow.to.stripIndex][arrow.to.cellIndex]
            let exS = plan.exitSides[ai]
            let enS = plan.enterSides[ai]
            let d = approxDepth(ai)
            let fromOther = (exS == .top || exS == .bottom) ? bTo.midX : bTo.midY
            let toOther = (enS == .top || enS == .bottom) ? bFrom.midX : bFrom.midY
            requests[PortKey(cell: arrow.from, side: exS), default: []].append(PortReq(arrowIndex: ai, isOut: true, otherCoord: fromOther, depth: d))
            requests[PortKey(cell: arrow.to, side: enS), default: []].append(PortReq(arrowIndex: ai, isOut: false, otherCoord: toOther, depth: d))
        }

        var startPts = Array(repeating: FlowPoint(x: 0, y: 0), count: count)
        var endPts = Array(repeating: FlowPoint(x: 0, y: 0), count: count)

        for (key, reqs) in requests {
            let strip = model.strips[key.cell.stripIndex]
            let box = positions.cellBoxes[key.cell.stripIndex][key.cell.cellIndex]
            let isHorizEdge = (key.side == .top || key.side == .bottom)
            let mid = isHorizEdge ? box.midX : box.midY
            let sorted = reqs.sorted { a, b in
                let da = a.otherCoord - mid
                let db = b.otherCoord - mid
                let sa = abs(da) < 0.5 ? 0 : (da < 0 ? -1 : 1)
                let sb = abs(db) < 0.5 ? 0 : (db < 0 ? -1 : 1)
                if sa != sb { return sa < sb }
                if sa == -1 { return a.depth != b.depth ? a.depth < b.depth : a.arrowIndex < b.arrowIndex }
                if sa == 1 { return a.depth != b.depth ? a.depth > b.depth : a.arrowIndex < b.arrowIndex }
                if a.arrowIndex == b.arrowIndex { return a.isOut && !b.isOut }
                return a.arrowIndex < b.arrowIndex
            }

            let coords: [Double]
            if isHorizEdge {
                let pad = min(6.0, box.w * 0.15)
                let lo = box.x + pad
                let hi = box.right - pad
                if key.side == .bottom, let idxSpec = strip.indexSpec {
                    let iw = measurer.width(idxSpec.label(at: key.cell.cellIndex), size: 12, medium: false)
                    let idxL = box.midX - iw / 2 - 3
                    let idxR = box.midX + iw / 2 + 3
                    if sorted.count == 1 {
                        if idxR + 3 <= hi { coords = [min(hi, idxR + 3)] }
                        else if idxL - 3 >= lo { coords = [max(lo, idxL - 3)] }
                        else { coords = [box.midX] }
                    } else {
                        let leftCount = sorted.count / 2
                        let rightCount = sorted.count - leftCount
                        let leftCoords = distribute(lo: lo, hi: max(lo, idxL - 2), n: leftCount)
                        let rightCoords = distribute(lo: min(hi, idxR + 2), hi: hi, n: rightCount)
                        coords = leftCoords + rightCoords
                    }
                } else {
                    coords = distribute(lo: lo, hi: hi, n: sorted.count)
                }
            } else {
                let pad = min(5.0, box.h * 0.15)
                coords = distribute(lo: box.y + pad, hi: box.bottom - pad, n: sorted.count)
            }

            for (i, req) in sorted.enumerated() {
                let p: FlowPoint
                switch key.side {
                case .top: p = FlowPoint(x: coords[i], y: box.y)
                case .bottom: p = FlowPoint(x: coords[i], y: box.bottom)
                case .left: p = FlowPoint(x: box.x, y: coords[i])
                case .right: p = FlowPoint(x: box.right, y: coords[i])
                }
                if req.isOut { startPts[req.arrowIndex] = p } else { endPts[req.arrowIndex] = p }
            }
        }

        // 3. Build orthogonal polylines from allocated ports and corridor lanes.
        var polylines: [[FlowPoint]] = Array(repeating: [], count: count)
        let lastRowPos = sizes.rowIndices.count - 1
        let lastColPos = sizes.colIndices.count - 1

        for (ai, arrow) in model.arrows.enumerated() {
            let sFrom = model.strips[arrow.from.stripIndex]
            let sp = startPts[ai]
            let ep = endPts[ai]
            let track = plan.arrowTrack[ai]
            var pts: [FlowPoint]

            switch plan.topologies[ai] {
            case .sameRow:
                let idxOff = sFrom.indexSpec != nil ? (indexH + indexGap) : 0
                let stepNow = (plan.sameRowHasLabel[arrow.from.stripIndex] ?? false) ? arcLabeledStep : arcStep
                let arcY = sp.y + idxOff + arcBase + Double(track) * stepNow
                pts = [sp, FlowPoint(x: sp.x, y: arcY), FlowPoint(x: ep.x, y: arcY), ep]

            case .sameCol:
                let ptrOff = sizes.maxPtrStack[arrow.from.stripIndex] > 0 ? (ptrArrowLen + sizes.maxPtrLabelW[arrow.from.stripIndex] + 14) : 0
                let stepNow = (plan.sameColHasLabel[arrow.from.stripIndex] ?? false) ? 20.0 : arcStep
                let arcX = sp.x + ptrOff + arcBase + Double(track) * stepNow
                pts = [sp, FlowPoint(x: arcX, y: sp.y), FlowPoint(x: arcX, y: ep.y), ep]

            case .adjRowDown(let u), .adjRowUp(let u):
                let ly = rowGapY[u]?[ai] ?? ((sp.y + ep.y) / 2)
                pts = [sp, FlowPoint(x: sp.x, y: ly), FlowPoint(x: ep.x, y: ly), ep]

            case .nonAdjRow(let fp, let tp):
                let sy = fp < lastRowPos ? (rowGapY[fp]?[ai] ?? sp.y + stubPad) : (rowColY[ai] ?? sp.y + stubPad)
                let rx = rightOuterX[ai] ?? (positions.rightOuterStartX)
                let ty = tp == 0 ? (topRowY[ai] ?? ep.y - stubPad) : (rowGapY[tp - 1]?[ai] ?? ep.y - stubPad)
                pts = [
                    sp,
                    FlowPoint(x: sp.x, y: sy),
                    FlowPoint(x: rx, y: sy),
                    FlowPoint(x: rx, y: ty),
                    FlowPoint(x: ep.x, y: ty),
                    ep,
                ]

            case .adjColRight(let l), .adjColLeft(let l):
                let lx = colGapX[l]?[ai] ?? ((sp.x + ep.x) / 2)
                pts = [sp, FlowPoint(x: lx, y: sp.y), FlowPoint(x: lx, y: ep.y), ep]

            case .nonAdjCol(let fp, let tp):
                let sx = fp < lastColPos ? (colGapX[fp]?[ai] ?? sp.x + stubPad) : (rightColX[ai] ?? sp.x + stubPad)
                let by = bottomOuterY[ai] ?? positions.bottomOuterGutterTop
                let tx = tp == 0 ? (leftColX[ai] ?? ep.x - stubPad) : (colGapX[tp - 1]?[ai] ?? ep.x - stubPad)
                pts = [
                    sp,
                    FlowPoint(x: sx, y: sp.y),
                    FlowPoint(x: sx, y: by),
                    FlowPoint(x: tx, y: by),
                    FlowPoint(x: tx, y: ep.y),
                    ep,
                ]

            case .rowToCol(let rp, let cp, let enterRight):
                let gy = rowColY[ai] ?? positions.rowColGutterTop + stubPad
                let ex: Double
                if enterRight {
                    ex = cp < lastColPos ? (colGapX[cp]?[ai] ?? ep.x + stubPad) : (rightColX[ai] ?? ep.x + stubPad)
                } else {
                    ex = cp == 0 ? (leftColX[ai] ?? ep.x - stubPad) : (colGapX[cp - 1]?[ai] ?? ep.x - stubPad)
                }
                if rp < lastRowPos {
                    let sy = rowGapY[rp]?[ai] ?? sp.y + stubPad
                    let rx = rightOuterX[ai] ?? positions.rightOuterStartX
                    pts = [
                        sp,
                        FlowPoint(x: sp.x, y: sy),
                        FlowPoint(x: rx, y: sy),
                        FlowPoint(x: rx, y: gy),
                        FlowPoint(x: ex, y: gy),
                        FlowPoint(x: ex, y: ep.y),
                        ep,
                    ]
                } else {
                    pts = [
                        sp,
                        FlowPoint(x: sp.x, y: gy),
                        FlowPoint(x: ex, y: gy),
                        FlowPoint(x: ex, y: ep.y),
                        ep,
                    ]
                }

            case .colToRow(let cp, let rp, let exitRight):
                let gy = rowColY[ai] ?? positions.rowColGutterTop + stubPad
                let ex: Double
                if exitRight {
                    ex = cp < lastColPos ? (colGapX[cp]?[ai] ?? sp.x + stubPad) : (rightColX[ai] ?? sp.x + stubPad)
                } else {
                    ex = cp == 0 ? (leftColX[ai] ?? sp.x - stubPad) : (colGapX[cp - 1]?[ai] ?? sp.x - stubPad)
                }
                if rp < lastRowPos {
                    let rx = rightOuterX[ai] ?? positions.rightOuterStartX
                    let ty = rowGapY[rp]?[ai] ?? ep.y + stubPad
                    pts = [
                        sp,
                        FlowPoint(x: ex, y: sp.y),
                        FlowPoint(x: ex, y: gy),
                        FlowPoint(x: rx, y: gy),
                        FlowPoint(x: rx, y: ty),
                        FlowPoint(x: ep.x, y: ty),
                        ep,
                    ]
                } else {
                    pts = [
                        sp,
                        FlowPoint(x: ex, y: sp.y),
                        FlowPoint(x: ex, y: gy),
                        FlowPoint(x: ep.x, y: gy),
                        ep,
                    ]
                }
            }
            polylines[ai] = simplifyOrthogonal(pts)
        }

        // 4. Separate any remaining collinear overlapping stubs between different arrows
        //    (e.g. colcol.flow where Page 3 and Frame 3 share the same midY).
        separateOverlappingStubs(polylines: &polylines, model: model, cellBoxes: positions.cellBoxes)

        // 5. Place arrow labels directly beside their own line, clear of cells/lines/heads/text,
        //    and nearer to their own arrow than to any other.
        let labels = placeArrowLabels(
            model: model, polylines: polylines, positions: positions,
            doc: doc, states: states, pointerStates: pointerStates,
            measurer: &measurer
        )

        // 6. Emit final paths using FlowScene.line and FlowScene.head (standard FlowMetrics size).
        var routes: [ArrowRoute] = []
        routes.reserveCapacity(count)
        for ai in 0..<count {
            let pts = polylines[ai]
            let lineD = FlowScene.line(pts, trimStart: false, trimEnd: true)
            let headD = FlowScene.head(pts, atEnd: true)
            let lbl = labels[ai]
            routes.append(ArrowRoute(
                points: pts, lineD: lineD, headD: headD,
                label: model.arrows[ai].label,
                labelX: lbl.x, labelY: lbl.y, labelAnchor: lbl.anchor
            ))
        }
        return routes
    }

    private static func distribute(lo: Double, hi: Double, n: Int) -> [Double] {
        guard n > 0 else { return [] }
        if n == 1 || hi <= lo + 0.01 { return [(lo + hi) / 2] }
        let step = (hi - lo) / Double(n - 1)
        return (0..<n).map { lo + Double($0) * step }
    }

    private static func simplifyOrthogonal(_ pts: [FlowPoint]) -> [FlowPoint] {
        guard pts.count > 2 else { return pts }
        var out: [FlowPoint] = [pts[0]]
        for i in 1..<pts.count {
            let p = pts[i]
            let last = out[out.count - 1]
            if abs(p.x - last.x) < 0.05 && abs(p.y - last.y) < 0.05 { continue }
            if out.count >= 2 {
                let prev = out[out.count - 2]
                let sameX = abs(prev.x - last.x) < 0.05 && abs(last.x - p.x) < 0.05
                let sameY = abs(prev.y - last.y) < 0.05 && abs(last.y - p.y) < 0.05
                if sameX || sameY {
                    out[out.count - 1] = p
                    continue
                }
            }
            out.append(p)
        }
        return out
    }

    /// Orders arrows in a horizontal corridor to minimize crossings using span sort + adjacent swaps.
    private static func orderCorridor(_ indices: [Int], model: Model, cellBoxes: [[Box]], horizontal: Bool) -> [Int] {
        guard indices.count > 1 else { return indices }
        var order = indices.sorted { a, b in
            let ba1 = cellBoxes[model.arrows[a].from.stripIndex][model.arrows[a].from.cellIndex]
            let ba2 = cellBoxes[model.arrows[a].to.stripIndex][model.arrows[a].to.cellIndex]
            let bb1 = cellBoxes[model.arrows[b].from.stripIndex][model.arrows[b].from.cellIndex]
            let bb2 = cellBoxes[model.arrows[b].to.stripIndex][model.arrows[b].to.cellIndex]
            let sa = horizontal ? abs(ba2.midX - ba1.midX) : abs(ba2.midY - ba1.midY)
            let sb = horizontal ? abs(bb2.midX - bb1.midX) : abs(bb2.midY - bb1.midY)
            if abs(sa - sb) > 0.5 { return sa < sb }
            return a < b
        }
        // 2 passes of adjacent swaps to cut crossings further.
        func pairCost(_ a: Int, _ b: Int) -> Int {
            let ax1 = cellBoxes[model.arrows[a].from.stripIndex][model.arrows[a].from.cellIndex].midX
            let ax2 = cellBoxes[model.arrows[a].to.stripIndex][model.arrows[a].to.cellIndex].midX
            let bx1 = cellBoxes[model.arrows[b].from.stripIndex][model.arrows[b].from.cellIndex].midX
            let bx2 = cellBoxes[model.arrows[b].to.stripIndex][model.arrows[b].to.cellIndex].midX
            let alo = min(ax1, ax2), ahi = max(ax1, ax2)
            var cross = 0
            if bx1 > alo && bx1 < ahi { cross += 1 }
            if bx2 > alo && bx2 < ahi { cross += 1 }
            return cross
        }
        for _ in 0..<2 {
            for i in 0..<(order.count - 1) {
                if pairCost(order[i + 1], order[i]) < pairCost(order[i], order[i + 1]) {
                    order.swapAt(i, i + 1)
                }
            }
        }
        return order
    }

    /// Orders arrows in a vertical corridor (such as between two columns) to keep crossings low.
    private static func orderVerticalCorridor(_ indices: [Int], model: Model, cellBoxes: [[Box]]) -> [Int] {
        guard indices.count > 1 else { return indices }
        func yPair(_ ai: Int) -> (Double, Double) {
            let a = model.arrows[ai]
            return (cellBoxes[a.from.stripIndex][a.from.cellIndex].midY,
                    cellBoxes[a.to.stripIndex][a.to.cellIndex].midY)
        }
        var order = indices.sorted { a, b in
            let (af, at) = yPair(a), (bf, bt) = yPair(b)
            let adir = at >= af ? 1 : -1
            let bdir = bt >= bf ? 1 : -1
            if adir != bdir { return adir < bdir }
            if adir > 0 { return af != bf ? af > bf : at < bt }
            return af != bf ? af < bf : at > bt
        }
        func crossings(_ ord: [Int]) -> Int {
            var c = 0
            for i in ord.indices {
                let (yf1, yt1) = yPair(ord[i])
                let lo1 = min(yf1, yt1), hi1 = max(yf1, yt1)
                for j in (i + 1)..<ord.count {
                    let (yf2, yt2) = yPair(ord[j])
                    let lo2 = min(yf2, yt2), hi2 = max(yf2, yt2)
                    // ord[i] is left of ord[j]: ord[i]'s target horizontal crosses ord[j]'s vertical if yt1 in (lo2, hi2);
                    // ord[j]'s source horizontal crosses ord[i]'s vertical if yf2 in (lo1, hi1).
                    if yt1 > lo2 && yt1 < hi2 { c += 1 }
                    if yf2 > lo1 && yf2 < hi1 { c += 1 }
                }
            }
            return c
        }
        var best = crossings(order)
        for _ in 0..<2 {
            var improved = false
            for i in 0..<(order.count - 1) {
                order.swapAt(i, i + 1)
                let cur = crossings(order)
                if cur < best { best = cur; improved = true }
                else { order.swapAt(i, i + 1) }
            }
            if !improved { break }
        }
        return order
    }

    /// Nudges endpoint stubs within their cell edges if two different arrows share a collinear Y (or X).
    private static func separateOverlappingStubs(polylines: inout [[FlowPoint]], model: Model, cellBoxes: [[Box]]) {
        guard polylines.count > 1 else { return }
        struct StubRef { let arrow: Int; let isStart: Bool; let minC: Double; let maxC: Double; let pos: Double; let lo: Double; let hi: Double }

        for _ in 0..<4 {
            var changed = false
            // Horizontal end-stubs (at index 0->1 and last-1->last).
            var hStubs: [StubRef] = []
            var vStubs: [StubRef] = []
            for ai in polylines.indices {
                let pts = polylines[ai]
                guard pts.count >= 3 else { continue }
                let bf = cellBoxes[model.arrows[ai].from.stripIndex][model.arrows[ai].from.cellIndex]
                let bt = cellBoxes[model.arrows[ai].to.stripIndex][model.arrows[ai].to.cellIndex]
                let s0 = pts[0], s1 = pts[1]
                if abs(s0.y - s1.y) < 0.25 {
                    hStubs.append(StubRef(arrow: ai, isStart: true, minC: min(s0.x, s1.x), maxC: max(s0.x, s1.x), pos: s0.y, lo: bf.y + 4, hi: bf.bottom - 4))
                } else if abs(s0.x - s1.x) < 0.25 {
                    vStubs.append(StubRef(arrow: ai, isStart: true, minC: min(s0.y, s1.y), maxC: max(s0.y, s1.y), pos: s0.x, lo: bf.x + 4, hi: bf.right - 4))
                }
                let e0 = pts[pts.count - 2], e1 = pts[pts.count - 1]
                if abs(e0.y - e1.y) < 0.25 {
                    hStubs.append(StubRef(arrow: ai, isStart: false, minC: min(e0.x, e1.x), maxC: max(e0.x, e1.x), pos: e1.y, lo: bt.y + 4, hi: bt.bottom - 4))
                } else if abs(e0.x - e1.x) < 0.25 {
                    vStubs.append(StubRef(arrow: ai, isStart: false, minC: min(e0.y, e1.y), maxC: max(e0.y, e1.y), pos: e1.x, lo: bt.x + 4, hi: bt.right - 4))
                }
            }

            func resolve(_ stubs: [StubRef], isHoriz: Bool) {
                let sorted = stubs.sorted { $0.pos < $1.pos }
                for i in sorted.indices {
                    for j in (i + 1)..<sorted.count {
                        let a = sorted[i], b = sorted[j]
                        if a.arrow == b.arrow { continue }
                        if b.pos - a.pos >= segClearGap { break }
                        let overlap = min(a.maxC, b.maxC) - max(a.minC, b.minC)
                        if overlap <= -0.5 { continue }
                        // Push a toward its lo, b toward its hi within their cell edges.
                        let need = segClearGap - (b.pos - a.pos)
                        let slackA = max(0, a.pos - a.lo)
                        let slackB = max(0, b.hi - b.pos)
                        let shiftA = min(slackA, need / 2)
                        let shiftB = min(slackB, need - shiftA)
                        let extraA = min(slackA - shiftA, need - shiftA - shiftB)
                        let finalA = a.pos - shiftA - extraA
                        let finalB = b.pos + shiftB
                        if abs(finalA - a.pos) > 0.1 {
                            if isHoriz {
                                if a.isStart { polylines[a.arrow][0].y = finalA; polylines[a.arrow][1].y = finalA }
                                else { let k = polylines[a.arrow].count; polylines[a.arrow][k - 1].y = finalA; polylines[a.arrow][k - 2].y = finalA }
                            } else {
                                if a.isStart { polylines[a.arrow][0].x = finalA; polylines[a.arrow][1].x = finalA }
                                else { let k = polylines[a.arrow].count; polylines[a.arrow][k - 1].x = finalA; polylines[a.arrow][k - 2].x = finalA }
                            }
                            changed = true
                        }
                        if abs(finalB - b.pos) > 0.1 {
                            if isHoriz {
                                if b.isStart { polylines[b.arrow][0].y = finalB; polylines[b.arrow][1].y = finalB }
                                else { let k = polylines[b.arrow].count; polylines[b.arrow][k - 1].y = finalB; polylines[b.arrow][k - 2].y = finalB }
                            } else {
                                if b.isStart { polylines[b.arrow][0].x = finalB; polylines[b.arrow][1].x = finalB }
                                else { let k = polylines[b.arrow].count; polylines[b.arrow][k - 1].x = finalB; polylines[b.arrow][k - 2].x = finalB }
                            }
                            changed = true
                        }
                    }
                }
            }
            resolve(hStubs, isHoriz: true)
            resolve(vStubs, isHoriz: false)
            if !changed { break }
        }
    }

    private struct PlacedText { let lx, rx, ty, by: Double }

    private static func placeArrowLabels(
        model: Model,
        polylines: [[FlowPoint]],
        positions: StripPositions,
        doc: FlowItemDoc,
        states: [FlowItemState],
        pointerStates: PointerStates,
        measurer: inout WidthCache
    ) -> [(x: Double, y: Double, anchor: String)] {
        let count = model.arrows.count
        var result = Array(repeating: (x: 0.0, y: 0.0, anchor: "middle"), count: count)
        let labeledIndices = model.arrows.indices.filter { !model.arrows[$0].label.isEmpty }
        guard !labeledIndices.isEmpty else { return result }

        // Build per-arrow segment lists, bounding boxes, and arrowhead bboxes.
        var arrowSegs: [[Seg]] = []
        var arrowBBoxes: [PlacedText] = []
        var arrowHeadBoxes: [PlacedText] = []
        var arrowLengths: [Double] = []
        for pts in polylines {
            var segs: [Seg] = []
            var total = 0.0
            var minX = Double.infinity, maxX = -Double.infinity
            var minY = Double.infinity, maxY = -Double.infinity
            for i in 0..<(pts.count - 1) {
                let s = Seg(x1: pts[i].x, y1: pts[i].y, x2: pts[i + 1].x, y2: pts[i + 1].y)
                segs.append(s)
                total += hypot(s.x2 - s.x1, s.y2 - s.y1)
                minX = min(minX, s.minX); maxX = max(maxX, s.maxX)
                minY = min(minY, s.minY); maxY = max(maxY, s.maxY)
            }
            arrowSegs.append(segs)
            arrowBBoxes.append(PlacedText(lx: minX, rx: maxX, ty: minY, by: maxY))
            arrowLengths.append(total)
            if pts.count >= 2 {
                let q = pts[pts.count - 1], f = pts[pts.count - 2]
                let len = max(hypot(q.x - f.x, q.y - f.y), 0.001)
                let ux = (q.x - f.x) / len, uy = (q.y - f.y) / len
                let tipX = q.x - ux * FlowMetrics.tipGap
                let tipY = q.y - uy * FlowMetrics.tipGap
                let baseX = tipX - ux * FlowMetrics.headLength
                let baseY = tipY - uy * FlowMetrics.headLength
                let h = FlowMetrics.headHalf
                let xs = [tipX, baseX - uy * h, baseX + uy * h]
                let ys = [tipY, baseY + ux * h, baseY - ux * h]
                arrowHeadBoxes.append(PlacedText(lx: xs.min()!, rx: xs.max()!, ty: ys.min()!, by: ys.max()!))
            } else {
                arrowHeadBoxes.append(PlacedText(lx: 0, rx: 0, ty: 0, by: 0))
            }
        }

        // Fixed obstacles: all cells + strip titles + indices + overflow labels + pointer labels.
        var obstacles: [PlacedText] = []
        for (si, strip) in model.strips.enumerated() {
            for b in positions.cellBoxes[si] {
                obstacles.append(PlacedText(lx: b.x, rx: b.right, ty: b.y, by: b.bottom))
            }
            if !strip.title.isEmpty {
                let tw = measurer.width(strip.title, size: 12, medium: false)
                let pos = positions.stripTitlePos[si]
                let lx = pos.anchor == "end" ? pos.x - tw : pos.x - tw / 2
                obstacles.append(PlacedText(lx: lx, rx: lx + tw, ty: pos.y - 7, by: pos.y + 7))
            }
            if let idxSpec = strip.indexSpec {
                for ci in strip.cells.indices {
                    let iw = measurer.width(idxSpec.label(at: ci), size: 12, medium: false)
                    let b = positions.cellBoxes[si][ci]
                    if strip.kind == .row {
                        let iy = b.bottom + indexGap + 7
                        obstacles.append(PlacedText(lx: b.midX - iw / 2, rx: b.midX + iw / 2, ty: iy - 7, by: iy + 7))
                    } else {
                        obstacles.append(PlacedText(lx: b.x - 8 - iw, rx: b.x - 8, ty: b.midY - 7, by: b.midY + 7))
                    }
                }
            }
        }
        for ov in positions.placedOverflowByRef.values {
            let bottom = ov.y + (ov.subtext.isEmpty ? 7 : 21)
            obstacles.append(PlacedText(lx: ov.x - ov.w / 2, rx: ov.x + ov.w / 2, ty: ov.y - 7, by: bottom))
        }
        for (stepIdx, state) in states.enumerated() {
            var stackByCell: [CellRef: [Int]] = [:]
            for pIdx in model.pointers.indices {
                guard let itemIdx = doc.itemIndex(model.pointers[pIdx].itemId), state.items[itemIdx].visible else { continue }
                stackByCell[pointerStates.positionsByStep[stepIdx][pIdx], default: []].append(pIdx)
            }
            for (ref, pIndices) in stackByCell {
                let strip = model.strips[ref.stripIndex]
                let box = positions.cellBoxes[ref.stripIndex][ref.cellIndex]
                let ovTop = positions.placedOverflowByRef[ref].flatMap { $0.isAbove ? ($0.h + 14) : nil } ?? 0
                for (slot, pIdx) in pIndices.enumerated() {
                    let lw = measurer.width(state.items[doc.itemIndex(model.pointers[pIdx].itemId)!].label, size: 12, medium: true)
                    if strip.kind == .row {
                        let ly = box.y - 2 - ovTop - ptrArrowLen - 6 - Double(slot) * ptrRowH
                        obstacles.append(PlacedText(lx: box.midX - lw / 2, rx: box.midX + lw / 2, ty: ly - 7, by: ly + 7))
                    } else {
                        let lx = box.right + 2 + ptrArrowLen + 5 + lw / 2
                        obstacles.append(PlacedText(lx: lx - lw / 2, rx: lx + lw / 2, ty: box.midY - 7, by: box.midY + 7))
                    }
                }
            }
        }

        func rectsOverlap(_ a: PlacedText, _ b: PlacedText, pad: Double) -> Bool {
            !(a.rx + pad <= b.lx || b.rx + pad <= a.lx || a.by + pad <= b.ty || b.by + pad <= a.ty)
        }
        func segHitsRect(_ s: Seg, _ r: PlacedText, pad: Double) -> Bool {
            let lx = r.lx - pad, rx = r.rx + pad, ty = r.ty - pad, by = r.by + pad
            if s.isH { return s.y1 >= ty && s.y1 <= by && s.maxX >= lx && s.minX <= rx }
            if s.isV { return s.x1 >= lx && s.x1 <= rx && s.maxY >= ty && s.minY <= by }
            return false
        }
        func rectSegDist(_ r: PlacedText, _ s: Seg) -> Double {
            if segHitsRect(s, r, pad: 0) { return 0 }
            let dx: Double
            if s.maxX < r.lx { dx = r.lx - s.maxX }
            else if s.minX > r.rx { dx = s.minX - r.rx }
            else { dx = 0 }
            let dy: Double
            if s.maxY < r.ty { dy = r.ty - s.maxY }
            else if s.minY > r.by { dy = s.minY - r.by }
            else { dy = 0 }
            return hypot(dx, dy)
        }

        let order = labeledIndices.sorted { arrowLengths[$0] < arrowLengths[$1] }
        let labelH = 10.8

        for ai in order {
            let text = model.arrows[ai].label
            let lw = measurer.width(text, size: 12, medium: false)
            let segs = arrowSegs[ai]
            var candidates: [(x: Double, y: Double, anchor: String, pref: Int)] = []

            for seg in segs {
                if seg.isH {
                    let len = seg.maxX - seg.minX
                    let midX = (seg.minX + seg.maxX) / 2
                    let yAbove = seg.y1 - 9.0
                    let yBelow = seg.y1 + 9.0
                    if len >= 10 {
                        candidates.append((midX, yAbove, "middle", 0))
                        candidates.append((midX, yBelow, "middle", 1))
                        candidates.append((seg.minX + 4, yAbove, "start", 2))
                        candidates.append((seg.maxX - 4, yAbove, "end", 2))
                        candidates.append((seg.minX + 4, yBelow, "start", 3))
                        candidates.append((seg.maxX - 4, yBelow, "end", 3))
                        if len >= 40 {
                            for frac in [0.15, 0.3, 0.7, 0.85] {
                                let fx = seg.minX + len * frac
                                candidates.append((fx, yAbove, "middle", 2))
                                candidates.append((fx, yBelow, "middle", 3))
                            }
                        }
                    }
                    // Off-corner candidates for short runs (like probe/rowrow.flow "frame").
                    candidates.append((seg.maxX + 6, seg.y1, "start", 4))
                    candidates.append((seg.minX - 6, seg.y1, "end", 4))
                    candidates.append((seg.maxX + 6, yAbove, "start", 5))
                    candidates.append((seg.minX - 6, yAbove, "end", 5))
                    candidates.append((seg.maxX + 6, yBelow, "start", 5))
                    candidates.append((seg.minX - 6, yBelow, "end", 5))
                } else if seg.isV {
                    let len = seg.maxY - seg.minY
                    let midY = (seg.minY + seg.maxY) / 2
                    if len >= 12 {
                        candidates.append((seg.x1 + 6, midY, "start", 1))
                        candidates.append((seg.x1 - 6, midY, "end", 1))
                        if len >= 36 {
                            for frac in [0.18, 0.35, 0.65, 0.82] {
                                let fy = seg.minY + len * frac
                                candidates.append((seg.x1 + 6, fy, "start", 3))
                                candidates.append((seg.x1 - 6, fy, "end", 3))
                            }
                        }
                    }
                }
            }

            var bestChoice: (x: Double, y: Double, anchor: String, rect: PlacedText)?
            var bestKey = (clean: -1, nearer: -1, negOwn: -Double.infinity, margin: -Double.infinity, negPref: -999)

            for cand in candidates {
                let lx: Double = cand.anchor == "middle" ? cand.x - lw / 2 : (cand.anchor == "end" ? cand.x - lw : cand.x)
                let rect = PlacedText(lx: lx, rx: lx + lw, ty: cand.y - labelH / 2, by: cand.y + labelH / 2)

                var hitObstacle = false
                for obs in obstacles where rectsOverlap(rect, obs, pad: 1.0) { hitObstacle = true; break }
                var hitLine = false
                var ownDist = Double.infinity
                var otherDist = Double.infinity
                for (aj, sList) in arrowSegs.enumerated() {
                    if aj == ai {
                        for s in sList {
                            if segHitsRect(s, rect, pad: 0.8) { hitLine = true }
                            ownDist = min(ownDist, rectSegDist(rect, s))
                        }
                    } else {
                        let bb = arrowBBoxes[aj]
                        let bbDx = bb.rx < rect.lx ? rect.lx - bb.rx : (bb.lx > rect.rx ? bb.lx - rect.rx : 0)
                        let bbDy = bb.by < rect.ty ? rect.ty - bb.by : (bb.ty > rect.by ? bb.ty - rect.by : 0)
                        let bbDist = hypot(bbDx, bbDy)
                        if bbDist < otherDist || bbDist <= 1.0 {
                            for s in sList {
                                if segHitsRect(s, rect, pad: 0.8) { hitLine = true }
                                otherDist = min(otherDist, rectSegDist(rect, s))
                            }
                        }
                        if rectsOverlap(rect, arrowHeadBoxes[aj], pad: 1.0) { hitLine = true }
                    }
                }
                if rectsOverlap(rect, arrowHeadBoxes[ai], pad: 0.8) { hitLine = true }

                let clean = (!hitObstacle && !hitLine) ? 1 : 0
                let nearer = (ownDist + 0.1 < otherDist) ? 1 : 0
                let key = (clean: clean, nearer: nearer, negOwn: -ownDist, margin: otherDist - ownDist, negPref: -cand.pref)
                if key > bestKey {
                    bestKey = key
                    bestChoice = (cand.x, cand.y, cand.anchor, rect)
                }
            }

            if let chosen = bestChoice {
                result[ai] = (chosen.x, chosen.y, chosen.anchor)
                obstacles.append(chosen.rect)
            } else if let mid = polylines[ai].dropFirst().first {
                result[ai] = (mid.x, mid.y - 9, "middle")
            }
        }
        return result
    }
}
