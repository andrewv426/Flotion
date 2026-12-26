import Foundation

/// A quadrant chart: a square split down both middles with labeled points in 0..1.
///
///     plot quadrant
///     x: Not urgent .. Urgent
///     y: Not important .. Important
///     exam: Exam tomorrow = 0.8, 0.85
///     mark exam: accent
public let plotQuadrantForm = FlowForm(
    name: "plot quadrant",
    use: "plot 1 to 40 labeled items on two 0..1 axes divided into four quadrants",
    example: "plot quadrant; x: Low .. High; y: Low .. High; a: Item = 0.8, 0.7",
    guide: """
        plot quadrant
        x: Low Label .. High Label  optional names at the left and right ends of the x axis
        y: Low Label .. High Label  optional names at the bottom and top ends of the y axis
        id: Label = x, y            1 to 40 points with both coordinates in 0..1
        mark id: accent|good|warn|bad|muted|none
        focus id, ...               dim all other points for this step
        tag id: status              short note under the point's label
        step "Title": caption       steps support set, hide, show, focus, tag, mark and new points

        Example:
        plot quadrant
        x: Not urgent .. Urgent
        y: Not important .. Important
        exam: Exam tomorrow = 0.8, 0.85
        start: Start the project = 0.22, 0.75
        email: Most email = 0.75, 0.3
        tidy: Tidy folders = 0.2, 0.2
        mark exam: accent
        """,
    scene: { body in
        PlotQuadrant.build(body)
    },
    summary: { scene in
        ["points": scene.marks.filter { $0.role == .dot }.count]
    }
)

private enum PlotQuadrant {
    static let maxPoints = 40
    static let side = 260.0
    static let dotRadius = 4.0
    static let margin = 16.0
    static let quarterPad = 3.5

    static func build(_ body: FlowBody) -> (scene: FlowScene?, issues: [FlowIssue]) {
        var headerIssues: [FlowIssue] = []
        if !body.args.isEmpty {
            headerIssues.append(FlowIssue(line: body.headerLine, message: "`plot quadrant` takes no extra words after the header, got `\(body.args)`"))
        }

        var xEnds: (low: String, high: String)?
        var yEnds: (low: String, high: String)?
        var xLine: Int?
        var yLine: Int?

        let doc = FlowItems.parse(
            body,
            maxItems: maxPoints,
            allowNumbers: true,
            allowGroups: false,
            readLine: { line, step, doc in
                let word = FlowSyntax.leadingWord(line.text)
                let rest = word.isEmpty ? line.text : line.text.dropFirst(word.count).trimmingCharacters(in: .whitespaces)
                guard (word == "x" || word == "y"), rest.hasPrefix(":") else { return false }
                if step >= 0 {
                    doc.fail(line.number, "write `\(word):` before the first step")
                    return true
                }
                if word == "x", let earlier = xLine {
                    doc.fail(line.number, "`x:` is already declared on line \(earlier)")
                    return true
                }
                if word == "y", let earlier = yLine {
                    doc.fail(line.number, "`y:` is already declared on line \(earlier)")
                    return true
                }
                let raw = rest.dropFirst().trimmingCharacters(in: .whitespaces)
                guard let split = raw.range(of: "..") else {
                    doc.fail(line.number, "write `\(word): Low Label .. High Label`")
                    return true
                }
                let low = FlowSyntax.unquote(String(raw[..<split.lowerBound]))
                let high = FlowSyntax.unquote(String(raw[split.upperBound...]))
                if low.isEmpty || high.isEmpty {
                    doc.fail(line.number, "give both end labels: `\(word): Low .. High`")
                    return true
                }
                if word == "x" { xEnds = (low, high); xLine = line.number }
                else { yEnds = (low, high); yLine = line.number }
                return true
            },
            validateNumbers: { id, nums, line, _ in
                var issues: [FlowIssue] = []
                if nums.count != 2 {
                    return [FlowIssue(line: line, message: "point `\(id)` takes two numbers `x, y` in 0..1, got \(nums.count)")]
                }
                for v in nums where v < 0 || v > 1 {
                    issues.append(FlowIssue(line: line, message: "coordinate \(FlowSyntax.formatNumber(v)) in `\(id)` must be between 0 and 1"))
                }
                return issues
            },
            finish: { doc in
                if doc.items.isEmpty {
                    let line = body.headerLine > 0 ? body.headerLine : 1
                    doc.failWhenOtherwiseClean(line, "`plot quadrant` needs 1 to \(maxPoints) points, write `id: Label = 0.8, 0.7`")
                }
                for item in doc.items {
                    if item.numbers.count != 2 {
                        doc.fail(item.line, "point `\(item.id)` takes two numbers `x, y` in 0..1")
                    } else {
                        for v in item.numbers where v < 0 || v > 1 {
                            doc.fail(item.line, "coordinate \(FlowSyntax.formatNumber(v)) in `\(item.id)` must be between 0 and 1")
                        }
                    }
                }
            }
        )

        let allIssues = headerIssues + doc.issues
        guard allIssues.isEmpty else { return (nil, allIssues) }
        return (layout(doc, xEnds: xEnds, yEnds: yEnds), [])
    }

