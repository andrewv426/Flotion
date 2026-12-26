import Foundation

/// A radar chart: distance from the center shows a score on each axis.
///
///     plot radar 0..5
///     axes Speed, Memory, Battery, Screen, Ports
///     a: Laptop A = 4, 3, 5, 3, 2
///     b: Laptop B = 3, 5, 2, 4, 4
///     mark a: accent
public let plotRadarForm = FlowForm(
    name: "plot radar",
    use: "compare 1 to 4 series across 3 to 10 radial axes within a fixed range",
    example: "plot radar 0..5; axes Speed, Memory, Battery; a: Laptop A = 4, 3, 5",
    guide: """
        plot radar low..high        required numeric range (low < high)
        unit <text>                 optional unit shown on ring labels
        axes A, B, C, ...           required list of 3 to 10 axis names
        id: Label = v1, v2, ...     1 to 4 series; one value per axis, within low..high
        mark id: accent|good|warn|bad|muted|none
        focus id, ...               dim all other series for this step
        tag id: status              short note beside the series label
        step "Title": caption       steps support set, hide, show, focus, tag, mark and new series

        Example:
        plot radar 0..5
        axes Speed, Memory, Battery, Screen, Ports
        a: Laptop A = 4, 3, 5, 3, 2
        b: Laptop B = 3, 5, 2, 4, 4
        mark a: accent
        """,
    scene: { body in
        PlotRadar.build(body)
    },
    summary: { scene in
        ["series": scene.marks.filter { $0.role == .band }.count]
    }
)

private enum PlotRadar {
    static let minAxes = 3
    static let maxAxes = 10
    static let maxSeries = 4
    static let maxRings = 6
    static let radius = 84.0
    static let labelGap = 14.0
    static let margin = 16.0
    static let neutralShades = ["n1", "n2", "n3"]

    static func build(_ body: FlowBody) -> (scene: FlowScene?, issues: [FlowIssue]) {
        var headerIssues: [FlowIssue] = []
        let line = body.headerLine > 0 ? body.headerLine : 1
        let parsedRange = FlowSyntax.parseRange(body.args)
        var low = 0.0, high = 5.0
        if body.args.isEmpty {
            headerIssues.append(FlowIssue(line: line, message: "write a range after `plot radar`, such as `plot radar 0..5`"))
        } else if let err = parsedRange.error {
            headerIssues.append(FlowIssue(line: line, message: "radar range: \(err)"))
        } else if let r = parsedRange.range {
            if r.low >= r.high {
                headerIssues.append(FlowIssue(line: line, message: "radar range must increase (`low < high`), got `\(body.args)`"))
            } else {
                low = r.low; high = r.high
            }
        }

        var axes: [String] = []
        var axesLine: Int?
        let doc = FlowItems.parse(
            body,
            maxItems: maxSeries,
            allowNumbers: true,
            allowGroups: false,
            extraKeywords: ["axes"],
            readLine: { line, step, doc in
                let word = FlowSyntax.leadingWord(line.text)
                let rest = word.isEmpty ? line.text : line.text.dropFirst(word.count).trimmingCharacters(in: .whitespaces)
                guard word == "axes", !rest.hasPrefix(":"), !rest.hasPrefix("=") else { return false }
                if step >= 0 {
                    doc.fail(line.number, "write `axes` before the first step")
                    return true
                }
                if let earlier = axesLine {
                    doc.fail(line.number, "`axes` is already declared on line \(earlier)")
                    return true
                }
                axesLine = line.number
                let parsed = FlowSyntax.parseList(rest).map(FlowSyntax.unquote)
                if parsed.count < minAxes || parsed.count > maxAxes {
                    doc.fail(line.number, "`plot radar` needs \(minAxes) to \(maxAxes) axes, got \(parsed.count)")
                } else {
                    axes = parsed
                }
                return true
            },
            validateNumbers: { id, nums, line, _ in
                var issues: [FlowIssue] = []
                if !axes.isEmpty && nums.count != axes.count {
                    issues.append(FlowIssue(line: line, message: "`\(id)` takes \(axes.count) values (one per axis), got \(nums.count)"))
                }
                if headerIssues.isEmpty {
                    for v in nums where v < low || v > high {
                        issues.append(FlowIssue(line: line, message: "value \(FlowSyntax.formatNumber(v)) in `\(id)` is outside the range \(FlowSyntax.formatNumber(low))..\(FlowSyntax.formatNumber(high))"))
                    }
                }
                return issues
            },
            finish: { doc in
                if axesLine == nil {
                    doc.fail(line, "`plot radar` needs an `axes` line, such as `axes Speed, Memory, Battery`")
                }
                if doc.items.isEmpty {
                    doc.fail(line, "`plot radar` needs 1 to \(maxSeries) series, write `a: Name = 4, 3, 5`")
                }
                for item in doc.items {
                    if !axes.isEmpty && item.numbers.count != axes.count {
                        doc.fail(item.line, "`\(item.id)` takes \(axes.count) values (one per axis), got \(item.numbers.count)")
                    }
                    if headerIssues.isEmpty {
                        for v in item.numbers where v < low || v > high {
                            doc.fail(item.line, "value \(FlowSyntax.formatNumber(v)) in `\(item.id)` is outside the range \(FlowSyntax.formatNumber(low))..\(FlowSyntax.formatNumber(high))")
                        }
                    }
                }
            }
        )

        let allIssues = headerIssues + doc.issues
        guard allIssues.isEmpty else { return (nil, allIssues) }
        return (layout(doc, axes: axes, low: low, high: high), [])
    }

