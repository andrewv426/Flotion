import Foundation

/// A bar chart with zero baseline: plain `Label = value` bars or grouped bars via `axes`.
/// Automatically switches to horizontal bars when category names would not fit upright.
///
///     plot bars
///     unit ms
///     axes Read, Write
///     a: Disk = 8, 12
///     b: SSD = 1, 2
public let plotBarsForm = FlowForm(
    name: "plot bars",
    use: "single or grouped bar charts anchored at zero (up to 12 categories by 6 series)",
    example: "plot bars; unit h; Sleep = 8; Class = 5; Study = 4",
    guide: """
        plot bars
        unit <text>                 optional unit shown after values
        axes Col1, Col2, ...        optional category columns for grouped bars (1 to 12)
        id: Label = <number>        plain mode: one bar per line (1 to 12 bars)
        id: Label = v1, v2, ...     grouped mode: one series across the declared axes (1 to 6 series)
        mark id: accent|good|warn|bad|muted|none
        focus id, ...               dim all other bars/series for this step
        tag id: status              short note beside the item
        step "Title": caption       steps support set, hide, show, focus, tag, mark and new items

        Example:
        plot bars
        unit ms
        axes Read, Write
        a: Disk = 8, 12
        b: SSD = 1, 2
        mark b: accent
        """,
    scene: { body in
        PlotBars.build(body)
    },
    summary: { scene in
        ["bars": scene.marks.filter { $0.role == .area }.count]
    }
)

private enum PlotBars {
    static let maxGroups = 12
    static let maxSeries = 6
    static let margin = 16.0
    static let neutralShades = ["n1", "n2", "n3"]

    static func build(_ body: FlowBody) -> (scene: FlowScene?, issues: [FlowIssue]) {
        var headerIssues: [FlowIssue] = []
        if !body.args.isEmpty {
            headerIssues.append(FlowIssue(line: body.headerLine, message: "`plot bars` takes no extra words after the header, got `\(body.args)`"))
        }

        var axes: [String] = []
        var axesLine: Int?

        let doc = FlowItems.parse(
            body,
            maxItems: maxGroups,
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
                if parsed.isEmpty {
                    doc.fail(line.number, "list at least one category after `axes`, such as `axes Read, Write`")
                } else if parsed.count > maxGroups {
                    doc.fail(line.number, "`plot bars` supports at most \(maxGroups) categories in `axes`, got \(parsed.count)")
                } else {
                    axes = parsed
                }
                return true
            },
            validateNumbers: { id, nums, line, _ in
                let expected = axes.isEmpty ? 1 : axes.count
                if nums.count != expected {
                    let word = expected == 1 ? "number" : "numbers"
                    return [FlowIssue(line: line, message: "`\(id)` takes \(expected) \(word), got \(nums.count)")]
                }
                return []
            },
            finish: { doc in
                let grouped = !axes.isEmpty
                let maxAllowed = grouped ? maxSeries : maxGroups
                if doc.items.isEmpty {
                    let line = body.headerLine > 0 ? body.headerLine : 1
                    doc.fail(line, "`plot bars` needs at least one item, write `Sleep = 8`")
                } else if doc.items.count > maxAllowed {
                    doc.fail(doc.items[maxAllowed].line,
                             grouped ? "grouped `plot bars` supports at most \(maxSeries) series" : "`plot bars` supports at most \(maxGroups) bars")
                }
                let expected = grouped ? axes.count : 1
                for item in doc.items {
                    if item.numbers.isEmpty {
                        let sample = grouped ? (1...expected).map { "\($0)" }.joined(separator: ", ") : "8"
                        doc.fail(item.line, "`\(item.id)` needs \(grouped ? "\(expected) numbers" : "a number"), write `\(item.id) = \(sample)`")
                    } else if item.numbers.count != expected {
                        let word = expected == 1 ? "number" : "numbers"
                        doc.fail(item.line, "`\(item.id)` takes \(expected) \(word), got \(item.numbers.count)")
                    }
                }
            }
        )

