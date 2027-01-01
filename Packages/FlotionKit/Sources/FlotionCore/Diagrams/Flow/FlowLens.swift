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
    /// Each payload struct lives in its own `Player/Tools/<Tool>.swift` file so form packages never edit `FlowLens.swift`.
    public enum Tool: Codable, Sendable, Equatable {
        case rows(Rows)
        case grips(Grips)
        case ruler(Ruler)
        case sum(Sum)
        case compare(Compare)
        case quarters(Quarters)
        case zoom(Zoom)
        case moment(Moment)
        case fold(Fold)
        case share(Share)
        case regions(Regions)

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
        let isStepped = !diagram.steps.isEmpty
        let measure390 = (390.0 - (isStepped ? Self.controlsWidth : 0)) * 0.97 - 4

        func nodeFallbackName(_ node: FlowNode, stateLabel: String) -> String {
            let trimmedState = stateLabel.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedState.isEmpty { return trimmedState }
            let trimmedLabel = node.label.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedLabel.isEmpty { return trimmedLabel }
            switch node.shape {
            case .start: return "Start"
            case .end: return "End"
            default: return node.id
            }
        }

        var parts: [Part] = []
        var nodePartIndex: [Int] = Array(repeating: 0, count: diagram.nodes.count)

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
                let rName = row.name.trimmingCharacters(in: .whitespacesAndNewlines)
                let rType = row.type.trimmingCharacters(in: .whitespacesAndNewlines)
                let rowName = rName.isEmpty ? "Row \(r + 1)" : (rType.isEmpty ? rName : "\(rName) (\(rType))")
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

        var edgeParts: [(partIndex: Int, edgeIndex: Int)] = []
        for (eIdx, edge) in diagram.edges.enumerated() {
            let hasLabel = edge.labels.contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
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
            var own: [Ref] = [.edge(eIdx)]
            var before: [Link] = []
            if let fromIdx = nodeIndex[edge.from], let toIdx = nodeIndex[edge.to] {
                if fromIdx == toIdx {
                    own.append(.node(fromIdx))
                } else {
                    switch edge.kind {
                    case .forward:
                        own.append(.node(toIdx))
                        before = [Link(part: nodePartIndex[fromIdx], via: nil)]
                    case .backward:
                        own.append(.node(fromIdx))
                        before = [Link(part: nodePartIndex[toIdx], via: nil)]
                    case .bidirectional, .undirected:
                        own.append(.node(fromIdx))
                        own.append(.node(toIdx))
                    }
                }
            }
            let label = edge.label.trimmingCharacters(in: .whitespacesAndNewlines)
            let srcName = nodeIndex[edge.from].map { nodeFallbackName(diagram.nodes[$0], stateLabel: diagram.nodes[$0].label) } ?? edge.from
            let dstName = nodeIndex[edge.to].map { nodeFallbackName(diagram.nodes[$0], stateLabel: diagram.nodes[$0].label) } ?? edge.to
            let partIdx = parts.count
            parts.append(Part(
                key: "e:\(eIdx)",
                name: label.isEmpty ? "\(srcName) to \(dstName)" : label,
                own: own,
                before: before,
                hit: hit
            ))
            edgeParts.append((partIdx, eIdx))
        }

        var groupParts: [(partIndex: Int, groupIndex: Int)] = []
        for (gIdx, group) in diagram.groups.enumerated() {
            let title = group.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let box = layout.groups[gIdx], !title.isEmpty else { continue }
            let memberSet = Set(group.members)
            let memberIdxs = group.members.compactMap { nodeIndex[$0] }
            let internalEdges = diagram.edges.indices.filter { eIdx in
                memberSet.contains(diagram.edges[eIdx].from) && memberSet.contains(diagram.edges[eIdx].to)
            }
            let titleW = FlowText.width(title, size: 12, medium: false)
            let hit = Rect(x: box.x + 6, y: box.y + 4, w: max(minHit, titleW + 16), h: minHit)
            let own: [Ref] = [.group(gIdx)] + memberIdxs.map { .node($0) } + internalEdges.map { .edge($0) }
            let partIdx = parts.count
            parts.append(Part(
                key: "g:\(group.id)",
                name: title,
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

        func fitSay(lead: String, body: String, shortLead: String? = nil, fallbacks: [String]) -> Say {
            func fits(_ l: String, _ b: String) -> Bool {
                let text = b.isEmpty ? l : l + "  " + b
                return FlowText.lines(text, size: 14, width: measure390, boldPrefix: l.utf16.count) <= 2
            }
            if fits(lead, body) { return Say(lead: lead, body: body) }
            for candidate in fallbacks {
                if fits(lead, candidate) { return Say(lead: lead, body: candidate) }
            }
            let baseBody = fallbacks.last ?? body
            if let shortLead, fits(shortLead, baseBody) { return Say(lead: shortLead, body: baseBody) }
            // Final fallback: truncate the body or lead with ellipsis until it fits in 2 lines.
            var curLead = lead
            if !baseBody.isEmpty && !fits(curLead, baseBody) {
                var lo = 1, hi = max(1, curLead.count)
                var best = String(curLead.prefix(1)) + "…"
                while lo <= hi {
                    let mid = (lo + hi) / 2
                    let candidate = mid >= curLead.count ? curLead : String(curLead.prefix(mid)).trimmingCharacters(in: .whitespaces) + "…"
                    if fits(candidate, baseBody) {
                        best = candidate
                        lo = mid + 1
                    } else {
                        hi = mid - 1
                    }
                }
                curLead = best
                if fits(curLead, baseBody) { return Say(lead: curLead, body: baseBody) }
            }
            var lo = 0, hi = baseBody.count
            var bestBody = ""
            while lo <= hi {
                let mid = (lo + hi) / 2
                let candidate = mid == 0 ? "" : String(baseBody.prefix(mid)).trimmingCharacters(in: .whitespaces) + "…"
                if fits(curLead, candidate) {
                    bestBody = candidate
                    lo = mid + 1
                } else {
                    hi = mid - 1
                }
            }
            return Say(lead: curLead, body: bestBody)
        }

        func sayForStep(_ state: FlowState) -> [Say] {
            var out = Array(repeating: Say(lead: "Step", body: ""), count: parts.count)
            func nameOf(_ idx: Int) -> String {
                nodeFallbackName(diagram.nodes[idx], stateLabel: state.nodes[idx].label)
            }

            // Nodes
            for i in diagram.nodes.indices {
                let lead = nameOf(i)
                var incoming: [(src: Int, label: String)] = []
                var loopBackIn: [Int] = []
                var outgoing: [(dst: Int, label: String)] = []
                var loopBackOut: [Int] = []
                var hasSelfLoop = false
                var symmetric: [Int] = []

                for (eIdx, edge) in diagram.edges.enumerated() {
                    guard state.edges[eIdx].visible,
                          let f = nodeIndex[edge.from], let t = nodeIndex[edge.to] else { continue }
                    // Node sentences describe the arrows as drawn, never borrowing a reversed send's label.
                    let lbl = edge.label.trimmingCharacters(in: .whitespacesAndNewlines)
                    let flipped = layout.edges[eIdx].flipped
                    if f == i && t == i {
                        hasSelfLoop = true
                        continue
                    }
                    switch edge.kind {
                    case .forward:
                        if t == i {
                            if flipped { loopBackIn.append(f) } else { incoming.append((f, lbl)) }
                        }
                        if f == i {
                            if flipped { loopBackOut.append(t) } else { outgoing.append((t, lbl)) }
                        }
                    case .backward:
                        if f == i {
                            if flipped { loopBackIn.append(t) } else { incoming.append((t, lbl)) }
                        }
                        if t == i {
                            if flipped { loopBackOut.append(f) } else { outgoing.append((f, lbl)) }
                        }
                    case .bidirectional, .undirected:
                        if f == i { symmetric.append(t) }
                        if t == i { symmetric.append(f) }
                    }
                }

                func buildNodeBody(includeLabels: Bool, capAt: Int, includeSecondary: Bool) -> String {
                    var clauses: [String] = []
                    if incoming.isEmpty {
                        if !symmetric.isEmpty {
                            clauses.append("Connects to \(finish(cappedList(countedNames(symmetric, nameOf), limit: capAt)))")
                        } else if !outgoing.isEmpty || !loopBackOut.isEmpty || !loopBackIn.isEmpty || hasSelfLoop {
                            clauses.append("The flow starts here.")
                        } else {
                            clauses.append("No arrows connect here.")
                        }
                    } else if incoming.count == 1 {
                        let inc = incoming[0]
                        let src = nameOf(inc.src)
                        if includeLabels && !inc.label.isEmpty {
                            if isQuestion(src) {
                                clauses.append("Comes from \(src) when the answer is \(finish(inc.label))")
                            } else {
                                clauses.append("Comes from \(src) via \(finish(inc.label))")
                            }
                        } else {
                            clauses.append("Comes from \(finish(src))")
                        }
                    } else {
                        clauses.append("Comes from \(finish(cappedList(countedNames(incoming.map(\.src), nameOf), limit: capAt)))")
                    }

                    if !loopBackIn.isEmpty {
                        let names = countedNames(loopBackIn, nameOf)
                        let verb = names.count == 1 && !names[0].contains(" ×") ? "leads" : "lead"
                        clauses.append("\(cappedList(names, limit: capAt)) \(verb) back here.")
                    }

                    if includeSecondary && !incoming.isEmpty && !symmetric.isEmpty {
                        clauses.append("Connects to \(finish(cappedList(countedNames(symmetric, nameOf), limit: capAt)))")
                    }

                    if outgoing.isEmpty && loopBackOut.isEmpty {
                        if !incoming.isEmpty && symmetric.isEmpty && loopBackIn.isEmpty && !hasSelfLoop {
                            clauses.append("The flow ends here.")
                        }
                    } else if outgoing.isEmpty && !loopBackOut.isEmpty {
                        clauses.append("Leads back to \(finish(cappedList(countedNames(loopBackOut, nameOf), limit: capAt)))")
                    } else if outgoing.count == 1 {
                        let outEdge = outgoing[0]
                        let dst = nameOf(outEdge.dst)
                        if includeLabels && !outEdge.label.isEmpty {
                            clauses.append("\(capitalize(outEdge.label)) leads to \(finish(dst))")
                        } else {
                            clauses.append("Leads to \(finish(dst))")
                        }
                        if includeSecondary && !loopBackOut.isEmpty {
                            clauses.append("Leads back to \(finish(cappedList(countedNames(loopBackOut, nameOf), limit: capAt)))")
                        }
                    } else if includeLabels && outgoing.count == 2 && outgoing.allSatisfy({ !$0.label.isEmpty }) && capAt >= 3 {
                        let a = outgoing[0], b = outgoing[1]
                        clauses.append("\(capitalize(a.label)) leads to \(nameOf(a.dst)), \(b.label) leads to \(finish(nameOf(b.dst)))")
                        if includeSecondary && !loopBackOut.isEmpty {
                            clauses.append("Leads back to \(finish(cappedList(countedNames(loopBackOut, nameOf), limit: capAt)))")
                        }
                    } else {
                        clauses.append("Leads to \(finish(cappedList(countedNames(outgoing.map(\.dst), nameOf), limit: capAt)))")
                        if includeSecondary && !loopBackOut.isEmpty {
                            clauses.append("Leads back to \(finish(cappedList(countedNames(loopBackOut, nameOf), limit: capAt)))")
                        }
                    }

                    if hasSelfLoop && (includeSecondary || clauses.isEmpty) {
                        clauses.append("Loops to itself.")
                    }
                    return clauses.joined(separator: " ")
                }

                let full = buildNodeBody(includeLabels: true, capAt: 3, includeSecondary: true)
                let noLabels = buildNodeBody(includeLabels: false, capAt: 3, includeSecondary: true)
                let capped1 = buildNodeBody(includeLabels: false, capAt: 1, includeSecondary: true)
                let minimal = buildNodeBody(includeLabels: false, capAt: 1, includeSecondary: false)
                out[nodePartIndex[i]] = fitSay(lead: lead, body: full, fallbacks: [noLabels, capped1, minimal])
            }

            // Table rows
            for (partIdx, i, r) in rowParts {
                let row = diagram.nodes[i].rows[r]
                let tableName = nameOf(i)
                let rName = row.name.trimmingCharacters(in: .whitespacesAndNewlines)
                let rType = row.type.trimmingCharacters(in: .whitespacesAndNewlines)
                let lead = rName.isEmpty ? "Row \(r + 1)" : (rType.isEmpty ? rName : "\(rName): \(rType)")
                let incoming = diagram.edges.enumerated().compactMap { eIdx, edge -> Int? in
                    guard state.edges[eIdx].visible, !edge.isSelfLoop, !layout.edges[eIdx].flipped,
                          let f = nodeIndex[edge.from], let t = nodeIndex[edge.to] else { return nil }
                    if edge.kind == .forward && t == i { return f }
                    if edge.kind == .backward && f == i { return t }
                    return nil
                }
                let plain = "Row in \(finish(tableName))"
                let withIn = incoming.isEmpty ? plain : "Row in \(tableName). From \(finish(cappedList(countedNames(incoming, nameOf), limit: 3)))"
                let withInShort = incoming.isEmpty ? plain : "Row in \(tableName). From \(finish(cappedList(countedNames(incoming, nameOf), limit: 1)))"
                out[partIdx] = fitSay(lead: lead, body: withIn, fallbacks: [withInShort, plain])
            }

            // Labeled edges
            for (partIdx, eIdx) in edgeParts {
                let edge = diagram.edges[eIdx]
                let srcIdx = nodeIndex[edge.from]
                let dstIdx = nodeIndex[edge.to]
                let src = srcIdx.map(nameOf) ?? edge.from
                let dst = dstIdx.map(nameOf) ?? edge.to
                let lbl = state.edges[eIdx].label.trimmingCharacters(in: .whitespacesAndNewlines)
                let lead = lbl.isEmpty ? "\(src) → \(dst)" : lbl
                let body: String
                if let send = state.sends.last(where: { $0.edge == eIdx }) {
                    let msgFrom = send.against ? dst : src
                    let msgTo = send.against ? src : dst
                    body = edge.isSelfLoop ? "Loops on \(finish(msgFrom))" : "From \(msgFrom) to \(finish(msgTo))"
                } else if edge.isSelfLoop {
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
                out[partIdx] = fitSay(lead: lead, body: body, fallbacks: [body])
            }

            // Groups
            for (partIdx, gIdx) in groupParts {
                let group = diagram.groups[gIdx]
                let visibleMembers = group.members.compactMap { id -> Int? in
                    guard let idx = nodeIndex[id], state.nodes[idx].visible else { return nil }
                    return idx
                }
                let lead = group.title.trimmingCharacters(in: .whitespacesAndNewlines)
                let full = visibleMembers.isEmpty ? "Empty group." : "Group: \(finish(cappedList(countedNames(visibleMembers, nameOf), limit: 3)))"
                let short = visibleMembers.isEmpty ? "Empty group." : "Group: \(finish(cappedList(countedNames(visibleMembers, nameOf), limit: 1)))"
                out[partIdx] = fitSay(lead: lead, body: full, fallbacks: [short])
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

    /// Deduplicates by node index and counts distinct nodes that share the same display name.
    static func countedNames(_ indices: [Int], _ nameOf: (Int) -> String) -> [String] {
        var seenNodes = Set<Int>()
        var order: [String] = []
        var counts: [String: Int] = [:]
        for idx in indices {
            guard seenNodes.insert(idx).inserted else { continue }
            let name = nameOf(idx)
            if counts[name] == nil { order.append(name) }
            counts[name, default: 0] += 1
        }
        return order.map { name in
            let n = counts[name] ?? 1
            return n > 1 ? "\(name) ×\(n)" : name
        }
    }

    static func cappedList(_ names: [String], limit: Int = 3) -> String {
        guard !names.isEmpty else { return "" }
        if names.count <= limit {
            if names.count == 1 { return names[0] }
            return names.dropLast().joined(separator: ", ") + " and " + names[names.count - 1]
        }
        let head = names.prefix(limit).joined(separator: ", ")
        return "\(head) and \(names.count - limit) more"
    }

    private static func isQuestion(_ text: String) -> Bool {
        text.hasSuffix("?") || text.hasSuffix("？")
    }

    private static func finish(_ text: String) -> String {
        guard let last = text.last else { return text }
        return ".?!。！？…".contains(last) ? text : text + "."
    }

    private static func capitalize(_ text: String) -> String {
        guard let first = text.first else { return text }
        return first.uppercased() + text.dropFirst()
    }
}
