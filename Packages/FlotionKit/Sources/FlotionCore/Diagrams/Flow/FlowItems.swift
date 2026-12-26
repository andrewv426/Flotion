import Foundation

/// One named element in a non-graph Flow form (a pie slice, bar, series, lane item, cell or set region).
public struct FlowItem: Sendable, Equatable {
    public var id: String
    public var label: String
    public var numbers: [Double]
    public var group: String?
    /// Step index where this item first appears; `-1` when declared before the first step.
    public var enter: Int
    public var line: Int
    /// Every label, status tag and number tuple seen across all steps, so layout can keep fixed scales.
    public var labels: [String]
    public var tags: [String]
    public var allNumbers: [[Double]]

    public init(
        id: String,
        label: String,
        numbers: [Double] = [],
        group: String? = nil,
        enter: Int = -1,
        line: Int = 0,
        labels: [String]? = nil,
        tags: [String] = [],
        allNumbers: [[Double]]? = nil
    ) {
        self.id = id
        self.label = label
        self.numbers = numbers
        self.group = group
        self.enter = enter
        self.line = line
        self.labels = labels ?? [label]
        self.tags = tags
        self.allNumbers = allNumbers ?? (numbers.isEmpty ? [] : [numbers])
    }
}

/// One shared step operation over `FlowItem`s. `focus` lasts one step; everything else carries forward.
public enum FlowItemOp: Sendable, Equatable {
    case show([String])
    case hide([String])
    case focus([String])
    case setLabel(String, String)
    case setNumbers(String, [Double])
    case setBoth(String, String, [Double])
    case tag([String], String)
    /// `nil` clears the tone.
    case mark([String], FlowTone?)
    /// A form-owned verb (such as `move` in `cells` or `send` in `sequence`), kept for the form's layout.
    case custom(verb: String, body: String, line: Int)
}

public struct FlowItemStep: Sendable, Equatable {
    public var title: String
    public var caption: String
    public var ops: [FlowItemOp]
    public var line: Int

    public init(title: String, caption: String, ops: [FlowItemOp] = [], line: Int) {
        self.title = title
        self.caption = caption
        self.ops = ops
        self.line = line
    }
}

/// The resolved picture of every item and group at one step.
public struct FlowItemState: Sendable, Equatable {
    public struct Item: Sendable, Equatable {
        public var visible: Bool
        public var dim: Bool
        public var label: String
        public var numbers: [Double]
        public var tag: String
        public var tone: FlowTone?
        /// The step is about this item: it changed, or is in focus. When no visible item is active, all are.
        public var active: Bool
    }
    public struct Group: Sendable, Equatable {
        public var visible: Bool
        public var dim: Bool
    }

    public var items: [Item]
    public var groups: [Group]
}

/// Shared document model for every form except ordinary `flow`.
public struct FlowItemDoc: Sendable, Equatable {
    public var unit: String?
    public var items: [FlowItem] = []
    public var groups: [FlowGroup] = []
    /// Operations written before the first `step` (`mark`, `focus`, `tag`).
    public var preOps: [FlowItemOp] = []
    public var steps: [FlowItemStep] = []
    public var issues: [FlowIssue] = []

    public private(set) var openGroup: Int?
    /// The verb whose targets are being read, for forms where a target only makes sense with some verbs.
    public fileprivate(set) var verb = ""
    fileprivate var itemAt: [String: Int] = [:]
    fileprivate var groupAt: [String: Int] = [:]

    public init() {}

    public func itemIndex(_ id: String) -> Int? { itemAt[id] }
    public func groupIndex(_ id: String) -> Int? { groupAt[id] }

    public mutating func fail(_ line: Int, _ message: String) {
        issues.append(FlowIssue(line: line, message: message))
    }

    /// Reports that the figure is empty, unless an earlier problem already explains why.
    public mutating func failWhenOtherwiseClean(_ line: Int, _ message: String) {
        if issues.isEmpty { fail(line, message) }
    }

