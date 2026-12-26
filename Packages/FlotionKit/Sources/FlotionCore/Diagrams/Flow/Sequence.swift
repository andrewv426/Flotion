import Foundation

/// A sequence diagram: left to right is who, top to bottom is when.
///
///     sequence
///     user: Browser
///     api: API
///     db: Database {shape: database}
///     user -> api: GET /notes
///     api -> api: Check the token
///     group retry "Until it succeeds" {
///       api -> db: SELECT
///     }
///     db -> api: rows {style: dashed}
///     note api: Cached for 60 s
public let sequenceForm = FlowForm(
    name: "sequence",
    use: "messages between participants over time, top to bottom",
    example: "sequence; a: Browser; b: API; a -> b: GET /notes; b -> a: 200 OK {style: dashed}",
    guide: """
        sequence
        id: Label {shape: box|pill|circle|diamond|database}   declare participants (1 to 12)
        a -> b: message {style: solid|dashed, type: forward|backward|bidirectional|undirected}
        a -> a: self call                                     loop to the right of `a`
        group id "Title" { ... }                              frame around messages and notes
        note a: short note                                    boxed note on `a`'s lifeline
        step "Title": caption                                 optional steps
          a -> b: message                                     appears and travels in this step
          send a -> b: message                                same as `a -> b: message`
          focus a, b | tag a: status | mark a: accent|good|warn|bad|muted|none
          mark a -> b: good | mark a -> b: ok: good         color messages, all or by label; focus takes them too
          set a: New label | hide a | show a

        Example:
        sequence
        user: Browser {shape: pill}
        api: API
        db: Database {shape: database}
        user -> api: GET /notes
        group retry "Until it succeeds" {
          api -> db: SELECT
        }
        db -> api: rows {style: dashed}
        note api: Cached for 60 s
        """,
    scene: { body in
        SequenceDiagramBuilder.build(body)
    },
    summary: { scene in
        ["participants": scene.nodes.count, "messages": scene.edges.count]
    }
)

private enum SequenceDiagramBuilder {
    static let maxParticipants = 12
    static let maxMessages = 60
    static let maxNotes = 30
    static let maxGroups = 20
    static let maxSteps = FlowParser.maxSteps

    static let participantGap = 28.0
    static let margin = 16.0
    static let topGapAfterHead = 24.0
    static let selfLoopW = 28.0
    static let selfLoopH = 24.0
    static let framePadX = 18.0
    static let frameHeaderH = 26.0
    static let frameAfterH = 12.0
    static let notePadX = 22.0
    static let noteH = 28.0

    static let shapeAliases = [
        "cylinder": "database", "db": "database", "rect": "box", "rectangle": "box", "square": "box",
        "rounded": "box", "oval": "pill", "ellipse": "pill", "stadium": "pill", "rhombus": "diamond",
        "decision": "diamond",
    ]
    static let edgeKindAliases = [
        "fwd": "forward", "bwd": "backward", "back": "backward", "reverse": "backward",
        "bi": "bidirectional", "both": "bidirectional", "two-way": "bidirectional", "twoway": "bidirectional",
        "none": "undirected", "plain": "undirected", "line": "undirected", "link": "undirected",
    ]
    static let shapes = [FlowShape.box, .pill, .circle, .diamond, .database].map(\.rawValue)
    static let edgeKinds = FlowEdgeKind.allCases.map(\.rawValue)
    static let reserved: Set<String> = [
        "sequence", "step", "group", "note", "unit", "send", "show", "hide", "set", "tag", "mark", "focus",
    ]

    struct Message {
        var from: String
        var to: String
        var label: String
        var kind: FlowEdgeKind
        var dashed: Bool
        var enter: Int
        var sendStep: Int?
        var line: Int
        var group: Int?
    }

    struct Note {
        var participant: String
        var text: String
        var enter: Int
        var line: Int
        var group: Int?
    }

    enum Event {
        case message(Int)
        case note(Int)
    }

    struct Group {
        var id: String
        var title: String
        var line: Int
        var enter: Int
        var eventIndices: [Int] = []
    }

    struct State {
        var participantShapes: [String: FlowShape] = [:]
        var messages: [Message] = []
        var notes: [Note] = []
        var events: [Event] = []
        var groups: [Group] = []
        var groupAt: [String: Int] = [:]
        var openGroup: Int?
    }

