import Foundation

/// General 2D Cartesian plot: lines, math curves, points, right-continuous stairs, shaded areas and dashed rules.
///
///     plot
///     x: z = -3..3
///     y: Density = 0..0.45
///     curve f: Normal = normal(x, 0, 1)
///     area p: 68% = f, -1..1
///     mark p: accent
public let plotForm = FlowForm(
    name: "plot",
    use: "lines, math curves, scatter points, step CDFs, shaded areas and reference rules",
    example: "plot; x: z = -3..3; curve f: Normal = normal(x, 0, 1); area p: 68% = f, -1..1",
    guide: """
        plot
        x: Title = low..high        optional fixed x range (needed if only curves are present)
        y: Title = low..high        optional fixed y range (auto-computed with round ticks if omitted)
        line id: Label = (x, y), ...    connected polyline (up to 200 points)
        curve id: Label = <expr>        math expression in x (pi, e, + - * / ^, exp ln log2 sqrt abs sin cos tan floor min max fact normal)
        points id: Label = (x, y), ...  scatter points (up to 200 points)
        stairs id: Label = (x, y), ...  right-continuous step function (open/closed dots up to 12 points)
        area id: Label = f, a..b        shade under curve or line f to y = 0 (or f, g, a..b between two series)
        rule id: Label = x 3 | y 10     thin dashed vertical or horizontal reference line
        mark id: accent|good|warn|bad|muted|none
        focus id, ...               dim all other items for this step
        tag id: status              short note beside the item's label
        step "Title": caption       steps support set, hide, show, focus, tag, mark and new series

        Example:
        plot
        x: z = -3..3
        y: Density = 0..0.45
        curve f: Normal = normal(x, 0, 1)
        area p: 68% = f, -1..1
        rule m: Mean = x 0
        mark p: accent
        """,
    scene: { body in
        Plot2D.build(body)
    },
    summary: { scene in
        let series = scene.marks.filter { $0.role == .line || $0.role == .dot }.count
        return ["series": series]
    }
)

enum Plot2D {
    static let maxSeries = 8
    static let maxPoints = 200
    static let curveSamples = 200
    static let areaSamples = 96
    static let maxSteps = 40
    static let plotW = 340.0
    static let plotH = 210.0
    static let margin = 16.0
    static let stairDotLimit = 12
    static let stairDotRadius = 3.0
    static let scatterRadius = 3.2

    enum Kind: Sendable, Equatable {
        case line, curve, points, stairs, area, rule

        var title: String {
            switch self {
            case .line: "line"
            case .curve: "curve"
            case .points: "points"
            case .stairs: "stairs"
            case .area: "area"
            case .rule: "rule"
            }
        }
    }

    enum AxisDir: Sendable, Equatable { case x, y }

    enum Payload: Sendable, Equatable {
        case pts([(x: Double, y: Double)])
        case expr(FlowExpr)
        case area(first: String, second: String?, low: Double, high: Double)
        case rule(axis: AxisDir, value: Double)

        static func == (lhs: Payload, rhs: Payload) -> Bool {
            switch (lhs, rhs) {
            case (.pts(let a), .pts(let b)):
                return a.count == b.count && zip(a, b).allSatisfy { $0.x == $1.x && $0.y == $1.y }
            case (.expr(let a), .expr(let b)): return a == b
            case (.area(let f1, let s1, let l1, let h1), .area(let f2, let s2, let l2, let h2)):
                return f1 == f2 && s1 == s2 && l1 == l2 && h1 == h2
            case (.rule(let a1, let v1), .rule(let a2, let v2)): return a1 == a2 && v1 == v2
            default: return false
            }
        }
    }

    struct AxisSpec {
        var title: String?
        var range: (low: Double, high: Double)?
        var line: Int
    }

    struct PlotModel {
        var doc: FlowItemDoc
        var xAxis: AxisSpec?
        var yAxis: AxisSpec?
        var kinds: [String: Kind]
        var payloads: [Payload]
    }

    struct AreaCandidate {
        let seriesIdx: Int
        let text: String
        let tag: String
        /// Item indices of the curves that bound the area.
        let boundary: [Int]
        let dim: Bool
        let tone: String?
        let active: Bool
        let height: Double
        let width: Double
        let upperPts: [(x: Double, y: Double)]
        let lowerPts: [(x: Double, y: Double)]
        let clampedLo: Double
        let clampedHi: Double
        let anchorX: Double
        let anchorY: Double
    }

