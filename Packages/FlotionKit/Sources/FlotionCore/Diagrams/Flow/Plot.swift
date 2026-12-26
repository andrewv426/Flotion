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

private enum Plot2D {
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

    struct Series {
        var id: String
        var kind: Kind
        var label: String
        var payload: Payload
        var enter: Int
        var line: Int
        var labels: [String]
        var tags: [String]
        var payloads: [Payload]
    }

    enum Op {
        case show([String])
        case hide([String])
        case focus([String])
        case tag([String], String)
        case mark([String], FlowTone?)
        case setLabel(String, String)
        case setPayload(String, Payload)
        case setBoth(String, String, Payload)
    }

    struct Step {
        var title: String
        var caption: String
        var ops: [Op] = []
        var line: Int
    }

    struct AxisSpec {
        var title: String?
        var range: (low: Double, high: Double)?
        var line: Int
    }

    struct Doc {
        var unit: String?
        var xAxis: AxisSpec?
        var yAxis: AxisSpec?
        var series: [Series] = []
        var indexOf: [String: Int] = [:]
        var preOps: [Op] = []
        var steps: [Step] = []
        var issues: [FlowIssue] = []

        mutating func fail(_ line: Int, _ msg: String) {
            issues.append(FlowIssue(line: line, message: msg))
        }
    }

    struct ResolvedSeries {
        var visible: Bool
        var dim: Bool
        var label: String
        var tag: String
        var tone: FlowTone?
        var payload: Payload
        var active: Bool
    }

    static func build(_ body: FlowBody) -> (scene: FlowScene?, issues: [FlowIssue]) {
        var doc = parse(body)
        guard doc.issues.isEmpty else { return (nil, doc.issues) }
        guard let scales = resolveScales(&doc) else { return (nil, doc.issues) }
        return (layout(doc, xScale: scales.x, yScale: scales.y), [])
    }

    // MARK: Parsing

    private static let seriesKeywords: Set<String> = ["line", "curve", "points", "stairs", "area", "rule"]
    private static let verbs: Set<String> = ["show", "hide", "focus", "tag", "mark", "set"]
    private static let preStepVerbs: Set<String> = ["mark", "focus", "tag"]

    private static func parse(_ body: FlowBody) -> Doc {
        var doc = Doc()
        if !body.args.isEmpty {
            doc.fail(body.headerLine, "`plot` takes no extra words after the header, got `\(body.args)`")
        }

        for line in body.lines {
            let s = line.text
            let step = doc.steps.count - 1
            let word = FlowSyntax.leadingWord(s)
            let rest = word.isEmpty ? s : s.dropFirst(word.count).trimmingCharacters(in: .whitespaces)

            if word == "unit", !rest.hasPrefix(":"), !rest.hasPrefix("=") {
                if step >= 0 { doc.fail(line.number, "write `unit` before the first step") }
                else if rest.isEmpty { doc.fail(line.number, "write a unit after `unit`, such as `unit ms`") }
                else { doc.unit = FlowSyntax.unquote(rest) }
                continue
            }
            if (word == "x" || word == "y"), rest.hasPrefix(":") || rest.hasPrefix("=") {
                readAxis(axis: word, body: rest, line: line.number, step: step, doc: &doc)
                continue
            }
            if word == "step", !rest.hasPrefix(":"), !rest.hasPrefix("=") {
                let parsed = FlowSyntax.parseStepHeader(rest, line: line.number)
                doc.issues.append(contentsOf: parsed.issues)
                if doc.steps.count >= maxSteps {
                    doc.fail(line.number, "a plot can have at most \(maxSteps) steps")
                    continue
                }
                doc.steps.append(Step(title: parsed.title, caption: parsed.caption, line: line.number))
                continue
            }
            if word == "send", !rest.hasPrefix(":"), !rest.hasPrefix("=") {
                doc.fail(line.number, "`send` only works in `flow` and `sequence`")
                continue
            }
            if verbs.contains(word), !rest.hasPrefix(":"), !rest.hasPrefix("=") {
                readVerb(word, body: rest, line: line.number, step: step, doc: &doc)
                continue
            }
            if seriesKeywords.contains(word), !rest.hasPrefix(":"), !rest.hasPrefix("=") {
                readSeries(keyword: word, body: rest, line: line.number, step: step, doc: &doc)
                continue
            }
            let guess = FlowSyntax.closest(word, in: Array(seriesKeywords.union(verbs)) + ["step", "unit"])
            doc.fail(line.number, "cannot read this line. Start with `x:`, `y:`, `line`, `curve`, `points`, `stairs`, `area`, `rule`, or `step`" + FlowSyntax.didYouMean(guess))
        }

        if doc.series.isEmpty {
            let line = body.headerLine > 0 ? body.headerLine : 1
            if doc.issues.isEmpty {
                doc.fail(line, "`plot` needs at least one series (`line`, `curve`, `points`, `stairs`, `area`, or `rule`)")
            }
        }
        return doc
    }

