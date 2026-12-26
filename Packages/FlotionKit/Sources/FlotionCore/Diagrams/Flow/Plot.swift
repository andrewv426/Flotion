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

    // MARK: Scales across all steps

    private static func payload(for numbers: [Double], in payloads: [Payload]) -> Payload? {
        guard let raw = numbers.first, raw.isFinite else { return nil }
        let idx = Int(raw)
        return payloads.indices.contains(idx) ? payloads[idx] : nil
    }

    private static func resolveScales(_ model: inout PlotModel) -> (x: PlotAxes.Scale, y: PlotAxes.Scale)? {
        // Determine x range from fixed spec or data series over all steps.
        let xScale: PlotAxes.Scale
        if let range = model.xAxis?.range {
            xScale = PlotAxes.scale(min: range.low, max: range.high, fixed: true)
        } else {
            var xs: [Double] = []
            for item in model.doc.items {
                for tuple in item.allNumbers {
                    guard let p = payload(for: tuple, in: model.payloads) else { continue }
                    switch p {
                    case .pts(let pts): xs.append(contentsOf: pts.map(\.x))
                    case .rule(axis: .x, value: let v): xs.append(v)
                    case .expr, .area, .rule: break
                    }
                }
            }
            let curves = model.doc.items.filter { model.kinds[$0.id] == .curve }
            if let firstCurve = curves.first, xs.isEmpty || (xs.min()! == xs.max()!) {
                model.doc.fail(firstCurve.line, "curve `\(firstCurve.id)` needs an x range; write `x: Name = 0..10`")
                return nil
            }
            let lo = xs.min() ?? 0
            let hi = xs.max() ?? 10
            xScale = PlotAxes.scale(min: lo, max: hi, fixed: false)
        }

        // Determine y range from fixed spec or data + curve samples across all steps.
        let yScale: PlotAxes.Scale
        if let range = model.yAxis?.range {
            yScale = PlotAxes.scale(min: range.low, max: range.high, fixed: true)
        } else {
            var ys: [Double] = []
            var curveYs: [Double] = []
            var needsZero = false
            for item in model.doc.items {
                for tuple in item.allNumbers {
                    guard let p = payload(for: tuple, in: model.payloads) else { continue }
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

    // MARK: Layout

    private static func layout(_ model: PlotModel, xScale: PlotAxes.Scale, yScale: PlotAxes.Scale) -> FlowScene {
        let doc = model.doc
        let allStates = doc.states()

        // Measure left margin from y tick labels (keep comfortable padding).
        let yTickTexts = yScale.ticks.map { PlotAxes.formatTick($0, step: yScale.step) }
        let maxYTickW = yTickTexts.map { FlowText.width($0, size: 12, medium: false) }.max() ?? 16
        let leftPad = max(44.0, maxYTickW + 14)
        let hasYTitle = model.yAxis?.title != nil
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
        if let yTitle = model.yAxis?.title {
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
        if let xTitle = model.xAxis?.title {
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
        var areaLeaderSlot: [Int: Int] = [:]
        var primarySlot: [Int: Int] = [:]
        var stairClosedSlot: [Int: Int] = [:]
        var stairOpenSlot: [Int: Int] = [:]
        var labelSlot: [Int: Int] = [:]
        var tagSlot: [Int: Int] = [:]

        // Put area fills first (back layer) so curves always draw cleanly on top.
        for (i, item) in doc.items.enumerated() where model.kinds[item.id] == .area {
            areaSlot[i] = marks.count
            marks.append(.init(role: .band, layer: .back))
        }
        // Closed stair dots sit behind the line so each horizontal segment visibly joins its dot.
        for (i, item) in doc.items.enumerated() where model.kinds[item.id] == .stairs {
            stairClosedSlot[i] = marks.count
            marks.append(.init(role: .dot, layer: .front))
        }
        for (i, item) in doc.items.enumerated() where model.kinds[item.id] != .area {
            let kind = model.kinds[item.id]!
            primarySlot[i] = marks.count
            marks.append(.init(role: kind == .points ? .dot : .line, layer: .front))
        }
        for (i, item) in doc.items.enumerated() where model.kinds[item.id] == .stairs {
            stairOpenSlot[i] = marks.count
            marks.append(.init(role: .frame, layer: .front))
        }
        for (i, item) in doc.items.enumerated() where model.kinds[item.id] == .area {
            areaLeaderSlot[i] = marks.count
            marks.append(.init(role: .leader, layer: .front))
        }
        for (i, _) in doc.items.enumerated() {
            labelSlot[i] = marks.count
            marks.append(.init(role: .title, layer: .front, anchor: "start"))
        }
        for (i, _) in doc.items.enumerated() {
            tagSlot[i] = marks.count
            marks.append(.init(role: .note, layer: .front, anchor: "start"))
        }
        let dynamicCount = marks.count - primaryStart

        // Record horizontal gridline segments once for obstacle-aware area label placement.
        var gridSegs: [(x0: Double, y0: Double, x1: Double, y1: Double)] = []
        for tv in yScale.ticks {
            let py = mapY(tv)
            guard py >= plotRect.top - 0.5 && py <= plotRect.bottom + 0.5, abs(py - plotRect.bottom) >= 0.5 else { continue }
            gridSegs.append((plotRect.left, py, plotRect.right, py))
        }

        // Pick a primary untoned series index for crisp ink contrast.
        let firstStrokeIdx = doc.items.firstIndex {
            let k = model.kinds[$0.id]
            return k == .curve || k == .line || k == .stairs
        }

        var stepMarkLists: [[FlowScene.MarkState]] = []
        stepMarkLists.reserveCapacity(allStates.count)

        for stepState in allStates {
            let itemStates = stepState.items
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
            }

            var rightLabels: [CandidateLabel] = []
            var ruleLabels: [CandidateLabel] = []
            var areaLabels: [AreaCandidate] = []
            var placedRects = reservedRects
            var obstacleSegs: [(x0: Double, y0: Double, x1: Double, y1: Double)] = []
            var obstacleDots: [(x: Double, y: Double, r: Double)] = []

            let stateByID = Dictionary(uniqueKeysWithValues: zip(doc.items.map(\.id), itemStates))

            // Draw areas first.
            for (i, item) in doc.items.enumerated() where model.kinds[item.id] == .area {
                let rs = itemStates[i]
                guard rs.visible,
                      let p = payload(for: rs.numbers, in: model.payloads),
                      case .area(let firstID, let secondID, let lo, let hi) = p,
                      let firstState = stateByID[firstID],
                      let firstPayload = payload(for: firstState.numbers, in: model.payloads) else { continue }
                let clampedLo = max(lo, xScale.min)
                let clampedHi = min(hi, xScale.max)
                guard clampedLo < clampedHi else { continue }

                let upperPts = sampleSeries(firstPayload, from: clampedLo, to: clampedHi, samples: areaSamples)
                let lowerPts: [(x: Double, y: Double)]
                if let secondID, let secondState = stateByID[secondID],
                   let secondPayload = payload(for: secondState.numbers, in: model.payloads) {
                    lowerPts = sampleSeries(secondPayload, from: clampedLo, to: clampedHi, samples: areaSamples)
                } else {
                    lowerPts = upperPts.map { ($0.x, 0.0) }
                }

                // Split into contiguous finite segments in case a curve has gaps.
                let runs = buildAreaRuns(upper: upperPts, lower: lowerPts, mapX: mapX, mapY: mapY, clipRect: plotRect)
                var d = ""
                for poly in runs {
                    d += PlotAxes.polygonPath(poly)
                }
                var anchorX = mapX((clampedLo + clampedHi) / 2), anchorY = plotRect.top + plotRect.h / 2, bestGap = -1.0
                for k in upperPts.indices where k < lowerPts.count {
                    let u = upperPts[k], l = lowerPts[k]
                    guard u.y.isFinite && l.y.isFinite else { continue }
                    let pyU = max(plotRect.top, min(plotRect.bottom, mapY(u.y)))
                    let pyL = max(plotRect.top, min(plotRect.bottom, mapY(l.y)))
                    let gap = abs(pyL - pyU)
                    if gap > bestGap {
                        bestGap = gap
                        anchorX = mapX(u.x)
                        anchorY = (pyU + pyL) / 2
                    }
                }
                guard !d.isEmpty, let slot = areaSlot[i] else { continue }
                setDyn(slot, .init(on: true, dim: rs.dim, d: d, tone: rs.tone?.rawValue, active: rs.active))

                let labelW = FlowText.width(rs.label, size: 14, medium: true)
                let tagW = rs.tag.isEmpty ? 0 : FlowText.width(rs.tag, size: 12, medium: false)
                let h = rs.tag.isEmpty ? 16.0 : 30.0
                areaLabels.append(AreaCandidate(
                    seriesIdx: i, text: rs.label, tag: rs.tag,
                    dim: rs.dim, tone: rs.tone?.rawValue, active: rs.active,
                    height: h, width: max(labelW, tagW),
                    upperPts: upperPts, lowerPts: lowerPts,
                    clampedLo: clampedLo, clampedHi: clampedHi,
                    anchorX: anchorX, anchorY: anchorY
                ))
            }

            // Draw lines, curves, points, stairs, rules.
            for (i, item) in doc.items.enumerated() where model.kinds[item.id] != .area {
                let kind = model.kinds[item.id]!
                let rs = itemStates[i]
                guard rs.visible, let slot = primarySlot[i],
                      let p = payload(for: rs.numbers, in: model.payloads) else { continue }
                let tone = rs.tone?.rawValue
                // Keep first untoned stroke series in ink so multiple series stay readable.
                let strokeActive = rs.active && (tone != nil || doc.steps.isEmpty ? (i == firstStrokeIdx || doc.items.count <= 2) : true)

                switch p {
                case .expr(let expr):
                    let raw = (0..<curveSamples).map { k -> (x: Double, y: Double) in
                        let x = xScale.min + (xScale.max - xScale.min) * Double(k) / Double(curveSamples - 1)
                        return (x, expr.evaluate(x: x))
                    }
                    let runs = splitCurveRuns(raw, xScale: xScale, yScale: yScale, mapX: mapX, mapY: mapY, clipRect: plotRect)
                    for run in runs {
                        for k in 1..<run.count { obstacleSegs.append((run[k - 1].x, run[k - 1].y, run[k].x, run[k].y)) }
                    }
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
                            dim: rs.dim, tone: tone, active: rs.active, height: h, width: w
                        ))
                    }

                case .pts(let pts):
                    switch kind {
                    case .line:
                        let mapped = pts.map { (mapX($0.x), mapY($0.y)) }
                        let runs = PlotAxes.clipPolyline(mapped, to: plotRect)
                        for run in runs {
                            for k in 1..<run.count { obstacleSegs.append((run[k - 1].x, run[k - 1].y, run[k].x, run[k].y)) }
                        }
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
                                dim: rs.dim, tone: tone, active: rs.active, height: h, width: w
                            ))
                        }

                    case .points:
                        var d = ""
                        var lastVisible: (x: Double, y: Double)?
                        for p in pts {
                            let px = mapX(p.x), py = mapY(p.y)
                            guard PlotAxes.inside(px, py, rect: plotRect) else { continue }
                            d += PlotAxes.circlePath(cx: px, cy: py, r: scatterRadius)
                            obstacleDots.append((px, py, scatterRadius + 1))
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
                                dim: rs.dim, tone: tone, active: rs.active, height: h, width: w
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
                                    obstacleDots.append((px, py, stairDotRadius + 1))
                                }
                                if k + 1 < sorted.count {
                                    let nextPt = sorted[k + 1]
                                    let nextX = mapX(nextPt.x)
                                    let hasJump = abs(nextPt.y - p.y) > 1e-12
                                    let segEnd = hasJump ? nextX - stairDotRadius : nextX
                                    if segEnd > px + 0.5 {
                                        let clipped = PlotAxes.clipPolyline([(px, py), (segEnd, py)], to: plotRect)
                                        lineRuns.append(contentsOf: clipped)
                                        for run in clipped {
                                            for m in 1..<run.count { obstacleSegs.append((run[m - 1].x, run[m - 1].y, run[m].x, run[m].y)) }
                                        }
                                    }
                                    // Draw an open dot only where the step jumps; flat continuations keep one normal closed dot.
                                    if hasJump && PlotAxes.inside(nextX, py, rect: plotRect) {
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
                            for run in lineRuns {
                                for m in 1..<run.count { obstacleSegs.append((run[m - 1].x, run[m - 1].y, run[m].x, run[m].y)) }
                            }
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
                                dim: rs.dim, tone: tone, active: rs.active, height: h, width: w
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
                        obstacleSegs.append((px, plotRect.top, px, plotRect.bottom))
                        lx = px
                        ly = plotRect.top - 10
                        isRight = false
                    case .y:
                        let py = mapY(value)
                        guard py >= plotRect.top - 0.5 && py <= plotRect.bottom + 0.5 else { continue }
                        d = PlotAxes.dashedLinePath(x1: plotRect.left, y1: py, x2: plotRect.right, y2: py, dash: 4, gap: 4)
                        obstacleSegs.append((plotRect.left, py, plotRect.right, py))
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
                        dim: rs.dim, tone: tone, active: rs.active, height: h, width: w
                    )
                    if isRight { rightLabels.append(item) } else { ruleLabels.append(item) }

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

            // Place vertical x-rule labels above the top axis line.
            for c in ruleLabels {
                let halfW = c.width / 2
                let cx = max(plotRect.left + halfW + 4, min(plotRect.right - halfW - 4, c.idealX))
                var cy = c.idealY
                var rect = PlotAxes.Rect(x: cx - halfW, y: cy - c.height / 2, w: c.width, h: c.height)
                if placedRects.contains(where: { $0.intersects(rect, pad: 2) }) {
                    for dy in [-18.0, -34.0, -50.0] {
                        let candidate = PlotAxes.Rect(x: cx - halfW, y: c.idealY + dy - c.height / 2, w: c.width, h: c.height)
                        if !placedRects.contains(where: { $0.intersects(candidate, pad: 2) }) {
                            cy = c.idealY + dy
                            rect = candidate
                            break
                        }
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

            // Place area labels cleanly inside the shaded area avoiding rules, curves, gridlines, dots and edges.
            // If no interior pocket fits cleanly, move the label outside with a thin leader line.
            for a in areaLabels {
                let placedChoice = placeAreaLabel(
                    a, plotRect: plotRect, mapX: mapX, mapY: mapY,
                    strokeSegs: obstacleSegs, gridSegs: gridSegs,
                    dots: obstacleDots, placedRects: placedRects
                )
                placedRects.append(placedChoice.rect)
                let cx = placedChoice.rect.left + a.width / 2
                let cy = placedChoice.rect.top + a.height / 2 - (a.tag.isEmpty ? 0 : 7)
                marks[labelSlot[a.seriesIdx]!].anchor = "middle"
                marks[tagSlot[a.seriesIdx]!].anchor = "middle"
                setDyn(labelSlot[a.seriesIdx]!, .init(on: true, dim: a.dim, text: a.text, x: cx, y: cy, tone: a.tone, active: a.active))
                if !a.tag.isEmpty {
                    setDyn(tagSlot[a.seriesIdx]!, .init(on: true, dim: a.dim, text: a.tag, x: cx, y: cy + 14, tone: a.tone, active: a.active))
                }
                if let end = placedChoice.leaderEnd, let lSlot = areaLeaderSlot[a.seriesIdx] {
                    setDyn(lSlot, .init(on: true, dim: a.dim,
                                        d: "M\(FlowScene.n(placedChoice.anchorX)),\(FlowScene.n(placedChoice.anchorY))L\(FlowScene.n(end.x)),\(FlowScene.n(end.y))",
                                        tone: a.tone, active: a.active))
                }
                minX = min(minX, placedChoice.rect.left)
                maxX = max(maxX, placedChoice.rect.right)
                minY = min(minY, placedChoice.rect.top)
                maxY = max(maxY, placedChoice.rect.bottom)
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

    /// Places an area label strictly inside its shaded pocket, clearing rules, curves, gridlines, dots
    /// and edges. If no interior spot is completely clear, moves it outside with a thin leader line.
    private static func placeAreaLabel(
        _ a: AreaCandidate,
        plotRect: PlotAxes.Rect,
        mapX: (Double) -> Double,
        mapY: (Double) -> Double,
        strokeSegs: [(x0: Double, y0: Double, x1: Double, y1: Double)],
        gridSegs: [(x0: Double, y0: Double, x1: Double, y1: Double)],
        dots: [(x: Double, y: Double, r: Double)],
        placedRects: [PlotAxes.Rect]
    ) -> (rect: PlotAxes.Rect, anchorX: Double, anchorY: Double, leaderEnd: (x: Double, y: Double)?) {
        let edgePad = 3.0
        let loPx = mapX(a.clampedLo)
        let hiPx = mapX(a.clampedHi)
        let count = min(a.upperPts.count, a.lowerPts.count)

        func verticalBounds(atPx px: Double) -> (top: Double, bottom: Double)? {
            guard count >= 2, px >= loPx - 0.1, px <= hiPx + 0.1 else { return nil }
            let frac = max(0, min(1, (px - loPx) / max(1e-9, hiPx - loPx)))
            let fIdx = frac * Double(count - 1)
            let lo = min(count - 2, max(0, Int(fIdx)))
            let t = fIdx - Double(lo)
            let u0 = a.upperPts[lo].y, u1 = a.upperPts[lo + 1].y
            let l0 = a.lowerPts[lo].y, l1 = a.lowerPts[lo + 1].y
            guard u0.isFinite && u1.isFinite && l0.isFinite && l1.isFinite else { return nil }
            let yu = mapY(u0 + t * (u1 - u0))
            let yl = mapY(l0 + t * (l1 - l0))
            let top = max(plotRect.top, min(plotRect.bottom, min(yu, yl)))
            let bottom = max(plotRect.top, min(plotRect.bottom, max(yu, yl)))
            return (top, bottom)
        }

        func rectInsideArea(_ r: PlotAxes.Rect) -> Bool {
            if r.left < loPx + edgePad || r.right > hiPx - edgePad { return false }
            if r.top < plotRect.top + edgePad || r.bottom > plotRect.bottom - edgePad { return false }
            for frac in [0.0, 0.25, 0.5, 0.75, 1.0] {
                let px = r.left + r.w * frac
                guard let bounds = verticalBounds(atPx: px) else { return false }
                if r.top < bounds.top + edgePad || r.bottom > bounds.bottom - edgePad { return false }
            }
            return true
        }

        func rectIsClear(_ r: PlotAxes.Rect) -> Bool {
            if placedRects.contains(where: { $0.intersects(r, pad: 2) }) { return false }
            for s in strokeSegs {
                if PlotAxes.segmentIntersectsRect(x0: s.x0, y0: s.y0, x1: s.x1, y1: s.y1, rect: r, pad: 2.0) { return false }
            }
            for g in gridSegs {
                if PlotAxes.segmentIntersectsRect(x0: g.x0, y0: g.y0, x1: g.x1, y1: g.y1, rect: r, pad: 1.5) { return false }
            }
            for d in dots {
                let cx = max(r.left, min(r.right, d.x))
                let cy = max(r.top, min(r.bottom, d.y))
                if ((d.x - cx) * (d.x - cx) + (d.y - cy) * (d.y - cy)).squareRoot() < d.r + 1.0 { return false }
            }
            return true
        }

        // 1. Search interior positions across the shaded region, preferring closest to the tallest midpoint.
        if a.width + edgePad * 2 <= (hiPx - loPx) {
            var best: (rect: PlotAxes.Rect, score: Double)?
            let minCX = loPx + a.width / 2 + edgePad
            let maxCX = hiPx - a.width / 2 - edgePad
            let stepX = max(4.0, (maxCX - minCX) / 14.0)
            var cx = minCX
            while cx <= maxCX + 0.01 {
                let clampedCX = min(maxCX, cx)
                if let bounds = verticalBounds(atPx: clampedCX) {
                    let minCY = bounds.top + a.height / 2 + edgePad
                    let maxCY = bounds.bottom - a.height / 2 - edgePad
                    if minCY <= maxCY {
                        let stepY = max(4.0, (maxCY - minCY) / 10.0)
                        var cy = minCY
                        while cy <= maxCY + 0.01 {
                            let clampedCY = min(maxCY, cy)
                            let r = PlotAxes.Rect(x: clampedCX - a.width / 2, y: clampedCY - a.height / 2, w: a.width, h: a.height)
                            if rectInsideArea(r) && rectIsClear(r) {
                                let dx = clampedCX - a.anchorX
                                let dy = clampedCY - a.anchorY
                                let dist = (dx * dx + dy * dy).squareRoot()
                                if best == nil || dist < best!.score {
                                    best = (r, dist)
                                }
                            }
                            if stepY <= 0 || minCY == maxCY { break }
                            cy += stepY
                        }
                    }
                }
                if stepX <= 0 || minCX == maxCX { break }
                cx += stepX
            }
            if let hit = best {
                return (hit.rect, a.anchorX, a.anchorY, nil)
            }
        }

        // 2. Fallback: place outside the plot area with a thin leader to a clean anchor inside the shaded region.
        // Pick an anchor point inside the area whose top edge is closest to the top of the plot (good for upper-peak leaders).
        var targetX = a.anchorX
        var targetY = a.anchorY
        var highestMid = plotRect.bottom
        for k in 0..<count {
            let u = a.upperPts[k], l = a.lowerPts[k]
            guard u.y.isFinite && l.y.isFinite else { continue }
            let pyU = max(plotRect.top, min(plotRect.bottom, mapY(u.y)))
            let pyL = max(plotRect.top, min(plotRect.bottom, mapY(l.y)))
            if abs(pyL - pyU) > 14 {
                let midY = (pyU + pyL) / 2
                if pyU < highestMid {
                    highestMid = pyU
                    targetX = mapX(u.x)
                    targetY = min(plotRect.bottom - 6, max(plotRect.top + 6, pyU + min(18, abs(pyL - pyU) * 0.35)))
                    _ = midY
                }
            }
        }

        func leaderClear(from ax: Double, _ ay: Double, to r: PlotAxes.Rect) -> Bool {
            let ex = max(r.left, min(r.right, ax))
            let ey = max(r.top, min(r.bottom, ay))
            let len = ((ex - ax) * (ex - ax) + (ey - ay) * (ey - ay)).squareRoot()
            let trim = min(1.5, len * 0.2)
            let ux = len > 0.01 ? (ex - ax) / len : 0
            let uy = len > 0.01 ? (ey - ay) / len : 0
            let tx = ex - ux * trim, ty = ey - uy * trim
            for pr in placedRects {
                if PlotAxes.segmentIntersectsRect(x0: ax, y0: ay, x1: tx, y1: ty, rect: pr, pad: 1) { return false }
            }
            return true
        }

        // Try above the plot first (aligned with the target peak), then right edge.
        var bestOut: (rect: PlotAxes.Rect, end: (x: Double, y: Double), score: Double)?
        let aboveY = plotRect.top - 10 - a.height / 2
        for xShift in [0.0, -30.0, 30.0, -60.0, 60.0, -90.0, 90.0] {
            let cx = max(plotRect.left + a.width / 2 + 4, min(plotRect.right - a.width / 2 - 4, targetX + xShift))
            let r = PlotAxes.Rect(x: cx - a.width / 2, y: aboveY - a.height / 2, w: a.width, h: a.height)
            guard !placedRects.contains(where: { $0.intersects(r, pad: 3) }) else { continue }
            guard leaderClear(from: targetX, targetY, to: r) else { continue }
            let end = (max(r.left, min(r.right, targetX)), r.bottom)
            let score = abs(xShift) + abs(end.1 - targetY) * 0.2
            if bestOut == nil || score < bestOut!.score {
                bestOut = (r, end, score)
            }
        }
        if let hit = bestOut {
            return (hit.rect, targetX, targetY, hit.end)
        }

        let rx = plotRect.right + 10
        var ry = max(plotRect.top, min(plotRect.bottom - a.height, targetY - a.height / 2))
        while ry <= plotRect.bottom + 80 {
            let r = PlotAxes.Rect(x: rx, y: ry, w: a.width, h: a.height)
            if !placedRects.contains(where: { $0.intersects(r, pad: 3) }) && leaderClear(from: targetX, targetY, to: r) {
                return (r, targetX, targetY, (r.left, max(r.top, min(r.bottom, targetY))))
            }
            ry += 18
        }
        let fallbackR = PlotAxes.Rect(x: rx, y: plotRect.top, w: a.width, h: a.height)
        return (fallbackR, targetX, targetY, (fallbackR.left, fallbackR.top + a.height / 2))
    }
}
