import CoreText
import Foundation
import Synchronization

public struct FlowPoint: Sendable, Equatable {
    public var x: Double
    public var y: Double
}

/// A rectangle by its top-left corner.
public struct FlowRect: Sendable, Equatable {
    public var x: Double
    public var y: Double
    public var w: Double
    public var h: Double
}

/// The one set of sizes every Flow diagram is drawn with.
enum FlowMetrics {
    static let labelSize = 14.0, tagSize = 12.0, edgeLabelSize = 12.0, boxRadius = 5.0
    static let groupPad = 16.0, groupTitle = 20.0, databaseRy = 6.0
    static let tipGap = 3.0, headLength = 8.0, headHalf = 3.4, margin = 14.0, cornerRadius = 8.0
    static let startRadius = 7.0, endRadius = 9.0, endCoreRadius = 5.0
    static let tableHeader = 30.0, tableHeaderTagged = 44.0, tableRow = 22.0, tableBottomPad = 6.0
    static let tablePadX = 12.0, tableColGap = 18.0, tableRowSize = 12.0
    static let endTextSize = 11.0, endTextGap = 7.0
}

/// Measures text in the system font, the same face the web view draws with.
public enum FlowText {
    private struct FontKey: Hashable, Sendable { let size: Double; let medium: Bool }
    private struct CachedFont: @unchecked Sendable { let value: CTFont }
    private static let fonts = Mutex<[FontKey: CachedFont]>([:])

    private static func font(size: Double, medium: Bool) -> CTFont {
        let key = FontKey(size: size, medium: medium)
        if let hit = fonts.withLock({ $0[key] }) { return hit.value }
        var created = CTFontCreateUIFontForLanguage(.system, size, nil) ?? CTFontCreateWithName("Helvetica Neue" as CFString, size, nil)
        if medium {
            let traits = [kCTFontTraitsAttribute: [kCTFontWeightTrait: 0.23]] as CFDictionary
            created = CTFontCreateWithFontDescriptor(CTFontDescriptorCreateCopyWithAttributes(CTFontCopyFontDescriptor(created), traits), size, nil)
        }
        let cached = CachedFont(value: created)
        fonts.withLock { $0[key] = cached }
        return created
    }

    /// The width `text` is drawn at, with no slack.
    public static func advance(_ text: String, size: Double, medium: Bool) -> Double {
        let font = font(size: size, medium: medium)
        let string = NSAttributedString(string: text, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
        return CTLineGetTypographicBounds(CTLineCreateWithAttributedString(string), nil, nil, nil)
    }

    /// `advance` plus a little slack, for boxes that must hold the text: the web view may shape it a fraction wider.
    public static func width(_ text: String, size: Double, medium: Bool) -> Double {
        slacked(advance(text, size: size, medium: medium))
    }

    public static func slacked(_ advance: Double) -> Double {
        ceil(advance * 1.03)
    }
}

extension FlowText {
    /// How many lines `text` wraps to in a column `width` points wide, with the first `boldPrefix`
    /// characters in the semibold face.
    static func lines(_ text: String, size: Double, width: Double, boldPrefix: Int = 0) -> Int {
        guard !text.isEmpty else { return 0 }
        let font = font(size: size, medium: false)
        let string = NSMutableAttributedString(string: text, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
        if boldPrefix > 0 {
            let traits = [kCTFontTraitsAttribute: [kCTFontWeightTrait: 0.4]] as CFDictionary
            let bold = CTFontCreateWithFontDescriptor(CTFontDescriptorCreateCopyWithAttributes(CTFontCopyFontDescriptor(font), traits), size, nil)
            string.addAttribute(NSAttributedString.Key(kCTFontAttributeName as String), value: bold,
                                range: NSRange(location: 0, length: min(boldPrefix, string.length)))
        }
        let typesetter = CTTypesetterCreateWithAttributedString(string)
        var start = 0, count = 0
        while start < string.length {
            let used = CTTypesetterSuggestLineBreak(typesetter, start, width)
            guard used > 0 else { break }
            start += used
            count += 1
        }
        return count
    }
}

/// Where everything in a diagram goes. Computed once over every element the diagram ever shows,
/// so nothing moves between steps: things only appear in the space already kept for them.
public struct FlowLayout: Sendable, Equatable {
    public struct Node: Sendable, Equatable {
        /// The centre.
        public var x: Double
        public var y: Double
        public var w: Double
        public var h: Double
        /// The node shows a status tag in at least one step, so it is tall enough for two lines.
        public var tagged: Bool
        /// External label offset (relative to node center) and anchor for `start`/`end` dots.
        public var labelOffset: FlowPoint? = nil
        public var labelAnchor: LabelAnchor? = nil
        /// Header and row heights for `table` nodes.
        public var tableHeaderH: Double? = nil
        public var tableRowH: Double? = nil
    }
    public enum LabelAnchor: String, Sendable, Equatable { case start, middle, end }

    public struct Edge: Sendable, Equatable {
        /// The corners of the route, from the end nearer the start of the flow to the end further along it.
        /// Every pair in a row is level or plumb; the first and last points sit on the node outlines.
        public var points: [FlowPoint]
        /// The edge closes a loop, so it was laid out against its declared direction: `points` runs from `to` to `from`.
        public var flipped: Bool
        /// Where the label's text is anchored, beside one straight run and vertically centred on this point.
        public var label: FlowPoint
        /// How the SVG text anchors horizontally relative to `label`.
        public var labelAnchor: LabelAnchor
        public var labelWidth: Double
        /// Both ends are in the same group.
        public var insideGroup: Bool
        /// Optional short end texts near `from` and `to`.
        public var fromLabel: FlowPoint? = nil
        public var fromAnchor: LabelAnchor? = nil
        public var fromWidth: Double = 0
        public var toLabel: FlowPoint? = nil
        public var toAnchor: LabelAnchor? = nil
        public var toWidth: Double = 0
    }

    public var horizontal: Bool
    public var nodes: [Node]
    public var edges: [Edge]
    /// `nil` for a group with no members.
    public var groups: [FlowRect?]
    public var bounds: FlowRect
    public var crossings: Int