    private static func readAxis(axis: String, body: String, line: Int, step: Int, doc: inout Doc) {
        if step >= 0 {
            doc.fail(line, "declare `\(axis):` before the first step")
            return
        }
        if axis == "x", doc.xAxis != nil {
            doc.fail(line, "x axis is already declared on line \(doc.xAxis!.line)")
            return
        }
        if axis == "y", doc.yAxis != nil {
            doc.fail(line, "y axis is already declared on line \(doc.yAxis!.line)")
            return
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
                return
            }
            if let range = r.range {
                if range.low >= range.high {
                    doc.fail(line, "\(axis) axis range must increase (`low < high`), got `\(rawRange)`")
                    return
                }
                parsedRange = range
            }
        }
        let spec = AxisSpec(title: (title?.isEmpty == false ? title : nil), range: parsedRange, line: line)
        if axis == "x" { doc.xAxis = spec } else { doc.yAxis = spec }
    }

    private static func readSeries(keyword: String, body: String, line: Int, step: Int, doc: inout Doc) {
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
        if let earlier = doc.indexOf[id].map({ doc.series[$0].line }) {
            doc.fail(line, "`\(id)` is already declared on line \(earlier)")
            return
        }
        if doc.series.count >= maxSeries {
            doc.fail(line, "a plot can have at most \(maxSeries) series")
            return
        }

        guard let payload = parsePayload(kind: kind, rhs: rhs, line: line, doc: &doc, selfID: id) else { return }
        let s = Series(id: id, kind: kind, label: label, payload: payload, enter: step, line: line,
                       labels: [label], tags: [], payloads: [payload])
        doc.indexOf[id] = doc.series.count
        doc.series.append(s)
    }

    private static func parsePayload(kind: Kind, rhs: String, line: Int, doc: inout Doc, selfID: String?) -> Payload? {
        switch kind {
        case .line, .points, .stairs:
            let parts = FlowSyntax.splitTopLevel(rhs, by: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            if parts.isEmpty || parts.allSatisfy(\.isEmpty) {
                doc.fail(line, "`\(kind.title)` expects points like `(0, 1), (2, 3)`")
                return nil
            }
            var pts: [(x: Double, y: Double)] = []
            for part in parts {
                guard part.hasPrefix("("), part.hasSuffix(")") else {
                    doc.fail(line, "`\(kind.title)` expects points written `(x, y)`, got `\(part)`")
                    return nil
                }
                let inner = String(part.dropFirst().dropLast())
                let coords = inner.split(separator: ",", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
                guard coords.count == 2 else {
                    doc.fail(line, "point `\(part)` needs exactly two numbers `(x, y)`")
                    return nil
                }
                let rx = FlowSyntax.parseNumber(coords[0])
                let ry = FlowSyntax.parseNumber(coords[1])
                var ok = true
                var px = 0.0, py = 0.0
                switch rx {
                case .value(let v): px = v
                case .invalid(let m): doc.fail(line, m); ok = false
                }
                switch ry {
                case .value(let v): py = v
                case .invalid(let m): doc.fail(line, m); ok = false
                }
                if ok { pts.append((px, py)) }
            }
            if pts.count > maxPoints {
                doc.fail(line, "`\(kind.title)` can have at most \(maxPoints) points, got \(pts.count)")
                return nil
            }
            guard !pts.isEmpty else { return nil }
            return .pts(pts)

        case .curve:
            if rhs.trimmingCharacters(in: .whitespaces).hasPrefix("("), rhs.contains("),") {
                doc.fail(line, "`curve` takes a math expression in `x` (such as `normal(x, 0, 1)`), not points")
                return nil
            }
            let parsed = FlowExpr.parse(rhs, line: line)
            if let issue = parsed.issue {
                doc.issues.append(issue)
                return nil
            }
            guard let expr = parsed.expr else { return nil }
            return .expr(expr)

        case .area:
            let parts = FlowSyntax.parseList(rhs)
            guard parts.count == 2 || parts.count == 3 else {
                doc.fail(line, "`area` is written `area id: Label = f, -1..1` or `area id: Label = f, g, 0..2`")
                return nil
            }
            let firstID = parts[0]
            let secondID: String? = parts.count == 3 ? parts[1] : nil
            let rawRange = parts.last!
            guard let fIdx = doc.indexOf[firstID] else {
                let guess = FlowSyntax.closest(firstID, in: doc.series.filter { $0.kind == .curve || $0.kind == .line }.map(\.id))
                doc.fail(line, "unknown series `\(firstID)` in `area`" + FlowSyntax.didYouMean(guess))
                return nil
            }
            if firstID == selfID {
                doc.fail(line, "`area` cannot reference itself")
                return nil
            }
            let fKind = doc.series[fIdx].kind
            guard fKind == .curve || fKind == .line else {
                doc.fail(line, "`area` works with a `curve` or `line`, not `\(fKind.title)` `\(firstID)`")
                return nil
            }
            if let secondID {
                guard let gIdx = doc.indexOf[secondID] else {
                    let guess = FlowSyntax.closest(secondID, in: doc.series.filter { $0.kind == .curve || $0.kind == .line }.map(\.id))
                    doc.fail(line, "unknown series `\(secondID)` in `area`" + FlowSyntax.didYouMean(guess))
                    return nil
                }
                let gKind = doc.series[gIdx].kind
                guard gKind == .curve || gKind == .line else {
                    doc.fail(line, "`area` works with a `curve` or `line`, not `\(gKind.title)` `\(secondID)`")
                    return nil
                }
            }
            let parsedRange = FlowSyntax.parseRange(rawRange)
            if let err = parsedRange.error {
                doc.fail(line, "`area` range: \(err)")
                return nil
            }
            guard let range = parsedRange.range, range.low < range.high else {
                doc.fail(line, "`area` range must increase (`low < high`), got `\(rawRange)`")
                return nil
            }
            return .area(first: firstID, second: secondID, low: range.low, high: range.high)

        case .rule:
            let parts = rhs.split(whereSeparator: \.isWhitespace).map(String.init)
            guard parts.count == 2 else {
                doc.fail(line, "write `rule id: Label = x 3` or `rule id: Label = y 10`")
                return nil
            }
            let dirWord = parts[0].lowercased()
            let axis: AxisDir
            if dirWord == "x" { axis = .x }
            else if dirWord == "y" { axis = .y }
            else {
                doc.fail(line, "`rule` takes `x` or `y`, got `\(parts[0])`")
                return nil
            }
            switch FlowSyntax.parseNumber(parts[1]) {
            case .value(let v): return .rule(axis: axis, value: v)
            case .invalid(let m): doc.fail(line, m); return nil
            }
        }
    }

    private static func appendOp(_ op: Op, step: Int, doc: inout Doc) {
        if step >= 0, step < doc.steps.count {
            doc.steps[step].ops.append(op)
        } else {
            doc.preOps.append(op)
        }
    }

    private static func resolveIDs(_ raw: String, line: Int, doc: inout Doc) -> [String] {
        let parts = FlowSyntax.parseList(raw)
        if parts.isEmpty {
            doc.fail(line, "name at least one series")
            return []
        }
        var out: [String] = []
        for part in parts {
            if doc.indexOf[part] != nil {
                out.append(part)
            } else {
                let guess = FlowSyntax.closest(part, in: doc.series.map(\.id))
                doc.fail(line, "unknown series `\(part)`" + FlowSyntax.didYouMean(guess))
            }
        }
        return out
    }

    private static func readVerb(_ verb: String, body: String, line: Int, step: Int, doc: inout Doc) {
        if step < 0 && !preStepVerbs.contains(verb) {
            doc.fail(line, "`\(verb)` only works inside a step")
            return
        }
        switch verb {
        case "show":
            appendOp(.show(resolveIDs(body, line: line, doc: &doc)), step: step, doc: &doc)
        case "hide":
            appendOp(.hide(resolveIDs(body, line: line, doc: &doc)), step: step, doc: &doc)
        case "focus":
            appendOp(.focus(resolveIDs(body, line: line, doc: &doc)), step: step, doc: &doc)
        case "tag":
            let split = FlowSyntax.splitFirst(body, on: ":")
            let head = split?.head ?? body.trimmingCharacters(in: .whitespaces)
            let value = split.map { FlowSyntax.unquote($0.tail) } ?? ""
            let ids = resolveIDs(head, line: line, doc: &doc)
            for id in ids { if let i = doc.indexOf[id] { doc.series[i].tags.append(value) } }
            appendOp(.tag(ids, value), step: step, doc: &doc)
        case "mark":
            guard let split = FlowSyntax.splitFirst(body, on: ":") else {
                doc.fail(line, "write `mark id: accent|good|warn|bad|muted|none`")
                return
            }
            let parsed = FlowSyntax.parseTone(split.tail, line: line)
            if let issue = parsed.issue { doc.issues.append(issue); return }
            appendOp(.mark(resolveIDs(split.head, line: line, doc: &doc), parsed.tone), step: step, doc: &doc)
        case "set":
            readSet(body: body, line: line, step: step, doc: &doc)
        default:
            break
        }
    }

    private static func readSet(body: String, line: Int, step: Int, doc: inout Doc) {
        let head: String
        var newLabel: String?
        var rawRHS: String?
        if let colon = FlowSyntax.splitFirst(body, on: ":") {
            head = colon.head
            if let eq = FlowSyntax.splitFirst(colon.tail, on: "=") {
                newLabel = FlowSyntax.unquote(eq.head)
                rawRHS = eq.tail
            } else {
                newLabel = FlowSyntax.unquote(colon.tail)
            }
        } else if let eq = FlowSyntax.splitFirst(body, on: "=") {
            head = eq.head
            rawRHS = eq.tail
        } else {
            doc.fail(line, "write `set id: New label` or `set id = ...`")
            return
        }

        guard let idx = doc.indexOf[head] else {
            let guess = FlowSyntax.closest(head, in: doc.series.map(\.id))
            doc.fail(line, "unknown series `\(head)`" + FlowSyntax.didYouMean(guess))
            return
        }
        let kind = doc.series[idx].kind
        var payload: Payload?
        if let rawRHS {
            guard let p = parsePayload(kind: kind, rhs: rawRHS, line: line, doc: &doc, selfID: head) else { return }
            payload = p
        }
        if let l = newLabel, !l.isEmpty { doc.series[idx].labels.append(l) }
        if let p = payload { doc.series[idx].payloads.append(p) }

        switch (newLabel, payload) {
        case (let l?, let p?) where !l.isEmpty:
            appendOp(.setBoth(head, l, p), step: step, doc: &doc)
        case (_, let p?):
            appendOp(.setPayload(head, p), step: step, doc: &doc)
        case (let l?, nil) where !l.isEmpty:
            appendOp(.setLabel(head, l), step: step, doc: &doc)
        default:
            doc.fail(line, "write `set id: New label` or `set id = ...`")
        }
    }

    // MARK: Scales across all steps

    private static func resolveScales(_ doc: inout Doc) -> (x: PlotAxes.Scale, y: PlotAxes.Scale)? {
        // Determine x range from fixed spec or data series over all steps.
        let xScale: PlotAxes.Scale
        if let range = doc.xAxis?.range {
            xScale = PlotAxes.scale(min: range.low, max: range.high, fixed: true)
        } else {
            var xs: [Double] = []
            for s in doc.series {
                for p in s.payloads {
                    switch p {
                    case .pts(let pts): xs.append(contentsOf: pts.map(\.x))
                    case .rule(axis: .x, value: let v): xs.append(v)
                    case .expr, .area, .rule: break
                    }
                }
            }
            let curves = doc.series.filter { $0.kind == .curve }
            if let firstCurve = curves.first, xs.isEmpty || (xs.min()! == xs.max()!) {
                doc.fail(firstCurve.line, "curve `\(firstCurve.id)` needs an x range; write `x: Name = 0..10`")
                return nil
            }
            let lo = xs.min() ?? 0
            let hi = xs.max() ?? 10
            xScale = PlotAxes.scale(min: lo, max: hi, fixed: false)
        }

        // Determine y range from fixed spec or data + curve samples across all steps.
        let yScale: PlotAxes.Scale
        if let range = doc.yAxis?.range {
            yScale = PlotAxes.scale(min: range.low, max: range.high, fixed: true)
        } else {
            var ys: [Double] = []
            var curveYs: [Double] = []
            var needsZero = false
            for s in doc.series {
                for p in s.payloads {
                    switch p {
                    case .pts(let pts): ys.append(contentsOf: pts.map(\.y))
                    case .rule(axis: .y, value: let v): ys.append(v)
                    case .area(_, second: nil, _, _): needsZero = true
                    case .expr(let expr):
                        for i in 0..<curveSamples {
                            let x = xScale.min + (xScale.max - xScale.min) * Double(i) / Double(curveSamples - 1)
                            let y = expr.evaluate(x: x)
                            if y.isFinite && abs(y) <= FlowSyntax.maxNumber {
                                curveYs.append(y)
                            }
                        }
                    case .area, .rule: break
                    }
                }
            }
            if !curveYs.isEmpty {
                let sorted = curveYs.sorted()
                let loAll = sorted.first!, hiAll = sorted.last!
                // Prevent vertical asymptotes from crushing the plot range.
                let medianAbs = sorted.map(abs).sorted()[sorted.count / 2]
                let ref = max(1.0, medianAbs * 10)
                if hiAll - loAll > ref * 20 && sorted.count >= 20 {
                    let p05 = sorted[sorted.count / 20]
                    let p95 = sorted[sorted.count - 1 - sorted.count / 20]
                    ys.append(p05)
                    ys.append(p95)
                } else {
                    ys.append(loAll)
                    ys.append(hiAll)
                }
            }
            if needsZero { ys.append(0) }
            let lo = ys.min() ?? 0
            let hi = ys.max() ?? 1
            yScale = PlotAxes.scale(min: lo, max: hi, fixed: false, includeZero: needsZero)
        }
        return (xScale, yScale)
    }

    // MARK: State resolution

    private static func states(for doc: Doc) -> [[ResolvedSeries]] {
        var hidden = Set<String>()
        var label: [String: String] = [:]
        var payload: [String: Payload] = [:]
        var tag: [String: String] = [:]
        var tone: [String: FlowTone] = [:]
        var preFocus: Set<String>?

        func apply(_ op: Op, focus: inout Set<String>?) {
            switch op {
            case .show(let ids): for id in ids { hidden.remove(id) }
            case .hide(let ids): for id in ids { hidden.insert(id) }
            case .focus(let ids): focus = (focus ?? []).union(ids)
            case .tag(let ids, let t): for id in ids { tag[id] = t.isEmpty ? nil : t }
            case .mark(let ids, let v): for id in ids { tone[id] = v }
            case .setLabel(let id, let l): label[id] = l
            case .setPayload(let id, let p): payload[id] = p
            case .setBoth(let id, let l, let p): label[id] = l; payload[id] = p
            }
        }

        for op in doc.preOps { apply(op, focus: &preFocus) }

        var before = doc.series.map { s in
            ResolvedSeries(
                visible: s.enter < 0 && !hidden.contains(s.id),
                dim: false,
                label: label[s.id] ?? s.label,
                tag: tag[s.id] ?? "",
                tone: tone[s.id],
                payload: payload[s.id] ?? s.payload,
                active: false
            )
        }

        var out: [[ResolvedSeries]] = []
        for i in 0..<max(1, doc.steps.count) {
            var focus: Set<String>? = (i == 0 ? preFocus : nil)
            if i < doc.steps.count {
                for op in doc.steps[i].ops { apply(op, focus: &focus) }
            }
            var nowList = doc.series.map { s in
                ResolvedSeries(
                    visible: s.enter <= i && !hidden.contains(s.id),
                    dim: focus.map { !$0.contains(s.id) } ?? false,
                    label: label[s.id] ?? s.label,
                    tag: tag[s.id] ?? "",
                    tone: tone[s.id],
                    payload: payload[s.id] ?? s.payload,
                    active: false
                )
            }
            let involved = focus ?? []
            for k in nowList.indices {
                let now = nowList[k], old = before[k]
                let changed = now.visible != old.visible || now.label != old.label
                    || now.tag != old.tag || now.tone != old.tone || now.payload != old.payload
                nowList[k].active = !doc.steps.isEmpty && (changed || involved.contains(doc.series[k].id))
            }
            if !nowList.contains(where: { $0.visible && $0.active }) {
                for k in nowList.indices { nowList[k].active = true }
            }
            before = nowList
            out.append(nowList)
        }
        return out
    }

    // MARK: Layout

    private static func layout(_ doc: Doc, xScale: PlotAxes.Scale, yScale: PlotAxes.Scale) -> FlowScene {
        let allStates = states(for: doc)

        // Measure left margin from y tick labels (keep comfortable padding).
        let yTickTexts = yScale.ticks.map { PlotAxes.formatTick($0, step: yScale.step) }
        let maxYTickW = yTickTexts.map { FlowText.width($0, size: 12, medium: false) }.max() ?? 16
        let leftPad = max(44.0, maxYTickW + 14)
        let hasYTitle = doc.yAxis?.title != nil
        let topPad = hasYTitle ? 34.0 : 18.0
        let plotRect = PlotAxes.Rect(x: leftPad, y: topPad, w: plotW, h: plotH)

        func mapX(_ x: Double) -> Double {
            plotRect.left + (x - xScale.min) / (xScale.max - xScale.min) * plotRect.w
        }
        func mapY(_ y: Double) -> Double {
            plotRect.bottom - (y - yScale.min) / (yScale.max - yScale.min) * plotRect.h
        }

        // Static marks:
        //   0..<yTicks.count              : horizontal gridlines (.grid, .back)
        //   axisX, axisY                  : crisp ink axis lines (.line, .front, active)
        //   x tick marks + labels         : (.tick, .front)
        //   y tick marks + labels         : (.tick, .front)
        //   x title, y title (optional)   : (.note, .front)
        // Dynamic marks per series (in fixed slots so steps align):
        //   area fills                    : (.band, .back)
        //   primary shapes                : line/curve/stairs/rule -> (.line, .front), points -> (.dot, .front)
        //   secondary dots (stairs)       : closed (.dot, .front), open (.frame, .front)
        //   series labels                 : (.title, .front)
        //   series tags                   : (.note, .front)
        var marks: [FlowScene.Mark] = []
        var staticStates: [FlowScene.MarkState] = []
        var reservedRects: [PlotAxes.Rect] = []
        var minX = 0.0, maxX = plotRect.right + 16, minY = 0.0, maxY = plotRect.bottom + 26

        // Horizontal gridlines.
        for tv in yScale.ticks {
            let py = mapY(tv)
            guard py >= plotRect.top - 0.5 && py <= plotRect.bottom + 0.5 else { continue }
            if abs(py - plotRect.bottom) < 0.5 { continue }
            let d = "M\(FlowScene.n(plotRect.left)),\(FlowScene.n(py))L\(FlowScene.n(plotRect.right)),\(FlowScene.n(py))"
            marks.append(.init(role: .grid, layer: .back))
            staticStates.append(.init(on: true, d: d, active: false))
        }

        // Axis lines in ink (.m-line active untoned draws in --fl-text).
        let xAxisY = (yScale.min < 0 && yScale.max > 0) ? mapY(0) : plotRect.bottom
        let xAxisPath = "M\(FlowScene.n(plotRect.left)),\(FlowScene.n(plotRect.bottom))L\(FlowScene.n(plotRect.right)),\(FlowScene.n(plotRect.bottom))"
        let yAxisPath = "M\(FlowScene.n(plotRect.left)),\(FlowScene.n(plotRect.top))L\(FlowScene.n(plotRect.left)),\(FlowScene.n(plotRect.bottom))"
        marks.append(.init(role: .line, layer: .front))
        staticStates.append(.init(on: true, d: xAxisPath, active: true))
        marks.append(.init(role: .line, layer: .front))
        staticStates.append(.init(on: true, d: yAxisPath, active: true))
        if abs(xAxisY - plotRect.bottom) > 2 {
            // Subtle zero reference line when y spans negative and positive.
            let zeroPath = "M\(FlowScene.n(plotRect.left)),\(FlowScene.n(xAxisY))L\(FlowScene.n(plotRect.right)),\(FlowScene.n(xAxisY))"
            marks.append(.init(role: .axis, layer: .back))
            staticStates.append(.init(on: true, d: zeroPath, active: false))
        }

        // X ticks.
        for tv in xScale.ticks {
            let px = mapX(tv)
            let label = PlotAxes.formatTick(tv, step: xScale.step)
            let tickD = "M\(FlowScene.n(px)),\(FlowScene.n(plotRect.bottom))L\(FlowScene.n(px)),\(FlowScene.n(plotRect.bottom + 4))"
            let ly = plotRect.bottom + 15
            marks.append(.init(role: .tick, layer: .front, x: px, y: ly, anchor: "middle"))
            staticStates.append(.init(on: true, d: tickD, text: label, x: px, y: ly, active: false))
            let tw = FlowText.width(label, size: 12, medium: false)
            reservedRects.append(.init(x: px - tw / 2, y: ly - 7, w: tw, h: 14))
            minX = min(minX, px - tw / 2)
            maxX = max(maxX, px + tw / 2)
        }

        // Y ticks.
        for tv in yScale.ticks {
            let py = mapY(tv)
            let label = PlotAxes.formatTick(tv, step: yScale.step)
            let tickD = "M\(FlowScene.n(plotRect.left - 4)),\(FlowScene.n(py))L\(FlowScene.n(plotRect.left)),\(FlowScene.n(py))"
            let lx = plotRect.left - 8
            marks.append(.init(role: .tick, layer: .front, x: lx, y: py, anchor: "end"))
            staticStates.append(.init(on: true, d: tickD, text: label, x: lx, y: py, active: false))
            let tw = FlowText.width(label, size: 12, medium: false)
            reservedRects.append(.init(x: lx - tw, y: py - 7, w: tw, h: 14))
            minX = min(minX, lx - tw)
            minY = min(minY, py - 8)
        }

        // Y axis title level above the axis.
        if let yTitle = doc.yAxis?.title {
            let tx = max(margin, plotRect.left - 18)
            let ty = plotRect.top - 16
            let tw = FlowText.width(yTitle, size: 12, medium: false)
            marks.append(.init(role: .note, layer: .front, x: tx, y: ty, anchor: "start"))
            staticStates.append(.init(on: true, text: yTitle, x: tx, y: ty, active: false))
            reservedRects.append(.init(x: tx, y: ty - 8, w: tw, h: 16))
            minX = min(minX, tx)
            maxX = max(maxX, tx + tw)
            minY = min(minY, ty - 10)
        }

        // X axis title centered below ticks.
        if let xTitle = doc.xAxis?.title {
            let tx = plotRect.left + plotRect.w / 2
            let ty = plotRect.bottom + 34
            let tw = FlowText.width(xTitle, size: 12, medium: false)
            marks.append(.init(role: .note, layer: .front, x: tx, y: ty, anchor: "middle"))
            staticStates.append(.init(on: true, text: xTitle, x: tx, y: ty, active: false))
            reservedRects.append(.init(x: tx - tw / 2, y: ty - 8, w: tw, h: 16))
            minX = min(minX, tx - tw / 2)
            maxX = max(maxX, tx + tw / 2)
            maxY = max(maxY, ty + 10)
        }

        // Allocate dynamic mark slots for every series.
        let primaryStart = marks.count
        var areaSlot: [Int: Int] = [:]
        var primarySlot: [Int: Int] = [:]
        var stairClosedSlot: [Int: Int] = [:]
        var stairOpenSlot: [Int: Int] = [:]
        var labelSlot: [Int: Int] = [:]
        var tagSlot: [Int: Int] = [:]

        // Put area fills first (back layer) so curves always draw cleanly on top.
        for (i, s) in doc.series.enumerated() where s.kind == .area {
            areaSlot[i] = marks.count
            marks.append(.init(role: .band, layer: .back))
        }
        for (i, s) in doc.series.enumerated() where s.kind != .area {
            primarySlot[i] = marks.count
            marks.append(.init(role: s.kind == .points ? .dot : .line, layer: .front))
        }
        for (i, s) in doc.series.enumerated() where s.kind == .stairs {
            stairClosedSlot[i] = marks.count
            marks.append(.init(role: .dot, layer: .front))
            stairOpenSlot[i] = marks.count
            marks.append(.init(role: .frame, layer: .front))
        }
        for (i, _) in doc.series.enumerated() {
            labelSlot[i] = marks.count
            marks.append(.init(role: .title, layer: .front, anchor: "start"))
        }
        for (i, _) in doc.series.enumerated() {
            tagSlot[i] = marks.count
            marks.append(.init(role: .note, layer: .front, anchor: "start"))
        }
        let dynamicCount = marks.count - primaryStart

        // Pick a primary untoned series index for crisp ink contrast.
        let firstStrokeIdx = doc.series.firstIndex { $0.kind == .curve || $0.kind == .line || $0.kind == .stairs }

        var stepMarkLists: [[FlowScene.MarkState]] = []
        stepMarkLists.reserveCapacity(allStates.count)

        for stepState in allStates {
            var dyn = Array(repeating: FlowScene.MarkState(on: false), count: dynamicCount)
            func setDyn(_ slot: Int, _ st: FlowScene.MarkState) { dyn[slot - primaryStart] = st }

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
                let preferredCenter: Bool
            }

            var rightLabels: [CandidateLabel] = []
            var inlineLabels: [CandidateLabel] = []
            var placedRects = reservedRects

            let stateByID = Dictionary(uniqueKeysWithValues: zip(doc.series.map(\.id), stepState))

            // Draw areas first.
            for (i, s) in doc.series.enumerated() where s.kind == .area {
                let rs = stepState[i]
                guard rs.visible, case .area(let firstID, let secondID, let lo, let hi) = rs.payload,
                      let firstState = stateByID[firstID] else { continue }
                let clampedLo = max(lo, xScale.min)
                let clampedHi = min(hi, xScale.max)
                guard clampedLo < clampedHi else { continue }

                let upperPts = sampleSeries(firstState.payload, from: clampedLo, to: clampedHi, samples: areaSamples)
                let lowerPts: [(x: Double, y: Double)]
                if let secondID, let secondState = stateByID[secondID] {
                    lowerPts = sampleSeries(secondState.payload, from: clampedLo, to: clampedHi, samples: areaSamples)
                } else {
                    lowerPts = upperPts.map { ($0.x, 0.0) }
                }

                // Split into contiguous finite segments in case a curve has gaps.
                let runs = buildAreaRuns(upper: upperPts, lower: lowerPts, mapX: mapX, mapY: mapY, clipRect: plotRect)
                var d = ""
                for poly in runs {
                    d += PlotAxes.polygonPath(poly)
                }
                // Place label at the tallest vertical gap between upper and lower edges so it clears both curves.
                var centroidX = 0.0, centroidY = 0.0, bestGap = -1.0
                for k in upperPts.indices where k < lowerPts.count {
                    let u = upperPts[k], l = lowerPts[k]
                    guard u.y.isFinite && l.y.isFinite else { continue }
                    let pyU = max(plotRect.top, min(plotRect.bottom, mapY(u.y)))
                    let pyL = max(plotRect.top, min(plotRect.bottom, mapY(l.y)))
                    let gap = abs(pyL - pyU)
                    if gap > bestGap {
                        bestGap = gap
                        centroidX = mapX(u.x)
                        centroidY = (pyU + pyL) / 2
                    }
                }
                guard !d.isEmpty, let slot = areaSlot[i] else { continue }
                setDyn(slot, .init(on: true, dim: rs.dim, d: d, tone: rs.tone?.rawValue, active: rs.active))

                let labelW = FlowText.width(rs.label, size: 14, medium: true)
                let tagW = rs.tag.isEmpty ? 0 : FlowText.width(rs.tag, size: 12, medium: false)
                let h = rs.tag.isEmpty ? 16.0 : 30.0
                inlineLabels.append(CandidateLabel(
                    seriesIdx: i, text: rs.label, tag: rs.tag,
                    idealX: centroidX, idealY: centroidY, isRightEdge: false,
                    dim: rs.dim, tone: rs.tone?.rawValue, active: rs.active,
                    height: h, width: max(labelW, tagW), preferredCenter: true
                ))
            }

            // Draw lines, curves, points, stairs, rules.
            for (i, s) in doc.series.enumerated() where s.kind != .area {
                let rs = stepState[i]
                guard rs.visible, let slot = primarySlot[i] else { continue }
                let tone = rs.tone?.rawValue
                // Keep first untoned stroke series in ink so multiple series stay readable.
                let strokeActive = rs.active && (tone != nil || doc.steps.isEmpty ? (i == firstStrokeIdx || doc.series.count <= 2) : true)

                switch rs.payload {
                case .expr(let expr):
                    let raw = (0..<curveSamples).map { k -> (x: Double, y: Double) in
                        let x = xScale.min + (xScale.max - xScale.min) * Double(k) / Double(curveSamples - 1)
                        return (x, expr.evaluate(x: x))
                    }
                    let runs = splitCurveRuns(raw, xScale: xScale, yScale: yScale, mapX: mapX, mapY: mapY, clipRect: plotRect)
                    let d = PlotAxes.polylinePath(runs)
                    guard !d.isEmpty else { continue }
                    setDyn(slot, .init(on: true, dim: rs.dim, d: d, tone: tone, active: strokeActive))
                    if let anchor = pickCurveLabelAnchor(runs: runs, plotRect: plotRect) {
                        let w = max(FlowText.width(rs.label, size: 14, medium: true),
                                    rs.tag.isEmpty ? 0 : FlowText.width(rs.tag, size: 12, medium: false))
                        let h = rs.tag.isEmpty ? 16.0 : 30.0
                        rightLabels.append(CandidateLabel(
                            seriesIdx: i, text: rs.label, tag: rs.tag,
                            idealX: anchor.x, idealY: anchor.y, isRightEdge: true,
                            dim: rs.dim, tone: tone, active: rs.active, height: h, width: w, preferredCenter: false
                        ))
                    }

                case .pts(let pts):
                    switch s.kind {
                    case .line:
                        let mapped = pts.map { (mapX($0.x), mapY($0.y)) }
                        let runs = PlotAxes.clipPolyline(mapped, to: plotRect)
                        let d = PlotAxes.polylinePath(runs)
                        guard !d.isEmpty else { continue }
                        setDyn(slot, .init(on: true, dim: rs.dim, d: d, tone: tone, active: strokeActive))
                        if let anchor = pickCurveLabelAnchor(runs: runs, plotRect: plotRect) {
                            let w = max(FlowText.width(rs.label, size: 14, medium: true),
                                        rs.tag.isEmpty ? 0 : FlowText.width(rs.tag, size: 12, medium: false))
                            let h = rs.tag.isEmpty ? 16.0 : 30.0
                            rightLabels.append(CandidateLabel(
                                seriesIdx: i, text: rs.label, tag: rs.tag,
                                idealX: anchor.x, idealY: anchor.y, isRightEdge: true,
                                dim: rs.dim, tone: tone, active: rs.active, height: h, width: w, preferredCenter: false
                            ))
                        }

                    case .points:
                        var d = ""
                        var lastVisible: (x: Double, y: Double)?
                        for p in pts {
                            let px = mapX(p.x), py = mapY(p.y)
                            guard PlotAxes.inside(px, py, rect: plotRect) else { continue }
                            d += PlotAxes.circlePath(cx: px, cy: py, r: scatterRadius)
                            if lastVisible == nil || px >= lastVisible!.x { lastVisible = (px, py) }
                        }
                        guard !d.isEmpty else { continue }
                        setDyn(slot, .init(on: true, dim: rs.dim, d: d, tone: tone, active: rs.active))
                        if let lv = lastVisible {
                            let w = max(FlowText.width(rs.label, size: 14, medium: true),
                                        rs.tag.isEmpty ? 0 : FlowText.width(rs.tag, size: 12, medium: false))
                            let h = rs.tag.isEmpty ? 16.0 : 30.0
                            rightLabels.append(CandidateLabel(
                                seriesIdx: i, text: rs.label, tag: rs.tag,
                                idealX: plotRect.right + 8, idealY: lv.y, isRightEdge: true,
                                dim: rs.dim, tone: tone, active: rs.active, height: h, width: w, preferredCenter: false
                            ))
                        }

                    case .stairs:
                        let sorted = normalizeStairs(pts)
                        let showDots = sorted.count <= stairDotLimit
                        var lineRuns: [[(x: Double, y: Double)]] = []
                        var closedD = ""
                        var openD = ""
                        if showDots {
                            for k in sorted.indices {
                                let p = sorted[k]
                                let px = mapX(p.x), py = mapY(p.y)
                                if PlotAxes.inside(px, py, rect: plotRect) {
                                    closedD += PlotAxes.circlePath(cx: px, cy: py, r: stairDotRadius)
                                }
                                if k + 1 < sorted.count {
                                    let nextX = mapX(sorted[k + 1].x)
                                    let segEnd = nextX - stairDotRadius
                                    if segEnd > px + 0.5 {
                                        lineRuns.append(contentsOf: PlotAxes.clipPolyline([(px, py), (segEnd, py)], to: plotRect))
                                    }
                                    if PlotAxes.inside(nextX, py, rect: plotRect) {
                                        openD += PlotAxes.circlePath(cx: nextX, cy: py, r: stairDotRadius)
                                    }
                                }
                            }
                        } else {
                            var stepPoly: [(x: Double, y: Double)] = []
                            for k in sorted.indices {
                                let px = mapX(sorted[k].x), py = mapY(sorted[k].y)
                                if k > 0 {
                                    stepPoly.append((px, mapY(sorted[k - 1].y)))
                                }
                                stepPoly.append((px, py))
                            }
                            lineRuns = PlotAxes.clipPolyline(stepPoly, to: plotRect)
                        }
                        let d = PlotAxes.polylinePath(lineRuns)
                        setDyn(slot, .init(on: !d.isEmpty, dim: rs.dim, d: d, tone: tone, active: strokeActive))
                        if let cSlot = stairClosedSlot[i] {
                            setDyn(cSlot, .init(on: !closedD.isEmpty, dim: rs.dim, d: closedD, tone: tone, active: rs.active))
                        }
                        if let oSlot = stairOpenSlot[i] {
                            setDyn(oSlot, .init(on: !openD.isEmpty, dim: rs.dim, d: openD, tone: tone, active: rs.active))
                        }
                        if let lastPt = sorted.last {
                            let ly = max(plotRect.top + 8, min(plotRect.bottom - 8, mapY(lastPt.y)))
                            let w = max(FlowText.width(rs.label, size: 14, medium: true),
                                        rs.tag.isEmpty ? 0 : FlowText.width(rs.tag, size: 12, medium: false))
                            let h = rs.tag.isEmpty ? 16.0 : 30.0
                            rightLabels.append(CandidateLabel(
                                seriesIdx: i, text: rs.label, tag: rs.tag,
                                idealX: plotRect.right + 8, idealY: ly, isRightEdge: true,
                                dim: rs.dim, tone: tone, active: rs.active, height: h, width: w, preferredCenter: false
                            ))
                        }

                    default:
                        break
                    }

                case .rule(let axis, let value):
                    let d: String
                    let lx: Double, ly: Double
                    let isRight: Bool
                    switch axis {
                    case .x:
                        let px = mapX(value)
                        guard px >= plotRect.left - 0.5 && px <= plotRect.right + 0.5 else { continue }
                        d = PlotAxes.dashedLinePath(x1: px, y1: plotRect.top, x2: px, y2: plotRect.bottom, dash: 4, gap: 4)
                        lx = px
                        ly = plotRect.top - 10
                        isRight = false
                    case .y:
                        let py = mapY(value)
                        guard py >= plotRect.top - 0.5 && py <= plotRect.bottom + 0.5 else { continue }
                        d = PlotAxes.dashedLinePath(x1: plotRect.left, y1: py, x2: plotRect.right, y2: py, dash: 4, gap: 4)
                        lx = plotRect.right + 8
                        ly = py
                        isRight = true
                    }
                    setDyn(slot, .init(on: true, dim: rs.dim, d: d, tone: tone, active: false))
                    let w = max(FlowText.width(rs.label, size: 14, medium: true),
                                rs.tag.isEmpty ? 0 : FlowText.width(rs.tag, size: 12, medium: false))
                    let h = rs.tag.isEmpty ? 16.0 : 30.0
                    let item = CandidateLabel(
                        seriesIdx: i, text: rs.label, tag: rs.tag,
                        idealX: lx, idealY: ly, isRightEdge: isRight,
                        dim: rs.dim, tone: tone, active: rs.active, height: h, width: w, preferredCenter: !isRight
                    )
                    if isRight { rightLabels.append(item) } else { inlineLabels.append(item) }

                case .area:
                    break
                }
            }

            // Place right-edge labels without overlapping each other or axis ticks.
            var rightStack = rightLabels.enumerated().map { (index: $0.offset, idealY: $0.element.idealY, height: $0.element.height, y: $0.element.idealY) }
            PlotAxes.spreadVertical(&rightStack, minY: plotRect.top + 8, maxY: plotRect.bottom - 8, gap: 5)
            for item in rightStack {
                let c = rightLabels[item.index]
                let lx = plotRect.right + 8
                let ly = item.y
                marks[labelSlot[c.seriesIdx]!].anchor = "start"
                marks[tagSlot[c.seriesIdx]!].anchor = "start"
                setDyn(labelSlot[c.seriesIdx]!, .init(on: true, dim: c.dim, text: c.text, x: lx, y: ly, tone: c.tone, active: c.active))
                if !c.tag.isEmpty {
                    setDyn(tagSlot[c.seriesIdx]!, .init(on: true, dim: c.dim, text: c.tag, x: lx, y: ly + 14, tone: c.tone, active: c.active))
                }
                placedRects.append(.init(x: lx, y: ly - 8, w: c.width, h: c.height))
                maxX = max(maxX, lx + c.width)
                minY = min(minY, ly - 10)
                maxY = max(maxY, ly + c.height - 6)
            }

            // Place inline labels (areas and vertical x-rules), nudging if they hit any reserved rect.
            for c in inlineLabels {
                let halfW = c.width / 2
                var cx = max(plotRect.left + halfW + 4, min(plotRect.right - halfW - 4, c.idealX))
                var cy = c.idealY
                var rect = PlotAxes.Rect(x: cx - halfW, y: cy - c.height / 2, w: c.width, h: c.height)
                if placedRects.contains(where: { $0.intersects(rect, pad: 2) }) {
                    // Try vertical nudges around idealY before falling back to the right edge.
                    let offsets: [Double] = [-18, 18, -34, 34, -50, 50]
                    var placed = false
                    for dy in offsets {
                        let ny = c.idealY + dy
                        if ny - c.height / 2 < min(plotRect.top - 22, 6) { continue }
                        let candidate = PlotAxes.Rect(x: cx - halfW, y: ny - c.height / 2, w: c.width, h: c.height)
                        if !placedRects.contains(where: { $0.intersects(candidate, pad: 2) }) {
                            cy = ny
                            rect = candidate
                            placed = true
                            break
                        }
                    }
                    if !placed {
                        // Place stacked cleanly above plot top or below prior right labels.
                        let fallbackY = max(plotRect.top + 8, (placedRects.filter { $0.left >= plotRect.right }.map(\.bottom).max() ?? plotRect.top) + 12)
                        cx = plotRect.right + 8 + halfW
                        cy = fallbackY
                        rect = PlotAxes.Rect(x: cx - halfW, y: cy - c.height / 2, w: c.width, h: c.height)
                    }
                }
                placedRects.append(rect)
                marks[labelSlot[c.seriesIdx]!].anchor = "middle"
                marks[tagSlot[c.seriesIdx]!].anchor = "middle"
                setDyn(labelSlot[c.seriesIdx]!, .init(on: true, dim: c.dim, text: c.text, x: cx, y: cy, tone: c.tone, active: c.active))
                if !c.tag.isEmpty {
                    setDyn(tagSlot[c.seriesIdx]!, .init(on: true, dim: c.dim, text: c.tag, x: cx, y: cy + 14, tone: c.tone, active: c.active))
                }
                minX = min(minX, rect.left)
                maxX = max(maxX, rect.right)
                minY = min(minY, rect.top)
                maxY = max(maxY, rect.bottom)
            }

            stepMarkLists.append(staticStates + dyn)
        }

        let bx = (minX - margin).rounded(.down)
        let by = (minY - margin).rounded(.down)
        let bw = ((maxX + margin) - bx).rounded(.up)
        let bh = ((maxY + margin) - by).rounded(.up)

        let sceneSteps = stepMarkLists.enumerated().map { i, ms in
            FlowScene.Step(
                title: i < doc.steps.count ? doc.steps[i].title : "",
                caption: i < doc.steps.count ? doc.steps[i].caption : "",
                marks: ms
            )
        }
        let titleWidth = doc.steps.map { FlowText.width($0.title, size: 12, medium: true) }.max() ?? 0
        return FlowScene(x: bx, y: by, w: bw, h: bh, stepped: !doc.steps.isEmpty, titleWidth: titleWidth, marks: marks, steps: sceneSteps)
    }

    // MARK: Sampling & geometry helpers

    private static func normalizeStairs(_ pts: [(x: Double, y: Double)]) -> [(x: Double, y: Double)] {
        let sorted = pts.sorted { a, b in a.x < b.x }
        var out: [(x: Double, y: Double)] = []
        for p in sorted {
            if let last = out.last, last.x == p.x {
                out[out.count - 1] = p // right-continuous keeps the upper jump value at duplicate x
            } else {
                out.append(p)
            }
        }
        return out
    }

    private static func sampleSeries(_ payload: Payload, from lo: Double, to hi: Double, samples: Int) -> [(x: Double, y: Double)] {
        switch payload {
        case .expr(let expr):
            return (0..<samples).map { k in
                let x = lo + (hi - lo) * Double(k) / Double(samples - 1)
                return (x, expr.evaluate(x: x))
            }
        case .pts(let pts):
            let sorted = pts.sorted { $0.x < $1.x }
            guard let first = sorted.first, let last = sorted.last else { return [] }
            let start = max(lo, first.x)
            let end = min(hi, last.x)
            guard start < end else { return [] }
            return (0..<samples).map { k in
                let x = start + (end - start) * Double(k) / Double(samples - 1)
                return (x, interpolate(sorted, x: x))
            }
        case .area, .rule:
            return []
        }
    }

    private static func interpolate(_ pts: [(x: Double, y: Double)], x: Double) -> Double {
        if pts.count == 1 { return pts[0].y }
        if x <= pts[0].x { return pts[0].y }
        if x >= pts[pts.count - 1].x { return pts[pts.count - 1].y }
        for i in 1..<pts.count {
            if x <= pts[i].x {
                let dx = pts[i].x - pts[i - 1].x
                let t = dx == 0 ? 0 : (x - pts[i - 1].x) / dx
                return pts[i - 1].y + t * (pts[i].y - pts[i - 1].y)
            }
        }
        return pts[pts.count - 1].y
    }

    /// Splits a sampled curve into finite runs, breaking across domain gaps and vertical asymptotes.
    private static func splitCurveRuns(
        _ raw: [(x: Double, y: Double)],
        xScale: PlotAxes.Scale,
        yScale: PlotAxes.Scale,
        mapX: (Double) -> Double,
        mapY: (Double) -> Double,
        clipRect: PlotAxes.Rect
    ) -> [[(x: Double, y: Double)]] {
        let ySpan = max(1e-9, yScale.max - yScale.min)
        var rawRuns: [[(x: Double, y: Double)]] = []
        var current: [(x: Double, y: Double)] = []
        var prev: (x: Double, y: Double)?

        for p in raw {
            guard p.y.isFinite && abs(p.y) <= FlowSyntax.maxNumber else {
                if current.count >= 2 { rawRuns.append(current) }
                current = []
                prev = nil
                continue
            }
            if let q = prev {
                let dy = abs(p.y - q.y)
                let oppositeSides = (q.y < yScale.min && p.y > yScale.max) || (q.y > yScale.max && p.y < yScale.min)
                let hugeSignFlip = (q.y * p.y < 0) && dy > ySpan * 2.5
                if oppositeSides || hugeSignFlip {
                    if current.count >= 2 { rawRuns.append(current) }
                    current = []
                }
            }
            current.append((mapX(p.x), mapY(p.y)))
            prev = p
        }
        if current.count >= 2 { rawRuns.append(current) }

        var clipped: [[(x: Double, y: Double)]] = []
        for run in rawRuns {
            clipped.append(contentsOf: PlotAxes.clipPolyline(run, to: clipRect))
        }
        return clipped
    }

    private static func buildAreaRuns(
        upper: [(x: Double, y: Double)],
        lower: [(x: Double, y: Double)],
        mapX: (Double) -> Double,
        mapY: (Double) -> Double,
        clipRect: PlotAxes.Rect
    ) -> [[(x: Double, y: Double)]] {
        guard upper.count == lower.count, upper.count >= 2 else { return [] }
        var out: [[(x: Double, y: Double)]] = []
        var topPts: [(x: Double, y: Double)] = []
        var botPts: [(x: Double, y: Double)] = []

        func flush() {
            if topPts.count >= 2 {
                let poly = topPts + botPts.reversed()
                let clipped = PlotAxes.clipPolygon(poly, to: clipRect)
                if clipped.count >= 3 { out.append(clipped) }
            }
            topPts.removeAll(keepingCapacity: true)
            botPts.removeAll(keepingCapacity: true)
        }

        for i in upper.indices {
            let u = upper[i], l = lower[i]
            if u.y.isFinite && l.y.isFinite && abs(u.y) <= FlowSyntax.maxNumber && abs(l.y) <= FlowSyntax.maxNumber {
                topPts.append((mapX(u.x), mapY(u.y)))
                botPts.append((mapX(l.x), mapY(l.y)))
            } else {
                flush()
            }
        }
        flush()
        return out
    }

    private static func pickCurveLabelAnchor(runs: [[(x: Double, y: Double)]], plotRect: PlotAxes.Rect) -> (x: Double, y: Double)? {
        guard let lastRun = runs.last, let endPt = lastRun.last else { return nil }
        let y = max(plotRect.top + 8, min(plotRect.bottom - 8, endPt.y))
        return (plotRect.right + 8, y)
    }
}
