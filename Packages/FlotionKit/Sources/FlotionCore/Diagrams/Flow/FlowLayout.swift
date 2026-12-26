import CoreText
import Foundation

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
}

/// Measures text in the system font, the same face the web view draws with.
public enum FlowText {
    /// Making a font costs more than measuring a short line, so each size and weight is made once.
    private static let fonts = FlowFontCache()

    public static func width(_ text: String, size: Double, medium: Bool) -> Double {
        let font = fonts.font(size: size, medium: medium)
        let string = NSAttributedString(string: text, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
        // A little slack: the web view may shape the same text a fraction wider.
        return ceil(CTLineGetTypographicBounds(CTLineCreateWithAttributedString(string), nil, nil, nil) * 1.03)
    }
}

/// Fonts made once per size and weight. CoreText fonts are immutable, so sharing one across threads is safe.
private final class FlowFontCache: @unchecked Sendable {
    private let lock = NSLock()
    private var fonts: [String: CTFont] = [:]

    func font(size: Double, medium: Bool) -> CTFont {
        let key = "\(size)|\(medium)"
        lock.lock()
        defer { lock.unlock() }
        if let hit = fonts[key] { return hit }
        var font = CTFontCreateUIFontForLanguage(.system, size, nil) ?? CTFontCreateWithName("Helvetica Neue" as CFString, size, nil)
        if medium {
            let traits = [kCTFontTraitsAttribute: [kCTFontWeightTrait: 0.23]] as CFDictionary
            font = CTFontCreateWithFontDescriptor(CTFontDescriptorCreateCopyWithAttributes(CTFontCopyFontDescriptor(font), traits), size, nil)
        }
        fonts[key] = font
        return font
    }
}

extension FlowText {
    /// How many lines `text` wraps to in a column `width` points wide, with the first `boldPrefix`
    /// characters in the semibold face.
    static func lines(_ text: String, size: Double, width: Double, boldPrefix: Int = 0) -> Int {
        guard !text.isEmpty else { return 0 }
        let font = CTFontCreateUIFontForLanguage(.system, size, nil) ?? CTFontCreateWithName("Helvetica Neue" as CFString, size, nil)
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
            }
            return Node(x: 0, y: 0, w: even(w), h: even(h), tagged: tagged)
        }

