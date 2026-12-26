import Foundation

/// Lays out a `LanesModel` into a `FlowScene` with fixed axes and rows across all steps.
/// Bars, signals and dependency routing live in their own files; this file holds the axes, rows and markers.
enum LanesLayout {
    static let margin = 16.0
    static let labelGap = 14.0
    static let barHeight = 24.0
    static let barRowGap = 8.0
    static let laneGap = 16.0
    /// Row and lane gaps when arrows are drawn: room for several tracks between bars.
    static let depRowGap = 24.0
    static let depLaneGap = 28.0
    static let barRadius = 3.0
    static let barTextPad = 10.0
    static let outsideLabelGap = 6.0
    static let signalHeight = 24.0
    static let signalRowGap = 14.0
    static let markerRowHeight = 18.0
    /// Gap between an `at` line and its label.
    static let markerLabelGap = 5.0
    static let axisGap = 12.0
    static let tickLength = 5.0
    static let axisLabelOffset = 18.0
    static let unitHeight = 18.0
    static let trackSpacing = 7.0
    static let maxPlotWidth = 620.0
    static let minPlotWidth = 340.0

    struct PlacedBar {
        var bar: LanesModel.Bar
        var subRow: Int
        var x: Double
        var y: Double
        var w: Double
        var h: Double
        var label: String
        var labelInside: Bool
        var labelX: Double
        var labelY: Double
        var labelAnchor: String
        var labelWidth: Double

        var box: LanesGeo.Box { LanesGeo.Box(x0: x, y0: y, x1: x + w, y1: y + h) }
        var textBox: LanesGeo.Box {
            LanesGeo.textBox(x: labelX, y: labelY, width: labelWidth, size: 12, anchor: labelAnchor)
        }
    }

    struct PlacedMarker {
        var marker: LanesModel.Marker
        var x: Double
        var labelY: Double
        var row: Int
        var labelWidth: Double
        /// The label sits to the right of its own `at` line, starting here.
        var labelX: Double

        var textBox: LanesGeo.Box {
            LanesGeo.textBox(x: labelX, y: labelY, width: labelWidth, size: 12, anchor: "start")
        }
    }

    struct Axis {
        var minVal: Double
        var maxVal: Double
        var left: Double
        var width: Double
        var ticks: [LanesTick]
        var unitText: String?

        var right: Double { left + width }

        func x(for value: Double) -> Double {
            let span = max(1e-9, maxVal - minVal)
            return left + (value - minVal) / span * width
        }
    }