    struct CandidateLabel {
        let seriesIdx: Int
        let text: String
        let tag: String
        let idealX: Double
        let idealY: Double
        let isRightEdge: Bool
        let dim: Bool
        let tone: String?
        let active: Bool
        let height: Double
        let width: Double
    }

    static func build(_ body: FlowBody) -> (scene: FlowScene?, issues: [FlowIssue]) {
        var model = parse(body)
        guard model.doc.issues.isEmpty else { return (nil, model.doc.issues) }
        guard let scales = resolveScales(&model) else { return (nil, model.doc.issues) }
        return (layout(model, xScale: scales.x, yScale: scales.y), [])
    }

    // MARK: Parsing

    private static let seriesKeywords: Set<String> = ["line", "curve", "points", "stairs", "area", "rule"]
    private static let verbs: Set<String> = ["show", "hide", "focus", "tag", "mark", "set"]

    private static func parse(_ body: FlowBody) -> PlotModel {
        var headerIssues: [FlowIssue] = []
        if !body.args.isEmpty {
            headerIssues.append(FlowIssue(line: body.headerLine, message: "`plot` takes no extra words after the header, got `\(body.args)`"))
        }

        var xAxis: AxisSpec?
        var yAxis: AxisSpec?
        var kinds: [String: Kind] = [:]
        var payloads: [Payload] = []

        func storePayload(_ payload: Payload) -> Double {
            if let existing = payloads.firstIndex(of: payload) { return Double(existing) }
            payloads.append(payload)
            return Double(payloads.count - 1)
        }

        let doc = FlowItems.parse(
            body,
            maxItems: maxSeries,
            maxSteps: maxSteps,
            allowNumbers: true,
            allowGroups: false,
            extraKeywords: seriesKeywords,
            readLine: { line, step, doc in
                let s = line.text
                if s == "}" { return false }
                let word = FlowSyntax.leadingWord(s)
                let rest = word.isEmpty ? s : s.dropFirst(word.count).trimmingCharacters(in: .whitespaces)

                if (word == "x" || word == "y"), rest.hasPrefix(":") || rest.hasPrefix("=") {
                    if let spec = readAxis(axis: word, body: rest, line: line.number, step: step, xAxis: xAxis, yAxis: yAxis, doc: &doc) {
                        if word == "x" { xAxis = spec } else { yAxis = spec }
                    }
                    return true
                }
                if seriesKeywords.contains(word), !rest.hasPrefix(":"), !rest.hasPrefix("=") {
                    readSeries(keyword: word, body: rest, line: line.number, step: step, doc: &doc, kinds: &kinds, store: storePayload)
                    return true
                }
                let guess = FlowSyntax.closest(word, in: Array(seriesKeywords.union(verbs)) + ["step", "unit"])
                doc.fail(line.number, "cannot read this line. Start with `x:`, `y:`, `line`, `curve`, `points`, `stairs`, `area`, `rule`, or `step`" + FlowSyntax.didYouMean(guess))
                return true
            },
            readSetValue: { id, rawRHS, line, doc in
                guard let kind = kinds[id] else {
                    return ([], [FlowIssue(line: line, message: "unknown series `\(id)`")])
                }
                var issues: [FlowIssue] = []
                guard let payload = parsePayload(kind: kind, rhs: rawRHS, line: line, doc: doc, kinds: kinds, selfID: id, issues: &issues) else {
                    return ([], issues)
                }
                return ([storePayload(payload)], issues)
            },
            finish: { doc in
                if doc.items.isEmpty && doc.issues.isEmpty && headerIssues.isEmpty {
                    let line = body.headerLine > 0 ? body.headerLine : 1
                    doc.fail(line, "`plot` needs at least one series (`line`, `curve`, `points`, `stairs`, `area`, or `rule`)")
                }
            }
        )

        var merged = doc
        if !headerIssues.isEmpty {
            merged.issues = headerIssues + merged.issues
        }
        return PlotModel(doc: merged, xAxis: xAxis, yAxis: yAxis, kinds: kinds, payloads: payloads)
    }