        // Break cycles: an edge that points back up the depth-first tree is laid out reversed.
        let index = Dictionary(uniqueKeysWithValues: diagram.nodes.enumerated().map { ($1.id, $0) })
        let ends = diagram.edges.map { (u: index[$0.from] ?? 0, v: index[$0.to] ?? 0) }
        var outgoing = [[Int]](repeating: [], count: count)
        for (i, end) in ends.enumerated() { outgoing[end.u].append(i) }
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
        let laid = ends.enumerated().map { i, end in flipped[i] ? (a: end.v, b: end.u) : (a: end.u, b: end.v) }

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
        func separation(_ a: Item, _ b: Item) -> Double { a.cs / 2 + b.cs / 2 + gap(a, b) }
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
            case .box: return (H ? hh : hw) - M.boxRadius - 1
            case .database: return H ? hh - M.databaseRy - 2 : 0
            case .pill: return H ? 0 : hw - hh - 2
            case .circle, .diamond: return 0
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
        let labelWidth = diagram.edges.map { edge in edge.labels.map { measure($0, M.edgeLabelSize, true) }.max() ?? 0 }
        for ei in diagram.edges.indices where labelWidth[ei] > 0 {
            let hop = hops[hopsOf[ei][labelSegment[ei]]]
            let track = hop.level > 0 ? firstTrack + Double(hop.level - 1) * trackSpacing : 0
            let need = H ? (hop.level > 0 ? track + labelWidth[ei] + 24 : labelWidth[ei] + 44) : (hop.level > 0 ? track + 40 : 0)
            rankGap[hop.gap] = max(rankGap[hop.gap], need.rounded(.up))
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
            case .circle: return max(0, hw * hw - d * d).squareRoot()
            case .diamond: return H ? hw * (1 - a / hh) : hh * (1 - a / hw)
            case .pill:
                if H { return hw - hh + max(0, hh * hh - d * d).squareRoot() }
                return a <= hw - hh ? hh : max(0, hh * hh - (a - hw + hh) * (a - hw + hh)).squareRoot()
            case .database: return H ? hw : hh - M.databaseRy + M.databaseRy * max(0, 1 - (d / hw) * (d / hw)).squareRoot()
            case .box: return H ? hw : hh
            }
        }
        func tenth(_ v: Double) -> Double { (v * 10).rounded() / 10 }
        func point(_ r: Double, _ c: Double) -> FlowPoint { H ? FlowPoint(x: tenth(r), y: tenth(c)) : FlowPoint(x: tenth(c), y: tenth(r)) }
        func alongOf(_ p: FlowPoint) -> Double { H ? p.x : p.y }

        // Each arrow as its corners: out of the source port, across on each hop's track, into the target port.
        var edgePoints: [[FlowPoint]] = chains.enumerated().map { ei, chain in
            let a = chain[0], b = chain[chain.count - 1]
            var cross = items[a].c + portOut[ei]
            var points = [point(items[a].r + reach(a, portOut[ei]), cross)]
            for h in hopsOf[ei] where hops[h].level > 0 {
                let k = hops[h].gap, offset = firstTrack + Double(hops[h].level - 1) * trackSpacing
                let track = nearTarget[k] ? along[k + 1] - rankSize[k + 1] / 2 - offset : along[k] + rankSize[k] / 2 + offset
                points.append(point(track, cross))
                cross = hops[h].t
                points.append(point(track, cross))
            }
            points.append(point(items[b].r - reach(b, cross - items[b].c), cross))
            return points
        }

        let groups: [FlowRect?] = diagram.groups.map { group in
            let members = group.members.compactMap { index[$0] }.map { nodes[$0] }
            guard !members.isEmpty else { return nil }
            let left = (members.map { $0.x - $0.w / 2 }.min() ?? 0) - M.groupPad, right = (members.map { $0.x + $0.w / 2 }.max() ?? 0) + M.groupPad
            let top = (members.map { $0.y - $0.h / 2 }.min() ?? 0) - M.groupPad - M.groupTitle, bottom = (members.map { $0.y + $0.h / 2 }.max() ?? 0) + M.groupPad
            return FlowRect(x: left, y: top, w: right - left, h: bottom - top)
        }

        let labelHalf = 7.0, labelGap = 7.0
        // Parallel edges (between the same two nodes) keep their outer labels on the outside.
        struct NodePair: Hashable { let lo: Int, hi: Int }
        var parallelGroups: [NodePair: [Int]] = [:]
        for (ei, end) in ends.enumerated() {
            parallelGroups[NodePair(lo: min(end.u, end.v), hi: max(end.u, end.v)), default: []].append(ei)
        }
        var parallelSide = [Int](repeating: 0, count: chains.count)
        var forced: [Int: (FlowPoint, LabelAnchor)] = [:]
        for (_, group) in parallelGroups.sorted(by: { $0.value[0] < $1.value[0] }) where group.count > 1 {
            func middle(_ ei: Int) -> Double { let h = hops[hopsOf[ei][labelSegment[ei]]]; return (h.s + h.t) / 2 }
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
        }
        var obstacles: [Box] = []
        for points in edgePoints {
            for (a, b) in zip(points, points.dropFirst()) {
                obstacles.append(Box(x0: min(a.x, b.x), y0: min(a.y, b.y), x1: max(a.x, b.x), y1: max(a.y, b.y)).padded(5))
            }
        }
        for node in nodes { obstacles.append(Box(x0: node.x - node.w / 2, y0: node.y - node.h / 2, x1: node.x + node.w / 2, y1: node.y + node.h / 2).padded(4)) }
        for (group, box) in zip(diagram.groups, groups) {
            guard let g = box else { continue }
            let x1 = g.x + g.w, y1 = g.y + g.h
            for side in [Box(x0: g.x, y0: g.y, x1: x1, y1: g.y), Box(x0: g.x, y0: y1, x1: x1, y1: y1),
                         Box(x0: g.x, y0: g.y, x1: g.x, y1: y1), Box(x0: x1, y0: g.y, x1: x1, y1: y1)] {
                obstacles.append(side.padded(3))
            }
            obstacles.append(Box(x0: g.x + 14, y0: g.y + 8, x1: g.x + 14 + measure(group.title, 12, true), y1: g.y + 24).padded(2))
        }
        func labelBox(_ p: FlowPoint, _ anchor: LabelAnchor, _ width: Double) -> Box {
            let left = switch anchor {
            case .start: p.x
            case .middle: p.x - width / 2
            case .end: p.x - width
            }
            return Box(x0: left, y0: p.y - labelHalf, x1: left + width, y1: p.y + labelHalf)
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

        var labels = [(FlowPoint, LabelAnchor)?](repeating: nil, count: chains.count)
        let order = diagram.edges.indices.filter { labelWidth[$0] > 0 }.sorted { (forced[$0] == nil ? 1 : 0, $0) < (forced[$1] == nil ? 1 : 0, $1) }
        for ei in order {
            var label = forced[ei]
            if label == nil {
                // The runs of the label hop, clipped to its stretch along the flow, longest first.
                let chain = chains[ei], k = labelSegment[ei], points = edgePoints[ei]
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
                              labelWidth: labelWidth[ei], insideGroup: from != nil && from == diagram.nodes[ends[ei].v].group))
            for p in points { grow(p.x, p.y, p.x, p.y) }
            if labelWidth[ei] > 0 {
                let box = labelBox(label, anchor, labelWidth[ei])
                grow(box.x0, box.y0, box.x1, box.y1)
            }
        }
        for node in nodes { grow(node.x - node.w / 2, node.y - node.h / 2, node.x + node.w / 2, node.y + node.h / 2) }
        for g in groups.compactMap({ $0 }) { grow(g.x, g.y, g.x + g.w, g.y + g.h) }
        let bounds = FlowRect(x: (x0 - M.margin).rounded(.down), y: (y0 - M.margin).rounded(.down),
                              w: (x1 - x0 + 2 * M.margin).rounded(.up), h: (y1 - y0 + 2 * M.margin).rounded(.up))
        return FlowLayout(horizontal: H, nodes: nodes, edges: edges, groups: groups, bounds: bounds, crossings: bestCount)
    }
}