    private static func layout(_ doc: FlowItemDoc, xEnds: (low: String, high: String)?, yEnds: (low: String, high: String)?) -> FlowScene {
        let count = doc.items.count
        let states = doc.states()

        let leftYLabelW = max(yEnds.map { FlowText.width($0.low, size: 12, medium: false) } ?? 0,
                              yEnds.map { FlowText.width($0.high, size: 12, medium: false) } ?? 0)
        let leftPad = yEnds != nil ? max(leftYLabelW + 14, 30) : 16.0
        let topPad = 16.0
        let box = PlotAxes.Rect(x: leftPad, y: topPad, w: side, h: side)
        let midX = box.left + box.w / 2
        let midY = box.top + box.h / 2

        func mapX(_ x: Double) -> Double { box.left + x * box.w }
        func mapY(_ y: Double) -> Double { box.bottom - y * box.h }

        var marks: [FlowScene.Mark] = []
        var staticStates: [FlowScene.MarkState] = []
        var minX = box.left, maxX = box.right, minY = box.top, maxY = box.bottom

        // Outer square frame and midlines.
        marks.append(.init(role: .frame, layer: .back))
        staticStates.append(.init(on: true, d: PlotAxes.rectPath(x: box.x, y: box.y, w: box.w, h: box.h), active: false))
        marks.append(.init(role: .grid, layer: .back))
        staticStates.append(.init(on: true, d: "M\(FlowScene.n(midX)),\(FlowScene.n(box.top))L\(FlowScene.n(midX)),\(FlowScene.n(box.bottom))", active: false))
        marks.append(.init(role: .grid, layer: .back))
        staticStates.append(.init(on: true, d: "M\(FlowScene.n(box.left)),\(FlowScene.n(midY))L\(FlowScene.n(box.right)),\(FlowScene.n(midY))", active: false))

        var axisRects: [PlotAxes.Rect] = []
        if let xe = xEnds {
            let yPos = box.bottom + 15
            marks.append(.init(role: .note, layer: .front, x: box.left, y: yPos, anchor: "start"))
            staticStates.append(.init(on: true, text: xe.low, x: box.left, y: yPos, active: false))
            marks.append(.init(role: .note, layer: .front, x: box.right, y: yPos, anchor: "end"))
            staticStates.append(.init(on: true, text: xe.high, x: box.right, y: yPos, active: false))
            let lw = FlowText.width(xe.low, size: 12, medium: false)
            let hw = FlowText.width(xe.high, size: 12, medium: false)
            axisRects.append(.init(x: box.left, y: yPos - 8, w: lw, h: 16))
            axisRects.append(.init(x: box.right - hw, y: yPos - 8, w: hw, h: 16))
            maxY = max(maxY, yPos + 9)
        }
        if let ye = yEnds {
            let xPos = box.left - 8
            marks.append(.init(role: .note, layer: .front, x: xPos, y: box.top + 8, anchor: "end"))
            staticStates.append(.init(on: true, text: ye.high, x: xPos, y: box.top + 8, active: false))
            marks.append(.init(role: .note, layer: .front, x: xPos, y: box.bottom - 8, anchor: "end"))
            staticStates.append(.init(on: true, text: ye.low, x: xPos, y: box.bottom - 8, active: false))
            let hw = FlowText.width(ye.high, size: 12, medium: false)
            let lw = FlowText.width(ye.low, size: 12, medium: false)
            axisRects.append(.init(x: xPos - hw, y: box.top, w: hw, h: 16))
            axisRects.append(.init(x: xPos - lw, y: box.bottom - 16, w: lw, h: 16))
            minX = min(minX, xPos - max(hw, lw))
        }

        // Dynamic slots per point: leader, dot, title, tag.
        let leaderStart = marks.count
        for _ in 0..<count { marks.append(.init(role: .leader, layer: .front)) }
        let dotStart = marks.count
        for _ in 0..<count { marks.append(.init(role: .dot, layer: .front)) }
        let titleStart = marks.count
        for _ in 0..<count { marks.append(.init(role: .title, layer: .front, anchor: "middle")) }
        let tagStart = marks.count
        for _ in 0..<count { marks.append(.init(role: .note, layer: .front, anchor: "middle")) }

        var stepMarks: [[FlowScene.MarkState]] = []
        let lineHRect = PlotAxes.Rect(x: box.left, y: midY - 1.5, w: box.w, h: 3)
        let lineVRect = PlotAxes.Rect(x: midX - 1.5, y: box.top, w: 3, h: box.h)

        for state in states {
            var leaders = Array(repeating: FlowScene.MarkState(on: false), count: count)
            var dots = Array(repeating: FlowScene.MarkState(on: false), count: count)
            var titles = Array(repeating: FlowScene.MarkState(on: false), count: count)
            var tags = Array(repeating: FlowScene.MarkState(on: false), count: count)

            var dotCoords: [(x: Double, y: Double, visible: Bool)] = []
            var placed = axisRects
            var placedLeaders: [(x0: Double, y0: Double, x1: Double, y1: Double)] = []

            for i in 0..<count {
                let item = state.items[i]
                let px = mapX(item.numbers.first ?? 0.5)
                let py = mapY(item.numbers.count >= 2 ? item.numbers[1] : 0.5)
                dotCoords.append((px, py, item.visible))
                if item.visible {
                    dots[i] = .init(on: true, dim: item.dim, d: PlotAxes.circlePath(cx: px, cy: py, r: dotRadius), tone: item.tone?.rawValue, active: item.active)
                }
            }

            let dotRects = dotCoords.map { d in
                PlotAxes.Rect(x: d.x - dotRadius - 2, y: d.y - dotRadius - 2, w: (dotRadius + 2) * 2, h: (dotRadius + 2) * 2)
            }
            let itemWidths: [Double] = state.items.map { item in
                max(FlowText.width(item.label, size: 14, medium: true),
                    item.tag.isEmpty ? 0 : FlowText.width(item.tag, size: 12, medium: false))
            }
            let itemHeights: [Double] = state.items.map { $0.tag.isEmpty ? 16.0 : 30.0 }

            // Try multiple deterministic orderings if a single greedy pass causes any leader crossing.
            let visibleIndices = (0..<count).filter { state.items[$0].visible }
            func constraintKey(_ i: Int) -> (Double, Int) {
                let p = dotCoords[i]
                var minNN = Double.greatestFiniteMagnitude
                for j in visibleIndices where j != i {
                    let q = dotCoords[j]
                    let d = ((p.x - q.x) * (p.x - q.x) + (p.y - q.y) * (p.y - q.y)).squareRoot()
                    if d < minNN { minNN = d }
                }
                let qEdge = min(abs(p.x - midX), abs(p.y - midY), p.x - box.left, box.right - p.x, p.y - box.top, box.bottom - p.y)
                return (min(minNN, qEdge * 1.4), i)
            }
            let radialOrder = visibleIndices.sorted { a, b in
                let pa = dotCoords[a], pb = dotCoords[b]
                let aa = atan2(pa.y - midY, pa.x - midX), ab = atan2(pb.y - midY, pb.x - midX)
                return aa != ab ? aa < ab : a < b
            }
            let orders: [(order: [Int], allowTier2: Bool)] = [
                (visibleIndices.sorted { let ka = constraintKey($0), kb = constraintKey($1); return ka.0 != kb.0 ? ka.0 < kb.0 : ka.1 < kb.1 }, true),
                (radialOrder, true),
                (radialOrder, false),
            ]

            struct PlacementResult {
                var rects: [Int: PlotAxes.Rect]
                var ends: [Int: (x: Double, y: Double)]
                var crossings: Int
            }
            var bestAttempt: PlacementResult?

            for (order, allowTier2) in orders {
                var attemptPlaced = axisRects
                var attemptLeaders: [(x0: Double, y0: Double, x1: Double, y1: Double)] = []
                var attemptRects: [Int: PlotAxes.Rect] = [:]
                var attemptEnds: [Int: (x: Double, y: Double)] = [:]
                var crossings = 0

                for i in order {
                    let px = dotCoords[i].x, py = dotCoords[i].y
                    let widest = itemWidths[i]
                    let totalH = itemHeights[i]
                    let inRight = px >= midX
                    let inTop = py <= midY
                    let quarter = PlotAxes.Rect(
                        x: (inRight ? midX : box.left) + quarterPad,
                        y: (inTop ? box.top : midY) + quarterPad,
                        w: box.w / 2 - quarterPad * 2,
                        h: box.h / 2 - quarterPad * 2
                    )
                    let chosen = chooseLabelRect(
                        dotIdx: i, dotX: px, dotY: py, width: widest, height: totalH,
                        box: box, quarter: quarter, inRight: inRight, inTop: inTop,
                        allowTier2: allowTier2,
                        dotCoords: dotCoords, dotRects: dotRects,
                        placed: attemptPlaced, placedLeaders: attemptLeaders
                    )
                    if let end = chosen.leaderEnd {
                        crossings += leaderCrossesCount(px: px, py: py, ex: end.x, ey: end.y,
                                                        dotIdx: i, dotCoords: dotCoords,
                                                        placed: attemptPlaced, placedLeaders: attemptLeaders)
                        attemptLeaders.append((px, py, end.x, end.y))
                        attemptEnds[i] = end
                    }
                    attemptPlaced.append(chosen.rect)
                    attemptRects[i] = chosen.rect
                }

                if bestAttempt == nil || crossings < bestAttempt!.crossings {
                    bestAttempt = PlacementResult(rects: attemptRects, ends: attemptEnds, crossings: crossings)
                    if crossings == 0 { break }
                }
            }

            if let final = bestAttempt {
                for i in visibleIndices {
                    let item = state.items[i]
                    guard let rect = final.rects[i] else { continue }
                    let px = dotCoords[i].x, py = dotCoords[i].y
                    let tone = item.tone?.rawValue
                    let widest = itemWidths[i]
                    let tx = rect.left + widest / 2
                    let ty = rect.top + 8
                    titles[i] = .init(on: true, dim: item.dim, text: item.label, x: tx, y: ty, tone: tone, active: item.active)
                    if !item.tag.isEmpty {
                        tags[i] = .init(on: true, dim: item.dim, text: item.tag, x: tx, y: ty + 14, tone: tone, active: item.active)
                    }
                    if let end = final.ends[i] {
                        placedLeaders.append((px, py, end.x, end.y))
                        leaders[i] = .init(on: true, dim: item.dim,
                                           d: "M\(FlowScene.n(px)),\(FlowScene.n(py))L\(FlowScene.n(end.x)),\(FlowScene.n(end.y))",
                                           tone: tone, active: item.active)
                    }
                    placed.append(rect)
                    minX = min(minX, rect.left)
                    maxX = max(maxX, rect.right)
                    minY = min(minY, rect.top)
                    maxY = max(maxY, rect.bottom)
                }
            }

            stepMarks.append(staticStates + leaders + dots + titles + tags)
        }

        _ = leaderStart; _ = dotStart; _ = titleStart; _ = tagStart; _ = lineHRect; _ = lineVRect
        let bx = (minX - margin).rounded(.down)
        let by = (minY - margin).rounded(.down)
        let bw = ((maxX + margin) - bx).rounded(.up)
        let bh = ((maxY + margin) - by).rounded(.up)

        let sceneSteps = stepMarks.enumerated().map { i, ms in
            FlowScene.Step(
                title: i < doc.steps.count ? doc.steps[i].title : "",
                caption: i < doc.steps.count ? doc.steps[i].caption : "",
                marks: ms
            )
        }
        let titleWidth = doc.steps.map { FlowText.width($0.title, size: 12, medium: true) }.max() ?? 0
        return FlowScene(x: bx, y: by, w: bw, h: bh, stepped: !doc.steps.isEmpty, titleWidth: titleWidth, marks: marks, steps: sceneSteps)
    }

