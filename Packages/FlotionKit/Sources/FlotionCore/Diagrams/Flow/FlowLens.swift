import Foundation

extension FlowScene {
    /// Interactive metadata resolved in Swift so the player only displays it. `nil` means the figure does not answer to pointing.
    public struct Lens: Codable, Sendable, Equatable {
        public var hint: String
        public var parts: [Part]
        public var tool: Tool?
        public var walk: Walk?

        public init(hint: String, parts: [Part], tool: Tool? = nil, walk: Walk? = nil) {
            self.hint = hint
            self.parts = parts
            self.tool = tool
            self.walk = walk
        }
    }

    public struct Part: Codable, Sendable, Equatable {
        /// Stable across steps.
        public var key: String
        /// Spoken by VoiceOver.
        public var name: String
        /// Elements that light up for this part.
        public var own: [Ref]
        /// Direct predecessors only; the player walks them to light a path.
        public var before: [Link]
        /// Larger target in viewBox points when the drawing is small.
        public var hit: Rect?

        public init(key: String, name: String, own: [Ref], before: [Link] = [], hit: Rect? = nil) {
            self.key = key
            self.name = name
            self.own = own
            self.before = before
            self.hit = hit
        }
    }

    public struct Link: Codable, Sendable, Equatable {
        public var part: Int
        public var via: Ref?

        public init(part: Int, via: Ref? = nil) {
            self.part = part
            self.via = via
        }
    }

    public enum Ref: Codable, Sendable, Equatable, Hashable {
        case node(Int)
        case edge(Int)
        case group(Int)
        case mark(Int)
        case row(node: Int, row: Int)

        public func encode(to encoder: Encoder) throws {
            var c = encoder.unkeyedContainer()
            switch self {
            case .node(let i):
                try c.encode("n")
                try c.encode(i)
            case .edge(let i):
                try c.encode("e")
                try c.encode(i)
            case .group(let i):
                try c.encode("g")
                try c.encode(i)
            case .mark(let i):
                try c.encode("m")
                try c.encode(i)
            case .row(let node, let row):
                try c.encode("r")
                try c.encode(node)
                try c.encode(row)
            }
        }

        public init(from decoder: Decoder) throws {
            var c = try decoder.unkeyedContainer()
            let kind = try c.decode(String.self)
            switch kind {
            case "n": self = .node(try c.decode(Int.self))
            case "e": self = .edge(try c.decode(Int.self))
            case "g": self = .group(try c.decode(Int.self))
            case "m": self = .mark(try c.decode(Int.self))
            case "r": self = .row(node: try c.decode(Int.self), row: try c.decode(Int.self))
            default:
                throw DecodingError.dataCorruptedError(in: c, debugDescription: "unknown FlowScene.Ref kind '\(kind)'")
            }
        }
    }

    public struct Say: Codable, Sendable, Equatable {
        public var lead: String
        public var body: String

        public init(lead: String, body: String) {
            self.lead = lead
            self.body = body
        }
    }

    public struct Rect: Codable, Sendable, Equatable {
        public var x: Double
        public var y: Double
        public var w: Double
        public var h: Double

        public init(x: Double, y: Double, w: Double, h: Double) {
            self.x = x
            self.y = y
            self.w = w
            self.h = h
        }
    }

    public struct Beat: Codable, Sendable, Equatable {
        public var part: Int
        public var edge: Ref?
        public var hold: Int?

        public init(part: Int, edge: Ref? = nil, hold: Int? = nil) {
            self.part = part
            self.edge = edge
            self.hold = hold
        }
    }

    public enum Walk: Codable, Sendable, Equatable {
        case graph(start: Int)
        case list([Beat])
        case sweep(from: Double, to: Double)
    }

    /// One optional special behavior a form may attach to its lens.
    public enum Tool: Codable, Sendable, Equatable {
        case rows
        case grips
        case ruler
        case sum
        case compare
        case quarters
        case zoom
        case moment
        case fold
        case share
        case regions