    static func build(_ body: FlowBody) -> (scene: FlowScene?, issues: [FlowIssue]) {
        var headerIssues: [FlowIssue] = []
        if !body.args.isEmpty {
            headerIssues.append(FlowIssue(line: body.headerLine, message: "`sequence` takes no extra words after the header, got `\(body.args)`"))
        }

        var st = State()
        let doc = FlowItems.parse(
            body,
            maxItems: maxParticipants,
            maxSteps: maxSteps,
            allowNumbers: false,
            allowGroups: false,
            handlesSend: true,
            handlesUnit: false,
            extraKeywords: ["note"],
            extraVerbs: ["send", "note"],
            itemHint: "Declare a participant as `user: Browser`, or a message as `user -> api: GET /notes`",
            readLine: { line, step, doc in
                readLine(line, step: step, doc: &doc, state: &st)
            },
            resolveTarget: { token, line, doc in
                if token.contains("->") { return messageTargets(token, line: line, verb: doc.verb, messages: st.messages) }
                guard st.groupAt[token] != nil else { return nil }
                return ([], [FlowIssue(line: line, message: "group `\(token)` encloses messages; name participants here")])
            },
            finish: { doc in
                if let open = st.openGroup {
                    doc.fail(st.groups[open].line, "group `\(st.groups[open].id)` is never closed with `}`")
                    st.openGroup = nil
                }
                for group in st.groups where group.eventIndices.isEmpty {
                    doc.fail(group.line, "group `\(group.id)` is empty; add at least one message or note inside it")
                }
                if doc.items.isEmpty {
                    let line = body.headerLine > 0 ? body.headerLine : 1
                    doc.failWhenOtherwiseClean(line, "`sequence` needs at least 1 participant, write `user: Browser`")
                } else if st.events.isEmpty {
                    let line = doc.items.last?.line ?? (body.headerLine > 0 ? body.headerLine : 1)
                    doc.failWhenOtherwiseClean(line, "`sequence` needs at least 1 message, write `\(doc.items[0].id) -> \(doc.items[0].id): hello`")
                }
            }
        )

        let allIssues = headerIssues + doc.issues
        guard allIssues.isEmpty else { return (nil, allIssues) }
        return (layout(doc: doc, state: st), [])
    }

    // MARK: Parsing

    /// The name a message goes by in `mark` and `focus`, which cannot clash with a participant's id.
    private static func messageID(_ index: Int) -> String { "#\(index)" }

    /// `a -> b` names every message from `a` to `b` so far; `a -> b: label` only those with that label.
    /// Focusing a message keeps its two participants lit as well.
    private static func messageTargets(_ token: String, line: Int, verb: String, messages: [Message]) -> (ids: [String], issues: [FlowIssue]) {
        func fail(_ message: String) -> (ids: [String], issues: [FlowIssue]) { ([], [FlowIssue(line: line, message: message)]) }
        guard verb == "mark" || verb == "focus" else { return fail("`\(verb)` takes participants; messages work with `mark` and `focus`") }
        let split = FlowSyntax.splitFirst(token, on: ":")
        guard let (a, b) = FlowSyntax.pair(split?.head ?? token) else { return fail("write a message as `a -> b` or `a -> b: label`") }
        let label = split.map { FlowSyntax.unquote($0.tail) }
        let sameEnds = messages.indices.filter { messages[$0].from == a && messages[$0].to == b }
        let found = sameEnds.filter { label == nil || messages[$0].label == label }
        guard !found.isEmpty else {
            let guess = label.flatMap { FlowSyntax.closest($0, in: sameEnds.map { messages[$0].label }) }
            return fail("no message `\(token)` before this line" + FlowSyntax.didYouMean(guess.map { "\(a) -> \(b): \($0)" }))
        }
        return ((verb == "focus" ? [a, b] : []) + found.map(messageID), [])
    }

    private static func readLine(_ line: FlowLine, step: Int, doc: inout FlowItemDoc, state st: inout State) -> Bool {
        let s = line.text
        if let open = st.openGroup, st.groups[open].enter != step {
            doc.fail(st.groups[open].line, "close group `\(st.groups[open].id)` with `}` before starting a new step")
            st.openGroup = nil
        }

        if s == "}" {
            if st.openGroup == nil {
                doc.fail(line.number, "`}` without an open group")
            } else {
                st.openGroup = nil
            }
            return true
        }

        let word = FlowSyntax.leadingWord(s)
        let rest = word.isEmpty ? s : s.dropFirst(word.count).trimmingCharacters(in: .whitespaces)

        if word == "unit", !rest.hasPrefix(":"), !rest.hasPrefix("=") {
            doc.fail(line.number, "`sequence` has no numbers and does not use `unit`")
            return true
        }

        if word == "group", !rest.hasPrefix(":"), !rest.hasPrefix("=") {
            readGroup(rest, line: line.number, step: step, doc: &doc, state: &st)
            return true
        }

        if word == "note", !rest.hasPrefix(":"), !rest.hasPrefix("=") {
            readNote(rest, line: line.number, step: step, doc: &doc, state: &st)
            return true
        }

        if word == "send", !rest.hasPrefix(":"), !rest.hasPrefix("=") {
            if step < 0 {
                doc.fail(line.number, "`send` only works inside a step")
                return true
            }
            readMessage(rest, line: line.number, step: step, isSend: true, doc: &doc, state: &st)
            return true
        }

        // Check for message arrows (or legacy arrow syntax) before participant declarations.
        if !reserved.contains(word) || rest.hasPrefix("->") || rest.hasPrefix("-->") || rest.hasPrefix("<->") {
            let block = FlowSyntax.attributeBlock(s)
            let withoutAttrs = block?.rest ?? s
            let colon = FlowSyntax.splitFirst(withoutAttrs, on: ":")
            let head = colon?.head ?? withoutAttrs
            if head.contains("->") || FlowSyntax.hasInvalidArrow(head) || FlowSyntax.legacyEdgeHint(head) != nil {
                readMessage(s, line: line.number, step: step, isSend: false, doc: &doc, state: &st)
                return true
            }
        }

        // Participant declaration: `id`, `id: Label`, or `id: Label {shape: ...}`.
        return readParticipant(s, line: line.number, step: step, doc: &doc, state: &st)
    }