    /// Registers a new item (checking duplicate ids against items and groups, and attaching to any open group).
    @discardableResult
    public mutating func addItem(_ item: FlowItem, maxItems: Int? = nil) -> Int? {
        if let earlier = itemAt[item.id].map({ items[$0].line }) ?? groupAt[item.id].map({ groups[$0].line }) {
            fail(item.line, "`\(item.id)` is already declared on line \(earlier)")
            return nil
        }
        if let maxItems, items.count >= maxItems {
            fail(item.line, "this figure can have at most \(maxItems) items")
            return nil
        }
        var copy = item
        if copy.group == nil, let open = openGroup {
            copy.group = groups[open].id
            groups[open].members.append(copy.id)
        }
        let index = items.count
        itemAt[copy.id] = index
        items.append(copy)
        return index
    }

    /// Records a label or number update on an existing item so layout keeps fixed scales over every step.
    public mutating func recordUpdate(id: String, label: String? = nil, numbers: [Double]? = nil, tag: String? = nil) {
        guard let index = itemAt[id] else { return }
        if let label { items[index].labels.append(label) }
        if let numbers { items[index].allNumbers.append(numbers) }
        if let tag { items[index].tags.append(tag) }
    }

    /// Appends an operation to the current step (`step >= 0`) or to `preOps` (`step < 0`).
    public mutating func appendOp(_ op: FlowItemOp, step: Int) {
        if step >= 0, step < steps.count {
            steps[step].ops.append(op)
        } else {
            preOps.append(op)
        }
    }

    public mutating func addGroup(id: String, title: String, line: Int) -> Int? {
        if openGroup != nil { fail(line, "groups cannot be nested"); return nil }
        if !steps.isEmpty { fail(line, "declare groups before the first step"); return nil }
        if itemAt[id] != nil || groupAt[id] != nil { fail(line, "`\(id)` is already declared"); return nil }
        let index = groups.count
        groupAt[id] = index
        openGroup = index
        groups.append(FlowGroup(id: id, title: title, line: line))
        return index
    }

    public mutating func closeGroup(line: Int) {
        if openGroup == nil { fail(line, "`}` without an open group") }
        openGroup = nil
    }

    /// One state per step, or a single state when there are no steps.
    public func states() -> [FlowItemState] {
        var hidden = Set<String>()
        var label: [String: String] = [:]
        var numbers: [String: [Double]] = [:]
        var tag: [String: String] = [:]
        var tone: [String: FlowTone] = [:]
        var preFocus: Set<String>?

        func apply(_ op: FlowItemOp, focus: inout Set<String>?) {
            switch op {
            case .show(let ids): for id in ids { hidden.remove(id) }
            case .hide(let ids): for id in ids { hidden.insert(id) }
            case .focus(let ids): focus = (focus ?? []).union(ids)
            case .setLabel(let id, let text): label[id] = text
            case .setNumbers(let id, let values): numbers[id] = values
            case .setBoth(let id, let text, let values): label[id] = text; numbers[id] = values
            case .tag(let ids, let text): for id in ids { tag[id] = text.isEmpty ? nil : text }
            case .mark(let ids, let value): for id in ids { tone[id] = value }
            case .custom: break
            }
        }

        // Pre-step ops describe the starting picture (and persist for mark/tag).
        for op in preOps { apply(op, focus: &preFocus) }

        var before = items.map { item in
            FlowItemState.Item(
                visible: item.enter < 0 && !hidden.contains(item.id),
                dim: false,
                label: label[item.id] ?? item.label,
                numbers: numbers[item.id] ?? item.numbers,
                tag: tag[item.id] ?? "",
                tone: tone[item.id],
                active: false
            )
        }

        var out: [FlowItemState] = []
        for i in 0..<max(1, steps.count) {
            var focus: Set<String>? = (i == 0 ? preFocus : nil)
            if i < steps.count {
                for op in steps[i].ops { apply(op, focus: &focus) }
            }
            var itemStates = items.map { item in
                FlowItemState.Item(
                    visible: item.enter <= i && !hidden.contains(item.id),
                    dim: focus.map { !$0.contains(item.id) } ?? false,
                    label: label[item.id] ?? item.label,
                    numbers: numbers[item.id] ?? item.numbers,
                    tag: tag[item.id] ?? "",
                    tone: tone[item.id],
                    active: false
                )
            }
            let involved = focus ?? []
            for k in itemStates.indices {
                let now = itemStates[k], old = before[k]
                let changed = now.visible != old.visible || now.label != old.label
                    || now.numbers != old.numbers || now.tag != old.tag || now.tone != old.tone
                itemStates[k].active = !steps.isEmpty && (changed || involved.contains(items[k].id))
            }
            if !itemStates.contains(where: { $0.visible && $0.active }) {
                for k in itemStates.indices { itemStates[k].active = true }
            }
            before = itemStates

            let visible = Dictionary(uniqueKeysWithValues: zip(items.map(\.id), itemStates.map(\.visible)))
            let groupStates = groups.map { group in
                FlowItemState.Group(
                    visible: group.members.contains { visible[$0] == true },
                    dim: focus.map { focused in !group.members.contains { focused.contains($0) } } ?? false
                )
            }
            out.append(FlowItemState(items: itemStates, groups: groupStates))
        }
        return out
    }
}

