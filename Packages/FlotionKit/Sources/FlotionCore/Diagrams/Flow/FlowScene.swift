import Foundation
import Synchronization

/// Everything the player needs to draw and animate one diagram, already resolved: outlines as SVG paths,
/// arrows cut to the node edges, and the full picture at every step. The player decides nothing; it only
/// switches between these states. Encoded as JSON into the diagram's document.
public struct FlowScene: Codable, Sendable, Equatable {
    public struct Node: Codable, Sendable, Equatable {
        public var x: Double
        public var y: Double
        /// The outline, centred on the origin.
        public var d: String
        /// How far the text sits below centre (a database's lid pushes it down).
        public var sink: Double
        /// Set only for extended node kinds (`"start"`, `"end"`, `"table"`).
        public var kind: String?
        /// Box dimensions and row layout, set only for `"table"` nodes.
        public var w: Double?
        public var h: Double?
        public var rows: [FlowTableRow]?
        public var headerH: Double?
        public var rowH: Double?
        /// External label offset and anchor, set only for `"start"` / `"end"` dots with text.
        public var lx: Double?
        public var ly: Double?
        public var la: String?

        public init(x: Double, y: Double, d: String, sink: Double,
                    kind: String? = nil, w: Double? = nil, h: Double? = nil,
                    rows: [FlowTableRow]? = nil, headerH: Double? = nil, rowH: Double? = nil,
                    lx: Double? = nil, ly: Double? = nil, la: String? = nil) {
            self.x = x; self.y = y; self.d = d; self.sink = sink
            self.kind = kind; self.w = w; self.h = h
            self.rows = rows; self.headerH = headerH; self.rowH = rowH
            self.lx = lx; self.ly = ly; self.la = la
        }
    }
    public struct Edge: Codable, Sendable, Equatable {
        /// The line trimmed for each arrowhead placement: far end, near end, both ends, or neither.
        public var lineHi: String
        public var lineLo: String
        public var lineBoth: String
        public var lineNone: String
        public var headHi: String
        public var headLo: String
        public var lx: Double
        public var ly: Double
        public var anchor: String
        public var solid: Bool
        public var inGroup: Bool
        /// Optional short end texts near `from` and `to`, omitted when unused.
        public var fromText: String?
        public var fx: Double?
        public var fy: Double?
        public var fa: String?
        public var toText: String?
        public var tx: Double?
        public var ty: Double?
        public var ta: String?

        public init(lineHi: String, lineLo: String, lineBoth: String, lineNone: String,
                    headHi: String, headLo: String, lx: Double, ly: Double, anchor: String,
                    solid: Bool, inGroup: Bool,
                    fromText: String? = nil, fx: Double? = nil, fy: Double? = nil, fa: String? = nil,
                    toText: String? = nil, tx: Double? = nil, ty: Double? = nil, ta: String? = nil) {
            self.lineHi = lineHi; self.lineLo = lineLo; self.lineBoth = lineBoth; self.lineNone = lineNone
            self.headHi = headHi; self.headLo = headLo; self.lx = lx; self.ly = ly; self.anchor = anchor
            self.solid = solid; self.inGroup = inGroup
            self.fromText = fromText; self.fx = fx; self.fy = fy; self.fa = fa
            self.toText = toText; self.tx = tx; self.ty = ty; self.ta = ta
        }
    }
    public struct Group: Codable, Sendable, Equatable {
        public var x: Double
        public var y: Double
        /// Zero for a group with no members, which draws nothing.
        public var w: Double
        public var h: Double
        public var title: String
    }
    public struct NodeState: Codable, Sendable, Equatable {
        public var on: Bool
        public var dim: Bool
        public var label: String
        public var tag: String
        public var tone: String?
        /// The step is about this node, so it draws in ink rather than at rest.
        public var active: Bool
        /// Per-row tones for `"table"` nodes, omitted when no row is marked.
        public var rowTones: [String?]?