    struct RowGeometry {
        var laneY: [Double] = []
        var laneHeights: [Double] = []
        var laneSubRows: [Int] = []
        /// The first row slot of each lane. Slots run top to bottom across all lanes.
        var laneSlotStart: [Int] = []
        var barSubRow: [Int] = []
        var barY: [Double] = []
        /// Gap g lies above slot g; the last gap lies below the last slot. Arrow tracks sit in these gaps.
        var gapTop: [Double] = []
        var gapH: [Double] = []
        var slotY: [Double] = []
        var plan = LanesRouter.Plan(arrows: [], upper: [], lower: [])
        var signalY: [Double] = []
        var markerZoneTop: Double = 0
        var plotTop: Double = 0
        var plotBottom: Double = 0
        var axisY: Double = 0
    }
    /// The scene, or nil with an issue per arrow that cannot be drawn clear of other bars.
    static func build(_ model: LanesModel) -> (scene: FlowScene?, issues: [FlowIssue]) {
        let states = model.doc.states()
        var widthCache: [String: Double] = [:]
        func measure(_ text: String, size: Double, medium: Bool) -> Double {
            let key = "\(size)|\(medium ? 1 : 0)|\(text)"
            if let hit = widthCache[key] { return hit }
            let w = FlowText.width(text, size: size, medium: medium)
            widthCache[key] = w
            return w
        }

        let (minVal, maxVal) = computeDomain(model)
        let leftColWidth = computeLeftColumnWidth(model, measure: measure)
        let plotWidth = computePlotWidth(model, minVal: minVal, maxVal: maxVal)
        let wholeValues = model.bars.allSatisfy { $0.start == $0.start.rounded() && $0.end == $0.end.rounded() }
            && model.markers.allSatisfy { $0.value == $0.value.rounded() }
        let rawTicks = model.axisKind == .date
            ? LanesAxisMath.dateTicks(min: minVal, max: maxVal)
            : LanesAxisMath.numberTicks(min: minVal, max: maxVal, whole: wholeValues)

        let axisLeft = margin + leftColWidth
        let preliminaryAxis = Axis(minVal: minVal, maxVal: maxVal, left: axisLeft, width: plotWidth,
                                   ticks: rawTicks, unitText: model.axisKind == .number ? model.doc.unit : nil)
        let ticks = LanesGeo.filterTicks(rawTicks, xFor: preliminaryAxis.x(for:))
        let axis = Axis(minVal: minVal, maxVal: maxVal, left: axisLeft, width: plotWidth,
                        ticks: ticks, unitText: model.axisKind == .number ? model.doc.unit : nil)

        let placedMarkers = placeMarkers(model.markers, axis: axis, measure: measure)
        let markerRows = (placedMarkers.map(\.row).max() ?? -1) + 1
        let geo = computeRows(model, markerRows: markerRows, axis: axis, markerXs: placedMarkers.map(\.x))
        // Arrows depend on bar boxes only, so route first and then keep outside labels off them.
        let placedDeps = routeDependencies(model, geo: geo, axis: axis, markerXs: placedMarkers.map(\.x))
        let placedBars = placeBars(model, axis: axis, geo: geo, routes: placedDeps, measure: measure)

        let placedSignals = model.signals.enumerated().map { i, sig in
            buildSignalGeometry(sig, yTop: geo.signalY[i], yBot: geo.signalY[i] + signalHeight, axis: axis, measure: measure)
        }

        // Collect all text boxes so vertical grid lines and `at` marker lines never pass through text.
        var allTextBoxes = placedMarkers.filter { !$0.marker.label.isEmpty }.map(\.textBox)
        // Bars are not blockers: they are opaque and sit above the lines, so lines run unbroken behind them.
        for pb in placedBars where !pb.labelInside {
            allTextBoxes.append(pb.textBox)
        }
        for ps in placedSignals {
            for bl in ps.labels {
                allTextBoxes.append(LanesGeo.textBox(x: bl.x, y: bl.y, width: bl.width, size: 12, anchor: "middle"))
            }
        }
        // Outside bar labels may extend right of the plot area.
        let barLabelMaxX = placedBars.map { $0.textBox.x1 }.max() ?? axis.right
        let markerMaxX = placedMarkers.map { $0.textBox.x1 }.max() ?? axis.right
        let barLabelMinY = placedBars.map { $0.textBox.y0 }.min() ?? geo.plotTop
        let barLabelMaxY = placedBars.map { $0.textBox.y1 }.max() ?? geo.plotBottom
        let lastTickRight = ticks.map { axis.x(for: $0.value) + measure($0.label, size: 12, medium: false) / 2 }.max() ?? axis.right
        let unitWidth = axis.unitText.map { measure($0, size: 12, medium: false) } ?? 0
        let maxContentX = max(axis.right, barLabelMaxX, markerMaxX, lastTickRight)

        let depMaxX = placedDeps.flatMap { $0 }.map(\.x).max() ?? axis.right
        let depMaxY = placedDeps.flatMap { $0 }.map(\.y).max() ?? geo.plotBottom
        let depMinY = placedDeps.flatMap { $0 }.map(\.y).min() ?? geo.plotTop

        let boundsW = (max(maxContentX, depMaxX) + margin).rounded(.up)
        let unitExtra = unitWidth > 0 ? unitHeight : 0
        let bottomContent = max(geo.axisY + axisLabelOffset + 10 + unitExtra, depMaxY + 8, barLabelMaxY + 4)
        let topContent = min(geo.markerZoneTop, depMinY - 4, barLabelMinY - 4)
        let bx = 0.0
        let by = min(0, (topContent - margin).rounded(.down))
        let bh = ((bottomContent + margin) - by).rounded(.up)

        var marks: [FlowScene.Mark] = []
        var stepMarks: [[FlowScene.MarkState]] = Array(repeating: [], count: states.count)

        // Bar fills come first in the front layer, so nothing in front of them is covered and arrows pass beneath them.
        appendBarFills(model, placedBars: placedBars, states: states, marks: &marks, stepMarks: &stepMarks)
        appendGridAndAxis(axis: axis, geo: geo, blockers: allTextBoxes, marks: &marks, stepMarks: &stepMarks)
        appendLaneRows(model, geo: geo, axis: axis, states: states, marks: &marks, stepMarks: &stepMarks)
        appendMarkers(placedMarkers, geo: geo, textBlockers: allTextBoxes, states: states, marks: &marks, stepMarks: &stepMarks)
        appendSignals(model, placedSignals: placedSignals, axis: axis, geo: geo, states: states, marks: &marks, stepMarks: &stepMarks)
        appendBarFrames(model, placedBars: placedBars, states: states, marks: &marks, stepMarks: &stepMarks)

        let (edges, stepEdges) = buildDependencyEdges(model, placedDeps: placedDeps, states: states)

        let steps = states.indices.map { i in
            FlowScene.Step(
                title: i < model.doc.steps.count ? model.doc.steps[i].title : "",
                caption: i < model.doc.steps.count ? model.doc.steps[i].caption : "",
                edges: stepEdges[i],
                marks: stepMarks[i]
            )
        }
        let titleWidth = model.doc.steps.map { measure($0.title, size: 12, medium: true) }.max() ?? 0
        return (FlowScene(
            x: bx, y: by, w: boundsW, h: bh,
            stepped: !model.doc.steps.isEmpty,
            titleWidth: titleWidth,
            edges: edges,
            marks: marks,
            steps: steps
        ), [])
    }
    // MARK: Domain & Sizing