    private static func readGroup(_ rest: String, line: Int, step: Int, doc: inout FlowItemDoc, state st: inout State) {
        let parsed = FlowSyntax.parseGroupHeader(rest, line: line)
        if let issue = parsed.issue {
            doc.issues.append(issue)
            return
        }
        if st.openGroup != nil {
            doc.fail(line, "groups cannot be nested")
            return
        }
        if doc.itemIndex(parsed.id) != nil || st.groupAt[parsed.id] != nil {
            doc.fail(line, "`\(parsed.id)` is already declared")
            return
        }
        if st.groups.count >= maxGroups {
            doc.fail(line, "a sequence diagram can have at most \(maxGroups) groups")
            return
        }
        let idx = st.groups.count
        st.groupAt[parsed.id] = idx
        st.openGroup = idx
        st.groups.append(Group(id: parsed.id, title: parsed.title, line: line, enter: step))
    }

    private static func readNote(_ rest: String, line: Int, step: Int, doc: inout FlowItemDoc, state st: inout State) {
        guard let split = FlowSyntax.splitFirst(rest, on: ":") else {
            doc.fail(line, "write a note as `note id: text`")
            return
        }
        let target = split.head
        let text = FlowSyntax.unquote(split.tail)
        if target.contains(",") {
            doc.fail(line, "a note attaches to one participant, write `note id: text`")
            return
        }
        guard knownParticipant(target, line: line, doc: &doc) else { return }
        guard !text.isEmpty else {
            doc.fail(line, "write text after `note \(target):`")
            return
        }
        if st.notes.count >= maxNotes {
            doc.fail(line, "a sequence diagram can have at most \(maxNotes) notes")
            return
        }
        let noteIdx = st.notes.count
        let eventIdx = st.events.count
        st.notes.append(Note(participant: target, text: text, enter: step, line: line, group: st.openGroup))
        st.events.append(.note(noteIdx))
        if let open = st.openGroup { st.groups[open].eventIndices.append(eventIdx) }
    }

    private static func readMessage(_ raw: String, line: Int, step: Int, isSend: Bool, doc: inout FlowItemDoc, state st: inout State) {
        var s = raw
        var attrs: [(key: String, value: String)] = []
        if let block = FlowSyntax.attributeBlock(s) {
            s = block.rest
            let parsed = FlowSyntax.parseAttributes(block.inner, line: line)
            doc.issues.append(contentsOf: parsed.issues)
            attrs = parsed.attrs
        }

        let split = FlowSyntax.splitFirst(s, on: ":")
        let head = split?.head ?? s
        let label = split.map { FlowSyntax.unquote($0.tail) } ?? ""

        var kind = FlowEdgeKind.forward
        var dashed = false
        for (key, value) in attrs {
            if key == "type" {
                if let found = FlowEdgeKind(rawValue: value) {
                    kind = found
                } else {
                    let guess = edgeKindAliases[value] ?? FlowSyntax.closest(value, in: edgeKinds)
                    doc.fail(line, "type must be one of \(edgeKinds.joined(separator: ", "))" + FlowSyntax.didYouMean(guess))
                }
            } else if key == "style" {
                if value == "dashed" || value == "solid" {
                    dashed = value == "dashed"
                } else {
                    doc.fail(line, "style must be `dashed` or `solid`")
                }
            } else {
                doc.fail(line, "messages take `type` or `style`, got `\(key)`")
            }
        }

        if let ids = FlowSyntax.arrowChain(head) {
            if ids.count != 2 {
                doc.fail(line, "write one message per line as `a -> b: label`")
                return
            }
            let a = ids[0], b = ids[1]
            let aOK = knownParticipant(a, line: line, doc: &doc)
            let bOK = knownParticipant(b, line: line, doc: &doc)
            guard aOK && bOK else { return }
            if st.messages.count >= maxMessages {
                doc.fail(line, "a sequence diagram can have at most \(maxMessages) messages")
                return
            }
            let msgIdx = st.messages.count
            let eventIdx = st.events.count
            st.messages.append(Message(
                from: a, to: b, label: label, kind: kind, dashed: dashed,
                enter: step, sendStep: step >= 0 ? step : nil, line: line, group: st.openGroup
            ))
            st.events.append(.message(msgIdx))
            if let open = st.openGroup { st.groups[open].eventIndices.append(eventIdx) }
            return
        }

        var hint = isSend ? " Write `send a -> b: label`." : " Write a message as `a -> b: label`."
        if FlowSyntax.hasInvalidArrow(head) || head.contains("==>") || head.contains("---") {
            hint = " Messages are written `a -> b: label`. Add `{style: dashed}` after it for a dashed line."
        } else if let legacy = FlowSyntax.legacyEdgeHint(head) {
            hint = legacy
        }
        doc.fail(line, "cannot read message `\(raw)`." + hint)
    }