    private static func layout(_ doc: FlowItemDoc, axes: [String], low: Double, high: Double) -> FlowScene {
        let count = axes.count
        let nSeries = doc.items.count
        let states = doc.states()
        let rings = PlotAxes.radarRings(low: low, high: high, maxRings: maxRings)

        func point(axis i: Int, value: Double) -> (x: Double, y: Double) {
            let frac = (value - low) / (high - low)
            let r = max(0, frac) * radius
            let angle = 2 * .pi * Double(i) / Double(count)
            return (r * sin(angle), -r * cos(angle))
        }

        var marks: [FlowScene.Mark] = []
        var staticStates: [FlowScene.MarkState] = []
        var minX = -radius, maxX = radius, minY = -radius, maxY = radius

        // Concentric grid rings.
        for rv in rings {
            let pts = (0..<count).map { point(axis: $0, value: rv) }
            marks.append(.init(role: .grid, layer: .back))
            staticStates.append(.init(on: true, d: PlotAxes.polygonPath(pts), active: false))
        }

        // Spokes from center to outer edge.
        for i in 0..<count {
            let outer = point(axis: i, value: high)
            marks.append(.init(role: .grid, layer: .back))
            staticStates.append(.init(on: true, d: "M0,0L\(FlowScene.n(outer.x)),\(FlowScene.n(outer.y))", active: false))
        }

        // Ring scale numbers slightly right of top spoke.
        for rv in rings {
            let p = point(axis: 0, value: rv)
            let label = FlowSyntax.formatNumber(rv)
            let lx = p.x + 5, ly = p.y
            marks.append(.init(role: .tick, layer: .front, x: lx, y: ly, anchor: "start"))
            staticStates.append(.init(on: true, text: label, x: lx, y: ly, active: false))
            maxX = max(maxX, lx + FlowText.width(label, size: 12, medium: false))
        }

        // Axis names outside the outer ring.
        for (i, name) in axes.enumerated() {
            let angle = 2 * .pi * Double(i) / Double(count)
            let sx = sin(angle), cy = -cos(angle)
            let r = radius + labelGap
            let lx = r * sx, ly = r * cy
            let anchor: String
            if abs(sx) < 0.15 { anchor = "middle" }
            else if sx > 0 { anchor = "start" }
            else { anchor = "end" }

            marks.append(.init(role: .note, layer: .front, x: lx, y: ly, anchor: anchor))
            staticStates.append(.init(on: true, text: name, x: lx, y: ly, active: false))

            let w = FlowText.width(name, size: 12, medium: false)
            let left = anchor == "start" ? lx : (anchor == "end" ? lx - w : lx - w / 2)
            let right = anchor == "end" ? lx : (anchor == "start" ? lx + w : lx + w / 2)
            minX = min(minX, left)
            maxX = max(maxX, right)
            minY = min(minY, ly - 9)
            maxY = max(maxY, ly + 9)
        }

        // Series slots: fill (.band, .back), outline (.line, .front), vertices (.dot, .front),
        // direct label stack (.title, .front), tag (.note, .front), tiny swatch (.line, .front).
        for _ in 0..<nSeries { marks.append(.init(role: .band, layer: .back)) }
        for _ in 0..<nSeries { marks.append(.init(role: .line, layer: .front)) }
        for _ in 0..<nSeries { marks.append(.init(role: .dot, layer: .front)) }

        let keyX = maxX + 20
        var keyY = minY + 8
        for s in 0..<nSeries {
            marks.append(.init(role: .line, layer: .front))
            marks.append(.init(role: .title, layer: .front, x: keyX + 16, y: keyY, anchor: "start"))
            marks.append(.init(role: .note, layer: .front, x: keyX + 16, y: keyY + 14, anchor: "start"))
            let item = doc.items[s]
            let hasTag = item.tags.contains { !$0.isEmpty }
            let widest = max(item.labels.map { FlowText.width($0, size: 14, medium: true) }.max() ?? 0,
                             item.tags.map { FlowText.width($0, size: 12, medium: false) }.max() ?? 0)
            maxX = max(maxX, keyX + 16 + widest)
            keyY += hasTag ? 34 : 22
        }
        maxY = max(maxY, keyY)

        var stepMarks: [[FlowScene.MarkState]] = []
        for state in states {
            var fills = Array(repeating: FlowScene.MarkState(on: false), count: nSeries)
            var strokes = Array(repeating: FlowScene.MarkState(on: false), count: nSeries)
            var dots = Array(repeating: FlowScene.MarkState(on: false), count: nSeries)
            var keys: [FlowScene.MarkState] = []
            var cursorY = minY + 8

            for s in 0..<nSeries {
                let item = state.items[s]
                let shade = item.tone?.rawValue ?? neutralShades[s % neutralShades.count]
                let lineTone = item.tone?.rawValue

                if item.numbers.count == count {
                    let pts = (0..<count).map { point(axis: $0, value: item.visible ? item.numbers[$0] : low) }
                    let poly = PlotAxes.polygonPath(pts)
                    fills[s] = .init(on: item.visible, dim: item.dim, d: poly, tone: shade, active: item.active)
                    strokes[s] = .init(on: item.visible, dim: item.dim, d: poly, tone: lineTone, active: item.active && (s == 0 || lineTone != nil))
                    var dotD = ""
                    for p in pts { dotD += PlotAxes.circlePath(cx: p.x, cy: p.y, r: 2.6) }
                    dots[s] = .init(on: item.visible, dim: item.dim, d: dotD, tone: lineTone, active: item.active)
                }

                let sw = "M\(FlowScene.n(keyX)),\(FlowScene.n(cursorY))L\(FlowScene.n(keyX + 10)),\(FlowScene.n(cursorY))"
                keys.append(.init(on: item.visible, dim: item.dim, d: sw, tone: lineTone, active: item.active && (s == 0 || lineTone != nil)))
                keys.append(.init(on: item.visible, dim: item.dim, text: item.label, x: keyX + 16, y: cursorY, tone: lineTone, active: item.active))
                keys.append(.init(on: item.visible && !item.tag.isEmpty, dim: item.dim, text: item.tag, x: keyX + 16, y: cursorY + 14, tone: lineTone, active: item.active))
                let hasTag = doc.items[s].tags.contains { !$0.isEmpty }
                cursorY += hasTag ? 34 : 22
            }

            stepMarks.append(staticStates + fills + strokes + dots + keys)
        }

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
}