    private static func leaderEndpoint(from px: Double, _ py: Double, to rect: PlotAxes.Rect) -> (x: Double, y: Double) {
        let cx = max(rect.left, min(rect.right, px))
        let cy = max(rect.top, min(rect.bottom, py))
        return (cx, cy)
    }

    private static func rectHitsLeader(
        _ rect: PlotAxes.Rect,
        leaders: [(x0: Double, y0: Double, x1: Double, y1: Double)],
        pad: Double = 2
    ) -> Bool {
        leaders.contains { PlotAxes.segmentIntersectsRect(x0: $0.x0, y0: $0.y0, x1: $0.x1, y1: $0.y1, rect: rect, pad: pad) }
    }

    private static func leaderCrossesCount(
        px: Double, py: Double, ex: Double, ey: Double,
        dotIdx: Int,
        dotCoords: [(x: Double, y: Double, visible: Bool)],
        placed: [PlotAxes.Rect],
        placedLeaders: [(x0: Double, y0: Double, x1: Double, y1: Double)],
        limit: Int = Int.max
    ) -> Int {
        let len = ((ex - px) * (ex - px) + (ey - py) * (ey - py)).squareRoot()
        let trim = min(1.5, len * 0.2)
        let ux = len > 0.01 ? (ex - px) / len : 0
        let uy = len > 0.01 ? (ey - py) / len : 0
        let tx = ex - ux * trim, ty = ey - uy * trim

        var hits = 0
        for r in placed {
            if PlotAxes.segmentIntersectsRect(x0: px, y0: py, x1: tx, y1: ty, rect: r, pad: 1) {
                hits += 1
                if hits > limit { return hits }
            }
        }
        let segMinX = min(px, ex) - dotRadius - 2, segMaxX = max(px, ex) + dotRadius + 2
        let segMinY = min(py, ey) - dotRadius - 2, segMaxY = max(py, ey) + dotRadius + 2
        for (j, d) in dotCoords.enumerated() where j != dotIdx && d.visible {
            if d.x < segMinX || d.x > segMaxX || d.y < segMinY || d.y > segMaxY { continue }
            let startDist = ((d.x - px) * (d.x - px) + (d.y - py) * (d.y - py)).squareRoot()
            if startDist < dotRadius + 1.5 { continue }
            if PlotAxes.segmentDistanceToPoint(x0: px, y0: py, x1: ex, y1: ey, px: d.x, py: d.y) < dotRadius + 1.8 {
                hits += 1
                if hits > limit { return hits }
            }
        }
        for l in placedLeaders {
            if PlotAxes.segmentIntersectsSegment(ax: px, ay: py, bx: ex, by: ey,
                                                 cx: l.x0, cy: l.y0, dx: l.x1, dy: l.y1, clearance: 1.5) {
                hits += 1
                if hits > limit { return hits }
            }
        }
        return hits
    }