    static func computeDomain(_ model: LanesModel) -> (Double, Double) {
        var lo = Double.infinity
        var hi = -Double.infinity
        for bar in model.bars {
            lo = min(lo, bar.start)
            hi = max(hi, bar.end)
        }
        for marker in model.markers {
            lo = min(lo, marker.value)
            hi = max(hi, marker.value)
        }
        if model.axisKind == .number, !model.signals.isEmpty {
            let maxSamples = model.signals.map { $0.values.count }.max() ?? 0
            if lo.isInfinite || lo > 0 { lo = 0 }
            hi = max(hi, Double(maxSamples))
        }
        if !lo.isFinite || !hi.isFinite {
            return (0, 10)
        }
        if hi <= lo { hi = lo + 1 }
        return (lo, hi)
    }

    static func computeLeftColumnWidth(_ model: LanesModel, measure: (String, Double, Bool) -> Double) -> Double {
        var widest = 0.0
        for lane in model.lanes {
            let item = model.doc.items[lane.itemIndex]
            for label in item.labels { widest = max(widest, measure(label, 14, true)) }
            for tag in item.tags where !tag.isEmpty { widest = max(widest, measure(tag, 12, false)) }
        }
        for sig in model.signals {
            let item = model.doc.items[sig.itemIndex]
            for label in item.labels { widest = max(widest, measure(label, 14, true)) }
            for tag in item.tags where !tag.isEmpty { widest = max(widest, measure(tag, 12, false)) }
        }
        return widest > 0 ? widest + labelGap : 0
    }

    static func computePlotWidth(_ model: LanesModel, minVal: Double, maxVal: Double) -> Double {
        let span = max(1e-9, maxVal - minVal)
        var desired = 500.0
        // Give short bars and signal samples comfortable breathing room without getting needlessly huge.
        if !model.signals.isEmpty {
            let maxSamples = model.signals.map(\.values.count).max() ?? 1
            desired = max(desired, Double(maxSamples) * 32)
        }
        if let minBarSpan = model.bars.map({ $0.end - $0.start }).min(), minBarSpan > 0 {
            let barsPerSpan = span / minBarSpan
            if barsPerSpan <= 30 {
                desired = max(desired, min(maxPlotWidth, barsPerSpan * 28))
            }
        }
        return min(maxPlotWidth, max(minPlotWidth, desired))
    }
    // MARK: Row Packing