    private static func readParticipant(_ raw: String, line: Int, step: Int, doc: inout FlowItemDoc, state st: inout State) -> Bool {
        var s = raw
        var attrs: [(key: String, value: String)] = []
        let attrBlock = FlowSyntax.attributeBlock(s)
        if let block = attrBlock {
            s = block.rest
        }

        let head: String
        let label: String
        if let colon = FlowSyntax.splitFirst(s, on: ":") {
            head = colon.head
            label = FlowSyntax.unquote(colon.tail)
        } else if let eq = FlowSyntax.splitFirst(s, on: "="), FlowSyntax.isID(eq.head) {
            doc.fail(line, "`\(eq.head)` does not take a number in a sequence diagram")
            return true
        } else {
            head = s
            label = ""
        }

        guard FlowSyntax.isID(head) else {
            return false
        }
        if reserved.contains(head) {
            doc.fail(line, "`\(head)` is a reserved word and cannot be a participant id")
            return true
        }
        if st.openGroup != nil {
            doc.fail(line, "declare participants outside groups")
            return true
        }
        if let existingGroup = st.groups.first(where: { $0.id == head }) {
            doc.fail(line, "`\(head)` is already declared on line \(existingGroup.line)")
            return true
        }

        if let block = attrBlock {
            let parsed = FlowSyntax.parseAttributes(block.inner, line: line)
            doc.issues.append(contentsOf: parsed.issues)
            attrs = parsed.attrs
        }

        var shape = FlowShape.box
        for (key, value) in attrs {
            if key != "shape" {
                doc.fail(line, "participants take `shape`, got `\(key)`")
            } else if shapes.contains(value), let known = FlowShape(rawValue: value) {
                shape = known
            } else {
                let guess = shapeAliases[value] ?? FlowSyntax.closest(value, in: shapes)
                doc.fail(line, "shape must be one of \(shapes.joined(separator: ", "))" + FlowSyntax.didYouMean(guess))
            }
        }

        let shown = label.isEmpty ? head : label
        let item = FlowItem(id: head, label: shown, enter: step, line: line)
        if doc.addItem(item, maxItems: maxParticipants) != nil {
            st.participantShapes[head] = shape
        }
        return true
    }

    private static func knownParticipant(_ id: String, line: Int, doc: inout FlowItemDoc) -> Bool {
        if doc.itemIndex(id) != nil { return true }
        let guess = FlowSyntax.closest(id, in: doc.items.map(\.id))
        let hint = guess.map { ", did you mean `\($0)`?" } ?? ". Declare it first: `\(id): Label`"
        doc.fail(line, "unknown participant `\(id)`" + hint)
        return false
    }

    // MARK: Layout