        public var name: String {
            switch self {
            case .rows: "rows"
            case .grips: "grips"
            case .ruler: "ruler"
            case .sum: "sum"
            case .compare: "compare"
            case .quarters: "quarters"
            case .zoom: "zoom"
            case .moment: "moment"
            case .fold: "fold"
            case .share: "share"
            case .regions: "regions"
            }
        }
    }

    // MARK: Ordinary flow graph lens

    static func buildGraphLens(diagram: FlowDiagram, layout: FlowLayout, states: [FlowState]) -> (lens: Lens, says: [[Say?]])? {
        guard !diagram.nodes.isEmpty else { return nil }

        let nodeIndex = Dictionary(uniqueKeysWithValues: diagram.nodes.enumerated().map { ($1.id, $0) })
        let minHit = 24.0

        func nodeFallbackName(_ node: FlowNode, stateLabel: String) -> String {
            if !stateLabel.isEmpty { return stateLabel }
            if !node.label.isEmpty { return node.label }
            switch node.shape {
            case .start: return "Start"
            case .end: return "End"
            default: return node.id
            }
        }

        var parts: [Part] = []
        var nodePartIndex: [Int] = Array(repeating: 0, count: diagram.nodes.count)

        // Nodes
        for (i, node) in diagram.nodes.enumerated() {
            let box = layout.nodes[i]
            let hit: Rect?
            if node.shape == .start || node.shape == .end || box.w < minHit || box.h < minHit {
                let hw = max(box.w, minHit) / 2
                let hh = max(box.h, minHit) / 2
                hit = Rect(x: box.x - hw, y: box.y - hh, w: hw * 2, h: hh * 2)
            } else {
                hit = nil
            }
            nodePartIndex[i] = parts.count
            parts.append(Part(
                key: "n:\(node.id)",
                name: nodeFallbackName(node, stateLabel: node.label),
                own: [.node(i)],
                before: [],
                hit: hit
            ))
        }

        // Table rows
        var rowParts: [(partIndex: Int, nodeIndex: Int, rowIndex: Int)] = []
        for (i, node) in diagram.nodes.enumerated() where node.shape == .table {
            let box = layout.nodes[i]
            let headerH = box.tableHeaderH ?? FlowMetrics.tableHeader
            let rowH = box.tableRowH ?? FlowMetrics.tableRow
            let topY = box.y - box.h / 2
            let leftX = box.x - box.w / 2
            for (r, row) in node.rows.enumerated() {
                let ry = topY + headerH + Double(r) * rowH
                let centerY = ry + rowH / 2
                let hitH = max(rowH, minHit)
                let rowName = row.type.isEmpty ? row.name : "\(row.name) (\(row.type))"
                let partIdx = parts.count
                parts.append(Part(
                    key: "r:\(node.id):\(r)",
                    name: rowName,
                    own: [.row(node: i, row: r)],
                    before: [Link(part: nodePartIndex[i], via: nil)],
                    hit: Rect(x: leftX, y: centerY - hitH / 2, w: box.w, h: hitH)
                ))
                rowParts.append((partIdx, i, r))
            }
        }

        // Labeled edges (in at least one step)
        var edgeParts: [(partIndex: Int, edgeIndex: Int)] = []
        for (eIdx, edge) in diagram.edges.enumerated() {
            let hasLabel = edge.labels.contains { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            guard hasLabel else { continue }
            let path = layout.edges[eIdx]
            let w = max(minHit, path.labelWidth + 12)
            let h = minHit
            let hitX: Double = switch path.labelAnchor {
            case .start: path.label.x - 6
            case .end: path.label.x - w + 6
            case .middle: path.label.x - w / 2
            }
            let hit = Rect(x: hitX, y: path.label.y - h / 2, w: w, h: h)
            var before: [Link] = []
            if let fromIdx = nodeIndex[edge.from], let toIdx = nodeIndex[edge.to] {
                switch edge.kind {
                case .forward:
                    before = [Link(part: nodePartIndex[fromIdx], via: nil)]
                case .backward:
                    before = [Link(part: nodePartIndex[toIdx], via: nil)]
                case .bidirectional, .undirected:
                    before = []
                }
            }
            let label = edge.label.trimmingCharacters(in: .whitespaces)
            let srcName = nodeIndex[edge.from].map { nodeFallbackName(diagram.nodes[$0], stateLabel: diagram.nodes[$0].label) } ?? edge.from
            let dstName = nodeIndex[edge.to].map { nodeFallbackName(diagram.nodes[$0], stateLabel: diagram.nodes[$0].label) } ?? edge.to
            let partIdx = parts.count
            parts.append(Part(
                key: "e:\(eIdx)",
                name: label.isEmpty ? "\(srcName) to \(dstName)" : label,
                own: [.edge(eIdx)],
                before: before,
                hit: hit
            ))
            edgeParts.append((partIdx, eIdx))
        }

        // Groups with a visible title
        var groupParts: [(partIndex: Int, groupIndex: Int)] = []
        for (gIdx, group) in diagram.groups.enumerated() {
            guard let box = layout.groups[gIdx], !group.title.isEmpty else { continue }
            let memberSet = Set(group.members)
            let memberIdxs = group.members.compactMap { nodeIndex[$0] }
            let internalEdges = diagram.edges.indices.filter { eIdx in
                memberSet.contains(diagram.edges[eIdx].from) && memberSet.contains(diagram.edges[eIdx].to)
            }
            let titleW = FlowText.width(group.title, size: 12, medium: false)
            let hit = Rect(x: box.x + 6, y: box.y + 4, w: max(minHit, titleW + 16), h: minHit)
            let own: [Ref] = [.group(gIdx)] + memberIdxs.map { .node($0) } + internalEdges.map { .edge($0) }
            let partIdx = parts.count
            parts.append(Part(
                key: "g:\(group.id)",
                name: group.title,
                own: own,
                before: [],
                hit: hit
            ))
            groupParts.append((partIdx, gIdx))
        }

        // Populate direct predecessors for nodes, leaving out flipped (loop-closing) and self edges.
        for (eIdx, edge) in diagram.edges.enumerated() {
            guard !edge.isSelfLoop, !layout.edges[eIdx].flipped,
                  let fromIdx = nodeIndex[edge.from], let toIdx = nodeIndex[edge.to] else { continue }
            switch edge.kind {
            case .forward:
                parts[nodePartIndex[toIdx]].before.append(Link(part: nodePartIndex[fromIdx], via: .edge(eIdx)))
            case .backward:
                parts[nodePartIndex[fromIdx]].before.append(Link(part: nodePartIndex[toIdx], via: .edge(eIdx)))
            case .bidirectional, .undirected:
                break
            }
        }

        // Per-step answers
        func sayForStep(_ state: FlowState) -> [Say] {
            var out = Array(repeating: Say(lead: "Step", body: ""), count: parts.count)
            func nameOf(_ idx: Int) -> String {
                nodeFallbackName(diagram.nodes[idx], stateLabel: state.nodes[idx].label)
            }

            // Nodes
            for i in diagram.nodes.indices {
                let lead = nameOf(i)
                var incoming: [(src: Int, label: String, flipped: Bool)] = []
                var outgoing: [(dst: Int, label: String, flipped: Bool)] = []
                var selfLoops: [String] = []
                var symmetric: [Int] = []
                for (eIdx, edge) in diagram.edges.enumerated() {
                    guard state.edges[eIdx].visible,
                          let f = nodeIndex[edge.from], let t = nodeIndex[edge.to] else { continue }
                    let lbl = state.edges[eIdx].label.trimmingCharacters(in: .whitespaces)
                    let flipped = layout.edges[eIdx].flipped
                    if f == i && t == i {
                        selfLoops.append(lbl)
                        continue
                    }
                    switch edge.kind {
                    case .forward:
                        if t == i { incoming.append((f, lbl, flipped)) }
                        if f == i { outgoing.append((t, lbl, flipped)) }
                    case .backward:
                        if f == i { incoming.append((t, lbl, flipped)) }
                        if t == i { outgoing.append((f, lbl, flipped)) }
                    case .bidirectional, .undirected:
                        if f == i { symmetric.append(t) }
                        if t == i { symmetric.append(f) }
                    }
                }

                let startSentence: String
                if incoming.isEmpty {
                    if outgoing.isEmpty && symmetric.isEmpty && selfLoops.isEmpty {
                        startSentence = "No arrows connect here."
                    } else if outgoing.isEmpty && selfLoops.isEmpty {
                        startSentence = "Connects to \(cappedList(uniqueNames(symmetric, nameOf)))."
                    } else {
                        startSentence = "The flow starts here."
                    }
                } else if incoming.count == 1 {
                    let inc = incoming[0]
                    let src = nameOf(inc.src)
                    if !inc.label.isEmpty {
                        if src.hasSuffix("?") {
                            startSentence = "Comes from \(src) when the answer is \(finish(inc.label))"
                        } else {
                            startSentence = "Comes from \(src) via \(finish(inc.label))"
                        }
                    } else {
                        startSentence = "Comes from \(finish(src))"
                    }
                } else {
                    let ordered = incoming.filter { !$0.flipped } + incoming.filter { $0.flipped }
                    startSentence = "Comes from \(finish(cappedList(uniqueNames(ordered.map(\.src), nameOf))))"
                }

                let nextSentence: String
                if outgoing.isEmpty {
                    if !incoming.isEmpty && symmetric.isEmpty {
                        nextSentence = selfLoops.isEmpty ? " The flow ends here." : " Loops to itself."
                    } else if !symmetric.isEmpty && !incoming.isEmpty {
                        nextSentence = " Connects to \(finish(cappedList(uniqueNames(symmetric, nameOf))))"
                    } else {
                        nextSentence = selfLoops.isEmpty ? "" : " Loops to itself."
                    }
                } else if outgoing.count == 1 {
                    let outEdge = outgoing[0]
                    let dst = nameOf(outEdge.dst)
                    if outEdge.flipped {
                        nextSentence = " Leads back to \(finish(dst))"
                    } else if !outEdge.label.isEmpty {
                        nextSentence = " \(capitalize(outEdge.label)) leads to \(finish(dst))"
                    } else {
                        nextSentence = " Leads to \(finish(dst))"
                    }
                } else if outgoing.count == 2 && outgoing.allSatisfy({ !$0.label.isEmpty }) {
                    let a = outgoing[0], b = outgoing[1]
                    let pair = " \(capitalize(a.label)) leads \(a.flipped ? "back " : "")to \(nameOf(a.dst)), \(b.label) leads \(b.flipped ? "back " : "")to \(finish(nameOf(b.dst)))"
                    if FlowText.lines(lead + "  " + startSentence + pair, size: 14, width: 290, boldPrefix: lead.utf16.count) <= 2 {
                        nextSentence = pair
                    } else {
                        nextSentence = " Leads to \(finish(cappedList(uniqueNames(outgoing.map(\.dst), nameOf))))"
                    }
                } else {
                    nextSentence = " Leads to \(finish(cappedList(uniqueNames(outgoing.map(\.dst), nameOf))))"
                }

                var body = (startSentence + nextSentence).trimmingCharacters(in: .whitespaces)
                // Keep answers concise so they stay within two lines at 390 pt.
                if FlowText.lines(lead + "  " + body, size: 14, width: 290, boldPrefix: lead.utf16.count) > 2 && incoming.count == 1 && !incoming[0].label.isEmpty {
                    let shortStart = "Comes from \(finish(nameOf(incoming[0].src)))"
                    body = (shortStart + nextSentence).trimmingCharacters(in: .whitespaces)
                }
                out[nodePartIndex[i]] = Say(lead: lead, body: body)
            }

            // Table rows
            for (partIdx, i, r) in rowParts {
                let row = diagram.nodes[i].rows[r]
                let tableName = nameOf(i)
                let lead = row.type.isEmpty ? row.name : "\(row.name): \(row.type)"
                let incoming = diagram.edges.enumerated().compactMap { eIdx, edge -> Int? in
                    guard state.edges[eIdx].visible, !edge.isSelfLoop, !layout.edges[eIdx].flipped,
                          let f = nodeIndex[edge.from], let t = nodeIndex[edge.to] else { return nil }
                    if edge.kind == .forward && t == i { return f }
                    if edge.kind == .backward && f == i { return t }
                    return nil
                }
                let body: String
                if incoming.isEmpty {
                    body = "Row in \(finish(tableName))"
                } else {
                    let short = "Row in \(tableName). From \(finish(cappedList(uniqueNames(incoming, nameOf))))"
                    body = FlowText.lines(lead + "  " + short, size: 14, width: 290, boldPrefix: lead.utf16.count) <= 2
                        ? short : "Row in \(finish(tableName))"
                }
                out[partIdx] = Say(lead: lead, body: body)
            }

            // Labeled edges
            for (partIdx, eIdx) in edgeParts {
                let edge = diagram.edges[eIdx]
                let srcIdx = nodeIndex[edge.from]
                let dstIdx = nodeIndex[edge.to]
                let src = srcIdx.map(nameOf) ?? edge.from
                let dst = dstIdx.map(nameOf) ?? edge.to
                let lbl = state.edges[eIdx].label.trimmingCharacters(in: .whitespaces)
                let lead = lbl.isEmpty ? "\(src) → \(dst)" : lbl
                let body: String
                if edge.isSelfLoop {
                    body = "Loops on \(finish(src))"
                } else {
                    switch edge.kind {
                    case .forward:
                        body = layout.edges[eIdx].flipped
                            ? "Loops back from \(src) to \(finish(dst))"
                            : "From \(src) to \(finish(dst))"
                    case .backward:
                        body = layout.edges[eIdx].flipped
                            ? "Loops back from \(dst) to \(finish(src))"
                            : "From \(dst) to \(finish(src))"
                    case .bidirectional:
                        body = "Two-way between \(src) and \(finish(dst))"
                    case .undirected:
                        body = "Links \(src) and \(finish(dst))"
                    }
                }
                out[partIdx] = Say(lead: lead, body: body)
            }

            // Groups
            for (partIdx, gIdx) in groupParts {
                let group = diagram.groups[gIdx]
                let visibleMembers = group.members.compactMap { id -> Int? in
                    guard let idx = nodeIndex[id], state.nodes[idx].visible else { return nil }
                    return idx
                }
                let lead = group.title
                let body = visibleMembers.isEmpty
                    ? "Empty group."
                    : "Group: \(finish(cappedList(uniqueNames(visibleMembers, nameOf))))"
                out[partIdx] = Say(lead: lead, body: body)
            }

            return out
        }

        var prevSays: [Say]? = nil
        let stepSays: [[Say?]] = states.map { state in
            let current = sayForStep(state)
            let diff: [Say?] = current.enumerated().map { idx, say in
                if let prev = prevSays, prev[idx] == say { return nil }
                return say
            }
            prevSays = current
            return diff
        }

        let hasEdges = !diagram.edges.isEmpty
        let hint = hasEdges ? "Point at a step to see how you get there." : "Point at a step to inspect it."
        return (Lens(hint: hint, parts: parts, tool: nil, walk: nil), stepSays)
    }

    private static func uniqueNames(_ indices: [Int], _ nameOf: (Int) -> String) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for idx in indices {
            let name = nameOf(idx)
            if seen.insert(name).inserted { out.append(name) }
        }
        return out
    }

    static func cappedList(_ names: [String]) -> String {
        switch names.count {
        case 0: ""
        case 1: names[0]
        case 2: "\(names[0]) and \(names[1])"
        case 3: "\(names[0]), \(names[1]) and \(names[2])"
        default: "\(names[0]), \(names[1]), \(names[2]) and \(names.count - 3) more"
        }
    }

    private static func finish(_ text: String) -> String {
        guard let last = text.last else { return text }
        return ".?!".contains(last) ? text : text + "."
    }

    private static func capitalize(_ text: String) -> String {
        guard let first = text.first else { return text }
        return first.uppercased() + text.dropFirst()
    }
}