/// Shared parser for every form except ordinary `flow`.
/// Forms customize declarations, extra verbs and target syntax through the non-escaping hooks below.
public enum FlowItems {
    public static let defaultMaxItems = 80
    private static let sharedVerbs: Set<String> = ["show", "hide", "set", "tag", "mark", "focus"]
    private static let preStepVerbs: Set<String> = ["mark", "focus", "tag"]

    public static func parse(
        _ body: FlowBody,
        maxItems: Int = defaultMaxItems,
        maxSteps: Int = FlowParser.maxSteps,
        allowNumbers: Bool = true,
        allowGroups: Bool = true,
        handlesSend: Bool = false,
        handlesUnit: Bool = true,
        extraKeywords: Set<String> = [],
        extraVerbs: [String] = [],
        itemHint: String = "Write an item as `id: Label = 8` or `id = 8`",
        readLine: ((FlowLine, Int, inout FlowItemDoc) -> Bool)? = nil,
        resolveTarget: ((String, Int, FlowItemDoc) -> (ids: [String], issues: [FlowIssue])?)? = nil,
        validateNumbers: ((String, [Double], Int, FlowItemDoc) -> [FlowIssue])? = nil,
        readSetValue: ((String, String, Int, FlowItemDoc) -> (numbers: [Double], issues: [FlowIssue]))? = nil,
        finish: ((inout FlowItemDoc) -> Void)? = nil
    ) -> FlowItemDoc {
        var doc = FlowItemDoc()
        let reserved = sharedVerbs.union(["step", "group", "send"]).union(handlesUnit ? ["unit"] : []).union(extraKeywords)

        for line in body.lines {
            let s = line.text
            let step = doc.steps.count - 1
            if s == "}" {
                if let readLine, readLine(line, step, &doc) { continue }
                doc.closeGroup(line: line.number)
                continue
            }

            let word = FlowSyntax.leadingWord(s)
            let rest = word.isEmpty ? s : s.dropFirst(word.count).trimmingCharacters(in: .whitespaces)

            if word == "unit", handlesUnit, !rest.hasPrefix(":"), !rest.hasPrefix("=") {
                if step >= 0 { doc.fail(line.number, "write `unit` before the first step") }
                else if rest.isEmpty { doc.fail(line.number, "write a unit after `unit`, such as `unit GB`") }
                else { doc.unit = FlowSyntax.unquote(rest) }
                continue
            }
            if word == "group", allowGroups, !rest.hasPrefix(":"), !rest.hasPrefix("=") {
                let parsed = FlowSyntax.parseGroupHeader(rest, line: line.number)
                if let issue = parsed.issue { doc.issues.append(issue) }
                else { _ = doc.addGroup(id: parsed.id, title: parsed.title, line: line.number) }
                continue
            }
            if word == "step", !rest.hasPrefix(":"), !rest.hasPrefix("=") {
                if let open = doc.openGroup {
                    doc.fail(line.number, "close group `\(doc.groups[open].id)` with `}` before the first step")
                    doc.closeGroup(line: line.number)
                }
                let parsed = FlowSyntax.parseStepHeader(rest, line: line.number)
                doc.issues.append(contentsOf: parsed.issues)
                if doc.steps.count >= maxSteps {
                    doc.fail(line.number, "a diagram can have at most \(maxSteps) steps")
                    continue
                }
                doc.steps.append(FlowItemStep(title: parsed.title, caption: parsed.caption, line: line.number))
                continue
            }
            if word == "send", !rest.hasPrefix(":"), !rest.hasPrefix("=") {
                if handlesSend, let readLine, readLine(line, step, &doc) { continue }
                doc.fail(line.number, "`send` only works in `flow` and `sequence`")
                continue
            }
            if sharedVerbs.contains(word), !rest.hasPrefix(":"), !rest.hasPrefix("=") {
                readVerb(word, body: rest, line: line.number, step: step, allowNumbers: allowNumbers,
                         doc: &doc, resolveTarget: resolveTarget, validateNumbers: validateNumbers, readSetValue: readSetValue)
                continue
            }
            if let readLine, readLine(line, step, &doc) {
                continue
            }
            if reserved.contains(word), rest.hasPrefix(":") {
                doc.fail(line.number, "`\(word)` is a reserved word and cannot be an item id")
                continue
            }
            if step >= 0, !FlowSyntax.isID(FlowSyntax.splitFirst(s, on: ":")?.head ?? FlowSyntax.splitFirst(s, on: "=")?.head ?? s),
               let problem = FlowSyntax.unknownVerb(s, verbs: ["focus", "tag", "mark", "set", "hide", "show"] + extraVerbs) {
                doc.fail(line.number, problem)
                continue
            }
            readItemDeclaration(s, line: line.number, step: step, maxItems: maxItems,
                                allowNumbers: allowNumbers, reserved: reserved, itemHint: itemHint, doc: &doc)
        }

        if let open = doc.openGroup {
            doc.fail(doc.groups[open].line, "group `\(doc.groups[open].id)` is never closed with `}`")
        }
        finish?(&doc)
        return doc
    }