    private static func layout(doc: FlowItemDoc, state st: State) -> FlowScene {
        let pCount = doc.items.count
        let mCount = st.messages.count
        let nCount = st.notes.count
        let gCount = st.groups.count
        let pIndex = Dictionary(uniqueKeysWithValues: doc.items.enumerated().map { ($1.id, $0) })

        // Size participant boxes from all labels and tags across every step.
        let anyTagged = doc.items.contains { item in
            let shape = st.participantShapes[item.id] ?? .box
            return [.box, .pill, .database].contains(shape) && item.tags.contains { !$0.isEmpty }
        }
        let boxes: [(w: Double, h: Double, sink: Double, shape: FlowShape)] = doc.items.map { item in
            let shape = st.participantShapes[item.id] ?? .box
            let textW = max(
                item.labels.map { FlowText.width($0, size: FlowMetrics.labelSize, medium: true) }.max() ?? 0,
                item.tags.map { FlowText.width($0, size: FlowMetrics.tagSize, medium: false) }.max() ?? 0
            )
            let tagged = item.tags.contains { !$0.isEmpty }
            var w = max(84.0, textW + 32.0)
            var h = anyTagged ? 52.0 : 44.0
            switch shape {
            case .box, .start, .end, .table: break
            case .pill: w += 8
            case .database: h += 10
            case .diamond: w = max(108, textW + 64); h = tagged ? 76 : 60
            case .circle:
                let d = max(56, textW + 28)
                w = d; h = d
            }
            let sink = shape == .database ? FlowMetrics.databaseRy / 2 : 0
            return (w, h, sink, shape)
        }

        // Solve horizontal spacing between adjacent participants.
        var gaps = Array(repeating: 0.0, count: max(0, pCount - 1))
        for i in 0..<gaps.count {
            gaps[i] = boxes[i].w / 2 + boxes[i + 1].w / 2 + participantGap
        }

        func positions(from gaps: [Double]) -> [Double] {
            var xs = Array(repeating: 0.0, count: pCount)
            for i in 1..<pCount { xs[i] = xs[i - 1] + gaps[i - 1] }
            return xs
        }

        // Self-message loops reserve room to the right of their lifeline.
        var selfRightNeed = Array(repeating: 0.0, count: pCount)
        for msg in st.messages where msg.from == msg.to {
            guard let i = pIndex[msg.from] else { continue }
            let lw = msg.label.isEmpty ? 0 : FlowText.width(msg.label, size: FlowMetrics.edgeLabelSize, medium: true)
            let rightExtent = selfLoopW + 8 + (lw > 0 ? lw + 12 : 0)
            selfRightNeed[i] = max(selfRightNeed[i], rightExtent)
            if i < gaps.count {
                gaps[i] = max(gaps[i], rightExtent + 16)
            }
        }

        // Push participants apart so every message label fits comfortably between its endpoints.
        let orderedMsgs = st.messages.compactMap { msg -> (lo: Int, hi: Int, lw: Double)? in
            guard let a = pIndex[msg.from], let b = pIndex[msg.to], a != b, !msg.label.isEmpty else { return nil }
            return (min(a, b), max(a, b), FlowText.width(msg.label, size: FlowMetrics.edgeLabelSize, medium: true))
        }.sorted { ($0.hi - $0.lo) < ($1.hi - $1.lo) }

        for m in orderedMsgs {
            let need = m.lw + 28
            let current = gaps[m.lo..<m.hi].reduce(0, +)
            if current < need {
                let extra = (need - current) / Double(m.hi - m.lo)
                for k in m.lo..<m.hi { gaps[k] += extra }
            }
        }

        let xs = positions(from: gaps)
        let maxHeadH = boxes.map(\.h).max() ?? 44.0
        let headY = maxHeadH / 2

        let nodes: [FlowScene.Node] = zip(doc.items.indices, boxes).map { i, box in
            FlowScene.Node(x: xs[i], y: headY, d: FlowScene.outline(box.shape, w: box.w, h: box.h), sink: box.sink)
        }

        // Measure note widths.
        let noteWidths = st.notes.map { note in
            max(72.0, FlowText.width(note.text, size: FlowMetrics.tagSize, medium: false) + notePadX)
        }

        // Track which groups start and end at each event index.
        var groupStarts = Array(repeating: [Int](), count: st.events.count)
        var groupEnds = Array(repeating: [Int](), count: st.events.count)
        for (g, group) in st.groups.enumerated() {
            if let first = group.eventIndices.min(), let last = group.eventIndices.max() {
                groupStarts[first].append(g)
                groupEnds[last].append(g)
            }
        }

        // Place events top to bottom in exact source order.
        var curY = maxHeadH + topGapAfterHead
        var groupTop = Array(repeating: 0.0, count: gCount)
        var groupBottom = Array(repeating: 0.0, count: gCount)
        var edges = Array(repeating: FlowScene.Edge(lineHi: "", lineLo: "", lineBoth: "", lineNone: "",
                                                     headHi: "", headLo: "", lx: 0, ly: 0, anchor: "middle",
                                                     solid: true, inGroup: false), count: mCount)
        var noteRects = Array(repeating: FlowRect(x: 0, y: 0, w: 0, h: 0), count: nCount)

        var minX = xs.indices.map { xs[$0] - boxes[$0].w / 2 }.min() ?? 0
        var maxX = xs.indices.map { xs[$0] + max(boxes[$0].w / 2, selfRightNeed[$0]) }.max() ?? 0

        for (eIdx, event) in st.events.enumerated() {
            for g in groupStarts[eIdx] {
                groupTop[g] = curY
                curY += frameHeaderH
            }
            switch event {
            case .message(let mIdx):
                let msg = st.messages[mIdx]
                let fromIdx = pIndex[msg.from] ?? 0
                let toIdx = pIndex[msg.to] ?? 0
                if fromIdx == toIdx {
                    let topY = curY + 12.0
                    let botY = topY + selfLoopH
                    let x0 = xs[fromIdx]
                    let pts = [
                        FlowPoint(x: x0, y: topY),
                        FlowPoint(x: x0 + selfLoopW, y: topY),
                        FlowPoint(x: x0 + selfLoopW, y: botY),
                        FlowPoint(x: x0, y: botY),
                    ]
                    let lx = x0 + selfLoopW + 8
                    let ly = (topY + botY) / 2
                    edges[mIdx] = FlowScene.Edge(
                        lineHi: FlowScene.line(pts, trimStart: false, trimEnd: true),
                        lineLo: FlowScene.line(pts, trimStart: true, trimEnd: false),
                        lineBoth: FlowScene.line(pts, trimStart: true, trimEnd: true),
                        lineNone: FlowScene.line(pts, trimStart: false, trimEnd: false),
                        headHi: FlowScene.head(pts, atEnd: true),
                        headLo: FlowScene.head(pts, atEnd: false),
                        lx: lx, ly: ly, anchor: "start",
                        solid: !msg.dashed, inGroup: msg.group != nil
                    )
                    if !msg.label.isEmpty {
                        maxX = max(maxX, lx + FlowText.width(msg.label, size: FlowMetrics.edgeLabelSize, medium: true) + 4)
                    } else {
                        maxX = max(maxX, x0 + selfLoopW + 6)
                    }
                    curY = botY + 14.0
                } else {
                    let above = msg.label.isEmpty ? 12.0 : 22.0
                    let arrowY = curY + above
                    let pts = [FlowPoint(x: xs[fromIdx], y: arrowY), FlowPoint(x: xs[toIdx], y: arrowY)]
                    let lo = min(fromIdx, toIdx), hi = max(fromIdx, toIdx)
                    let lx = messageLabelX(xs: xs, lo: lo, hi: hi, from: fromIdx, label: msg.label)
                    edges[mIdx] = FlowScene.Edge(
                        lineHi: FlowScene.line(pts, trimStart: false, trimEnd: true),
                        lineLo: FlowScene.line(pts, trimStart: true, trimEnd: false),
                        lineBoth: FlowScene.line(pts, trimStart: true, trimEnd: true),
                        lineNone: FlowScene.line(pts, trimStart: false, trimEnd: false),
                        headHi: FlowScene.head(pts, atEnd: true),
                        headLo: FlowScene.head(pts, atEnd: false),
                        lx: lx, ly: arrowY - 11.0, anchor: "middle",
                        solid: !msg.dashed, inGroup: msg.group != nil
                    )
                    curY = arrowY + 14.0
                }
            case .note(let nIdx):
                let note = st.notes[nIdx]
                let pIdx = pIndex[note.participant] ?? 0
                let nw = noteWidths[nIdx]
                let topY = curY + 8.0
                let rect = FlowRect(x: xs[pIdx] - nw / 2, y: topY, w: nw, h: noteH)
                noteRects[nIdx] = rect
                minX = min(minX, rect.x)
                maxX = max(maxX, rect.x + rect.w)
                curY = topY + noteH + 12.0
            }
            for g in groupEnds[eIdx] {
                groupBottom[g] = curY + 2
                curY += frameAfterH
            }
        }

        let lifelineBottom = curY + 4.0

        // Compute group frame rectangles.
        var groupRects = Array(repeating: FlowRect(x: 0, y: 0, w: 0, h: 0), count: gCount)
        var groupTitleWidths = Array(repeating: 0.0, count: gCount)
        for (g, group) in st.groups.enumerated() {
            var gx0 = Double.infinity
            var gx1 = -Double.infinity
            for eIdx in group.eventIndices {
                switch st.events[eIdx] {
                case .message(let mIdx):
                    let msg = st.messages[mIdx]
                    let a = pIndex[msg.from] ?? 0, b = pIndex[msg.to] ?? 0
                    gx0 = min(gx0, xs[a], xs[b])
                    gx1 = max(gx1, xs[a], xs[b])
                    if a == b {
                        let lw = msg.label.isEmpty ? 0 : FlowText.width(msg.label, size: FlowMetrics.edgeLabelSize, medium: true)
                        gx1 = max(gx1, xs[a] + selfLoopW + 8 + lw)
                    }
                case .note(let nIdx):
                    let r = noteRects[nIdx]
                    gx0 = min(gx0, r.x)
                    gx1 = max(gx1, r.x + r.w)
                }
            }
            if !gx0.isFinite { gx0 = 0; gx1 = 80 }
            let titleW = FlowText.width(group.title, size: FlowMetrics.tagSize, medium: false)
            groupTitleWidths[g] = titleW
            let left = gx0 - framePadX
            let right = max(gx1 + framePadX, left + titleW + 24)
            groupRects[g] = FlowRect(x: left, y: groupTop[g], w: right - left, h: groupBottom[g] - groupTop[g])
            minX = min(minX, left)
            maxX = max(maxX, right)
        }

        // Marks layout:
        //   0..<pCount                           : lifelines (.grid, .back)
        //   pCount ..< pCount+gCount             : group frames (.frame, .back)
        //   pCount+gCount ..< pCount+2*gCount    : group titles (.note, .front)
        //   ... + 0..<nCount                     : note boxes (.frame, .front)
        //   ... + 0..<nCount                     : note texts (.note, .front)
        var marks: [FlowScene.Mark] = []
        marks.reserveCapacity(pCount + gCount * 2 + nCount * 2)
        for _ in 0..<pCount { marks.append(.init(role: .grid, layer: .back)) }
        for _ in 0..<gCount { marks.append(.init(role: .frame, layer: .back)) }
        for _ in 0..<gCount { marks.append(.init(role: .note, layer: .front, anchor: "start")) }
        for _ in 0..<nCount { marks.append(.init(role: .frame, layer: .front)) }
        for _ in 0..<nCount { marks.append(.init(role: .note, layer: .front, anchor: "middle")) }

        let groupFramePaths = groupRects.map { roundedRectPath(x: $0.x, y: $0.y, w: $0.w, h: $0.h, r: 5) }
        let noteBoxPaths = noteRects.map { roundedRectPath(x: $0.x, y: $0.y, w: $0.w, h: $0.h, r: 4) }

        let itemStates = doc.states()
        var steps: [FlowScene.Step] = []
        steps.reserveCapacity(itemStates.count)

        var messageTones: [String: FlowTone] = [:]
        for (stepIdx, state) in itemStates.enumerated() {
            var focusedMessages = Set<String>()
            for op in (stepIdx == 0 ? doc.preOps : []) + (stepIdx < doc.steps.count ? doc.steps[stepIdx].ops : []) {
                switch op {
                case .mark(let ids, let tone): for id in ids { messageTones[id] = tone }
                case .focus(let ids): focusedMessages.formUnion(ids.filter { $0.hasPrefix("#") })
                default: break
                }
            }
            let pVisible = state.items.map(\.visible)
            let pDim = state.items.map(\.dim)
            let hasFocus = pDim.contains(true)

            var sends: [FlowScene.Send] = []
            var liveParticipants = Set<Int>()
            let edgeStates: [FlowScene.EdgeState] = st.messages.enumerated().map { mIdx, msg in
                let a = pIndex[msg.from] ?? 0
                let b = pIndex[msg.to] ?? 0
                let visible = msg.enter <= stepIdx && pVisible[a] && pVisible[b]
                let isSentNow = visible && msg.sendStep == stepIdx
                if isSentNow {
                    liveParticipants.insert(a)
                    liveParticipants.insert(b)
                    let forward = msg.kind != .backward
                    sends.append(FlowScene.Send(
                        edge: mIdx,
                        forward: forward,
                        to: forward ? b : a,
                        from: forward ? a : b
                    ))
                }
                let focused = focusedMessages.isEmpty ? !hasFocus || (!pDim[a] && !pDim[b]) : focusedMessages.contains(messageID(mIdx))
                let dim = !isSentNow && !focused
                return FlowScene.EdgeState(
                    on: visible,
                    dim: dim,
                    live: isSentNow,
                    label: msg.label,
                    heads: heads(for: msg.kind),
                    tone: messageTones[messageID(mIdx)]?.rawValue
                )
            }

            // Reconcile active participants with any messages sent in this step.
            var nodeStates: [FlowScene.NodeState] = state.items.enumerated().map { i, item in
                let active = if !liveParticipants.isEmpty && !hasFocus {
                    liveParticipants.contains(i) || (doc.steps.isEmpty ? true : item.active)
                } else {
                    item.active
                }
                return FlowScene.NodeState(
                    on: item.visible,
                    dim: item.dim,
                    label: item.label,
                    tag: item.tag,
                    tone: item.tone?.rawValue,
                    active: active
                )
            }
            if !liveParticipants.isEmpty && !hasFocus && doc.steps.count > 0 {
                // If FlowItems fell back to "all active" because no item changed, keep only the senders/receivers active.
                let allActive = nodeStates.enumerated().allSatisfy { !$0.element.on || $0.element.active }
                if allActive {
                    for i in nodeStates.indices {
                        nodeStates[i].active = liveParticipants.contains(i)
                    }
                }
            }

            let noteVisible: [Bool] = st.notes.map { note in
                let p = pIndex[note.participant] ?? 0
                return note.enter <= stepIdx && pVisible[p]
            }
            let noteDim: [Bool] = st.notes.map { note in
                let p = pIndex[note.participant] ?? 0
                return pDim[p]
            }

            // Group visibility and dim state derived from contained events.
            var groupStates: [FlowScene.MarkState] = []
            var groupTitleStates: [FlowScene.MarkState] = []
            groupStates.reserveCapacity(gCount)
            groupTitleStates.reserveCapacity(gCount)
            for (g, group) in st.groups.enumerated() {
                var anyOn = false
                var anyBright = false
                for eIdx in group.eventIndices {
                    switch st.events[eIdx] {
                    case .message(let mIdx):
                        if edgeStates[mIdx].on {
                            anyOn = true
                            if !edgeStates[mIdx].dim { anyBright = true }
                        }
                    case .note(let nIdx):
                        if noteVisible[nIdx] {
                            anyOn = true
                            if !noteDim[nIdx] { anyBright = true }
                        }
                    }
                }
                let dim = hasFocus && !anyBright
                let r = groupRects[g]
                groupStates.append(FlowScene.MarkState(on: anyOn, dim: dim, d: groupFramePaths[g], active: !dim))
                groupTitleStates.append(FlowScene.MarkState(on: anyOn, dim: dim, text: group.title, x: r.x + 10, y: r.y + 13, active: !dim))
            }

            // Break each lifeline behind visible notes and frame titles so text stays crisp without a stroke behind it.
            var lifelineStates: [FlowScene.MarkState] = []
            lifelineStates.reserveCapacity(pCount)
            for i in 0..<pCount {
                let lx = xs[i]
                var gaps: [(Double, Double)] = []
                for nIdx in 0..<nCount where noteVisible[nIdx] {
                    let r = noteRects[nIdx]
                    if lx >= r.x - 1 && lx <= r.x + r.w + 1 {
                        gaps.append((r.y - 1, r.y + r.h + 1))
                    }
                }
                for g in 0..<gCount where groupTitleStates[g].on {
                    let r = groupRects[g]
                    let tx0 = r.x + 6
                    let tx1 = r.x + 14 + groupTitleWidths[g]
                    if lx >= tx0 && lx <= tx1 {
                        gaps.append((r.y + 0.5, r.y + 22))
                    }
                }
                let top = headY + boxes[i].h / 2
                let d = lifelinePath(x: lx, top: top, bottom: lifelineBottom, gaps: gaps)
                lifelineStates.append(FlowScene.MarkState(on: pVisible[i], dim: pDim[i], d: d, active: false))
            }

            var noteBoxStates: [FlowScene.MarkState] = []
            var noteTextStates: [FlowScene.MarkState] = []
            noteBoxStates.reserveCapacity(nCount)
            noteTextStates.reserveCapacity(nCount)
            for nIdx in 0..<nCount {
                let note = st.notes[nIdx]
                let r = noteRects[nIdx]
                let on = noteVisible[nIdx]
                let dim = noteDim[nIdx]
                let active = (stepIdx < doc.steps.count && note.enter == stepIdx) || !dim
                noteBoxStates.append(FlowScene.MarkState(on: on, dim: dim, d: noteBoxPaths[nIdx], active: active))
                noteTextStates.append(FlowScene.MarkState(on: on, dim: dim, text: note.text, x: r.x + r.w / 2, y: r.y + r.h / 2, active: active))
            }

            steps.append(FlowScene.Step(
                title: stepIdx < doc.steps.count ? doc.steps[stepIdx].title : "",
                caption: stepIdx < doc.steps.count ? doc.steps[stepIdx].caption : "",
                nodes: nodeStates,
                edges: edgeStates,
                groups: [],
                sends: sends,
                marks: lifelineStates + groupStates + groupTitleStates + noteBoxStates + noteTextStates
            ))
        }

        let bx = (minX - margin).rounded(.down)
        let by = (headY - maxHeadH / 2 - margin).rounded(.down)
        let bw = ((maxX + margin) - bx).rounded(.up)
        let bh = ((lifelineBottom + margin) - by).rounded(.up)
        let titleWidth = doc.steps.map { FlowText.width($0.title, size: FlowMetrics.tagSize, medium: true) }.max() ?? 0

        return FlowScene(
            x: bx, y: by, w: bw, h: bh,
            stepped: !doc.steps.isEmpty,
            titleWidth: titleWidth,
            nodes: nodes,
            edges: edges,
            groups: [],
            marks: marks,
            steps: steps
        )
    }