    static func computeRows(_ model: LanesModel, markerRows: Int, axis: Axis, markerXs: [Double]) -> RowGeometry {
        var geo = RowGeometry()
        geo.markerZoneTop = margin
        let markerZoneHeight = markerRows > 0 ? Double(markerRows) * markerRowHeight + 8 : 0
        geo.plotTop = geo.markerZoneTop + markerZoneHeight

        var partners = Array(repeating: Set<Int>(), count: model.bars.count)
        for dep in model.dependencies {
            partners[dep.fromBar].insert(dep.toBar)
            partners[dep.toBar].insert(dep.fromBar)
        }
        let ptPerUnit = axis.width / max(1e-9, axis.maxVal - axis.minVal)

        var laneSubRows = Array(repeating: 1, count: model.lanes.count)
        var barSubRow = Array(repeating: 0, count: model.bars.count)

        // Greedy interval packing per lane: overlapping bars take extra rows, touching bars share a row.
        // A bar joined to the bar before it by a dependency and closer than `separateRowsBelow` takes another row.
        for laneIdx in model.lanes.indices {
            let indices = model.bars.indices
                .filter { model.bars[$0].laneIndex == laneIdx }
                .sorted { a, b in
                    if model.bars[a].start != model.bars[b].start { return model.bars[a].start < model.bars[b].start }
                    return model.bars[a].end < model.bars[b].end
                }
            var rowEnds: [Double] = []
            var rowLast: [Int] = []
            for idx in indices {
                let bar = model.bars[idx]
                let fit = rowEnds.indices.first { r in
                    guard rowEnds[r] <= bar.start + 1e-9 else { return false }
                    let tooClose = partners[idx].contains(rowLast[r])
                        && (bar.start - rowEnds[r]) * ptPerUnit < LanesRouter.separateRowsBelow
                    return !tooClose
                }
                if let fit {
                    barSubRow[idx] = fit
                    rowEnds[fit] = bar.end
                    rowLast[fit] = idx
                } else {
                    barSubRow[idx] = rowEnds.count
                    rowEnds.append(bar.end)
                    rowLast.append(idx)
                }
            }
            laneSubRows[laneIdx] = max(1, rowEnds.count)
        }

        var laneSlotStart: [Int] = []
        var slotLane: [Int] = []
        for laneIdx in model.lanes.indices {
            laneSlotStart.append(slotLane.count)
            slotLane += Array(repeating: laneIdx, count: laneSubRows[laneIdx])
        }
        let slotCount = slotLane.count
        let slotOfBar = model.bars.indices.map { laneSlotStart[model.bars[$0].laneIndex] + barSubRow[$0] }

        let spans = model.bars.map { barSpan($0, axis: axis) }
        let plan = LanesRouter.plan(
            spans: spans, slot: slotOfBar, slotCount: slotCount,
            deps: model.dependencies.map { (from: $0.fromBar, to: $0.toBar) }, markerXs: markerXs
        )

        let rowGap = model.dependencies.isEmpty ? barRowGap : depRowGap
        let laneGapNow = model.dependencies.isEmpty ? laneGap : depLaneGap
        var y = geo.plotTop + 4
        for g in 0...slotCount {
            let base: Double
            if slotCount == 0 || g == 0 {
                base = 0
            } else if g == slotCount {
                base = model.signals.isEmpty ? 0 : laneGapNow
            } else {
                base = slotLane[g - 1] == slotLane[g] ? rowGap : laneGapNow
            }
            let h = LanesRouter.gapHeight(base: base, upper: plan.upper[g], lower: plan.lower[g])
            geo.gapTop.append(y)
            geo.gapH.append(h)
            y += h
            if g < slotCount {
                geo.slotY.append(y)
                y += barHeight
            }
        }

        geo.laneY = laneSlotStart.map { geo.slotY[$0] }
        geo.laneHeights = model.lanes.indices.map { lane in
            geo.slotY[laneSlotStart[lane] + laneSubRows[lane] - 1] + barHeight - geo.laneY[lane]
        }
        geo.barY = slotOfBar.map { geo.slotY[$0] }

        var signalY: [Double] = []
        if !model.signals.isEmpty {
            if !model.lanes.isEmpty { y += 4 }
            for _ in model.signals.indices {
                signalY.append(y)
                y += signalHeight + signalRowGap
            }
            y -= signalRowGap
        }

        geo.laneSlotStart = laneSlotStart
        geo.laneSubRows = laneSubRows
        geo.barSubRow = barSubRow
        geo.plan = plan
        geo.signalY = signalY
        geo.plotBottom = max(geo.plotTop + 20, y + 6)
        geo.axisY = geo.plotBottom + axisGap
        return geo
    }
    // MARK: Markers