    private static func readVerb(
        _ verb: String,
        body: String,
        line: Int,
        step: Int,
        allowNumbers: Bool,
        doc: inout FlowItemDoc,
        resolveTarget: ((String, Int, FlowItemDoc) -> (ids: [String], issues: [FlowIssue])?)?,
        validateNumbers: ((String, [Double], Int, FlowItemDoc) -> [FlowIssue])?,
        readSetValue: ((String, String, Int, FlowItemDoc) -> (numbers: [Double], issues: [FlowIssue]))?
    ) {
        if step < 0 && !preStepVerbs.contains(verb) {
            doc.fail(line, "`\(verb)` only works inside a step")
            return
        }

        doc.verb = verb
        switch verb {
        case "show":
            let ids = resolveTargets(body, line: line, doc: &doc, resolveTarget: resolveTarget)
            doc.appendOp(.show(ids), step: step)
        case "hide":
            let ids = resolveTargets(body, line: line, doc: &doc, resolveTarget: resolveTarget)
            doc.appendOp(.hide(ids), step: step)
        case "focus":
            let ids = resolveTargets(body, line: line, doc: &doc, resolveTarget: resolveTarget)
            doc.appendOp(.focus(ids), step: step)
        case "tag":
            let split = FlowSyntax.splitFirst(body, on: ":")
            let head = split?.head ?? body.trimmingCharacters(in: .whitespaces)
            let value = split.map { FlowSyntax.unquote($0.tail) } ?? ""
            let ids = resolveTargets(head, line: line, doc: &doc, resolveTarget: resolveTarget)
            for id in ids { doc.recordUpdate(id: id, tag: value) }
            doc.appendOp(.tag(ids, value), step: step)
        case "mark":
            // The last colon: a marked arrow may carry its own label, as in `mark a -> b: ack: good`.
            guard let split = FlowSyntax.splitLast(body, on: ":") else {
                doc.fail(line, "write `mark id: accent|good|warn|bad|muted|none`")
                return
            }
            let parsed = FlowSyntax.parseTone(split.tail, line: line)
            if let issue = parsed.issue {
                doc.issues.append(issue)
                return
            }
            let ids = resolveTargets(split.head, line: line, doc: &doc, resolveTarget: resolveTarget)
            doc.appendOp(.mark(ids, parsed.tone), step: step)
        case "set":
            readSet(body: body, line: line, step: step, allowNumbers: allowNumbers,
                    doc: &doc, resolveTarget: resolveTarget, validateNumbers: validateNumbers, readSetValue: readSetValue)
        default:
            break
        }
    }