    private static func readAxis(axis: String, body: String, line: Int, step: Int, xAxis: AxisSpec?, yAxis: AxisSpec?, doc: inout FlowItemDoc) -> AxisSpec? {
        if step >= 0 {
            doc.fail(line, "declare `\(axis):` before the first step")
            return nil
        }
        if axis == "x", let existing = xAxis {
            doc.fail(line, "x axis is already declared on line \(existing.line)")
            return nil
        }
        if axis == "y", let existing = yAxis {
            doc.fail(line, "y axis is already declared on line \(existing.line)")
            return nil
        }

        var title: String?
        var rawRange: String?
        if body.hasPrefix(":") {
            let tail = body.dropFirst().trimmingCharacters(in: .whitespaces)
            if let eq = FlowSyntax.splitFirst(tail, on: "=") {
                title = FlowSyntax.unquote(eq.head)
                rawRange = eq.tail
            } else {
                title = FlowSyntax.unquote(tail)
            }
        } else if body.hasPrefix("=") {
            rawRange = body.dropFirst().trimmingCharacters(in: .whitespaces)
        }

        var parsedRange: (low: Double, high: Double)?
        if let rawRange {
            let r = FlowSyntax.parseRange(rawRange)
            if let err = r.error {
                doc.fail(line, "\(axis) axis range: \(err)")
                return nil
            }
            if let range = r.range {
                if range.low >= range.high {
                    doc.fail(line, "\(axis) axis range must increase (`low < high`), got `\(rawRange)`")
                    return nil
                }
                parsedRange = range
            }
        }
        return AxisSpec(title: (title?.isEmpty == false ? title : nil), range: parsedRange, line: line)
    }

    private static func readSeries(
        keyword: String, body: String, line: Int, step: Int,
        doc: inout FlowItemDoc, kinds: inout [String: Kind],
        store: (Payload) -> Double
    ) {
        let kind: Kind
        switch keyword {
        case "line": kind = .line
        case "curve": kind = .curve
        case "points": kind = .points
        case "stairs": kind = .stairs
        case "area": kind = .area
        case "rule": kind = .rule
        default: return
        }

        guard let eq = FlowSyntax.splitFirst(body, on: "=") else {
            doc.fail(line, "write `\(keyword) id: Label = ...`")
            return
        }
        let head = eq.head
        let rhs = eq.tail
        let id: String
        let label: String
        if let colon = FlowSyntax.splitFirst(head, on: ":") {
            id = colon.head
            let unq = FlowSyntax.unquote(colon.tail)
            label = unq.isEmpty ? id : unq
        } else {
            id = head
            label = id
        }

        guard FlowSyntax.isID(id) else {
            doc.fail(line, "invalid id `\(id)`. Start with a letter or `_`, then letters, digits, `_`, or `-`")
            return
        }
        if let earlier = doc.itemIndex(id).map({ doc.items[$0].line }) {
            doc.fail(line, "`\(id)` is already declared on line \(earlier)")
            return
        }
        if doc.items.count >= maxSeries {
            doc.fail(line, "a plot can have at most \(maxSeries) series")
            return
        }

        var issues: [FlowIssue] = []
        guard let payload = parsePayload(kind: kind, rhs: rhs, line: line, doc: doc, kinds: kinds, selfID: id, issues: &issues) else {
            doc.issues.append(contentsOf: issues)
            return
        }
        doc.issues.append(contentsOf: issues)
        let payloadIndex = store(payload)
        let item = FlowItem(id: id, label: label, numbers: [payloadIndex], enter: step, line: line)
        if doc.addItem(item, maxItems: maxSeries) != nil {
            kinds[id] = kind
        }
    }