    /// Labels sit right of their own `at` line. A label takes the first row where no other label overlaps it and no
    /// `at` line passes through it, keeping 4 pt clear.
    static func placeMarkers(_ markers: [LanesModel.Marker], axis: Axis, measure: (String, Double, Bool) -> Double) -> [PlacedMarker] {
        let clearance = 4.0
        let unlabeledX = markers.filter { $0.label.isEmpty }.map { axis.x(for: $0.value) }
        var out: [PlacedMarker] = []
        for marker in markers.sorted(by: { $0.value < $1.value }) {
            let x = axis.x(for: marker.value)
            let w = marker.label.isEmpty ? 0 : measure(marker.label, 12, false)
            let labelX = x + markerLabelGap
            var row = 0
            if !marker.label.isEmpty {
                let fits = { (r: Int) -> Bool in
                    // Other labels in this row must not overlap.
                    for p in out where p.row == r && !p.marker.label.isEmpty {
                        if labelX - clearance < p.labelX + p.labelWidth && p.labelX - clearance < labelX + w { return false }
                    }
                    // Lines running down through this row: unlabeled `at` lines run from the top of the plot, labelled ones
                    // start under their own label. A line from a higher label must not cross this one.
                    for ux in unlabeledX where ux > labelX - clearance && ux < labelX + w + clearance { return false }
                    for p in out where p.row < r && p.x > labelX - clearance && p.x < labelX + w + clearance { return false }
                    // This line runs down past the labels in lower rows.
                    for p in out where p.row > r && !p.marker.label.isEmpty {
                        if x > p.labelX - clearance && x < p.labelX + p.labelWidth + clearance { return false }
                    }
                    return true
                }
                while !fits(row) { row += 1 }
            }
            out.append(PlacedMarker(marker: marker, x: x, labelY: margin + Double(row) * markerRowHeight + 7,
                                    row: row, labelWidth: w, labelX: labelX))
        }
        return out
    }
    // MARK: Mark Emission