    /// Short on purpose: a block of bad lines would repeat a long hint on every line.
    /// A name that starts with a digit gets the same line with a letter in front, built from the reader's values.
    static func badNameMessage(head: String, statement: String, itemHint: String) -> String {
        if head.count > 2, head.hasPrefix("\""), head.hasSuffix("\"") {
            let name = FlowSyntax.unquote(head), id = FlowArrowItems.suggestedID(from: name)
            let value = statement.dropFirst(head.count).trimmingCharacters(in: .whitespaces)
            return "`\(head)` is a label, not a name. Give it both, as in `\(id): \(name)\(value.hasPrefix("=") ? " " + value : "")`"
        }
        let fix = "k" + head
        if !head.isEmpty, FlowSyntax.isID(fix) {
            return "`\(head)` is not a name, since names start with a letter. Try `\(fix): \(statement)`"
        }
        return "cannot read this line. \(itemHint)"
    }

    private static func readSet(
        body: String,
        line: Int,
        step: Int,
        allowNumbers: Bool,
        doc: inout FlowItemDoc,
        resolveTarget: ((String, Int, FlowItemDoc) -> (ids: [String], issues: [FlowIssue])?)?,
        validateNumbers: ((String, [Double], Int, FlowItemDoc) -> [FlowIssue])?,
        readSetValue: ((String, String, Int, FlowItemDoc) -> (numbers: [Double], issues: [FlowIssue]))?
    ) {
        let head: String
        var newLabel: String?
        var rawNumbers: String?

        if let colon = FlowSyntax.splitFirst(body, on: ":") {
            head = colon.head
            if allowNumbers, let eq = FlowSyntax.splitLast(colon.tail, on: "=") {
                newLabel = FlowSyntax.unquote(eq.head)
                rawNumbers = eq.tail
            } else {
                newLabel = FlowSyntax.unquote(colon.tail)
            }
        } else if let eq = FlowSyntax.splitFirst(body, on: "=") {
            head = eq.head
            rawNumbers = eq.tail
        } else {
            doc.fail(line, allowNumbers ? "write `set id: New label` or `set id = 9`" : "write `set id: New label`")
            return
        }

        if rawNumbers != nil && !allowNumbers {
            doc.fail(line, "write the new value after `:`, as in `set \(head): \(rawNumbers ?? "")`")
            return
        }
        if let label = newLabel, label.isEmpty, rawNumbers == nil {
            doc.fail(line, "write `set id: New label`")
            return
        }

        let targetIDs: [String]
        if let custom = resolveTarget?(head, line, doc) {
            doc.issues.append(contentsOf: custom.issues)
            targetIDs = custom.ids
        } else if doc.itemAt[head] != nil {
            targetIDs = [head]
        } else {
            let guess = FlowSyntax.closest(head, in: doc.items.map(\.id))
            doc.fail(line, "unknown item `\(head)`" + FlowSyntax.didYouMean(guess))
            return
        }
        guard targetIDs.count == 1 else {
            if !targetIDs.isEmpty { doc.fail(line, "`set` takes one item at a time") }
            return
        }
        let id = targetIDs[0]

        var parsedNumbers: [Double]?
        if let rawNumbers {
            if let readSetValue {
                let parsed = readSetValue(id, rawNumbers, line, doc)
                doc.issues.append(contentsOf: parsed.issues)
                guard parsed.issues.isEmpty else { return }
                parsedNumbers = parsed.numbers
            } else {
                let parsed = FlowSyntax.parseNumberList(rawNumbers, line: line)
                doc.issues.append(contentsOf: parsed.issues)
                guard parsed.issues.isEmpty else { return }
                if let validateNumbers {
                    let extra = validateNumbers(id, parsed.values, line, doc)
                    doc.issues.append(contentsOf: extra)
                    guard extra.isEmpty else { return }
                }
                parsedNumbers = parsed.values
            }
        }

        switch (newLabel, parsedNumbers) {
        case (let label?, let nums?) where !label.isEmpty:
            doc.recordUpdate(id: id, label: label, numbers: nums)
            doc.appendOp(.setBoth(id, label, nums), step: step)
        case (_, let nums?):
            doc.recordUpdate(id: id, numbers: nums)
            doc.appendOp(.setNumbers(id, nums), step: step)
        case (let label?, nil) where !label.isEmpty:
            doc.recordUpdate(id: id, label: label)
            doc.appendOp(.setLabel(id, label), step: step)
        default:
            doc.fail(line, "write `set id: New label` or `set id = 9`")
        }
    }