    private static func parsePayload(
        kind: Kind, rhs: String, line: Int,
        doc: FlowItemDoc, kinds: [String: Kind], selfID: String?,
        issues: inout [FlowIssue]
    ) -> Payload? {
        func fail(_ msg: String) { issues.append(FlowIssue(line: line, message: msg)) }

        switch kind {
        case .line, .points, .stairs:
            let parts = FlowSyntax.splitTopLevel(rhs, by: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            if parts.isEmpty || parts.allSatisfy(\.isEmpty) {
                fail("`\(kind.title)` expects points like `(0, 1), (2, 3)`")
                return nil
            }
            var pts: [(x: Double, y: Double)] = []
            for part in parts {
                guard part.hasPrefix("("), part.hasSuffix(")") else {
                    fail("`\(kind.title)` expects points written `(x, y)`, got `\(part)`")
                    return nil
                }
                let inner = String(part.dropFirst().dropLast())
                let coords = inner.split(separator: ",", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
                guard coords.count == 2 else {
                    fail("point `\(part)` needs exactly two numbers `(x, y)`")
                    return nil
                }
                let rx = FlowSyntax.parseNumber(coords[0])
                let ry = FlowSyntax.parseNumber(coords[1])
                var ok = true
                var px = 0.0, py = 0.0
                switch rx {
                case .value(let v): px = v
                case .invalid(let m): fail(m); ok = false
                }
                switch ry {
                case .value(let v): py = v
                case .invalid(let m): fail(m); ok = false
                }
                if ok { pts.append((px, py)) }
            }
            if pts.count > maxPoints {
                fail("`\(kind.title)` can have at most \(maxPoints) points, got \(pts.count)")
                return nil
            }
            guard !pts.isEmpty else { return nil }
            return .pts(pts)

        case .curve:
            if rhs.trimmingCharacters(in: .whitespaces).hasPrefix("("), rhs.contains("),") {
                fail("`curve` takes a math expression in `x` (such as `normal(x, 0, 1)`), not points")
                return nil
            }
            let parsed = FlowExpr.parse(rhs, line: line)
            if let issue = parsed.issue {
                issues.append(issue)
                return nil
            }
            guard let expr = parsed.expr else { return nil }
            return .expr(expr)

        case .area:
            let parts = FlowSyntax.parseList(rhs)
            guard parts.count == 2 || parts.count == 3 else {
                fail("`area` is written `area id: Label = f, -1..1` or `area id: Label = f, g, 0..2`")
                return nil
            }
            let firstID = parts[0]
            let secondID: String? = parts.count == 3 ? parts[1] : nil
            let rawRange = parts.last!
            let curveOrLineIDs = doc.items.map(\.id).filter { kinds[$0] == .curve || kinds[$0] == .line }
            guard let fKind = kinds[firstID], doc.itemIndex(firstID) != nil else {
                let guess = FlowSyntax.closest(firstID, in: curveOrLineIDs)
                fail("unknown series `\(firstID)` in `area`" + FlowSyntax.didYouMean(guess))
                return nil
            }
            if firstID == selfID {
                fail("`area` cannot reference itself")
                return nil
            }
            guard fKind == .curve || fKind == .line else {
                fail("`area` works with a `curve` or `line`, not `\(fKind.title)` `\(firstID)`")
                return nil
            }
            if let secondID {
                guard let gKind = kinds[secondID], doc.itemIndex(secondID) != nil else {
                    let guess = FlowSyntax.closest(secondID, in: curveOrLineIDs)
                    fail("unknown series `\(secondID)` in `area`" + FlowSyntax.didYouMean(guess))
                    return nil
                }
                guard gKind == .curve || gKind == .line else {
                    fail("`area` works with a `curve` or `line`, not `\(gKind.title)` `\(secondID)`")
                    return nil
                }
            }
            let parsedRange = FlowSyntax.parseRange(rawRange)
            if let err = parsedRange.error {
                fail("`area` range: \(err)")
                return nil
            }
            guard let range = parsedRange.range, range.low < range.high else {
                fail("`area` range must increase (`low < high`), got `\(rawRange)`")
                return nil
            }
            return .area(first: firstID, second: secondID, low: range.low, high: range.high)

        case .rule:
            let parts = rhs.split(whereSeparator: \.isWhitespace).map(String.init)
            guard parts.count == 2 else {
                fail("write `rule id: Label = x 3` or `rule id: Label = y 10`")
                return nil
            }
            let dirWord = parts[0].lowercased()
            let axis: AxisDir
            if dirWord == "x" { axis = .x }
            else if dirWord == "y" { axis = .y }
            else {
                fail("`rule` takes `x` or `y`, got `\(parts[0])`")
                return nil
            }
            switch FlowSyntax.parseNumber(parts[1]) {
            case .value(let v): return .rule(axis: axis, value: v)
            case .invalid(let m): fail(m); return nil
            }
        }
    }
}