    private static func rectClear(
        _ rect: PlotAxes.Rect,
        dotCoords: [(x: Double, y: Double, visible: Bool)],
        dotRects: [PlotAxes.Rect],
        placed: [PlotAxes.Rect],
        placedLeaders: [(x0: Double, y0: Double, x1: Double, y1: Double)]
    ) -> Bool {
        if placed.contains(where: { $0.intersects(rect, pad: 2) }) { return false }
        for (j, d) in dotCoords.enumerated() where d.visible {
            if dotRects[j].intersects(rect, pad: 1) { return false }
        }
        if rectHitsLeader(rect, leaders: placedLeaders, pad: 2) { return false }
        return true
    }

    private static func chooseLabelRect(
        dotIdx: Int,
        dotX: Double, dotY: Double, width: Double, height: Double,
        box: PlotAxes.Rect,
        quarter: PlotAxes.Rect,
        inRight: Bool, inTop: Bool,
        allowTier2: Bool,
        dotCoords: [(x: Double, y: Double, visible: Bool)],
        dotRects: [PlotAxes.Rect],
        placed: [PlotAxes.Rect],
        placedLeaders: [(x0: Double, y0: Double, x1: Double, y1: Double)]
    ) -> (rect: PlotAxes.Rect, leaderEnd: (x: Double, y: Double)?) {
        func insideQuarter(_ r: PlotAxes.Rect) -> Bool {
            r.left >= quarter.left && r.right <= quarter.right && r.top >= quarter.top && r.bottom <= quarter.bottom
        }
        func clampToQuarter(_ r: PlotAxes.Rect) -> PlotAxes.Rect {
            let maxX = max(quarter.left, quarter.right - width)
            let maxY = max(quarter.top, quarter.bottom - height)
            return .init(x: max(quarter.left, min(maxX, r.x)), y: max(quarter.top, min(maxY, r.y)), w: width, h: height)
        }
        func distSq(_ r: PlotAxes.Rect) -> Double {
            let end = leaderEndpoint(from: dotX, dotY, to: r)
            let dx = end.x - dotX, dy = end.y - dotY
            return dx * dx + dy * dy
        }

        // Tier 1: strictly inside own quarter, close enough to need no leader.
        let canFitInQuarter = width <= quarter.w && height <= quarter.h
        if canFitInQuarter && allowTier2 {
            var bestTier1: (rect: PlotAxes.Rect, score: Double)?
            for radius in [7.0, 10.0, 13.0] {
                let raw: [PlotAxes.Rect] = [
                    .init(x: dotX - width / 2, y: dotY + radius, w: width, h: height),
                    .init(x: dotX - width / 2, y: dotY - radius - height, w: width, h: height),
                    .init(x: dotX + radius, y: dotY - height / 2, w: width, h: height),
                    .init(x: dotX - radius - width, y: dotY - height / 2, w: width, h: height),
                    .init(x: dotX + radius * 0.7, y: dotY + radius * 0.7, w: width, h: height),
                    .init(x: dotX - radius * 0.7 - width, y: dotY + radius * 0.7, w: width, h: height),
                    .init(x: dotX + radius * 0.7, y: dotY - radius * 0.7 - height, w: width, h: height),
                    .init(x: dotX - radius * 0.7 - width, y: dotY - radius * 0.7 - height, w: width, h: height),
                ]
                for candidate in raw {
                    let r = insideQuarter(candidate) ? candidate : clampToQuarter(candidate)
                    let d = distSq(r).squareRoot()
                    if d > 16.5 { continue }
                    guard rectClear(r, dotCoords: dotCoords, dotRects: dotRects, placed: placed, placedLeaders: placedLeaders) else { continue }
                    let s = d + (r == candidate ? 0 : 1.0)
                    if bestTier1 == nil || s < bestTier1!.score {
                        bestTier1 = (r, s)
                    }
                }
            }
            if let hit = bestTier1 { return (hit.rect, nil) }

            // Tier 2: strictly inside own quarter, with a clean non-crossing leader.
            var bestTier2: (rect: PlotAxes.Rect, end: (x: Double, y: Double), score: Double)?
            let maxX = quarter.right - width
            let maxY = quarter.bottom - height
            var y = quarter.top
            while y <= maxY + 0.01 {
                var x = quarter.left
                while x <= maxX + 0.01 {
                    let r = PlotAxes.Rect(x: min(maxX, x), y: min(maxY, y), w: width, h: height)
                    let end = leaderEndpoint(from: dotX, dotY, to: r)
                    let d = ((end.x - dotX) * (end.x - dotX) + (end.y - dotY) * (end.y - dotY)).squareRoot()
                    let dxOut = inRight ? (r.left + width / 2 - dotX) : (dotX - (r.left + width / 2))
                    let dyOut = inTop ? (dotY - (r.top + height / 2)) : (r.top + height / 2 - dotY)
                    let s = d - (dxOut + dyOut) * 0.08
                    if (bestTier2 == nil || s < bestTier2!.score)
                        && rectClear(r, dotCoords: dotCoords, dotRects: dotRects, placed: placed, placedLeaders: placedLeaders)
                        && leaderCrossesCount(px: dotX, py: dotY, ex: end.x, ey: end.y,
                                              dotIdx: dotIdx, dotCoords: dotCoords,
                                              placed: placed, placedLeaders: placedLeaders, limit: 0) == 0 {
                        bestTier2 = (r, end, s)
                    }
                    x += 12
                }
                y += 10
            }
            if let hit = bestTier2 {
                let d = ((hit.end.x - dotX) * (hit.end.x - dotX) + (hit.end.y - dotY) * (hit.end.y - dotY)).squareRoot()
                return (hit.rect, d <= 16.5 ? nil : hit.end)
            }
        }

        // Tier 3: strictly outside the quadrant square with a clean non-crossing leader.
        var bestClean: (rect: PlotAxes.Rect, end: (x: Double, y: Double), score: Double)?
        var bestFallback: (rect: PlotAxes.Rect, end: (x: Double, y: Double), score: Double)?

        let preferredEdges: [Int] = {
            // 0 = left, 1 = right, 2 = top, 3 = bottom
            let hEdge = inRight ? 1 : 0
            let vEdge = inTop ? 2 : 3
            return [hEdge, vEdge, 1 - hEdge, 5 - vEdge]
        }()

        func considerOutside(_ r: PlotAxes.Rect, edgeRank: Int) {
            guard !r.intersects(box, pad: 4) else { return }
            let end = leaderEndpoint(from: dotX, dotY, to: r)
            let d = ((end.x - dotX) * (end.x - dotX) + (end.y - dotY) * (end.y - dotY)).squareRoot()
            let score = d + Double(edgeRank) * 8.0
            if let bc = bestClean, score >= bc.score { return }
            guard rectClear(r, dotCoords: dotCoords, dotRects: dotRects, placed: placed, placedLeaders: placedLeaders) else { return }
            let hitLimit = bestClean != nil ? 0 : (bestFallback.map { Int($0.score / 10_000.0) } ?? Int.max)
            let hits = leaderCrossesCount(px: dotX, py: dotY, ex: end.x, ey: end.y,
                                          dotIdx: dotIdx, dotCoords: dotCoords,
                                          placed: placed, placedLeaders: placedLeaders, limit: hitLimit)
            if hits == 0 {
                bestClean = (r, end, score)
            } else if bestClean == nil {
                let pen = Double(hits) * 10_000.0 + score
                if bestFallback == nil || pen < bestFallback!.score {
                    bestFallback = (r, end, pen)
                }
            }
        }

        for (rank, edge) in preferredEdges.enumerated() {
            let distToEdge: Double
            switch edge {
            case 0: distToEdge = dotX - box.left
            case 1: distToEdge = box.right - dotX
            case 2: distToEdge = dotY - box.top
            default: distToEdge = box.bottom - dotY
            }
            for offset in [12.0, 30.0, 52.0, 80.0, 114.0, 152.0] {
                let railLowerBound = distToEdge + offset + Double(rank) * 8.0
                if let bc = bestClean, railLowerBound >= bc.score { break }
                switch edge {
                case 0: // left of square
                    let x = box.left - offset - width
                    let baseY = dotY - height / 2
                    for step in 0...10 {
                        let d = Double(step) * 20.0
                        if let bc = bestClean, (railLowerBound * railLowerBound + max(0, d - height) * max(0, d - height)).squareRoot() >= bc.score { break }
                        if baseY - d >= box.top - 50 { considerOutside(.init(x: x, y: baseY - d, w: width, h: height), edgeRank: rank) }
                        if step > 0 && baseY + d <= box.bottom + 50 { considerOutside(.init(x: x, y: baseY + d, w: width, h: height), edgeRank: rank) }
                    }
                case 1: // right of square
                    let x = box.right + offset
                    let baseY = dotY - height / 2
                    for step in 0...10 {
                        let d = Double(step) * 20.0
                        if let bc = bestClean, (railLowerBound * railLowerBound + max(0, d - height) * max(0, d - height)).squareRoot() >= bc.score { break }
                        if baseY - d >= box.top - 50 { considerOutside(.init(x: x, y: baseY - d, w: width, h: height), edgeRank: rank) }
                        if step > 0 && baseY + d <= box.bottom + 50 { considerOutside(.init(x: x, y: baseY + d, w: width, h: height), edgeRank: rank) }
                    }
                case 2: // above square
                    let y = box.top - offset - height
                    let baseX = dotX - width / 2
                    for step in 0...10 {
                        let d = Double(step) * 22.0
                        if let bc = bestClean, (railLowerBound * railLowerBound + max(0, d - width) * max(0, d - width)).squareRoot() >= bc.score { break }
                        if baseX - d >= box.left - 50 { considerOutside(.init(x: baseX - d, y: y, w: width, h: height), edgeRank: rank) }
                        if step > 0 && baseX + d <= box.right + 50 { considerOutside(.init(x: baseX + d, y: y, w: width, h: height), edgeRank: rank) }
                    }
                default: // below square
                    let y = box.bottom + offset
                    let baseX = dotX - width / 2
                    for step in 0...10 {
                        let d = Double(step) * 22.0
                        if let bc = bestClean, (railLowerBound * railLowerBound + max(0, d - width) * max(0, d - width)).squareRoot() >= bc.score { break }
                        if baseX - d >= box.left - 50 { considerOutside(.init(x: baseX - d, y: y, w: width, h: height), edgeRank: rank) }
                        if step > 0 && baseX + d <= box.right + 50 { considerOutside(.init(x: baseX + d, y: y, w: width, h: height), edgeRank: rank) }
                    }
                }
                if bestClean != nil && offset >= 30.0 { break }
            }
        }

        if bestClean == nil && bestFallback != nil && placed.count <= 28 {
            // Try one more pass over further outer rails with finer spacing before accepting a crossing.
            for (rank, edge) in preferredEdges.enumerated() {
                for offset in [180.0, 210.0, 240.0] {
                    switch edge {
                    case 0:
                        let x = box.left - offset - width
                        var y = box.top - 80
                        while y <= box.bottom + 80 { considerOutside(.init(x: x, y: y, w: width, h: height), edgeRank: rank); y += 16 }
                    case 1:
                        let x = box.right + offset
                        var y = box.top - 80
                        while y <= box.bottom + 80 { considerOutside(.init(x: x, y: y, w: width, h: height), edgeRank: rank); y += 16 }
                    case 2:
                        let y = box.top - offset - height
                        var x = box.left - 80
                        while x <= box.right + 80 { considerOutside(.init(x: x, y: y, w: width, h: height), edgeRank: rank); x += 18 }
                    default:
                        let y = box.bottom + offset
                        var x = box.left - 80
                        while x <= box.right + 80 { considerOutside(.init(x: x, y: y, w: width, h: height), edgeRank: rank); x += 18 }
                    }
                    if bestClean != nil { break }
                }
                if bestClean != nil { break }
            }
        }
        if let hit = bestClean { return (hit.rect, hit.end) }
        if let hit = bestFallback { return (hit.rect, hit.end) }

        // Guaranteed non-overlapping slot far right if all local bands are completely full.
        let farX = box.right + 120
        let farY = (placed.map(\.bottom).max() ?? box.top) + 12
        let r = PlotAxes.Rect(x: farX, y: farY, w: width, h: height)
        return (r, leaderEndpoint(from: dotX, dotY, to: r))
    }
}