    static func appendGridAndAxis(
        axis: Axis, geo: RowGeometry, blockers: [LanesGeo.Box],
        marks: inout [FlowScene.Mark], stepMarks: inout [[FlowScene.MarkState]]
    ) {
        // Vertical grid lines in .back, broken around outside text boxes.
        for tick in axis.ticks {
            let x = axis.x(for: tick.value)
            let d = LanesGeo.verticalLinePath(x: x, y0: geo.plotTop, y1: geo.axisY, avoiding: blockers, pad: 2)
            appendStatic(FlowScene.Mark(role: .grid, layer: .back), d: d, marks: &marks, stepMarks: &stepMarks)
        }
        // Horizontal axis baseline.
        let axisPath = "M\(FlowScene.n(axis.left)),\(FlowScene.n(geo.axisY))H\(FlowScene.n(axis.right))"
        appendStatic(FlowScene.Mark(role: .axis, layer: .front), d: axisPath, marks: &marks, stepMarks: &stepMarks)

        // Tick marks and labels.
        for tick in axis.ticks {
            let x = axis.x(for: tick.value)
            let tickD = "M\(FlowScene.n(x)),\(FlowScene.n(geo.axisY))V\(FlowScene.n(geo.axisY + tickLength))"
            appendStatic(FlowScene.Mark(role: .tick, layer: .front, x: x, y: geo.axisY + axisLabelOffset, anchor: "middle"),
                         d: tickD, text: tick.label, x: x, y: geo.axisY + axisLabelOffset, marks: &marks, stepMarks: &stepMarks)
        }

        // Axis unit label below the right end of the axis so it never collides with tick labels.
        if let unit = axis.unitText, !unit.isEmpty {
            let uy = geo.axisY + axisLabelOffset + unitHeight
            appendStatic(FlowScene.Mark(role: .note, layer: .front, x: axis.right, y: uy, anchor: "end"),
                         text: unit, x: axis.right, y: uy, marks: &marks, stepMarks: &stepMarks)
        }
    }
    static func appendLaneRows(
        _ model: LanesModel, geo: RowGeometry, axis: Axis, states: [FlowItemState],
        marks: inout [FlowScene.Mark], stepMarks: inout [[FlowScene.MarkState]]
    ) {
        for (i, lane) in model.lanes.enumerated() {
            let y = geo.laneY[i]
            let h = geo.laneHeights[i]
            let midY = y + h / 2
            // Subtle baseline separating adjacent lanes (omit after the final row when no signals follow).
            if i < model.lanes.count - 1 || !model.signals.isEmpty {
                let gap = geo.laneSlotStart[i] + geo.laneSubRows[i]
                let ruleY = geo.gapTop[gap] + geo.gapH[gap] / 2
                let ruleD = "M\(FlowScene.n(axis.left)),\(FlowScene.n(ruleY))H\(FlowScene.n(axis.right))"
                appendStatic(FlowScene.Mark(role: .grid, layer: .back), d: ruleD, marks: &marks, stepMarks: &stepMarks)
            }

            let labelX = axis.left - labelGap
            let labelMarkIdx = marks.count
            marks.append(FlowScene.Mark(role: .title, layer: .front, x: labelX, y: midY, anchor: "end"))
            for stepIdx in states.indices {
                let st = states[stepIdx].items[lane.itemIndex]
                stepMarks[stepIdx].append(FlowScene.MarkState(
                    on: st.visible, dim: st.dim, d: "", text: st.label,
                    x: labelX, y: st.tag.isEmpty ? midY : midY - 6, tone: st.tone?.rawValue, active: st.active
                ))
            }
            _ = labelMarkIdx

            // Optional lane tag underneath its label.
            let hasTag = states.contains { !$0.items[lane.itemIndex].tag.isEmpty }
            if hasTag {
                marks.append(FlowScene.Mark(role: .note, layer: .front, x: labelX, y: midY + 9, anchor: "end"))
                for stepIdx in states.indices {
                    let st = states[stepIdx].items[lane.itemIndex]
                    stepMarks[stepIdx].append(FlowScene.MarkState(
                        on: st.visible && !st.tag.isEmpty, dim: st.dim, d: "", text: st.tag,
                        x: labelX, y: midY + 9, tone: st.tone?.rawValue, active: st.active
                    ))
                }
            }
        }
    }
    static func appendMarkers(
        _ placedMarkers: [PlacedMarker], geo: RowGeometry, textBlockers: [LanesGeo.Box], states: [FlowItemState],
        marks: inout [FlowScene.Mark], stepMarks: inout [[FlowScene.MarkState]]
    ) {
        for pm in placedMarkers {
            let lineTop = pm.marker.label.isEmpty ? geo.plotTop : pm.labelY + 9
            // Exclude this marker's own label from its own stem? No, start below labelY + 9 so it cleanly stops under its text.
            let d = LanesGeo.verticalLinePath(x: pm.x, y0: lineTop, y1: geo.axisY, avoiding: textBlockers, pad: 2)
            marks.append(FlowScene.Mark(role: .leader, layer: .back, x: pm.x, y: pm.labelY, anchor: "middle"))
            for stepIdx in states.indices {
                let on = pm.marker.enter <= stepIdx
                stepMarks[stepIdx].append(FlowScene.MarkState(on: on, dim: false, d: d, text: "", x: pm.x, y: pm.labelY, active: true))
            }
            if !pm.marker.label.isEmpty {
                marks.append(FlowScene.Mark(role: .note, layer: .front, x: pm.labelX, y: pm.labelY, anchor: "start"))
                for stepIdx in states.indices {
                    let on = pm.marker.enter <= stepIdx
                    stepMarks[stepIdx].append(FlowScene.MarkState(
                        on: on, dim: false, d: "", text: pm.marker.label, x: pm.labelX, y: pm.labelY, active: true
                    ))
                }
            }
        }
    }
    static func appendStatic(
        _ mark: FlowScene.Mark, d: String = "", text: String = "", x: Double = 0, y: Double = 0,
        marks: inout [FlowScene.Mark], stepMarks: inout [[FlowScene.MarkState]]
    ) {
        marks.append(mark)
        let st = FlowScene.MarkState(on: true, dim: false, d: d, text: text, x: x, y: y, tone: nil, active: true)
        for i in stepMarks.indices {
            stepMarks[i].append(st)
        }
    }
}