        let allIssues = headerIssues + doc.issues
        guard allIssues.isEmpty else { return (nil, allIssues) }
        return (layout(doc, axes: axes), [])
    }

    private static func layout(_ doc: FlowItemDoc, axes: [String]) -> FlowScene {
        let grouped = !axes.isEmpty
        let states = doc.states()
        let unitSuffix = doc.unit.map { " \($0)" } ?? ""

        let categoryNames: [String] = grouped ? axes : doc.items.map { $0.labels.last ?? $0.label }
        let nGroups = categoryNames.count
        let nSeries = grouped ? doc.items.count : 1

        // Fixed scale over ALL steps, always including zero.
        var allValues: [Double] = [0]
        for item in doc.items {
            for tuple in item.allNumbers {
                allValues.append(contentsOf: tuple)
            }
        }
        let scale = PlotAxes.scale(min: allValues.min() ?? 0, max: allValues.max() ?? 1, fixed: false, includeZero: true)

        // Choose horizontal layout automatically if category labels or value labels won't fit upright.
        let maxCatW = categoryNames.map { FlowText.width($0, size: 12, medium: false) }.max() ?? 0
        var maxValW = Array(repeating: Array(repeating: 0.0, count: nSeries), count: nGroups)
        for state in states {
            for g in 0..<nGroups {
                for s in 0..<nSeries {
                    let item = grouped ? state.items[s] : state.items[g]
                    guard item.visible else { continue }
                    let val = grouped ? (g < item.numbers.count ? item.numbers[g] : 0) : (item.numbers.first ?? 0)
                    let vw = FlowText.width(FlowSyntax.formatNumber(val) + unitSuffix, size: 12, medium: false)
                    if vw > maxValW[g][s] { maxValW[g][s] = vw }
                }
            }
        }
        let minLabelGap = 6.0
        var neededBarPitch = grouped ? 28.0 : 38.0
        var neededGroupGap = grouped ? 16.0 : 12.0
        for g in 0..<nGroups {
            if grouped {
                for s in 0..<(nSeries - 1) {
                    let pitch = (maxValW[g][s] + maxValW[g][s + 1]) / 2 + minLabelGap
                    if pitch > neededBarPitch { neededBarPitch = pitch }
                }
            }
            if g + 1 < nGroups {
                let leftW = grouped ? maxValW[g][nSeries - 1] : maxValW[g][0]
                let rightW = maxValW[g + 1][0]
                let edgeGap = (leftW + rightW) / 2 + minLabelGap
                if edgeGap > neededGroupGap { neededGroupGap = edgeGap }
            }
        }
        let barGap = grouped ? 4.0 : 0.0
        let barW = grouped ? max(24.0, neededBarPitch - barGap) : max(26.0, min(48.0, neededBarPitch - 8.0))
        let groupInnerW = grouped ? (barW * Double(nSeries) + barGap * Double(max(0, nSeries - 1))) : barW
        let minGroupSlotForValues = grouped
            ? max(groupInnerW + 14.0, (barW * Double(nSeries - 1) + barGap * Double(max(0, nSeries - 1))) + neededGroupGap)
            : max(barW + 12.0, neededGroupGap)
        let minGroupSlot = max(minGroupSlotForValues, maxCatW + 14.0)
        let estPlotW = max(240.0, Double(nGroups) * minGroupSlot)
        let horizontal = maxCatW > (minGroupSlot - 10.0) || estPlotW > 560.0

        if horizontal {
            return layoutHorizontal(doc: doc, states: states, axes: axes, categories: categoryNames,
                                    scale: scale, unitSuffix: unitSuffix, grouped: grouped)
        } else {
            return layoutVertical(doc: doc, states: states, axes: axes, categories: categoryNames,
                                  scale: scale, unitSuffix: unitSuffix, grouped: grouped,
                                  plotW: estPlotW, barW: barW, barGap: barGap)
        }
    }

    private static func layoutVertical(
        doc: FlowItemDoc,
        states: [FlowItemState],
        axes: [String],
        categories: [String],
        scale: PlotAxes.Scale,
        unitSuffix: String,
        grouped: Bool,
        plotW: Double,
        barW: Double,
        barGap: Double
    ) -> FlowScene {
        let nGroups = categories.count
        let nSeries = grouped ? doc.items.count : 1
        let plotH = 190.0

        let tickTexts = scale.ticks.map { PlotAxes.formatTick($0, step: scale.step) }
        let maxTickW = tickTexts.map { FlowText.width($0, size: 12, medium: false) }.max() ?? 18
        let leftPad = max(42.0, maxTickW + 14)
        let topPad = grouped ? 44.0 : 28.0
        let plotRect = PlotAxes.Rect(x: leftPad, y: topPad, w: plotW, h: plotH)

        func mapY(_ v: Double) -> Double {
            plotRect.bottom - (v - scale.min) / (scale.max - scale.min) * plotRect.h
        }
        let zeroY = mapY(0)
        let groupSlot = plotRect.w / Double(max(1, nGroups))

        var marks: [FlowScene.Mark] = []
        var staticStates: [FlowScene.MarkState] = []
        var minX = 0.0, maxX = plotRect.right + 16, minY = 0.0, maxY = plotRect.bottom + 26

        // Horizontal gridlines.
        for tv in scale.ticks {
            let py = mapY(tv)
            if abs(py - zeroY) < 0.5 { continue }
            let d = "M\(FlowScene.n(plotRect.left)),\(FlowScene.n(py))L\(FlowScene.n(plotRect.right)),\(FlowScene.n(py))"
            marks.append(.init(role: .grid, layer: .back))
            staticStates.append(.init(on: true, d: d, active: false))
        }

        // Y-axis ticks.
        for tv in scale.ticks {
            let py = mapY(tv)
            let text = PlotAxes.formatTick(tv, step: scale.step)
            let lx = plotRect.left - 8
            marks.append(.init(role: .tick, layer: .front, x: lx, y: py, anchor: "end"))
            staticStates.append(.init(on: true, d: "M\(FlowScene.n(plotRect.left - 4)),\(FlowScene.n(py))L\(FlowScene.n(plotRect.left)),\(FlowScene.n(py))",
                                      text: text, x: lx, y: py, active: false))
            minX = min(minX, lx - FlowText.width(text, size: 12, medium: false))
        }

        // Zero baseline in ink + left axis.
        marks.append(.init(role: .line, layer: .front))
        staticStates.append(.init(on: true, d: "M\(FlowScene.n(plotRect.left)),\(FlowScene.n(zeroY))L\(FlowScene.n(plotRect.right)),\(FlowScene.n(zeroY))", active: true))
        marks.append(.init(role: .line, layer: .front))
        staticStates.append(.init(on: true, d: "M\(FlowScene.n(plotRect.left)),\(FlowScene.n(plotRect.top))L\(FlowScene.n(plotRect.left)),\(FlowScene.n(plotRect.bottom))", active: true))

        // Grouped inline series key at top right (compact swatches + names, no box).
        var seriesSwatchSlots: [Int] = []
        var seriesLabelSlots: [Int] = []
        if grouped {
            var cursorX = plotRect.right
            let keyY = topPad - 20
            for idx in stride(from: doc.items.count - 1, through: 0, by: -1) {
                let itemLabel = doc.items[idx].label
                let lw = FlowText.width(itemLabel, size: 12, medium: false)
                cursorX -= lw
                let labelIdx = marks.count
                marks.append(.init(role: .note, layer: .front, x: cursorX, y: keyY, anchor: "start"))
                seriesLabelSlots.insert(labelIdx, at: 0)
                cursorX -= 14
                let swatchIdx = marks.count
                marks.append(.init(role: .area, layer: .front))
                seriesSwatchSlots.insert(swatchIdx, at: 0)
                cursorX -= 14
            }
            minX = min(minX, cursorX)
            minY = min(minY, keyY - 10)
        }

        // Dynamic slots:
        //   bars (.area, .back)
        //   value labels (.value, .front)
        //   category labels (.title, .front)
        //   optional tags (.note, .front)
        let barCount = nGroups * nSeries
        let barStart = marks.count
        for _ in 0..<barCount { marks.append(.init(role: .area, layer: .back)) }
        let valStart = marks.count
        for _ in 0..<barCount { marks.append(.init(role: .value, layer: .front, anchor: "middle", halo: true)) }
        let catStart = marks.count
        for _ in 0..<nGroups { marks.append(.init(role: .title, layer: .front, anchor: "middle")) }
        let tagStart = marks.count
        for _ in 0..<doc.items.count { marks.append(.init(role: .note, layer: .front, anchor: "middle")) }

        let keyStart = barStart - (grouped ? doc.items.count * 2 : 0)
        var stepMarks: [[FlowScene.MarkState]] = []

        for state in states {
            var keyStates = grouped ? Array(repeating: FlowScene.MarkState(on: false), count: doc.items.count * 2) : []
            var barStates = Array(repeating: FlowScene.MarkState(on: false), count: barCount)
            var valStates = Array(repeating: FlowScene.MarkState(on: false), count: barCount)
            var catStates = Array(repeating: FlowScene.MarkState(on: false), count: nGroups)
            var tagStates = Array(repeating: FlowScene.MarkState(on: false), count: doc.items.count)

            if grouped {
                var cursorX = plotRect.right
                let keyY = topPad - 20
                for idx in stride(from: doc.items.count - 1, through: 0, by: -1) {
                    let item = state.items[idx]
                    let shade = item.tone?.rawValue ?? neutralShades[idx % neutralShades.count]
                    let lw = FlowText.width(item.label, size: 12, medium: false)
                    cursorX -= lw
                    let lOff = seriesLabelSlots[idx] - keyStart
                    keyStates[lOff] = .init(on: item.visible, dim: item.dim, text: item.label, x: cursorX, y: keyY, tone: item.tone?.rawValue, active: item.active)
                    cursorX -= 14
                    let sOff = seriesSwatchSlots[idx] - keyStart
                    keyStates[sOff] = .init(on: item.visible, dim: item.dim, d: PlotAxes.rectPath(x: cursorX, y: keyY - 5, w: 10, h: 10), tone: shade, active: item.active)
                    cursorX -= 14
                }
            }

            if grouped {
                for g in 0..<nGroups {
                    let gx = plotRect.left + Double(g) * groupSlot + (groupSlot - (barW * Double(nSeries) + barGap * Double(max(0, nSeries - 1)))) / 2
                    let catX = plotRect.left + (Double(g) + 0.5) * groupSlot
                    let catY = plotRect.bottom + 16
                    catStates[g] = .init(on: true, text: categories[g], x: catX, y: catY, active: false)
                    let cw = FlowText.width(categories[g], size: 14, medium: true)
                    minX = min(minX, catX - cw / 2)
                    maxX = max(maxX, catX + cw / 2)
                    maxY = max(maxY, catY + 10)

                    for s in 0..<nSeries {
                        let item = state.items[s]
                        let val = g < item.numbers.count ? item.numbers[g] : 0
                        let x = gx + Double(s) * (barW + barGap)
                        let yVal = item.visible ? mapY(val) : zeroY
                        let top = min(zeroY, yVal)
                        let h = abs(yVal - zeroY)
                        let shade = item.tone?.rawValue ?? neutralShades[s % neutralShades.count]
                        let slot = g * nSeries + s
                        // Keep a 4-vertex rectangle path even when hidden so height animates from zero.
                        barStates[slot] = .init(on: item.visible, dim: item.dim, d: PlotAxes.rectPath(x: x, y: top, w: barW, h: h), tone: shade, active: item.active)
                        if item.visible {
                            let vText = FlowSyntax.formatNumber(val) + unitSuffix
                            let vy = val >= 0 ? top - 10 : (top + h) + 13
                            valStates[slot] = .init(on: true, dim: item.dim, text: vText, x: x + barW / 2, y: vy, tone: item.tone?.rawValue, active: item.active)
                            minY = min(minY, vy - 8)
                            maxY = max(maxY, vy + 8)
                        }
                    }
                }
            } else {
                for g in 0..<nGroups {
                    let item = state.items[g]
                    let val = item.numbers.first ?? 0
                    let x = plotRect.left + Double(g) * groupSlot + (groupSlot - barW) / 2
                    let yVal = item.visible ? mapY(val) : zeroY
                    let top = min(zeroY, yVal)
                    let h = abs(yVal - zeroY)
                    let shade = item.tone?.rawValue ?? "n2"
                    barStates[g] = .init(on: item.visible, dim: item.dim, d: PlotAxes.rectPath(x: x, y: top, w: barW, h: h), tone: shade, active: item.active)

                    let catX = x + barW / 2
                    let catY = plotRect.bottom + 16
                    catStates[g] = .init(on: item.visible, dim: item.dim, text: item.label, x: catX, y: catY, tone: item.tone?.rawValue, active: item.active)
                    let cw = FlowText.width(item.label, size: 14, medium: true)
                    minX = min(minX, catX - cw / 2)
                    maxX = max(maxX, catX + cw / 2)
                    maxY = max(maxY, catY + 10)

                    if item.visible {
                        let vText = FlowSyntax.formatNumber(val) + unitSuffix
                        let vy = val >= 0 ? top - 10 : (top + h) + 13
                        valStates[g] = .init(on: true, dim: item.dim, text: vText, x: catX, y: vy, tone: item.tone?.rawValue, active: item.active)
                        minY = min(minY, vy - 8)
                        maxY = max(maxY, vy + 8)
                        if !item.tag.isEmpty {
                            tagStates[g] = .init(on: true, dim: item.dim, text: item.tag, x: catX, y: catY + 14, tone: item.tone?.rawValue, active: item.active)
                            maxY = max(maxY, catY + 24)
                        }
                    }
                }
            }

            stepMarks.append(staticStates + keyStates + barStates + valStates + catStates + tagStates)
        }

        // Adjust viewBox for horizontal extents of value labels only once at end? Keep safe padding.
        _ = barStart; _ = valStart; _ = catStart; _ = tagStart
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

    private static func layoutHorizontal(
        doc: FlowItemDoc,
        states: [FlowItemState],
        axes: [String],
        categories: [String],
        scale: PlotAxes.Scale,
        unitSuffix: String,
        grouped: Bool
    ) -> FlowScene {
        let nGroups = categories.count
        let nSeries = grouped ? doc.items.count : 1
        let plotW = 280.0
        let barH = grouped ? 16.0 : 22.0
        let barGap = grouped ? 3.0 : 0.0
        let groupH = Double(nSeries) * barH + Double(max(0, nSeries - 1)) * barGap + 16.0
        let plotH = Double(nGroups) * groupH

        let maxCatW = categories.map { FlowText.width($0, size: 14, medium: true) }.max() ?? 40
        let maxTagW = grouped ? 0 : (doc.items.flatMap(\.tags).map { FlowText.width($0, size: 12, medium: false) }.max() ?? 0)
        // Reserve room left of negative bars so value labels sit cleanly outside instead of overlapping fills or category labels.
        let maxNegValW = scale.min < 0
            ? (doc.items.flatMap(\.allNumbers).flatMap { $0 }.filter { $0 < 0 }
                .map { FlowText.width(FlowSyntax.formatNumber($0) + unitSuffix, size: 12, medium: false) + 12 }.max() ?? 0)
            : 0
        let leftPad = max(maxCatW, maxTagW) + 22 + maxNegValW
        let topPad = grouped ? 34.0 : 18.0
        let plotRect = PlotAxes.Rect(x: leftPad, y: topPad, w: plotW, h: plotH)

        func mapX(_ v: Double) -> Double {
            plotRect.left + (v - scale.min) / (scale.max - scale.min) * plotRect.w
        }
        let zeroX = mapX(0)

        var marks: [FlowScene.Mark] = []
        var staticStates: [FlowScene.MarkState] = []
        var minX = 0.0, maxX = plotRect.right + 48, minY = 0.0, maxY = plotRect.bottom + 28

        // Vertical gridlines.
        for tv in scale.ticks {
            let px = mapX(tv)
            if abs(px - zeroX) < 0.5 { continue }
            marks.append(.init(role: .grid, layer: .back))
            staticStates.append(.init(on: true, d: "M\(FlowScene.n(px)),\(FlowScene.n(plotRect.top))L\(FlowScene.n(px)),\(FlowScene.n(plotRect.bottom))", active: false))
        }

        // X ticks below.
        for tv in scale.ticks {
            let px = mapX(tv)
            let label = PlotAxes.formatTick(tv, step: scale.step)
            let ty = plotRect.bottom + 15
            marks.append(.init(role: .tick, layer: .front, x: px, y: ty, anchor: "middle"))
            staticStates.append(.init(on: true, d: "M\(FlowScene.n(px)),\(FlowScene.n(plotRect.bottom))L\(FlowScene.n(px)),\(FlowScene.n(plotRect.bottom + 4))",
                                      text: label, x: px, y: ty, active: false))
            let tw = FlowText.width(label, size: 12, medium: false)
            minX = min(minX, px - tw / 2)
            maxX = max(maxX, px + tw / 2)
        }

        // Zero baseline in ink + bottom axis.
        marks.append(.init(role: .line, layer: .front))
        staticStates.append(.init(on: true, d: "M\(FlowScene.n(zeroX)),\(FlowScene.n(plotRect.top))L\(FlowScene.n(zeroX)),\(FlowScene.n(plotRect.bottom))", active: true))
        marks.append(.init(role: .line, layer: .front))
        staticStates.append(.init(on: true, d: "M\(FlowScene.n(plotRect.left)),\(FlowScene.n(plotRect.bottom))L\(FlowScene.n(plotRect.right)),\(FlowScene.n(plotRect.bottom))", active: true))

        // Grouped inline series key at top right.
        var seriesSwatchSlots: [Int] = []
        var seriesLabelSlots: [Int] = []
        let keyStart = marks.count
        if grouped {
            var cursorX = plotRect.right
            let keyY = topPad - 18
            for idx in stride(from: doc.items.count - 1, through: 0, by: -1) {
                let lw = FlowText.width(doc.items[idx].label, size: 12, medium: false)
                cursorX -= lw
                seriesLabelSlots.insert(marks.count, at: 0)
                marks.append(.init(role: .note, layer: .front, x: cursorX, y: keyY, anchor: "start"))
                cursorX -= 14
                seriesSwatchSlots.insert(marks.count, at: 0)
                marks.append(.init(role: .area, layer: .front))
                cursorX -= 14
            }
            minX = min(minX, cursorX)
            minY = min(minY, keyY - 10)
        }

        let barCount = nGroups * nSeries
        for _ in 0..<barCount { marks.append(.init(role: .area, layer: .back)) }
        for _ in 0..<barCount { marks.append(.init(role: .value, layer: .front, anchor: "start", halo: true)) }
        for _ in 0..<nGroups { marks.append(.init(role: .title, layer: .front, anchor: "end")) }
        for _ in 0..<doc.items.count { marks.append(.init(role: .note, layer: .front, anchor: "end")) }

        var stepMarks: [[FlowScene.MarkState]] = []
        for state in states {
            var keyStates = grouped ? Array(repeating: FlowScene.MarkState(on: false), count: doc.items.count * 2) : []
            var barStates = Array(repeating: FlowScene.MarkState(on: false), count: barCount)
            var valStates = Array(repeating: FlowScene.MarkState(on: false), count: barCount)
            var catStates = Array(repeating: FlowScene.MarkState(on: false), count: nGroups)
            var tagStates = Array(repeating: FlowScene.MarkState(on: false), count: doc.items.count)

            if grouped {
                var cursorX = plotRect.right
                let keyY = topPad - 18
                for idx in stride(from: doc.items.count - 1, through: 0, by: -1) {
                    let item = state.items[idx]
                    let shade = item.tone?.rawValue ?? neutralShades[idx % neutralShades.count]
                    let lw = FlowText.width(item.label, size: 12, medium: false)
                    cursorX -= lw
                    keyStates[seriesLabelSlots[idx] - keyStart] = .init(on: item.visible, dim: item.dim, text: item.label, x: cursorX, y: keyY, tone: item.tone?.rawValue, active: item.active)
                    cursorX -= 14
                    keyStates[seriesSwatchSlots[idx] - keyStart] = .init(on: item.visible, dim: item.dim, d: PlotAxes.rectPath(x: cursorX, y: keyY - 5, w: 10, h: 10), tone: shade, active: item.active)
                    cursorX -= 14
                }
            }

            for g in 0..<nGroups {
                let gy = plotRect.top + Double(g) * groupH + 8
                let centerY = gy + (Double(nSeries) * barH + Double(max(0, nSeries - 1)) * barGap) / 2
                let catX = plotRect.left - maxNegValW - 10
                if grouped {
                    catStates[g] = .init(on: true, text: categories[g], x: catX, y: centerY, active: false)
                } else {
                    let item = state.items[g]
                    let ly = item.tag.isEmpty ? centerY : centerY - 6
                    catStates[g] = .init(on: item.visible, dim: item.dim, text: item.label, x: catX, y: ly, tone: item.tone?.rawValue, active: item.active)
                    if item.visible && !item.tag.isEmpty {
                        tagStates[g] = .init(on: true, dim: item.dim, text: item.tag, x: catX, y: ly + 13, tone: item.tone?.rawValue, active: item.active)
                    }
                }
                let cw = FlowText.width(categories[g], size: 14, medium: true)
                minX = min(minX, catX - cw)

                for s in 0..<nSeries {
                    let item = grouped ? state.items[s] : state.items[g]
                    let val = grouped ? (g < item.numbers.count ? item.numbers[g] : 0) : (item.numbers.first ?? 0)
                    let y = gy + Double(s) * (barH + barGap)
                    let xVal = item.visible ? mapX(val) : zeroX
                    let left = min(zeroX, xVal)
                    let w = abs(xVal - zeroX)
                    let shade = item.tone?.rawValue ?? (grouped ? neutralShades[s % neutralShades.count] : "n2")
                    let slot = g * nSeries + s
                    barStates[slot] = .init(on: item.visible, dim: item.dim, d: PlotAxes.rectPath(x: left, y: y, w: w, h: barH), tone: shade, active: item.active)
                    if item.visible {
                        let vText = FlowSyntax.formatNumber(val) + unitSuffix
                        let vw = FlowText.width(vText, size: 12, medium: false)
                        let vx = val >= 0 ? left + w + 6 : left - vw - 6
                        valStates[slot] = .init(on: true, dim: item.dim, text: vText, x: vx, y: y + barH / 2, tone: item.tone?.rawValue, active: item.active)
                        minX = min(minX, vx)
                        maxX = max(maxX, vx + vw)
                    }
                }
            }

            stepMarks.append(staticStates + keyStates + barStates + valStates + catStates + tagStates)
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
