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
    static let side = 240.0
    static let dotRadius = 4.0
    static let margin = 16.0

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
                    doc.fail(line, "`plot quadrant` needs 1 to \(maxPoints) points, write `id: Label = 0.8, 0.7`")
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

            var dotRects: [PlotAxes.Rect] = []
            var placed = axisRects
            var coords: [(x: Double, y: Double)] = []
            for i in 0..<count {
                let item = state.items[i]
                let px = mapX(item.numbers.first ?? 0.5)
                let py = mapY(item.numbers.count >= 2 ? item.numbers[1] : 0.5)
                coords.append((px, py))
                if item.visible {
                    dotRects.append(.init(x: px - dotRadius - 2, y: py - dotRadius - 2, w: (dotRadius + 2) * 2, h: (dotRadius + 2) * 2))
                }
            }

            // Place points near edges/corners last? Place in deterministic order, trying 8 positions then outward rings.
            for i in 0..<count {
                let item = state.items[i]
                guard item.visible else { continue }
                let px = coords[i].x, py = coords[i].y
                let tone = item.tone?.rawValue
                dots[i] = .init(on: true, dim: item.dim, d: PlotAxes.circlePath(cx: px, cy: py, r: dotRadius), tone: tone, active: item.active)

                let lw = FlowText.width(item.label, size: 14, medium: true)
                let tw = item.tag.isEmpty ? 0 : FlowText.width(item.tag, size: 12, medium: false)
                let widest = max(lw, tw)
                let totalH = item.tag.isEmpty ? 16.0 : 30.0

                let chosen = chooseLabelRect(
                    dotX: px, dotY: py, width: widest, height: totalH,
                    box: box, midLineH: lineHRect, midLineV: lineVRect,
                    dots: dotRects, placed: placed
                )
                placed.append(chosen.rect)

                let tx = chosen.rect.left + widest / 2
                let ty = chosen.rect.top + 8
                titles[i] = .init(on: true, dim: item.dim, text: item.label, x: tx, y: ty, tone: tone, active: item.active)
                if !item.tag.isEmpty {
                    tags[i] = .init(on: true, dim: item.dim, text: item.tag, x: tx, y: ty + 14, tone: tone, active: item.active)
                }
                if chosen.needsLeader {
                    let cx = max(chosen.rect.left, min(chosen.rect.right, px))
                    let cy = max(chosen.rect.top, min(chosen.rect.bottom, py))
                    leaders[i] = .init(on: true, dim: item.dim,
                                       d: "M\(FlowScene.n(px)),\(FlowScene.n(py))L\(FlowScene.n(cx)),\(FlowScene.n(cy))",
                                       tone: tone, active: item.active)
                }
                minX = min(minX, chosen.rect.left)
                maxX = max(maxX, chosen.rect.right)
                minY = min(minY, chosen.rect.top)
                maxY = max(maxY, chosen.rect.bottom)
            }

            stepMarks.append(staticStates + leaders + dots + titles + tags)
        }

        _ = leaderStart; _ = dotStart; _ = titleStart; _ = tagStart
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

    private static func chooseLabelRect(
        dotX: Double, dotY: Double, width: Double, height: Double,
        box: PlotAxes.Rect, midLineH: PlotAxes.Rect, midLineV: PlotAxes.Rect,
        dots: [PlotAxes.Rect], placed: [PlotAxes.Rect]
    ) -> (rect: PlotAxes.Rect, needsLeader: Bool) {
        let gap = 7.0
        func clampedX(_ x: Double) -> Double {
            max(box.left + 6, min(box.right - width - 6, x))
        }
        func candidates(radius: Double) -> [(PlotAxes.Rect, Bool)] {
            [
                // Below and above, centered then gently clamped inside the box.
                (.init(x: dotX - width / 2, y: dotY + radius, w: width, h: height), radius > 12),
                (.init(x: dotX - width / 2, y: dotY - radius - height, w: width, h: height), radius > 12),
                (.init(x: clampedX(dotX - width / 2), y: dotY + radius, w: width, h: height), radius > 12),
                (.init(x: clampedX(dotX - width / 2), y: dotY - radius - height, w: width, h: height), radius > 12),
                // Right and left
                (.init(x: dotX + radius, y: dotY - height / 2, w: width, h: height), radius > 12),
                (.init(x: dotX - radius - width, y: dotY - height / 2, w: width, h: height), radius > 12),
                // Diagonals
                (.init(x: dotX + radius, y: dotY + radius * 0.6, w: width, h: height), radius > 12),
                (.init(x: dotX - radius - width, y: dotY + radius * 0.6, w: width, h: height), radius > 12),
                (.init(x: dotX + radius, y: dotY - radius * 0.6 - height, w: width, h: height), radius > 12),
                (.init(x: dotX - radius - width, y: dotY - radius * 0.6 - height, w: width, h: height), radius > 12),
            ]
        }

        func score(_ rect: PlotAxes.Rect) -> Double {
            var penalty = 0.0
            for r in placed where r.intersects(rect, pad: 2) { penalty += 1000 }
            for r in dots where r.intersects(rect, pad: 1) { penalty += 400 }
            if rect.intersects(midLineH, pad: 1) { penalty += 160 }
            if rect.intersects(midLineV, pad: 1) { penalty += 160 }
            // Strongly prefer keeping labels cleanly inside the square quadrant frame.
            if rect.left < box.left + 2 || rect.right > box.right - 2 { penalty += 220 }
            if rect.top < box.top + 2 || rect.bottom > box.bottom - 2 { penalty += 220 }
            // Extra penalty if label straddles an outer border line.
            if rect.left < box.left && rect.right > box.left { penalty += 260 }
            if rect.left < box.right && rect.right > box.right { penalty += 260 }
            if rect.top < box.top && rect.bottom > box.top { penalty += 260 }
            if rect.top < box.bottom && rect.bottom > box.bottom { penalty += 260 }
            return penalty
        }

        var bestRect = PlotAxes.Rect(x: dotX - width / 2, y: dotY + gap, w: width, h: height)
        var bestScore = Double.greatestFiniteMagnitude
        var bestLeader = false

        for radius in [gap, 18.0, 32.0, 48.0, 68.0] {
            for (rect, leader) in candidates(radius: radius) {
                let s = score(rect) + (leader ? radius * 0.3 : 0)
                if s < bestScore {
                    bestScore = s
                    bestRect = rect
                    bestLeader = leader
                    if s == 0 { return (rect, leader) }
                }
            }
        }
        return (bestRect, bestLeader)
    }
}