    public static func compute(_ diagram: FlowDiagram,
                               measure: (_ text: String, _ size: Double, _ medium: Bool) -> Double = FlowText.width) -> FlowLayout {
        typealias M = FlowMetrics
        let H = diagram.direction == .right
        let count = diagram.nodes.count
        guard count > 0 else {
            return FlowLayout(horizontal: H, nodes: [], edges: [], groups: diagram.groups.map { _ in nil }, bounds: FlowRect(x: 0, y: 0, w: 0, h: 0), crossings: 0)
        }
        func even(_ v: Double) -> Double { 2 * (v / 2).rounded(.up) }

        // Boxes, pills and databases share one height, so a row of them lines up even when only some carry a tag.
        let anyTagged = diagram.nodes.contains { node in [.box, .pill, .database].contains(node.shape) && node.tags.contains { !$0.isEmpty } }
        var nodes: [Node] = diagram.nodes.map { node in
            let text = max(node.labels.map { measure($0, M.labelSize, true) }.max() ?? 0, node.tags.map { measure($0, M.tagSize, false) }.max() ?? 0)
            let tagged = node.tags.contains { !$0.isEmpty }
            var w = max(104, text + 36), h: Double = anyTagged ? 52 : 44
            switch node.shape {
            case .box: break
            case .pill: w += 8
            case .database: h += 10
            case .diamond: w = max(116, text + 72); h = tagged ? 82 : 64
            case .circle: w = max(tagged ? 72 : 60, text + 30); h = w
            case .start: w = 2 * M.startRadius; h = w
            case .end: w = 2 * M.endRadius; h = w
            case .table:
                let headerH = tagged ? M.tableHeaderTagged : M.tableHeader
                let rowW = node.rows.map { row -> Double in
                    let nw = measure(row.name, M.tableRowSize, false)
                    let tw = row.type.isEmpty ? 0 : M.tableColGap + measure(row.type, M.tableRowSize, false)
                    return nw + tw + 2 * M.tablePadX
                }.max() ?? 0
                w = max(120, text + 2 * M.tablePadX, rowW)
                h = headerH + Double(node.rows.count) * M.tableRow + M.tableBottomPad
                return Node(x: 0, y: 0, w: even(w), h: even(h), tagged: tagged, tableHeaderH: headerH, tableRowH: M.tableRow)
            }
            // In a downward flow the third arrow to itself nests outside the first one, so the side needs room for both.
            if !H, [.box, .pill, .database].contains(node.shape), diagram.edges.filter({ $0.from == node.id && $0.to == node.id }).count > 2 {
                h = max(h, 60)
            }
            return Node(x: 0, y: 0, w: even(w), h: even(h), tagged: tagged)
        }

        // Break cycles: an edge that points back up the depth-first tree is laid out reversed.
        // Self-loops are excluded from ranking and tracks, and placed beside their node after layout.
        let index = Dictionary(uniqueKeysWithValues: diagram.nodes.enumerated().map { ($1.id, $0) })
        let ends = diagram.edges.map { (u: index[$0.from] ?? 0, v: index[$0.to] ?? 0) }
        let labelWidth = diagram.edges.map { edge in edge.labels.map { measure($0, M.edgeLabelSize, true) }.max() ?? 0 }
        let fromWidth = diagram.edges.map { $0.fromText.isEmpty ? 0 : measure($0.fromText, M.endTextSize, false) }
        let toWidth = diagram.edges.map { $0.toText.isEmpty ? 0 : measure($0.toText, M.endTextSize, false) }

        enum SelfSide { case top, bottom, left, right }
        struct SelfPlacement {
            var edge: Int
            var side: SelfSide
            var stack: Int
            var depth: Double
            var leg: Double
            var isCorner: Bool
        }
        var selfEdgesOf = [[Int]](repeating: [], count: count)
        var nonSelfEdges: [Int] = []
        for (ei, end) in ends.enumerated() {
            if end.u == end.v { selfEdgesOf[end.u].append(ei) }
            else { nonSelfEdges.append(ei) }
        }
        var selfPlacements: [Int: SelfPlacement] = [:]
        var padCrossLo = [Double](repeating: 0, count: count)
        var padCrossHi = [Double](repeating: 0, count: count)
        var padAlongLo = [Double](repeating: 0, count: count)
        var padAlongHi = [Double](repeating: 0, count: count)
        for i in 0..<count {
            let list = selfEdgesOf[i]
            guard !list.isEmpty else { continue }
            let isDot = diagram.nodes[i].shape == .start || diagram.nodes[i].shape == .end
            let sides: [(SelfSide, Int)] = H
                ? [(.top, 0), (.bottom, 0), (.top, 1)]
                : [(.right, 0), (.left, 0), (.right, 1)]
            var depthBySide: [SelfSide: Double] = [:]
            for (k, ei) in list.prefix(3).enumerated() {
                let (side, stack) = sides[k]
                let verticalLoop = (side == .top || side == .bottom)
                let sideHalf = verticalLoop ? nodes[i].w / 2 : nodes[i].h / 2
                let isCorner = isDot || sideHalf < 18
                let leg: Double
                if isCorner {
                    leg = 0
                } else {
                    let maxFlat: Double
                    switch diagram.nodes[i].shape {
                    case .box, .table: maxFlat = sideHalf - M.boxRadius - 2
                    case .pill: maxFlat = verticalLoop ? max(6, sideHalf - nodes[i].h / 2 - 2) : 0
                    case .database: maxFlat = verticalLoop ? sideHalf - 6 : max(6, sideHalf - M.databaseRy - 2)
                    case .diamond, .circle: maxFlat = sideHalf * 0.45
                    case .start, .end: maxFlat = 0
                    }
                    let baseLeg = verticalLoop ? min(18.0, max(10.0, sideHalf * 0.35)) : min(11.0, max(8.0, sideHalf * 0.42))
                    leg = stack == 0 ? min(baseLeg, max(6.0, maxFlat)) : min(max(baseLeg + 12.0, sideHalf * 0.62), max(baseLeg + 7.0, maxFlat))
                }
                let prevDepth = depthBySide[side] ?? 0
                let baseDepth: Double = stack == 0 ? 24.0 : prevDepth + (verticalLoop ? 34.0 : 28.0)
                let lw = labelWidth[ei]
                let endMax = max(fromWidth[ei], toWidth[ei])
                depthBySide[side] = baseDepth + (verticalLoop ? 0 : lw + (lw > 0 ? 12 : 0))
                selfPlacements[ei] = SelfPlacement(edge: ei, side: side, stack: stack, depth: baseDepth, leg: leg, isCorner: isCorner)

                let extentPerp = baseDepth + (verticalLoop ? (lw > 0 ? 26.0 : 12.0) : (lw > 0 ? lw + 16.0 : 12.0))
                let extraAlong: Double
                if isCorner {
                    extraAlong = baseDepth + (lw > 0 ? max(0, lw / 2) : 8)
                } else if verticalLoop {
                    extraAlong = max(0, max(lw, endMax * 2) / 2 - nodes[i].w / 2 + 6)
                } else {
                    extraAlong = max(0, endMax > 0 ? 16.0 : 0)
                }
                switch side {
                case .top:
                    if H { padCrossLo[i] = max(padCrossLo[i], extentPerp); padAlongHi[i] = max(padAlongHi[i], extraAlong); padAlongLo[i] = max(padAlongLo[i], isCorner ? 0 : extraAlong) }
                    else { padAlongLo[i] = max(padAlongLo[i], extentPerp) }
                case .bottom:
                    if H { padCrossHi[i] = max(padCrossHi[i], extentPerp); padAlongHi[i] = max(padAlongHi[i], extraAlong); padAlongLo[i] = max(padAlongLo[i], isCorner ? 0 : extraAlong) }
                    else { padAlongHi[i] = max(padAlongHi[i], extentPerp) }
                case .left:
                    if H { padAlongLo[i] = max(padAlongLo[i], extentPerp) }
                    else { padCrossLo[i] = max(padCrossLo[i], extentPerp) }
                case .right:
                    if H { padAlongHi[i] = max(padAlongHi[i], extentPerp) }
                    else { padCrossHi[i] = max(padCrossHi[i], extentPerp) }
                }
            }
        }

        // External label placement and padding for `start`/`end` dots that carry a label or tag.
        for i in 0..<count {
            let node = diagram.nodes[i]
            guard node.shape == .start || node.shape == .end else { continue }
            let hasLabel = !node.labels.isEmpty
            let hasTag = nodes[i].tagged
            guard hasLabel || hasTag else { continue }
            let textW = max(node.labels.map { measure($0, M.labelSize, true) }.max() ?? 0,
                            node.tags.map { measure($0, M.tagSize, false) }.max() ?? 0)
            let r = node.shape == .start ? M.startRadius : M.endRadius
            let hasTop = selfEdgesOf[i].contains { selfPlacements[$0]?.side == .top }
            let hasBot = selfEdgesOf[i].contains { selfPlacements[$0]?.side == .bottom }
            let hasRight = selfEdgesOf[i].contains { selfPlacements[$0]?.side == .right }
            let hasLeft = selfEdgesOf[i].contains { selfPlacements[$0]?.side == .left }
            if H {
                let putAbove = hasBot && !hasTop
                let yOff = putAbove ? -(r + 14 + (hasLabel && hasTag ? 14 : 0)) : (r + 14)
                nodes[i].labelOffset = FlowPoint(x: 0, y: yOff)
                nodes[i].labelAnchor = .middle
                let need = (hasLabel && hasTag ? 38.0 : 22.0) + 4
                if putAbove { padCrossLo[i] = max(padCrossLo[i], need) }
                else { padCrossHi[i] = max(padCrossHi[i], need) }
                let halfExtra = max(0, textW / 2 - r)
                padAlongLo[i] = max(padAlongLo[i], halfExtra)
                padAlongHi[i] = max(padAlongHi[i], halfExtra)
            } else {
                let putLeft = hasRight && !hasLeft
                let xOff = putLeft ? -(r + 8) : (r + 8)
                let yOff = (hasLabel && hasTag) ? -7.0 : 0.0
                nodes[i].labelOffset = FlowPoint(x: xOff, y: yOff)
                nodes[i].labelAnchor = putLeft ? .end : .start
                let need = textW + 12
                if putLeft { padCrossLo[i] = max(padCrossLo[i], need) }
                else { padCrossHi[i] = max(padCrossHi[i], need) }
            }
        }

        var outgoing = [[Int]](repeating: [], count: count)
        for ei in nonSelfEdges { outgoing[ends[ei].u].append(ei) }
        var flipped = [Bool](repeating: false, count: ends.count)
        var seen = [Int](repeating: 0, count: count)
        func visit(_ u: Int) {
            seen[u] = 1
            for ei in outgoing[u] {
                let v = ends[ei].v
                if seen[v] == 1 { flipped[ei] = true } else if seen[v] == 0 { visit(v) }
            }
            seen[u] = 2
        }
        for i in 0..<count where seen[i] == 0 { visit(i) }
        let chainEdgeIndices = nonSelfEdges
        let chainOfEdge: [Int?] = {
            var map = [Int?](repeating: nil, count: ends.count)
            for (ci, ei) in chainEdgeIndices.enumerated() { map[ei] = ci }
            return map
        }()
        let laid = chainEdgeIndices.map { ei in
            let end = ends[ei]
            return flipped[ei] ? (a: end.v, b: end.u) : (a: end.u, b: end.v)
        }

        // Rank by longest path, then pull lone sources next to what they feed.
        var rank = [Int](repeating: 0, count: count)
        var succ = [[Int]](repeating: [], count: count), pred = [[Int]](repeating: [], count: count)
        for l in laid { succ[l.a].append(l.b); pred[l.b].append(l.a) }
        var waiting = pred.map(\.count)
        var queue = (0..<count).filter { waiting[$0] == 0 }
        var next = 0
        while next < queue.count {
            let u = queue[next]
            next += 1
            for v in succ[u] {
                rank[v] = max(rank[v], rank[u] + 1)
                waiting[v] -= 1
                if waiting[v] == 0 { queue.append(v) }
            }
        }
        for i in 0..<count where pred[i].isEmpty && !succ[i].isEmpty { rank[i] = (succ[i].map { rank[$0] }.min() ?? 1) - 1 }

        // Items are real nodes plus one dummy per rank a long edge passes through.
        struct Item {
            var node: Int?
            var rank: Int
            var rs: Double   // size along the flow
            var cs: Double   // size across it
            var group: String?
            var up: [Int] = []
            var down: [Int] = []
            var c = 0.0
            var r = 0.0
            var dummy: Bool { node == nil }
        }
        var items = (0..<count).map { Item(node: $0, rank: rank[$0], rs: H ? nodes[$0].w : nodes[$0].h, cs: H ? nodes[$0].h : nodes[$0].w, group: diagram.nodes[$0].group) }
        var chains: [[Int]] = []
        for l in laid {
            let group = diagram.nodes[l.a].group
            let shared = group != nil && group == diagram.nodes[l.b].group ? group : nil
            var chain = [l.a]
            if rank[l.b] - rank[l.a] > 1 {
                for r in (rank[l.a] + 1)..<rank[l.b] {
                    items.append(Item(node: nil, rank: r, rs: 0, cs: 0, group: shared))
                    chain.append(items.count - 1)
                }
            }
            chain.append(l.b)
            for k in 0..<(chain.count - 1) {
                items[chain[k]].down.append(chain[k + 1])
                items[chain[k + 1]].up.append(chain[k])
            }
            chains.append(chain)
        }
        let R = (items.map(\.rank).max() ?? 0) + 1
        var ranks = [[Int]](repeating: [], count: R)
        for (i, item) in items.enumerated() { ranks[item.rank].append(i) }

        // Order each rank by the barycenter of its neighbours, keeping group members together.
        let segments = chains.flatMap { chain in zip(chain, chain.dropFirst()).map { ($0, $1) } }
        func crossingCount(_ order: [[Int]]) -> Int {
            var position = [Int](repeating: 0, count: items.count)
            for r in order { for (i, item) in r.enumerated() { position[item] = i } }
            var perRank = [[(Int, Int)]](repeating: [], count: R)
            for (a, b) in segments { perRank[items[a].rank].append((position[a], position[b])) }
            var total = 0
            for list in perRank {
                for i in 0..<list.count {
                    for j in (i + 1)..<list.count where (list[i].0 - list[j].0) * (list[i].1 - list[j].1) < 0 { total += 1 }
                }
            }
            return total
        }
        func arrange(_ k: Int, _ weight: [Int: Double]) {
            var sums: [String: (sum: Double, n: Double)] = [:]
            for item in ranks[k] {
                guard let group = items[item].group else { continue }
                let old = sums[group] ?? (0, 0)
                sums[group] = (old.sum + (weight[item] ?? 0), old.n + 1)
            }
            func key(_ item: Int) -> Double {
                if let group = items[item].group, let s = sums[group] { return s.sum / s.n }
                return weight[item] ?? 0
            }
            func unit(_ item: Int) -> String { items[item].group ?? "~\(item)" }
            let now = Dictionary(uniqueKeysWithValues: ranks[k].enumerated().map { ($1, $0) })
            ranks[k] = ranks[k].sorted { a, b in
                let ka = key(a), kb = key(b)
                if ka != kb { return ka < kb }
                let ua = unit(a), ub = unit(b)
                if ua != ub { return ua < ub }
                let wa = weight[a] ?? 0, wb = weight[b] ?? 0
                if wa != wb { return wa < wb }
                return (now[a] ?? 0) < (now[b] ?? 0)
            }
        }
        func sweep(down: Bool) {
            guard R > 1 else { return }
            for s in 1..<R {
                let k = down ? s : R - 1 - s
                var position: [Int: Double] = [:]
                for (i, item) in ranks[down ? k - 1 : k + 1].enumerated() { position[item] = Double(i) }
                var weight: [Int: Double] = [:]
                for (i, item) in ranks[k].enumerated() {
                    let neighbours = down ? items[item].up : items[item].down
                    weight[item] = neighbours.isEmpty ? Double(i) : neighbours.reduce(0) { $0 + (position[$1] ?? 0) } / Double(neighbours.count)
                }
                arrange(k, weight)
            }
        }
        for k in 0..<R { arrange(k, Dictionary(uniqueKeysWithValues: ranks[k].enumerated().map { ($1, Double($0)) })) }
        var best = ranks, bestCount = crossingCount(ranks)
        for pass in 0..<8 {
            sweep(down: pass % 2 == 0)
            let found = crossingCount(ranks)
            if found < bestCount || (pass == 0 && found == bestCount) { bestCount = found; best = ranks }
        }
        ranks = best

        // Positions across the flow. Each rank is first packed at its minimum spacing and centred.
        func gap(_ a: Item, _ b: Item) -> Double {
            let dummies = (a.dummy ? 1 : 0) + (b.dummy ? 1 : 0)
            if a.group == b.group { return dummies == 2 ? 16 : dummies == 1 ? 22 : 28 }
            return (dummies > 0 ? 10 : 24) + (a.group != nil ? M.groupPad : 0) + (b.group != nil ? M.groupPad + (H ? M.groupTitle : 0) : 0)
        }
        func separation(_ a: Item, _ b: Item) -> Double {
            let aHi = a.node.map { padCrossHi[$0] } ?? 0
            let bLo = b.node.map { padCrossLo[$0] } ?? 0
            return a.cs / 2 + aHi + b.cs / 2 + bLo + gap(a, b)
        }
        for r in ranks {
            var c = 0.0
            for (i, item) in r.enumerated() {
                if i > 0 { c += separation(items[r[i - 1]], items[item]) }
                items[item].c = c
            }
            for item in r { items[item].c -= c / 2 }
        }
        // Then minimise the weighted sum of |offset| over every edge segment (the objective Graphviz dot uses),
        // by iteratively reweighted least squares one rank at a time. Absolute distance, unlike squared distance,
        // settles on exact alignment: a chain comes out dead straight and a branch hangs off it.
        // The spacing within each rank and every item's neighbours stay the same from pass to pass.
        let rankOffsets = ranks.map { r in
            r.indices.reduce(into: [Double]()) { offsets, i in offsets.append(i == 0 ? 0 : offsets[i - 1] + separation(items[r[i - 1]], items[r[i]])) }
        }
        let neighbours = items.map { $0.up + $0.down }, dummy = items.map(\.dummy)
        func pull(_ a: Int, _ b: Int) -> Double { dummy[a] && dummy[b] ? 4 : dummy[a] || dummy[b] ? 0.5 : 1 }
        for pass in 0..<90 {
            let epsilon = max(0.2, 24 * pow(0.86, Double(pass)))
            for s in 0..<R {
                let k = pass % 2 == 1 ? R - 1 - s : s, r = ranks[k], offset = rankOffsets[k]
                // Pool adjacent violators: the weighted least-squares positions that keep the order and spacing.
                var blocks: [(sum: Double, weight: Double, n: Int)] = []
                for (i, ix) in r.enumerated() {
                    let c = items[ix].c
                    var weight = 1e-6, sum = 1e-6 * c
                    for other in neighbours[ix] {
                        let w = pull(ix, other) / max(epsilon, abs(c - items[other].c))
                        sum += w * items[other].c
                        weight += w
                    }
                    blocks.append(((sum / weight - offset[i]) * weight, weight, 1))
                    while blocks.count > 1 {
                        let b = blocks[blocks.count - 1], a = blocks[blocks.count - 2]
                        if a.sum / a.weight <= b.sum / b.weight { break }
                        blocks.removeLast()
                        blocks[blocks.count - 1] = (a.sum + b.sum, a.weight + b.weight, a.n + b.n)
                    }
                }
                var i = 0
                for block in blocks {
                    for _ in 0..<block.n {
                        items[r[i]].c = block.sum / block.weight + offset[i]
                        i += 1
                    }
                }
            }
        }
        // Snap to whole points, giving items that ended up within a fraction of each other the same value.
        var anchor = -Double.infinity, snapped = 0.0
        for ix in items.indices.sorted(by: { items[$0].c < items[$1].c }) {
            if items[ix].c - anchor > 0.4 { anchor = items[ix].c; snapped = items[ix].c.rounded() }
            items[ix].c = snapped
        }

        // Ports: edges sharing a side fan out along it, ordered by where they are going.
        var portOut = [Double](repeating: 0, count: chains.count), portIn = portOut
        var outEdges = [[Int]](repeating: [], count: count), inEdges = outEdges
        for (ei, chain) in chains.enumerated() { outEdges[chain[0]].append(ei); inEdges[chain[chain.count - 1]].append(ei) }
        for i in 0..<count {
            for out in [true, false] {
                var list = (out ? outEdges[i] : inEdges[i]).map { ei in
                    (edge: ei, other: items[chains[ei][out ? 1 : chains[ei].count - 2]].c)
                }
                guard list.count > 1 else { continue }
                list.sort { $0.other != $1.other ? $0.other < $1.other : $0.edge < $1.edge }
                let curved = diagram.nodes[i].shape == .circle || diagram.nodes[i].shape == .diamond
                let stride = min(curved ? 9 : 12, items[i].cs * (curved ? 0.34 : 0.56) / Double(list.count - 1))
                for (j, entry) in list.enumerated() {
                    let offset = (Double(j) - Double(list.count - 1) / 2) * stride
                    if out { portOut[entry.edge] = offset } else { portIn[entry.edge] = offset }
                }
            }
        }
        /// How far off-centre a port can sit and still leave from a flat stretch of the outline.
        func flat(_ i: Int) -> Double {
            let hw = nodes[i].w / 2, hh = nodes[i].h / 2
            switch diagram.nodes[i].shape {
            case .box, .table: return (H ? hh : hw) - M.boxRadius - 1
            case .database: return H ? hh - M.databaseRy - 2 : 0
            case .pill: return H ? 0 : hw - hh - 2
            case .circle, .diamond, .start, .end: return 0
            }
        }
        // The edges leaving (`out`) or entering a node, and how far its ports there may sit off-centre: the flat
        // stretch of the outline, or for a fan as far again as the fan already spreads.
        func side(_ i: Int, _ out: Bool) -> [Int] { out ? outEdges[i] : inEdges[i] }
        func port(_ ei: Int, _ out: Bool) -> Double { out ? portOut[ei] : portIn[ei] }
        func limit(_ i: Int, _ out: Bool) -> Double { max(flat(i), 2 * (side(i, out).map { abs(port($0, out)) }.max() ?? 0)) }
        // No tiny jogs: when the two ends of a hop nearly line up (`misses` says by how much), the fan of ports at
        // one end shifts (a lone port is a fan of one) or a long edge's lane slides, so the arrow runs dead straight.
        var settled = Set<Int>()
        func key(_ i: Int, _ out: Bool) -> Int { 2 * i + (out ? 1 : 0) }
        func shift(_ i: Int, _ out: Bool, _ d: Double) -> Bool {
            let edges = side(i, out), room = limit(i, out)
            guard !settled.contains(key(i, out)), edges.allSatisfy({ abs(port($0, out) + d) <= room }) else { return false }
            for ei in edges { if out { portOut[ei] += d } else { portIn[ei] += d } }
            return true
        }
        func slide(_ ei: Int, to c: Double) -> Bool {
            let lane = Array(chains[ei].dropFirst().dropLast())
            guard lane.allSatisfy({ items[$0].c == items[lane[0]].c }) else { return false }
            for ix in lane {
                let r = ranks[items[ix].rank], at = r.firstIndex(of: ix)!
                if at > 0, c - items[r[at - 1]].c < separation(items[r[at - 1]], items[ix]) { return false }
                if at < r.count - 1, items[r[at + 1]].c - c < separation(items[ix], items[r[at + 1]]) { return false }
            }
            for ix in lane { items[ix].c = c }
            return true
        }
        func misses(_ ei: Int) -> (first: Double, last: Double) {
            let chain = chains[ei], direct = chain.count == 2
            return (items[chain[1]].c + (direct ? portIn[ei] : 0) - (items[chain[0]].c + portOut[ei]),
                    items[chain[chain.count - 1]].c + portIn[ei] - (items[chain[chain.count - 2]].c + (direct ? portOut[ei] : 0)))
        }
        for ei in chains.indices {
            let (first, last) = misses(ei)
            if abs(first) < 0.5 { settled.insert(key(chains[ei][0], true)) }
            if abs(last) < 0.5 { settled.insert(key(chains[ei][chains[ei].count - 1], false)) }
        }
        for ei in chains.indices {
            let chain = chains[ei], a = chain[0], b = chain[chain.count - 1], direct = chain.count == 2
            let first = misses(ei).first
            if abs(first) >= 0.5, abs(first) < 16 {
                // The wider fan moves first, so the straight arrow stays centred on the node with one port.
                var options = [(a, true, first)]
                if direct { options.insert((b, false, -first), at: side(a, true).count >= side(b, false).count ? 1 : 0) }
                let straight = options.contains { shift($0.0, $0.1, $0.2) }
                    || (!direct && abs(misses(ei).last) >= 0.5 && slide(ei, to: items[a].c + portOut[ei]))
                if straight {
                    settled.insert(key(a, true))
                    if direct { settled.insert(key(b, false)) }
                }
            }
            let last = misses(ei).last
            if !direct, abs(last) >= 0.5, abs(last) < 16,
               shift(b, false, -last) || (abs(misses(ei).first) >= 0.5 && slide(ei, to: items[b].c + portIn[ei])) {
                settled.insert(key(b, false))
            }
        }

        // Every hop between neighbouring ranks that changes its position across the flow turns on a track: a run
        // across the flow inside the gap. Hops whose spans overlap need different tracks; the order of the tracks
        // is the one that crosses least.
        struct Hop {
            var edge: Int, gap: Int, from: Int, to: Int
            var s: Double, t: Double
            var level = 0
            var lo: Double { min(s, t) }
            var hi: Double { max(s, t) }
        }
        var hops: [Hop] = []
        var hopsOf = [[Int]](repeating: [], count: chains.count)
        for (ei, chain) in chains.enumerated() {
            for k in 0..<(chain.count - 1) {
                let a = chain[k], b = chain[k + 1]
                let s = items[a].c + (k == 0 ? portOut[ei] : 0), t = items[b].c + (k == chain.count - 2 ? portIn[ei] : 0)
                hopsOf[ei].append(hops.count)
                hops.append(Hop(edge: ei, gap: items[a].rank, from: a, to: b, s: s, t: t))
            }
        }
        func overlap(_ e: Hop, _ f: Hop) -> Bool { max(e.lo, f.lo) <= min(e.hi, f.hi) + 6 }
        // The crossings when e turns nearer the start of the flow than f: e's last run meets f's track,
        // and f's first run meets e's track. Worse than either: e's last run on the line of f's first run.
        func cost(_ e: Int, _ f: Int) -> Int {
            let e = hops[e], f = hops[f]
            return (e.t > f.lo && e.t < f.hi ? 1 : 0) + (f.s > e.lo && f.s < e.hi ? 1 : 0) + (abs(e.t - f.s) < 8 ? 3 : 0)
        }
        /// The order with the fewest crossings: exact up to six hops (a search over subsets: the best order of each
        /// set of hops that come first), then each further hop inserted where it costs least.
        func leastCrossing(_ list: [Int]) -> [Int] {
            let n = list.count
            if n <= 6 {
                let c = list.map { e in list.map { f in e == f ? 0 : cost(e, f) } }
                var best = [Int](repeating: Int.max, count: 1 << n), last = [Int](repeating: 0, count: 1 << n)
                best[0] = 0
                for mask in 1..<(1 << n) {
                    for x in 0..<n where mask & (1 << x) != 0 {
                        let rest = mask & ~(1 << x)
                        var sum = best[rest]
                        for y in 0..<n where rest & (1 << y) != 0 { sum += c[y][x] }
                        if sum < best[mask] { best[mask] = sum; last[mask] = x }
                    }
                }
                var order: [Int] = [], mask = (1 << n) - 1
                while mask != 0 { order.append(list[last[mask]]); mask &= ~(1 << last[mask]) }
                return order.reversed()
            }
            var order: [Int] = []
            for next in list {
                // In front of everything, `next` turns before each hop; moving it past one swaps that pair's cost.
                var added = order.reduce(0) { $0 + cost(next, $1) }
                var least = added, at = 0
                for (i, other) in order.enumerated() {
                    added += cost(other, next) - cost(next, other)
                    if added < least { least = added; at = i + 1 }
                }
                order.insert(next, at: at)
            }
            return order
        }
        let firstTrack = 22.0, trackSpacing = 14.0
        var trackCount = [Int](repeating: 0, count: max(0, R - 1))
        // A gap gathering more arrows into shared targets than it spreads from shared sources turns them near the
        // target; otherwise near the source, so the run into each target is the long one.
        var nearTarget = [Bool](repeating: false, count: max(0, R - 1))
        /// Orders the gap's turning hops from the start of the flow onward and puts each on a track.
        func assign(_ k: Int) -> [Int] {
            let inGap = hops.indices.filter { hops[$0].gap == k }
            var outs: [Int: Int] = [:], ins: [Int: Int] = [:]
            for h in inGap { outs[hops[h].from, default: 0] += 1; ins[hops[h].to, default: 0] += 1; hops[h].level = 0 }
            let fanOut = inGap.filter { outs[hops[$0].from]! > 1 }.count, fanIn = inGap.filter { ins[hops[$0].to]! > 1 }.count
            nearTarget[k] = fanIn > fanOut
            let turning = inGap.filter { abs(hops[$0].s - hops[$0].t) > 0.5 }
                .sorted { (hops[$0].s, hops[$0].t, $0) < (hops[$1].s, hops[$1].t, $1) }
            // Levels count out from the side the tracks pack against.
            let order = leastCrossing(turning), packed = nearTarget[k] ? Array(order.reversed()) : order
            trackCount[k] = 0
            for (i, h) in packed.enumerated() {
                hops[h].level = 1 + (packed[..<i].filter { overlap(hops[$0], hops[h]) }.map { hops[$0].level }.max() ?? 0)
                trackCount[k] = max(trackCount[k], hops[h].level)
            }
            return order
        }
        /// Moves the port at one end of a hop to `cross`, if that end is a node with room there.
        func movePort(_ h: Int, out: Bool, to cross: Double) -> Bool {
            let hop = hops[h], ei = hop.edge, node = out ? hop.from : hop.to
            guard node < count, out ? hopsOf[ei].first == h : hopsOf[ei].last == h else { return false }
            let offset = cross - items[node].c
            guard abs(offset) <= limit(node, out), side(node, out).allSatisfy({ $0 == ei || abs(port($0, out) - offset) >= 8 }) else { return false }
            if out { portOut[ei] = offset; hops[h].s = cross } else { portIn[ei] = offset; hops[h].t = cross }
            return true
        }
        for k in trackCount.indices {
            var order = assign(k)
            // Two hops can meet end to end, one's last run on the line of the other's first run, as mirror images
            // do between aligned rows. One port moves 10pt, so the two cross once instead.
            for _ in 0..<3 {
                var moved = false
                for (i, e) in order.enumerated() {
                    for f in order[(i + 1)...] where overlap(hops[e], hops[f]) && abs(hops[e].t - hops[f].s) < 8 {
                        let towardF = hops[f].t > hops[f].s ? 1.0 : -1.0, backE = hops[e].s > hops[e].t ? 1.0 : -1.0
                        if [towardF, -towardF].contains(where: { movePort(f, out: true, to: hops[e].t + 10 * $0) })
                            || [backE, -backE].contains(where: { movePort(e, out: false, to: hops[f].s + 10 * $0) }) { moved = true }
                    }
                }
                guard moved else { break }
                order = assign(k)
            }
        }

        // Positions along the flow. A gap widens to hold its tracks and the longest label that sits in it.
        let rankSize = ranks.map { r in r.map { items[$0].rs }.max() ?? 0 }
        var rankGap = [Double](repeating: H ? 76 : 60, count: max(0, R - 1))
        // A gap where a group's border falls keeps the group's padding (and its title, above it in a vertical flow) clear.
        let memberRanks = diagram.groups.map { group in Set(group.members.compactMap { index[$0] }.map { rank[$0] }) }
        for k in rankGap.indices {
            let closing = memberRanks.contains { $0.contains(k) && !$0.contains(k + 1) }
            let opening = memberRanks.contains { !$0.contains(k) && $0.contains(k + 1) }
            rankGap[k] += (closing ? M.groupPad : 0) + (opening ? M.groupPad + (H ? 0 : M.groupTitle) : 0)
        }
        for k in rankGap.indices where trackCount[k] > 0 {
            rankGap[k] = max(rankGap[k], 2 * firstTrack + Double(trackCount[k] - 1) * trackSpacing)
        }
        let labelSegment = chains.map { ($0.count - 2) / 2 }
        for k in rankGap.indices {
            let padHi = ranks[k].compactMap { items[$0].node.map { padAlongHi[$0] } }.max() ?? 0
            let padLo = ranks[k + 1].compactMap { items[$0].node.map { padAlongLo[$0] } }.max() ?? 0
            if padHi > 0 || padLo > 0 {
                rankGap[k] = max(rankGap[k], (padHi + padLo + 18).rounded(.up))
            }
        }
        for (ci, ei) in chainEdgeIndices.enumerated() {
            let hop = hops[hopsOf[ci][labelSegment[ci]]]
            let track = hop.level > 0 ? firstTrack + Double(hop.level - 1) * trackSpacing : 0
            let lw = labelWidth[ei]
            let endSum = fromWidth[ei] + toWidth[ei]
            if lw > 0 || endSum > 0 {
                let need: Double
                if H {
                    let textNeed = endSum > 0 ? endSum + lw + 52 : lw + 44
                    need = hop.level > 0 ? max(track + lw + 24, textNeed) : textNeed
                } else {
                    need = max(hop.level > 0 ? track + 40 : 0, endSum > 0 ? 68 : 0)
                }
                rankGap[hop.gap] = max(rankGap[hop.gap], need.rounded(.up))
            }
        }
        var along = [0.0]
        for k in 1..<max(1, R) { along.append(along[k - 1] + rankSize[k - 1] / 2 + rankGap[k - 1] + rankSize[k] / 2) }
        for ix in items.indices { items[ix].r = along[items[ix].rank] }
        for i in 0..<count {
            nodes[i].x = H ? items[i].r : items[i].c
            nodes[i].y = H ? items[i].c : items[i].r
        }

        /// How far the outline is from the centre along the flow, `d` off-centre across it.
        func reach(_ i: Int, _ d: Double) -> Double {
            let hw = nodes[i].w / 2, hh = nodes[i].h / 2, a = abs(d)
            switch diagram.nodes[i].shape {
            case .circle, .start, .end: return max(0, hw * hw - d * d).squareRoot()
            case .diamond: return H ? hw * (1 - a / hh) : hh * (1 - a / hw)
            case .pill:
                if H { return hw - hh + max(0, hh * hh - d * d).squareRoot() }
                return a <= hw - hh ? hh : max(0, hh * hh - (a - hw + hh) * (a - hw + hh)).squareRoot()
            case .database: return H ? hw : hh - M.databaseRy + M.databaseRy * max(0, 1 - (d / hw) * (d / hw)).squareRoot()
            case .box, .table: return H ? hw : hh
            }
        }
        /// Distance from the centre perpendicular to a horizontal/vertical side at offset `d`.
        func sideReach(_ i: Int, vertical: Bool, offset d: Double) -> Double {
            let hw = nodes[i].w / 2, hh = nodes[i].h / 2, a = abs(d)
            switch diagram.nodes[i].shape {
            case .box, .table: return vertical ? hh : hw
            case .circle, .start, .end: return max(0, hw * hw - d * d).squareRoot()
            case .diamond: return vertical ? hh * (1 - a / hw) : hw * (1 - a / hh)
            case .pill:
                if vertical { return a <= hw - hh ? hh : max(0, hh * hh - (a - hw + hh) * (a - hw + hh)).squareRoot() }
                return hw - hh + max(0, hh * hh - d * d).squareRoot()
            case .database:
                return vertical ? hh - M.databaseRy + M.databaseRy * max(0, 1 - (d / hw) * (d / hw)).squareRoot() : hw
            }
        }
        func tenth(_ v: Double) -> Double { (v * 10).rounded() / 10 }
        func point(_ r: Double, _ c: Double) -> FlowPoint { H ? FlowPoint(x: tenth(r), y: tenth(c)) : FlowPoint(x: tenth(c), y: tenth(r)) }
        func alongOf(_ p: FlowPoint) -> Double { H ? p.x : p.y }

        // Each non-self arrow as its corners: out of the source port, across on each hop's track, into the target port.
        let chainPoints: [[FlowPoint]] = chains.enumerated().map { ci, chain in
            let a = chain[0], b = chain[chain.count - 1]
            var cross = items[a].c + portOut[ci]
            var points = [point(items[a].r + reach(a, portOut[ci]), cross)]
            for h in hopsOf[ci] where hops[h].level > 0 {
                let k = hops[h].gap, offset = firstTrack + Double(hops[h].level - 1) * trackSpacing
                let track = nearTarget[k] ? along[k + 1] - rankSize[k + 1] / 2 - offset : along[k] + rankSize[k] / 2 + offset
                points.append(point(track, cross))
                cross = hops[h].t
                points.append(point(track, cross))
            }
            points.append(point(items[b].r - reach(b, cross - items[b].c), cross))
            return points
        }

        // Compute self-loop polylines and fixed label anchors.
        var edgePoints = [[FlowPoint]](repeating: [], count: diagram.edges.count)
        for (ci, ei) in chainEdgeIndices.enumerated() { edgePoints[ei] = chainPoints[ci] }
        var forced: [Int: (FlowPoint, LabelAnchor)] = [:]
        for (ei, sp) in selfPlacements {
            let n = nodes[ends[ei].u]
            let hw = n.w / 2, hh = n.h / 2
            let d = sp.depth, leg = sp.leg
            let pts: [FlowPoint]
            let lbl: (FlowPoint, LabelAnchor)?
            if sp.isCorner {
                switch sp.side {
                case .top:
                    let yOut = tenth(n.y - hh - d), xOut = tenth(n.x + hw + d)
                    pts = [FlowPoint(x: tenth(n.x), y: tenth(n.y - hh)), FlowPoint(x: tenth(n.x), y: yOut),
                           FlowPoint(x: xOut, y: yOut), FlowPoint(x: xOut, y: tenth(n.y)), FlowPoint(x: tenth(n.x + hw), y: tenth(n.y))]
                    lbl = labelWidth[ei] > 0 ? (FlowPoint(x: tenth((n.x + xOut) / 2), y: tenth(yOut - 13)), .middle) : nil
                case .bottom:
                    let yOut = tenth(n.y + hh + d), xOut = tenth(n.x + hw + d)
                    pts = [FlowPoint(x: tenth(n.x), y: tenth(n.y + hh)), FlowPoint(x: tenth(n.x), y: yOut),
                           FlowPoint(x: xOut, y: yOut), FlowPoint(x: xOut, y: tenth(n.y)), FlowPoint(x: tenth(n.x + hw), y: tenth(n.y))]
                    lbl = labelWidth[ei] > 0 ? (FlowPoint(x: tenth((n.x + xOut) / 2), y: tenth(yOut + 13)), .middle) : nil
                case .right:
                    let xOut = tenth(n.x + hw + d), yOut = tenth(n.y - hh - d)
                    pts = [FlowPoint(x: tenth(n.x + hw), y: tenth(n.y)), FlowPoint(x: xOut, y: tenth(n.y)),
                           FlowPoint(x: xOut, y: yOut), FlowPoint(x: tenth(n.x), y: yOut), FlowPoint(x: tenth(n.x), y: tenth(n.y - hh))]
                    lbl = labelWidth[ei] > 0 ? (FlowPoint(x: tenth(xOut + 8), y: tenth((n.y + yOut) / 2)), .start) : nil
                case .left:
                    let xOut = tenth(n.x - hw - d), yOut = tenth(n.y - hh - d)
                    pts = [FlowPoint(x: tenth(n.x - hw), y: tenth(n.y)), FlowPoint(x: xOut, y: tenth(n.y)),
                           FlowPoint(x: xOut, y: yOut), FlowPoint(x: tenth(n.x), y: yOut), FlowPoint(x: tenth(n.x), y: tenth(n.y - hh))]
                    lbl = labelWidth[ei] > 0 ? (FlowPoint(x: tenth(xOut - 8), y: tenth((n.y + yOut) / 2)), .end) : nil
                }
            } else {
                switch sp.side {
                case .top:
                    let y0 = tenth(n.y - sideReach(ends[ei].u, vertical: true, offset: -leg))
                    let y3 = tenth(n.y - sideReach(ends[ei].u, vertical: true, offset: leg))
                    let yOut = tenth(n.y - hh - d)
                    pts = [FlowPoint(x: tenth(n.x - leg), y: y0), FlowPoint(x: tenth(n.x - leg), y: yOut),
                           FlowPoint(x: tenth(n.x + leg), y: yOut), FlowPoint(x: tenth(n.x + leg), y: y3)]
                    lbl = labelWidth[ei] > 0 ? (FlowPoint(x: tenth(n.x), y: tenth(yOut - 13)), .middle) : nil
                case .bottom:
                    let y0 = tenth(n.y + sideReach(ends[ei].u, vertical: true, offset: leg))
                    let y3 = tenth(n.y + sideReach(ends[ei].u, vertical: true, offset: -leg))
                    let yOut = tenth(n.y + hh + d)
                    pts = [FlowPoint(x: tenth(n.x + leg), y: y0), FlowPoint(x: tenth(n.x + leg), y: yOut),
                           FlowPoint(x: tenth(n.x - leg), y: yOut), FlowPoint(x: tenth(n.x - leg), y: y3)]
                    lbl = labelWidth[ei] > 0 ? (FlowPoint(x: tenth(n.x), y: tenth(yOut + 13)), .middle) : nil
                case .right:
                    let x0 = tenth(n.x + sideReach(ends[ei].u, vertical: false, offset: -leg))
                    let x3 = tenth(n.x + sideReach(ends[ei].u, vertical: false, offset: leg))
                    let xOut = tenth(n.x + hw + d)
                    pts = [FlowPoint(x: x0, y: tenth(n.y - leg)), FlowPoint(x: xOut, y: tenth(n.y - leg)),
                           FlowPoint(x: xOut, y: tenth(n.y + leg)), FlowPoint(x: x3, y: tenth(n.y + leg))]
                    lbl = labelWidth[ei] > 0 ? (FlowPoint(x: tenth(xOut + 8), y: tenth(n.y)), .start) : nil
                case .left:
                    let x0 = tenth(n.x - sideReach(ends[ei].u, vertical: false, offset: leg))
                    let x3 = tenth(n.x - sideReach(ends[ei].u, vertical: false, offset: -leg))
                    let xOut = tenth(n.x - hw - d)
                    pts = [FlowPoint(x: x0, y: tenth(n.y + leg)), FlowPoint(x: xOut, y: tenth(n.y + leg)),
                           FlowPoint(x: xOut, y: tenth(n.y - leg)), FlowPoint(x: x3, y: tenth(n.y - leg))]
                    lbl = labelWidth[ei] > 0 ? (FlowPoint(x: tenth(xOut - 8), y: tenth(n.y)), .end) : nil
                }
            }
            edgePoints[ei] = pts
            if let lbl { forced[ei] = lbl }
        }

        let groups: [FlowRect?] = diagram.groups.map { group in
            let memberIndices = group.members.compactMap { index[$0] }
            guard !memberIndices.isEmpty else { return nil }
            let members = memberIndices.map { nodes[$0] }
            var minX = members.map { $0.x - $0.w / 2 }.min() ?? 0
            var maxX = members.map { $0.x + $0.w / 2 }.max() ?? 0
            var minY = members.map { $0.y - $0.h / 2 }.min() ?? 0
            var maxY = members.map { $0.y + $0.h / 2 }.max() ?? 0
            for mi in memberIndices {
                for ei in selfEdgesOf[mi] {
                    for p in edgePoints[ei] {
                        minX = min(minX, p.x); maxX = max(maxX, p.x)
                        minY = min(minY, p.y); maxY = max(maxY, p.y)
                    }
                    if let (lp, anchor) = forced[ei], labelWidth[ei] > 0 {
                        let w = labelWidth[ei]
                        let lx0 = anchor == .start ? lp.x : anchor == .middle ? lp.x - w / 2 : lp.x - w
                        minX = min(minX, lx0); maxX = max(maxX, lx0 + w)
                        minY = min(minY, lp.y - 7); maxY = max(maxY, lp.y + 7)
                    }
                }
                if let off = nodes[mi].labelOffset, let anchor = nodes[mi].labelAnchor {
                    let node = diagram.nodes[mi]
                    let w = max(node.labels.map { measure($0, M.labelSize, true) }.max() ?? 0,
                                node.tags.map { measure($0, M.tagSize, false) }.max() ?? 0)
                    let lx = nodes[mi].x + off.x, ly = nodes[mi].y + off.y
                    let lx0 = anchor == .start ? lx : anchor == .middle ? lx - w / 2 : lx - w
                    minX = min(minX, lx0); maxX = max(maxX, lx0 + w)
                    minY = min(minY, ly - 7); maxY = max(maxY, ly + (nodes[mi].tagged ? 22 : 7))
                }
            }
            let left = minX - M.groupPad, right = maxX + M.groupPad
            let top = minY - M.groupPad - M.groupTitle, bottom = maxY + M.groupPad
            return FlowRect(x: left, y: top, w: right - left, h: bottom - top)
        }

        let labelHalf = 7.0, labelGap = 7.0
        // Parallel edges (between the same two nodes) keep their outer labels on the outside.
        struct NodePair: Hashable { let lo: Int, hi: Int }
        var parallelGroups: [NodePair: [Int]] = [:]
        for ei in chainEdgeIndices {
            let end = ends[ei]
            parallelGroups[NodePair(lo: min(end.u, end.v), hi: max(end.u, end.v)), default: []].append(ei)
        }
        var parallelSide = [Int](repeating: 0, count: diagram.edges.count)
        for (_, group) in parallelGroups.sorted(by: { $0.value[0] < $1.value[0] }) where group.count > 1 {
            func middle(_ ei: Int) -> Double {
                guard let ci = chainOfEdge[ei] else { return 0 }
                let h = hops[hopsOf[ci][labelSegment[ci]]]; return (h.s + h.t) / 2
            }
            let ordered = group.sorted { middle($0) != middle($1) ? middle($0) < middle($1) : $0 < $1 }
            parallelSide[ordered[0]] = -1
            parallelSide[ordered[ordered.count - 1]] = 1
            // Three straight parallel lines in a vertical flow: the middle label sits on its own line and the
            // outer lines step out around it, so all three labels share one row.
            guard !H, ordered.count == 3, ordered.allSatisfy({ edgePoints[$0].count == 2 }) else { continue }
            let line = edgePoints[ordered[1]], mx = line[0].x, my = tenth((line[0].y + line[1].y) / 2)
            forced[ordered[1]] = (FlowPoint(x: mx, y: my), .middle)
            let clear = labelWidth[ordered[1]] / 2 + 8
            for ei in [ordered[0], ordered[2]] {
                let side = Double(parallelSide[ei]), p = edgePoints[ei], x0 = p[0].x, x = tenth(mx + side * clear)
                if side * (x - x0) > 0 {
                    edgePoints[ei] = [p[0], FlowPoint(x: x0, y: my - 12), FlowPoint(x: x, y: my - 12),
                                      FlowPoint(x: x, y: my + 12), FlowPoint(x: x0, y: my + 12), p[1]]
                }
                let outer = side < 0 ? min(x, x0) : max(x, x0)
                forced[ei] = (FlowPoint(x: outer + side * (labelGap + 1), y: my), side < 0 ? .end : .start)
            }
        }

        // Labels go beside the longest free run of the label hop: above a run across the page, right of a run down it,
        // with the text at least 7pt off the line so the travelling dot passes clear. Anything a label could touch
        // is an obstacle: every line, node, group border and title, and the labels already placed.
        struct Box {
            var x0, y0, x1, y1: Double
            func padded(_ d: Double) -> Box { Box(x0: x0 - d, y0: y0 - d, x1: x1 + d, y1: y1 + d) }
            func overlaps(_ other: Box) -> Bool { x0 < other.x1 && other.x0 < x1 && y0 < other.y1 && other.y0 < y1 }
        }
        var obstacles: [Box] = []
        for points in edgePoints {
            for (a, b) in zip(points, points.dropFirst()) {
                obstacles.append(Box(x0: min(a.x, b.x), y0: min(a.y, b.y), x1: max(a.x, b.x), y1: max(a.y, b.y)).padded(5))
            }
        }
        for (i, node) in nodes.enumerated() {
            obstacles.append(Box(x0: node.x - node.w / 2, y0: node.y - node.h / 2, x1: node.x + node.w / 2, y1: node.y + node.h / 2).padded(4))
            if let off = node.labelOffset, let anchor = node.labelAnchor {
                let dnode = diagram.nodes[i]
                let w = max(dnode.labels.map { measure($0, M.labelSize, true) }.max() ?? 0,
                            dnode.tags.map { measure($0, M.tagSize, false) }.max() ?? 0)
                let lx = node.x + off.x, ly = node.y + off.y
                let lx0 = anchor == .start ? lx : anchor == .middle ? lx - w / 2 : lx - w
                let extraBot = (!dnode.labels.isEmpty && node.tagged) ? 15.0 : 0.0
                obstacles.append(Box(x0: lx0, y0: ly - labelHalf, x1: lx0 + w, y1: ly + labelHalf + extraBot).padded(3))
            }
        }
        for (group, box) in zip(diagram.groups, groups) {
            guard let g = box else { continue }
            let x1 = g.x + g.w, y1 = g.y + g.h
            for side in [Box(x0: g.x, y0: g.y, x1: x1, y1: g.y), Box(x0: g.x, y0: y1, x1: x1, y1: y1),
                         Box(x0: g.x, y0: g.y, x1: g.x, y1: y1), Box(x0: x1, y0: g.y, x1: x1, y1: y1)] {
                obstacles.append(side.padded(3))
            }
            obstacles.append(Box(x0: g.x + 14, y0: g.y + 8, x1: g.x + 14 + measure(group.title, 12, true), y1: g.y + 24).padded(2))
        }
        func labelBox(_ p: FlowPoint, _ anchor: LabelAnchor, _ width: Double, half: Double = labelHalf) -> Box {
            let left = switch anchor {
            case .start: p.x
            case .middle: p.x - width / 2
            case .end: p.x - width
            }
            return Box(x0: left, y0: p.y - half, x1: left + width, y1: p.y + half)
        }
        // Place optional edge end texts (`fromText` / `toText`) near each end before placing main labels.
        var fromLabels = [(FlowPoint, LabelAnchor)?](repeating: nil, count: diagram.edges.count)
        var toLabels = [(FlowPoint, LabelAnchor)?](repeating: nil, count: diagram.edges.count)
        var endTextBoxes: [Box] = []
        // Spread end texts on shared fan-out / fan-in sides: upper edge puts text above/left, lower puts it below/right.
        var outPortOrder = [Int: (rank: Int, count: Int)]()
        var inPortOrder = [Int: (rank: Int, count: Int)]()
        for i in 0..<count {
            let outs = outEdges[i].map { ci in (chainEdgeIndices[ci], portOut[ci]) }.sorted { $0.1 < $1.1 }
            if outs.count > 1 { for (r, entry) in outs.enumerated() { outPortOrder[entry.0] = (r, outs.count) } }
            let ins = inEdges[i].map { ci in (chainEdgeIndices[ci], portIn[ci]) }.sorted { $0.1 < $1.1 }
            if ins.count > 1 { for (r, entry) in ins.enumerated() { inPortOrder[entry.0] = (r, ins.count) } }
        }
        func placeEndText(anchorPoint a: FlowPoint, toward b: FlowPoint, width: Double, preferSide: Int) -> (FlowPoint, LabelAnchor) {
            let across = a.y == b.y
            let half = 6.5
            let sides: [Double] = preferSide != 0 ? [Double(preferSide), Double(-preferSide)] : (across ? [-1.0, 1.0] : [1.0, -1.0])
            let gaps: [Double] = [11.0, 22.0, 34.0, 46.0]
            var fallback: (FlowPoint, LabelAnchor)?
            var textOnlyFallback: (FlowPoint, LabelAnchor)?
            for alongGap in gaps {
                for side in sides {
                    let p: FlowPoint
                    let anchor: LabelAnchor
                    if across {
                        let dir = b.x >= a.x ? 1.0 : -1.0
                        p = FlowPoint(x: tenth(a.x + dir * alongGap), y: tenth(a.y + side * (M.endTextGap + half)))
                        anchor = dir > 0 ? .start : .end
                    } else {
                        let dir = b.y >= a.y ? 1.0 : -1.0
                        p = FlowPoint(x: tenth(a.x + side * (M.endTextGap + 2)), y: tenth(a.y + dir * (alongGap + half)))
                        anchor = side > 0 ? .start : .end
                    }
                    let candidate = labelBox(p, anchor, width, half: half)
                    if fallback == nil { fallback = (p, anchor) }
                    if textOnlyFallback == nil, !endTextBoxes.contains(where: { $0.overlaps(candidate) }) {
                        textOnlyFallback = (p, anchor)
                    }
                    if !obstacles.contains(where: { $0.overlaps(candidate) }) {
                        return (p, anchor)
                    }
                }
            }
            return textOnlyFallback ?? fallback!
        }
        func preferredEndSide(edge ei: Int, isFrom: Bool) -> Int {
            if parallelSide[ei] != 0 { return parallelSide[ei] }
            let isStart = isFrom != flipped[ei]
            if let info = isStart ? outPortOrder[ei] : inPortOrder[ei] {
                if info.rank == 0 { return -1 }
                if info.rank == info.count - 1 { return 1 }
            }
            return 0
        }
        for ei in diagram.edges.indices where fromWidth[ei] > 0 || toWidth[ei] > 0 {
            let pts = edgePoints[ei]
            guard pts.count >= 2 else { continue }
            let startRun = (pts[0], pts[1]), endRun = (pts[pts.count - 1], pts[pts.count - 2])
            let fromRun = flipped[ei] ? endRun : startRun
            let toRun = flipped[ei] ? startRun : endRun
            if fromWidth[ei] > 0 {
                let placed = placeEndText(anchorPoint: fromRun.0, toward: fromRun.1, width: fromWidth[ei], preferSide: preferredEndSide(edge: ei, isFrom: true))
                fromLabels[ei] = placed
                let b = labelBox(placed.0, placed.1, fromWidth[ei], half: 6.5)
                endTextBoxes.append(b)
                obstacles.append(b.padded(2))
            }
            if toWidth[ei] > 0 {
                let placed = placeEndText(anchorPoint: toRun.0, toward: toRun.1, width: toWidth[ei], preferSide: preferredEndSide(edge: ei, isFrom: false))
                toLabels[ei] = placed
                let b = labelBox(placed.0, placed.1, toWidth[ei], half: 6.5)
                endTextBoxes.append(b)
                obstacles.append(b.padded(2))
            }
        }
        /// The label beside a run on one side, as near the run's middle as obstacles allow.
        func place(_ a: FlowPoint, _ b: FlowPoint, side: Double, width: Double) -> (FlowPoint, LabelAnchor)? {
            let across = a.y == b.y
            let lo = across ? min(a.x, b.x) : min(a.y, b.y), hi = across ? max(a.x, b.x) : max(a.y, b.y)
            let length = across ? width : 2 * labelHalf
            let band: (Double, Double) = across
                ? (side < 0 ? (a.y - labelGap - 2 * labelHalf, a.y - labelGap) : (a.y + labelGap, a.y + labelGap + 2 * labelHalf))
                : (side > 0 ? (a.x + labelGap + 1, a.x + labelGap + 1 + width) : (a.x - labelGap - 1 - width, a.x - labelGap - 1))
            var free = [(lo + length / 2, hi - length / 2)].filter { $0.0 <= $0.1 }
            for o in obstacles {
                let (b0, b1) = across ? (o.y0, o.y1) : (o.x0, o.x1)
                guard b0 < band.1, b1 > band.0 else { continue }
                let (c0, c1) = across ? (o.x0 - length / 2, o.x1 + length / 2) : (o.y0 - length / 2, o.y1 + length / 2)
                free = free.flatMap { f -> [(Double, Double)] in
                    guard c0 < f.1, c1 > f.0 else { return [f] }
                    return [(f.0, min(f.1, c0)), (max(f.0, c1), f.1)].filter { $0.0 < $0.1 }
                }
            }
            // The free stretch nearest the run's middle; the label sits in the middle of whichever part of it is clear.
            let centre = (lo + hi) / 2
            guard let f = free.min(by: { abs(min(max(centre, $0.0), $0.1) - centre) < abs(min(max(centre, $1.0), $1.1) - centre) }) else { return nil }
            let p = f.0 <= centre && centre <= f.1 ? centre : (f.0 + f.1) / 2
            if across { return (FlowPoint(x: tenth(p), y: (band.0 + band.1) / 2), .middle) }
            return (FlowPoint(x: side > 0 ? band.0 : band.1, y: tenth(p)), side > 0 ? .start : .end)
        }

        var labels = [(FlowPoint, LabelAnchor)?](repeating: nil, count: diagram.edges.count)
        let order = diagram.edges.indices.filter { labelWidth[$0] > 0 }.sorted { (forced[$0] == nil ? 1 : 0, $0) < (forced[$1] == nil ? 1 : 0, $1) }
        for ei in order {
            var label = forced[ei]
            if label == nil, let ci = chainOfEdge[ei] {
                // The runs of the label hop, clipped to its stretch along the flow, longest first.
                let chain = chains[ci], k = labelSegment[ci], points = edgePoints[ei]
                let start = k == 0 ? alongOf(points[0]) : items[chain[k]].r
                let end = k == chain.count - 2 ? alongOf(points[points.count - 1]) : items[chain[k + 1]].r
                var runs: [(FlowPoint, FlowPoint)] = []
                for (a, b) in zip(points, points.dropFirst()) {
                    let lo = max(min(alongOf(a), alongOf(b)), start), hi = min(max(alongOf(a), alongOf(b)), end)
                    if alongOf(a) == alongOf(b) {
                        if alongOf(a) >= start && alongOf(a) <= end { runs.append((a, b)) }
                    } else if hi > lo {
                        runs.append(H ? (FlowPoint(x: lo, y: a.y), FlowPoint(x: hi, y: a.y)) : (FlowPoint(x: a.x, y: lo), FlowPoint(x: a.x, y: hi)))
                    }
                }
                func length(_ r: (FlowPoint, FlowPoint)) -> Double { abs(r.0.x - r.1.x) + abs(r.0.y - r.1.y) }
                // Runs along the flow first, where a label reads as part of the arrow, then the tracks across it.
                func across(_ r: (FlowPoint, FlowPoint)) -> Int { alongOf(r.0) == alongOf(r.1) ? 1 : 0 }
                runs = runs.enumerated().sorted {
                    (across($0.element), -length($0.element), $0.offset) < (across($1.element), -length($1.element), $1.offset)
                }.map(\.element)
                func preferred(_ r: (FlowPoint, FlowPoint)) -> Double {
                    parallelSide[ei] != 0 ? Double(parallelSide[ei]) : r.0.y == r.1.y ? -1 : 1
                }
                for flip in [1.0, -1.0] where label == nil {
                    for run in runs where label == nil { label = place(run.0, run.1, side: flip * preferred(run), width: labelWidth[ei]) }
                }
                // Nowhere free: on the line itself, where the label's halo knocks it out.
                if label == nil, let run = runs.first {
                    label = (FlowPoint(x: tenth((run.0.x + run.1.x) / 2), y: tenth((run.0.y + run.1.y) / 2)), .middle)
                }
            }
            labels[ei] = label
            if let (p, anchor) = label { obstacles.append(labelBox(p, anchor, labelWidth[ei]).padded(4)) }
        }

        var x0 = Double.infinity, y0 = Double.infinity, x1 = -Double.infinity, y1 = -Double.infinity
        func grow(_ ax: Double, _ ay: Double, _ bx: Double, _ by: Double) { x0 = min(x0, ax); y0 = min(y0, ay); x1 = max(x1, bx); y1 = max(y1, by) }
        var edges: [Edge] = []
        for (ei, points) in edgePoints.enumerated() {
            let first = points[0], last = points[points.count - 1]
            let (label, anchor) = labels[ei] ?? (FlowPoint(x: tenth((first.x + last.x) / 2), y: tenth((first.y + last.y) / 2)), .middle)
            let from = diagram.nodes[ends[ei].u].group
            edges.append(Edge(points: points, flipped: flipped[ei], label: label, labelAnchor: anchor,
                              labelWidth: labelWidth[ei], insideGroup: from != nil && from == diagram.nodes[ends[ei].v].group,
                              fromLabel: fromLabels[ei]?.0, fromAnchor: fromLabels[ei]?.1, fromWidth: fromWidth[ei],
                              toLabel: toLabels[ei]?.0, toAnchor: toLabels[ei]?.1, toWidth: toWidth[ei]))
            for p in points { grow(p.x, p.y, p.x, p.y) }
            if labelWidth[ei] > 0 {
                let box = labelBox(label, anchor, labelWidth[ei])
                grow(box.x0, box.y0, box.x1, box.y1)
            }
            if let (p, a) = fromLabels[ei], fromWidth[ei] > 0 {
                let box = labelBox(p, a, fromWidth[ei], half: 6.5)
                grow(box.x0, box.y0, box.x1, box.y1)
            }
            if let (p, a) = toLabels[ei], toWidth[ei] > 0 {
                let box = labelBox(p, a, toWidth[ei], half: 6.5)
                grow(box.x0, box.y0, box.x1, box.y1)
            }
        }
        for (i, node) in nodes.enumerated() {
            grow(node.x - node.w / 2, node.y - node.h / 2, node.x + node.w / 2, node.y + node.h / 2)
            if let off = node.labelOffset, let anchor = node.labelAnchor {
                let dnode = diagram.nodes[i]
                let w = max(dnode.labels.map { measure($0, M.labelSize, true) }.max() ?? 0,
                            dnode.tags.map { measure($0, M.tagSize, false) }.max() ?? 0)
                let lx = node.x + off.x, ly = node.y + off.y
                let lx0 = anchor == .start ? lx : anchor == .middle ? lx - w / 2 : lx - w
                let extraBot = (!dnode.labels.isEmpty && node.tagged) ? 15.0 : 0.0
                grow(lx0, ly - labelHalf, lx0 + w, ly + labelHalf + extraBot)
            }
        }
        for g in groups.compactMap({ $0 }) { grow(g.x, g.y, g.x + g.w, g.y + g.h) }
        let bounds = FlowRect(x: (x0 - M.margin).rounded(.down), y: (y0 - M.margin).rounded(.down),
                              w: (x1 - x0 + 2 * M.margin).rounded(.up), h: (y1 - y0 + 2 * M.margin).rounded(.up))
        return FlowLayout(horizontal: H, nodes: nodes, edges: edges, groups: groups, bounds: bounds, crossings: bestCount)
    }
}