    private static func messageLabelX(xs: [Double], lo: Int, hi: Int, from: Int, label: String) -> Double {
        let mid = (xs[lo] + xs[hi]) / 2
        if hi - lo <= 1 || label.isEmpty { return mid }
        let lw = FlowText.width(label, size: FlowMetrics.edgeLabelSize, medium: true)
        // Prefer placing a multi-hop label inside a gap near its sender so it avoids intermediate lifelines.
        var best: (x: Double, dist: Double)?
        for k in lo..<hi {
            let gapW = xs[k + 1] - xs[k]
            if gapW >= lw + 16 {
                let cx = (xs[k] + xs[k + 1]) / 2
                let d = abs(cx - xs[from])
                if best == nil || d < best!.dist {
                    best = (cx, d)
                }
            }
        }
        return best?.x ?? mid
    }

    private static func heads(for kind: FlowEdgeKind) -> String {
        switch kind {
        case .forward: "hi"
        case .backward: "lo"
        case .bidirectional: "both"
        case .undirected: "none"
        }
    }

    private static func roundedRectPath(x: Double, y: Double, w: Double, h: Double, r: Double) -> String {
        let nr = min(r, max(0, w / 2), max(0, h / 2))
        let x1 = FlowScene.n(x + nr), x2 = FlowScene.n(x + w - nr), xr = FlowScene.n(x + w), xl = FlowScene.n(x)
        let y1 = FlowScene.n(y + nr), y2 = FlowScene.n(y + h - nr), yb = FlowScene.n(y + h), yt = FlowScene.n(y)
        let rs = FlowScene.n(nr)
        return "M\(x1),\(yt)H\(x2)A\(rs),\(rs) 0 0 1 \(xr),\(y1)V\(y2)A\(rs),\(rs) 0 0 1 \(x2),\(yb)H\(x1)A\(rs),\(rs) 0 0 1 \(xl),\(y2)V\(y1)A\(rs),\(rs) 0 0 1 \(x1),\(yt)Z"
    }

    private static func lifelinePath(x: Double, top: Double, bottom: Double, gaps: [(Double, Double)]) -> String {
        guard bottom > top else { return "" }
        let merged = gaps.filter { $0.1 > top && $0.0 < bottom }.sorted { $0.0 < $1.0 }
        var segments: [(Double, Double)] = []
        var cur = top
        for (g0, g1) in merged {
            let s = max(top, g0), e = min(bottom, g1)
            if s > cur + 1 { segments.append((cur, s)) }
            cur = max(cur, e)
        }
        if bottom > cur + 1 { segments.append((cur, bottom)) }
        let nx = FlowScene.n(x)
        return segments.map { "M\(nx),\(FlowScene.n($0.0))V\(FlowScene.n($0.1))" }.joined()
    }
}