    private static func resolveTargets(
        _ list: String,
        line: Int,
        doc: inout FlowItemDoc,
        resolveTarget: ((String, Int, FlowItemDoc) -> (ids: [String], issues: [FlowIssue])?)?
    ) -> [String] {
        let parts = FlowSyntax.parseList(list)
        if parts.isEmpty {
            doc.fail(line, "name at least one item" + (doc.groups.isEmpty ? "" : " or group"))
            return []
        }
        var out: [String] = []
        for part in parts {
            if let custom = resolveTarget?(part, line, doc) {
                doc.issues.append(contentsOf: custom.issues)
                out.append(contentsOf: custom.ids)
            } else if doc.itemAt[part] != nil {
                out.append(part)
            } else if let groupIdx = doc.groupAt[part] {
                out.append(contentsOf: doc.groups[groupIdx].members)
            } else {
                let options = doc.items.map(\.id) + doc.groups.map(\.id)
                let guess = FlowSyntax.closest(part, in: options)
                let kind = doc.groups.isEmpty ? "item" : "item or group"
                doc.fail(line, "unknown \(kind) `\(part)`" + FlowSyntax.didYouMean(guess))
            }
        }
        return out
    }

    private static func readItemDeclaration(
        _ statement: String,
        line: Int,
        step: Int,
        maxItems: Int,
        allowNumbers: Bool,
        reserved: Set<String>,
        itemHint: String,
        doc: inout FlowItemDoc
    ) {
        var s = statement
        if let block = FlowSyntax.attributeBlock(s) {
            doc.fail(line, "unexpected attributes `{\(block.inner)}`")
            s = block.rest
        }

        let head: String
        var label: String?
        var rawNumbers: String?

        if let colon = FlowSyntax.splitFirst(s, on: ":") {
            head = colon.head
            if allowNumbers, let eq = FlowSyntax.splitLast(colon.tail, on: "=") {
                label = FlowSyntax.unquote(eq.head)
                rawNumbers = eq.tail
            } else {
                label = FlowSyntax.unquote(colon.tail)
            }
        } else if let eq = FlowSyntax.splitFirst(s, on: "=") {
            head = eq.head
            rawNumbers = eq.tail
        } else {
            head = s
        }

        guard FlowSyntax.isID(head) else {
            doc.fail(line, badNameMessage(head: head, statement: s, itemHint: itemHint))
            return
        }
        if reserved.contains(head) {
            doc.fail(line, "`\(head)` is a reserved word and cannot be an item id")
            return
        }

        var numbers: [Double] = []
        if let rawNumbers {
            if !allowNumbers {
                doc.fail(line, "`\(head)` does not take a number in this form")
                return
            }
            let parsed = FlowSyntax.parseNumberList(rawNumbers, line: line)
            doc.issues.append(contentsOf: parsed.issues)
            guard parsed.issues.isEmpty else { return }
            numbers = parsed.values
        }

        let shown = (label?.isEmpty == false ? label! : head)
        let item = FlowItem(id: head, label: shown, numbers: numbers, enter: step, line: line)
        doc.addItem(item, maxItems: maxItems)
    }
}