        public init(on: Bool, dim: Bool, label: String, tag: String, tone: String?, active: Bool, rowTones: [String?]? = nil) {
            self.on = on; self.dim = dim; self.label = label; self.tag = tag; self.tone = tone; self.active = active; self.rowTones = rowTones
        }
    }
    public struct EdgeState: Codable, Sendable, Equatable {
        public var on: Bool
        public var dim: Bool
        public var live: Bool
        public var label: String
        /// Arrowhead placement along the laid-out path: `"hi"`, `"lo"`, `"both"`, or `"none"`.
        public var heads: String
        /// Omitted when the arrow is not marked.
        public var tone: String? = nil
    }
    public struct GroupState: Codable, Sendable, Equatable {
        public var on: Bool
        public var dim: Bool
    }
    public struct Send: Codable, Sendable, Equatable {
        public var edge: Int
        /// The message travels with the flow (from the line's start to its end).
        public var forward: Bool
        /// Index of the receiving node, which pulses when the message lands.
        public var to: Int
        /// Optional index of the sending node. When omitted, the player picks the node nearest the path start.
        public var from: Int?

        private enum CodingKeys: String, CodingKey { case edge, forward, to, from }

        public init(edge: Int, forward: Bool, to: Int, from: Int? = nil) {
            self.edge = edge; self.forward = forward; self.to = to; self.from = from
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            edge = try c.decode(Int.self, forKey: .edge)
            forward = try c.decode(Bool.self, forKey: .forward)
            to = try c.decode(Int.self, forKey: .to)
            from = try c.decodeIfPresent(Int.self, forKey: .from)
        }

        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(edge, forKey: .edge)
            try c.encode(forward, forKey: .forward)
            try c.encode(to, forKey: .to)
            if let from { try c.encode(from, forKey: .from) }
        }
    }
    /// Simple primitives drawn behind (`back`) or in front of (`front`) graph elements.
    /// Forms such as `plot pie`, `plot`, `lanes`, `cells`, `sets` and `sequence` build these.
    public struct Mark: Codable, Sendable, Equatable {
        public enum Role: String, Codable, Sendable, Equatable, CaseIterable {
            case axis, grid, tick, area, band, bar, line, dot, frame, title, value, note, leader
        }
        public enum Layer: String, Codable, Sendable, Equatable {
            case back, front
        }

        public var role: Role
        public var layer: Layer
        public var x: Double
        public var y: Double
        public var anchor: String
        /// Draws text with a stroke in the background color behind it, for labels over grid lines.
        public var halo: Bool

        private enum CodingKeys: String, CodingKey { case role, layer, x, y, anchor, halo }

        public init(role: Role, layer: Layer = .front, x: Double = 0, y: Double = 0, anchor: String = "start", halo: Bool = false) {
            self.role = role; self.layer = layer; self.x = x; self.y = y; self.anchor = anchor; self.halo = halo
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            role = try c.decode(Role.self, forKey: .role)
            layer = try c.decode(Layer.self, forKey: .layer)
            x = try c.decode(Double.self, forKey: .x)
            y = try c.decode(Double.self, forKey: .y)
            anchor = try c.decode(String.self, forKey: .anchor)
            halo = try c.decodeIfPresent(Bool.self, forKey: .halo) ?? false
        }

        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(role, forKey: .role)
            try c.encode(layer, forKey: .layer)
            try c.encode(x, forKey: .x)
            try c.encode(y, forKey: .y)
            try c.encode(anchor, forKey: .anchor)
            if halo { try c.encode(halo, forKey: .halo) }
        }
    }
    public struct MarkState: Codable, Sendable, Equatable {
        public var on: Bool
        public var dim: Bool
        public var d: String
        public var text: String
        public var x: Double
        public var y: Double
        /// Role tone (`accent`, `good`, `warn`, `bad`, `muted`) or internal neutral level (`n1`, `n2`, `n3`).
        public var tone: String?
        public var active: Bool

        public init(on: Bool = true, dim: Bool = false, d: String = "", text: String = "",
                    x: Double = 0, y: Double = 0, tone: String? = nil, active: Bool = true) {
            self.on = on; self.dim = dim; self.d = d; self.text = text
            self.x = x; self.y = y; self.tone = tone; self.active = active
        }
    }
    public struct Step: Codable, Sendable, Equatable {
        public var title: String
        public var caption: String
        public var nodes: [NodeState]
        public var edges: [EdgeState]
        public var groups: [GroupState]
        public var sends: [Send]
        public var marks: [MarkState]
        /// One answer per lens part; `nil` means unchanged since the step before.
        public var says: [Say?]

        private enum CodingKeys: String, CodingKey { case title, caption, nodes, edges, groups, sends, marks, says }

        public init(title: String, caption: String, nodes: [NodeState] = [], edges: [EdgeState] = [],
                    groups: [GroupState] = [], sends: [Send] = [], marks: [MarkState] = [], says: [Say?] = []) {
            self.title = title; self.caption = caption; self.nodes = nodes; self.edges = edges
            self.groups = groups; self.sends = sends; self.marks = marks; self.says = says
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            title = try c.decode(String.self, forKey: .title)
            caption = try c.decode(String.self, forKey: .caption)
            nodes = try c.decode([NodeState].self, forKey: .nodes)
            edges = try c.decode([EdgeState].self, forKey: .edges)
            groups = try c.decode([GroupState].self, forKey: .groups)
            sends = try c.decode([Send].self, forKey: .sends)
            marks = try c.decodeIfPresent([MarkState].self, forKey: .marks) ?? []
            says = try c.decodeIfPresent([Say?].self, forKey: .says) ?? []
        }

        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(title, forKey: .title)
            try c.encode(caption, forKey: .caption)
            try c.encode(nodes, forKey: .nodes)
            try c.encode(edges, forKey: .edges)
            try c.encode(groups, forKey: .groups)
            try c.encode(sends, forKey: .sends)
            if !marks.isEmpty { try c.encode(marks, forKey: .marks) }
            if !says.isEmpty { try c.encode(says, forKey: .says) }
        }
    }

    /// The drawing's bounds in points; also its SVG view box.
    public var x: Double
    public var y: Double
    public var w: Double
    public var h: Double
    /// False for a diagram without steps: it shows one picture and no step line, caption or controls.
    public var stepped: Bool
    /// The widest step title on the step line. When a title does not fit its station's column, the
    /// stations show numbers and the current title leads the caption instead.
    public var titleWidth: Double
    public var nodes: [Node]
    public var edges: [Edge]
    public var groups: [Group]
    public var marks: [Mark]
    public var steps: [Step]
    /// Interactive pointing metadata. `nil` when the figure does not answer to pointing.
    public var lens: Lens?
    private var heights = HeightCache()

    private enum CodingKeys: String, CodingKey { case x, y, w, h, stepped, titleWidth, nodes, edges, groups, marks, steps, lens }

    public init(x: Double, y: Double, w: Double, h: Double, stepped: Bool, titleWidth: Double,
                nodes: [Node] = [], edges: [Edge] = [], groups: [Group] = [], marks: [Mark] = [], steps: [Step],
                lens: Lens? = nil) {
        self.x = x; self.y = y; self.w = w; self.h = h
        self.stepped = stepped; self.titleWidth = titleWidth
        self.nodes = nodes; self.edges = edges; self.groups = groups; self.marks = marks; self.steps = steps
        self.lens = lens
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        x = try c.decode(Double.self, forKey: .x)
        y = try c.decode(Double.self, forKey: .y)
        w = try c.decode(Double.self, forKey: .w)
        h = try c.decode(Double.self, forKey: .h)
        stepped = try c.decode(Bool.self, forKey: .stepped)
        titleWidth = try c.decode(Double.self, forKey: .titleWidth)
        nodes = try c.decode([Node].self, forKey: .nodes)
        edges = try c.decode([Edge].self, forKey: .edges)
        groups = try c.decode([Group].self, forKey: .groups)
        marks = try c.decodeIfPresent([Mark].self, forKey: .marks) ?? []
        steps = try c.decode([Step].self, forKey: .steps)
        lens = try c.decodeIfPresent(Lens.self, forKey: .lens)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(x, forKey: .x)
        try c.encode(y, forKey: .y)
        try c.encode(w, forKey: .w)
        try c.encode(h, forKey: .h)
        try c.encode(stepped, forKey: .stepped)
        try c.encode(titleWidth, forKey: .titleWidth)
        try c.encode(nodes, forKey: .nodes)
        try c.encode(edges, forKey: .edges)
        try c.encode(groups, forKey: .groups)
        if !marks.isEmpty { try c.encode(marks, forKey: .marks) }
        try c.encode(steps, forKey: .steps)
        if let lens { try c.encode(lens, forKey: .lens) }
    }

    /// The step line under the drawing with the space around it, and the caption under that: as many lines
    /// of `captionLine` points as the longest caption needs, next to the step controls, which take `controlsWidth`.
    public static let stripHeight = 58.0
    public static let captionLine = 21.0
    public static let controlsWidth = 96.0
    /// Space above the answer line under a still interactive figure.
    public static let answerGap = 12.0

    /// The height the diagram needs in a column `width` points wide: the drawing, which is never enlarged,
    /// only scaled down to fit, then the step line and room for the longest caption or answer at that width.
    public func displayHeight(forWidth width: Double) -> Double {
        let scale = w > 0 ? min(1, max(0.1, width / w)) : 1
        let drawing = (h * scale).rounded(.up)
        // An unbounded column, as when a diagram's stored height is worked out, sets captions as wide as the drawing.
        let column = width.isFinite ? width : max(w, 420)
        if stepped {
            let captionH = heights.value(for: .caption, width: column) { captionHeight(forWidth: column) }
            let answerH = lens != nil ? heights.value(for: .answer, width: column) { answerHeight(forWidth: column, hasControls: true) } : 0
            return drawing + Self.stripHeight + max(captionH, answerH)
        }
        if lens != nil {
            let answerH = heights.value(for: .answer, width: column) { answerHeight(forWidth: column, hasControls: false) }
            return drawing + Self.answerGap + answerH
        }
        return drawing
    }

    /// Whether the step titles are too wide for their stations, so numbers show instead.
    public func numbered(forWidth width: Double) -> Bool { width / Double(max(1, steps.count)) - 8 < titleWidth }

    private func captionHeight(forWidth width: Double) -> Double {
        // A little narrower than the web view's column, which may set the same words a fraction wider.
        let measure = max(80, width - Self.controlsWidth) * 0.97 - 4
        let numbered = numbered(forWidth: width)
        let lines = steps.map { step in
            numbered && !step.title.isEmpty
                ? FlowText.lines(step.title + "  " + step.caption, size: 14, width: measure, boldPrefix: step.title.utf16.count)
                : FlowText.lines(step.caption, size: 14, width: measure)
        }.max() ?? 0
        return Double(max(1, lines)) * Self.captionLine + 4
    }

    private func answerHeight(forWidth width: Double, hasControls: Bool) -> Double {
        guard let lens else { return 0 }
        let measure = max(1, hasControls ? width - Self.controlsWidth : width) * 0.97 - 4
        var maxLines = FlowText.lines(lens.hint, size: 14, width: measure)
        for step in steps {
            for case let say? in step.says {
                let text = say.body.isEmpty ? say.lead : say.lead + "  " + say.body
                let lines = FlowText.lines(text, size: 14, width: measure, boldPrefix: say.lead.utf16.count)
                if lines > maxLines { maxLines = lines }
            }
        }
        return Double(max(1, maxLines)) * Self.captionLine + 4
    }

    /// Parses and lays out Flow source (ordinary `flow` or any registered form).
    /// Throws `FlotionError.invalid` listing every problem by line.
    public init(source: String) throws {
        let (scene, _, issues) = FlowForms.parse(source)
        guard issues.isEmpty, let scene else { throw FlotionError.invalid(FlowIssue.report(issues)) }
        self = scene
    }

    public init(diagram: FlowDiagram, layout: FlowLayout? = nil) {
        let layout = layout ?? FlowLayout.compute(diagram)
        x = layout.bounds.x; y = layout.bounds.y; w = layout.bounds.w; h = layout.bounds.h
        stepped = !diagram.steps.isEmpty
        titleWidth = diagram.steps.map { FlowText.width($0.title, size: 12, medium: true) }.max() ?? 0
        nodes = zip(diagram.nodes, layout.nodes).map { node, box in
            let kind: String? = switch node.shape {
            case .start: "start"
            case .end: "end"
            case .table: "table"
            default: nil
            }
            let isTable = node.shape == .table
            let isDot = node.shape == .start || node.shape == .end
            return Node(x: box.x, y: box.y, d: Self.outline(node.shape, w: box.w, h: box.h),
                        sink: node.shape == .database ? FlowMetrics.databaseRy / 2 : 0,
                        kind: kind,
                        w: isTable ? box.w : nil,
                        h: isTable ? box.h : nil,
                        rows: isTable ? node.rows : nil,
                        headerH: isTable ? box.tableHeaderH : nil,
                        rowH: isTable ? box.tableRowH : nil,
                        lx: isDot ? box.labelOffset?.x : nil,
                        ly: isDot ? box.labelOffset?.y : nil,
                        la: isDot ? box.labelAnchor?.rawValue : nil)
        }
        edges = zip(diagram.edges, layout.edges).map { edge, path in
            let hasFrom = !edge.fromText.isEmpty && path.fromLabel != nil
            let hasTo = !edge.toText.isEmpty && path.toLabel != nil
            return Edge(lineHi: Self.line(path.points, trimStart: false, trimEnd: true),
                        lineLo: Self.line(path.points, trimStart: true, trimEnd: false),
                        lineBoth: Self.line(path.points, trimStart: true, trimEnd: true),
                        lineNone: Self.line(path.points, trimStart: false, trimEnd: false),
                        headHi: Self.head(path.points, atEnd: true), headLo: Self.head(path.points, atEnd: false),
                        lx: path.label.x, ly: path.label.y, anchor: path.labelAnchor.rawValue,
                        solid: !edge.dashed, inGroup: path.insideGroup,
                        fromText: hasFrom ? edge.fromText : nil,
                        fx: hasFrom ? path.fromLabel?.x : nil,
                        fy: hasFrom ? path.fromLabel?.y : nil,
                        fa: hasFrom ? path.fromAnchor?.rawValue : nil,
                        toText: hasTo ? edge.toText : nil,
                        tx: hasTo ? path.toLabel?.x : nil,
                        ty: hasTo ? path.toLabel?.y : nil,
                        ta: hasTo ? path.toAnchor?.rawValue : nil)
        }
        groups = zip(diagram.groups, layout.groups).map { group, box in
            Group(x: box?.x ?? 0, y: box?.y ?? 0, w: box?.w ?? 0, h: box?.h ?? 0, title: group.title)
        }
        marks = []
        let index = Dictionary(uniqueKeysWithValues: diagram.nodes.enumerated().map { ($1.id, $0) })
        let states = diagram.states()
        let graphLens = Self.buildGraphLens(diagram: diagram, layout: layout, states: states)
        lens = graphLens?.lens
        steps = states.enumerated().map { i, state in
            Step(title: i < diagram.steps.count ? diagram.steps[i].title : "",
                 caption: i < diagram.steps.count ? diagram.steps[i].caption : "",
                 nodes: zip(diagram.nodes, state.nodes).map { dnode, snode in
                     let rowTones: [String?]? = (dnode.shape == .table && !snode.rowTones.isEmpty)
                         ? (0..<dnode.rows.count).map { snode.rowTones[$0]?.rawValue }
                         : nil
                     return NodeState(on: snode.visible, dim: snode.dim, label: snode.label, tag: snode.tag,
                                      tone: snode.tone?.rawValue, active: snode.active, rowTones: rowTones)
                 },
                 edges: zip(state.edges, layout.edges).map {
                     EdgeState(on: $0.visible, dim: $0.dim, live: $0.live, label: $0.label,
                               heads: Self.resolvedHeads($0.heads, flipped: $1.flipped), tone: $0.tone?.rawValue)
                 },
                 groups: state.groups.map { GroupState(on: $0.visible, dim: $0.dim) },
                 sends: state.sends.map { Send(edge: $0.edge, forward: $0.against == layout.edges[$0.edge].flipped, to: index[$0.to] ?? 0) },
                 says: graphLens?.says[i] ?? [])
        }
    }

    private static func resolvedHeads(_ heads: FlowEdgeHeads, flipped: Bool) -> String {
        switch heads {
        case .to: flipped ? "lo" : "hi"
        case .from: flipped ? "hi" : "lo"
        case .both: "both"
        case .none: "none"
        }
    }

    // MARK: Paths

    /// A coordinate to one decimal place, without a trailing `.0`.
    public static func n(_ value: Double) -> String {
        let r = (value * 10).rounded() / 10
        if r == 0 { return "0" }
        return r == r.rounded() ? String(Int(r)) : String(r)
    }

    /// The route as straight runs with rounded corners. Each end carrying an arrowhead stops short of it.
    static func line(_ points: [FlowPoint], trimStart: Bool, trimEnd: Bool) -> String {
        func toward(_ a: FlowPoint, _ b: FlowPoint, _ d: Double) -> FlowPoint {
            let length = distance(a, b)
            return length > 0 ? FlowPoint(x: a.x + (b.x - a.x) / length * d, y: a.y + (b.y - a.y) / length * d) : a
        }
        var p = points
        let cut = FlowMetrics.tipGap + FlowMetrics.headLength - 1.5
        if trimEnd { p[p.count - 1] = toward(p[p.count - 1], p[p.count - 2], cut) }
        if trimStart { p[0] = toward(p[0], p[1], cut) }
        func xy(_ q: FlowPoint) -> String { "\(n(q.x)),\(n(q.y))" }
        var d = "M" + xy(p[0])
        for i in p.indices.dropFirst().dropLast() {
            let r = min(FlowMetrics.cornerRadius, distance(p[i - 1], p[i]) / 2, distance(p[i], p[i + 1]) / 2)
            d += "L" + xy(toward(p[i], p[i - 1], r)) + "Q" + xy(p[i]) + " " + xy(toward(p[i], p[i + 1], r))
        }
        return d + "L" + xy(p[p.count - 1])
    }

    private static func distance(_ a: FlowPoint, _ b: FlowPoint) -> Double { ((b.x - a.x) * (b.x - a.x) + (b.y - a.y) * (b.y - a.y)).squareRoot() }

    /// A small solid triangle along the end run, its tip just short of the node outline.
    static func head(_ points: [FlowPoint], atEnd: Bool) -> String {
        let q = atEnd ? points[points.count - 1] : points[0], from = atEnd ? points[points.count - 2] : points[1]
        let length = max(distance(from, q), 0.001), ux = (q.x - from.x) / length, uy = (q.y - from.y) / length
        let tip = FlowPoint(x: q.x - ux * FlowMetrics.tipGap, y: q.y - uy * FlowMetrics.tipGap)
        let base = FlowPoint(x: tip.x - ux * FlowMetrics.headLength, y: tip.y - uy * FlowMetrics.headLength), half = FlowMetrics.headHalf
        return "M\(n(tip.x)),\(n(tip.y))L\(n(base.x - uy * half)),\(n(base.y + ux * half))L\(n(base.x + uy * half)),\(n(base.y - ux * half))Z"
    }

    static func outline(_ shape: FlowShape, w: Double, h: Double) -> String {
        let x = -w / 2, y = -h / 2
        func roundRect(_ r: Double) -> String {
            "M\(n(x + r)),\(n(y))H\(n(x + w - r))A\(n(r)),\(n(r)) 0 0 1 \(n(x + w)),\(n(y + r))V\(n(y + h - r))"
                + "A\(n(r)),\(n(r)) 0 0 1 \(n(x + w - r)),\(n(y + h))H\(n(x + r))A\(n(r)),\(n(r)) 0 0 1 \(n(x)),\(n(y + h - r))"
                + "V\(n(y + r))A\(n(r)),\(n(r)) 0 0 1 \(n(x + r)),\(n(y))Z"
        }
        switch shape {
        case .box, .table: return roundRect(FlowMetrics.boxRadius)
        case .pill: return roundRect(h / 2)
        case .circle, .start, .end:
            let r = n(w / 2)
            return "M\(n(x)),0A\(r),\(r) 0 1 1 \(n(w / 2)),0A\(r),\(r) 0 1 1 \(n(x)),0Z"
        case .diamond:
            // Each corner is rounded by cutting it short on both sides and curving through the point.
            let corners = [(0.0, y), (w / 2, 0.0), (0.0, h / 2), (x, 0.0)], radius = 6.0
            var d = ""
            for (i, p) in corners.enumerated() {
                func toward(_ q: (Double, Double)) -> String {
                    let dx = q.0 - p.0, dy = q.1 - p.1, length = (dx * dx + dy * dy).squareRoot()
                    return "\(n(p.0 + dx / length * radius)),\(n(p.1 + dy / length * radius))"
                }
                d += (i == 0 ? "M" : "L") + toward(corners[(i + 3) % 4]) + "Q\(n(p.0)),\(n(p.1)) " + toward(corners[(i + 1) % 4])
            }
            return d + "Z"
        case .database:
            let ry = FlowMetrics.databaseRy, rx = n(w / 2)
            return "M\(n(x)),\(n(y + ry))A\(rx),\(n(ry)) 0 0 1 \(n(x + w)),\(n(y + ry))V\(n(y + h - ry))A\(rx),\(n(ry)) 0 0 1 \(n(x)),\(n(y + h - ry))Z"
                + "M\(n(x)),\(n(y + ry))A\(rx),\(n(ry)) 0 0 0 \(n(x + w)),\(n(y + ry))"
        }
    }
}

/// Caption heights by column width. Not part of the scene's value: two scenes are equal whatever they have measured.
private final class HeightCache: Sendable, Equatable {
    enum Kind: Hashable, Sendable { case caption, answer }
    struct Key: Hashable, Sendable {
        let kind: Kind
        let width: Double
    }
    private let byKey = Mutex<[Key: Double]>([:])

    func value(for kind: Kind, width: Double, _ compute: () -> Double) -> Double {
        let key = Key(kind: kind, width: width)
        if let hit = byKey.withLock({ $0[key] }) { return hit }
        let value = compute()
        byKey.withLock { cache in
            if cache.count > 64 { cache.removeAll() }
            cache[key] = value
        }
        return value
    }

    static func == (_: HeightCache, _: HeightCache) -> Bool { true }
}

public extension FlowIssue {
    /// Every problem, one per line, in a form a model can act on in its next call.
    static func report(_ issues: [FlowIssue]) -> String {
        let count = issues.count == 1 ? "1 problem" : "\(issues.count) problems"
        return "The diagram source has \(count). Fix and send it again.\n" + issues.map { "line \($0.line): \($0.message)" }.joined(separator: "\n")
    }
}
