import Foundation

/// Lays out a `LanesModel` into a `FlowScene` with fixed axes and rows across all steps.
/// Keeps functions small and separated by job: row packing, bar labels, signals, markers, and dependency routing.
enum LanesLayout {
    private static let margin = 16.0
    private static let labelGap = 14.0
    private static let barHeight = 24.0
    private static let barRowGap = 8.0
    private static let laneGap = 16.0
    private static let barRadius = 3.0
    private static let barTextPad = 10.0
    private static let outsideLabelGap = 6.0
    private static let signalHeight = 24.0
    private static let signalRowGap = 14.0
    private static let markerRowHeight = 18.0
    private static let axisGap = 12.0
    private static let tickLength = 5.0
    private static let axisLabelOffset = 18.0
    private static let unitHeight = 18.0
    private static let trackSpacing = 7.0
    private static let maxPlotWidth = 620.0
    private static let minPlotWidth = 340.0

    private struct PlacedBar {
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

    private struct PlacedMarker {
        var marker: LanesModel.Marker
        var x: Double
        var labelY: Double
        var row: Int
        var labelWidth: Double

        var textBox: LanesGeo.Box {
            LanesGeo.textBox(x: x, y: labelY, width: labelWidth, size: 12, anchor: "middle")
        }
    }

    private struct Axis {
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

    private struct RowGeometry {
        var laneY: [Double] = []
        var laneHeights: [Double] = []
        var laneSubRows: [Int] = []
        var barSubRow: [Int] = []
        var signalY: [Double] = []
        var markerZoneTop: Double = 0
        var plotTop: Double = 0
        var plotBottom: Double = 0
        var axisY: Double = 0
    }

    static func build(_ model: LanesModel) -> FlowScene {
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
        let rawTicks = model.axisKind == .date
            ? LanesAxisMath.dateTicks(min: minVal, max: maxVal)
            : LanesAxisMath.numberTicks(min: minVal, max: maxVal)

        let axisLeft = margin + leftColWidth
        let preliminaryAxis = Axis(minVal: minVal, maxVal: maxVal, left: axisLeft, width: plotWidth,
                                   ticks: rawTicks, unitText: model.axisKind == .number ? model.doc.unit : nil)
        let ticks = LanesGeo.filterTicks(rawTicks, xFor: preliminaryAxis.x(for:))
        let axis = Axis(minVal: minVal, maxVal: maxVal, left: axisLeft, width: plotWidth,
                        ticks: ticks, unitText: model.axisKind == .number ? model.doc.unit : nil)

        let placedMarkers = placeMarkers(model.markers, axis: axis, measure: measure)
        let markerRows = (placedMarkers.map(\.row).max() ?? -1) + 1
        let geo = computeRows(model, markerRows: markerRows)
        let placedBars = placeBars(model, axis: axis, geo: geo, measure: measure)

        let placedSignals = model.signals.enumerated().map { i, sig in
            buildSignalGeometry(sig, yTop: geo.signalY[i], yBot: geo.signalY[i] + signalHeight, axis: axis, measure: measure)
        }

        // Collect all text boxes so vertical grid lines and `at` marker lines never pass through text.
        var allTextBoxes = placedMarkers.filter { !$0.marker.label.isEmpty }.map(\.textBox)
        for pb in placedBars {
            allTextBoxes.append(pb.box)
            if !pb.labelInside {
                allTextBoxes.append(pb.textBox)
            }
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

        let placedDeps = routeDependencies(model, placedBars: placedBars, geo: geo, axis: axis)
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

        appendGridAndAxis(axis: axis, geo: geo, blockers: allTextBoxes, marks: &marks, stepMarks: &stepMarks)
        appendLaneRows(model, geo: geo, axis: axis, states: states, marks: &marks, stepMarks: &stepMarks)
        appendMarkers(placedMarkers, geo: geo, textBlockers: allTextBoxes, states: states, marks: &marks, stepMarks: &stepMarks)
        appendSignals(model, placedSignals: placedSignals, axis: axis, geo: geo, states: states, marks: &marks, stepMarks: &stepMarks)
        appendBars(model, placedBars: placedBars, states: states, marks: &marks, stepMarks: &stepMarks)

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
        return FlowScene(
            x: bx, y: by, w: boundsW, h: bh,
            stepped: !model.doc.steps.isEmpty,
            titleWidth: titleWidth,
            edges: edges,
            marks: marks,
            steps: steps
        )
    }

    // MARK: Domain & Sizing

    private static func computeDomain(_ model: LanesModel) -> (Double, Double) {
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

    private static func computeLeftColumnWidth(_ model: LanesModel, measure: (String, Double, Bool) -> Double) -> Double {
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

    private static func computePlotWidth(_ model: LanesModel, minVal: Double, maxVal: Double) -> Double {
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

    private static func computeRows(_ model: LanesModel, markerRows: Int) -> RowGeometry {
        var geo = RowGeometry()
        geo.markerZoneTop = margin
        let markerZoneHeight = markerRows > 0 ? Double(markerRows) * markerRowHeight + 8 : 0
        geo.plotTop = geo.markerZoneTop + markerZoneHeight

        var laneSubRows = Array(repeating: 1, count: model.lanes.count)
        var barSubRow = Array(repeating: 0, count: model.bars.count)

        // Greedy interval packing per lane: overlapping bars take extra rows, touching bars share a row.
        for laneIdx in model.lanes.indices {
            let indices = model.bars.indices
                .filter { model.bars[$0].laneIndex == laneIdx }
                .sorted { a, b in
                    if model.bars[a].start != model.bars[b].start { return model.bars[a].start < model.bars[b].start }
                    return model.bars[a].end < model.bars[b].end
                }
            var rowEnds: [Double] = []
            for idx in indices {
                let bar = model.bars[idx]
                if let fit = rowEnds.firstIndex(where: { $0 <= bar.start + 1e-9 }) {
                    barSubRow[idx] = fit
                    rowEnds[fit] = bar.end
                } else {
                    barSubRow[idx] = rowEnds.count
                    rowEnds.append(bar.end)
                }
            }
            laneSubRows[laneIdx] = max(1, rowEnds.count)
        }

        let rowGap = model.dependencies.isEmpty ? barRowGap : 14.0
        let laneGapNow = model.dependencies.isEmpty ? laneGap : 22.0
        var y = geo.plotTop + 4
        var laneY: [Double] = []
        var laneHeights: [Double] = []
        for laneIdx in model.lanes.indices {
            let subCount = laneSubRows[laneIdx]
            let h = Double(subCount) * barHeight + Double(subCount - 1) * rowGap
            laneY.append(y)
            laneHeights.append(h)
            y += h + laneGapNow
        }

        var signalY: [Double] = []
        if !model.signals.isEmpty {
            if !model.lanes.isEmpty { y += 4 }
            for _ in model.signals.indices {
                signalY.append(y)
                y += signalHeight + signalRowGap
            }
            y -= signalRowGap
        } else if !model.lanes.isEmpty {
            y -= laneGapNow
        }

        geo.laneY = laneY
        geo.laneHeights = laneHeights
        geo.laneSubRows = laneSubRows
        geo.barSubRow = barSubRow
        geo.signalY = signalY
        geo.plotBottom = max(geo.plotTop + 20, y + 6)
        geo.axisY = geo.plotBottom + axisGap
        return geo
    }

    // MARK: Bar Labels

    private static func placeBars(_ model: LanesModel, axis: Axis, geo: RowGeometry, measure: (String, Double, Bool) -> Double) -> [PlacedBar] {
        var placed: [PlacedBar] = []
        placed.reserveCapacity(model.bars.count)
        var allBarBoxes: [LanesGeo.Box] = []
        let rowGap = model.dependencies.isEmpty ? barRowGap : 14.0

        for (i, bar) in model.bars.enumerated() {
            let sub = geo.barSubRow[i]
            let x0 = axis.x(for: bar.start)
            let x1 = axis.x(for: bar.end)
            let w = max(4.0, x1 - x0)
            let y = geo.laneY[bar.laneIndex] + Double(sub) * (barHeight + rowGap)
            let item = model.doc.items[bar.itemIndex]
            let origLabel = item.label
            let baseText = bar.customLabel ?? origLabel
            var labelW = measure(baseText, 12, true)
            for lbl in item.labels where lbl != origLabel {
                labelW = max(labelW, measure(lbl, 12, true))
            }
            for tag in item.tags where !tag.isEmpty {
                labelW = max(labelW, measure("\(baseText) · \(tag)", 12, true))
            }
            let inside = labelW + barTextPad <= w
            allBarBoxes.append(LanesGeo.Box(x0: x0, y0: y, x1: x0 + w, y1: y + barHeight))
            placed.append(PlacedBar(
                bar: bar, subRow: sub, x: x0, y: y, w: w, h: barHeight,
                label: baseText, labelInside: inside,
                labelX: x0 + w / 2, labelY: y + barHeight / 2,
                labelAnchor: "middle", labelWidth: labelW
            ))
        }

        // Place outside labels without overlapping any bar or another outside label.
        var occupiedTexts: [LanesGeo.Box] = []
        let order = placed.indices.sorted { placed[$0].x < placed[$1].x }
        for i in order where !placed[i].labelInside {
            let pb = placed[i]
            let cy = pb.y + pb.h / 2
            let candidates: [(x: Double, y: Double, anchor: String)] = [
                (pb.x + pb.w + outsideLabelGap, cy, "start"),
                (pb.x - outsideLabelGap, cy, "end"),
                (pb.x + pb.w / 2, pb.y - 9, "middle"),
                (pb.x + pb.w / 2, pb.y + pb.h + 10, "middle"),
            ]
            var chosen = candidates[0]
            var bestScore = Int.max
            for cand in candidates {
                let box = LanesGeo.textBox(x: cand.x, y: cand.y, width: pb.labelWidth, size: 12, anchor: cand.anchor)
                // Never cross into the lane label column on the left.
                if box.x0 < axis.left - 4 { continue }
                var hits = 0
                for otherBar in allBarBoxes.indices where otherBar != i && box.intersects(allBarBoxes[otherBar], pad: 1) { hits += 10 }
                for otherText in occupiedTexts where box.intersects(otherText, pad: 2) { hits += 10 }
                if cand.anchor == "middle" { hits += 2 }
                if hits < bestScore {
                    bestScore = hits
                    chosen = cand
                    if hits == 0 { break }
                }
            }
            // If every standard spot collided (e.g. very packed short bars), place in clear row above/below.
            if bestScore >= 10 {
                let rightX = pb.x + pb.w + outsideLabelGap
                if let clear = findClearOffset(x: rightX, baseY: cy, width: pb.labelWidth, anchor: "start",
                                               bars: allBarBoxes, excludeBar: i, texts: occupiedTexts) {
                    chosen = (clear.x, clear.y, clear.anchor)
                }
            }
            placed[i].labelX = chosen.x
            placed[i].labelY = chosen.y
            placed[i].labelAnchor = chosen.anchor
            occupiedTexts.append(placed[i].textBox)
        }
        return placed
    }

    private static func findClearOffset(
        x: Double, baseY: Double, width: Double, anchor: String,
        bars: [LanesGeo.Box], excludeBar: Int, texts: [LanesGeo.Box]
    ) -> (x: Double, y: Double, anchor: String)? {
        for shift in [16.0, -16.0, 28.0, -28.0, 40.0, -40.0] {
            let box = LanesGeo.textBox(x: x, y: baseY + shift, width: width, size: 12, anchor: anchor)
            let barHit = bars.indices.contains { $0 != excludeBar && box.intersects(bars[$0], pad: 1) }
            let textHit = texts.contains { box.intersects($0, pad: 2) }
            if !barHit && !textHit { return (x, baseY + shift, anchor) }
        }
        return nil
    }

    // MARK: Markers

    private static func placeMarkers(_ markers: [LanesModel.Marker], axis: Axis, measure: (String, Double, Bool) -> Double) -> [PlacedMarker] {
        var rowRights: [Double] = []
        var out: [PlacedMarker] = []
        let sorted = markers.sorted { $0.value < $1.value }
        for marker in sorted {
            let x = axis.x(for: marker.value)
            let w = marker.label.isEmpty ? 0 : measure(marker.label, 12, false)
            var row = 0
            if !marker.label.isEmpty {
                let left = x - w / 2
                if let fit = rowRights.firstIndex(where: { $0 + 8 <= left }) {
                    row = fit
                    rowRights[fit] = x + w / 2
                } else {
                    row = rowRights.count
                    rowRights.append(x + w / 2)
                }
            }
            let labelY = margin + Double(row) * markerRowHeight + 7
            out.append(PlacedMarker(marker: marker, x: x, labelY: labelY, row: row, labelWidth: w))
        }
        return out
    }

    // MARK: Dependency Routing

    /// Routes orthogonal end-to-start dependency arrows using dedicated track offsets
    /// so no arrow passes through a bar and no two arrows share a stretch.
    private static func routeDependencies(
        _ model: LanesModel,
        placedBars: [PlacedBar],
        geo: RowGeometry,
        axis: Axis
    ) -> [[FlowPoint]] {
        guard !model.dependencies.isEmpty else { return [] }
        let barBoxes = placedBars.map(\.box)
        let headRun = FlowMetrics.tipGap + FlowMetrics.headLength + 3.0 // keeps final horizontal run flush with arrowhead
        var usedHoriz: [(y: Double, x0: Double, x1: Double)] = []
        var usedVert: [(x: Double, y0: Double, y1: Double)] = []

        func isClearSegment(_ a: FlowPoint, _ b: FlowPoint, excludeA: Int, excludeB: Int) -> Bool {
            for idx in barBoxes.indices where idx != excludeA && idx != excludeB {
                if barBoxes[idx].padded(0.5).intersectsSegment(a, b) { return false }
            }
            return true
        }

        func isClearRoute(_ pts: [FlowPoint], excludeA: Int, excludeB: Int) -> Bool {
            for (a, b) in zip(pts, pts.dropFirst()) {
                if !isClearSegment(a, b, excludeA: excludeA, excludeB: excludeB) { return false }
            }
            return true
        }

        func sharesSegment(_ pts: [FlowPoint]) -> Bool {
            for (a, b) in zip(pts, pts.dropFirst()) {
                if abs(a.y - b.y) < 0.5 {
                    let lo = min(a.x, b.x), hi = max(a.x, b.x)
                    if usedHoriz.contains(where: { abs($0.y - a.y) < 3.5 && max(lo, $0.x0) < min(hi, $0.x1) - 0.5 }) { return true }
                } else if abs(a.x - b.x) < 0.5 {
                    let lo = min(a.y, b.y), hi = max(a.y, b.y)
                    if usedVert.contains(where: { abs($0.x - a.x) < 3.5 && max(lo, $0.y0) < min(hi, $0.y1) - 0.5 }) { return true }
                }
            }
            return false
        }

        func record(_ pts: [FlowPoint]) {
            for (a, b) in zip(pts, pts.dropFirst()) {
                if abs(a.y - b.y) < 0.5 {
                    usedHoriz.append((a.y, min(a.x, b.x), max(a.x, b.x)))
                } else if abs(a.x - b.x) < 0.5 {
                    usedVert.append((a.x, min(a.y, b.y), max(a.y, b.y)))
                }
            }
        }

        func freeHorizY(_ preferred: Double, x0: Double, x1: Double, step: Double, excludeA: Int, excludeB: Int) -> Double {
            let lo = min(x0, x1), hi = max(x0, x1)
            for k in 0..<24 {
                let sign: Double = k % 2 == 0 ? 1 : -1
                let dist = Double((k + 1) / 2) * step
                let cand = preferred + sign * dist
                let hitsBar = barBoxes.indices.contains { idx in
                    idx != excludeA && idx != excludeB
                        && cand > barBoxes[idx].y0 - 2 && cand < barBoxes[idx].y1 + 2
                        && hi > barBoxes[idx].x0 && lo < barBoxes[idx].x1
                }
                let hitsSeg = usedHoriz.contains { abs($0.y - cand) < 3.5 && max(lo, $0.x0) < min(hi, $0.x1) - 0.5 }
                if !hitsBar && !hitsSeg { return cand }
            }
            return preferred
        }

        func freeVertX(_ preferred: Double, y0: Double, y1: Double, step: Double,
                       excludeA: Int, excludeB: Int, minX: Double = -Double.infinity, maxX: Double = Double.infinity) -> Double {
            let lo = min(y0, y1), hi = max(y0, y1)
            for k in 0..<24 {
                let sign: Double = k % 2 == 0 ? 1 : -1
                let dist = Double((k + 1) / 2) * step
                let cand = preferred + sign * dist
                guard cand >= minX && cand <= maxX else { continue }
                let hitsBar = barBoxes.indices.contains { idx in
                    idx != excludeA && idx != excludeB
                        && cand > barBoxes[idx].x0 - 2 && cand < barBoxes[idx].x1 + 2
                        && hi > barBoxes[idx].y0 && lo < barBoxes[idx].y1
                }
                let hitsSeg = usedVert.contains { abs($0.x - cand) < 3.5 && max(lo, $0.y0) < min(hi, $0.y1) - 0.5 }
                if !hitsBar && !hitsSeg { return cand }
            }
            return min(maxX, max(minX, preferred))
        }

        func bestForwardRoute(start: FlowPoint, end: FlowPoint, dep: LanesModel.Dependency) -> [FlowPoint]? {
            if abs(start.y - end.y) < 1 && isClearSegment(start, end, excludeA: dep.fromBar, excludeB: dep.toBar) {
                let straight = [start, end]
                if !sharesSegment(straight) { return straight }
            }
            if end.x >= start.x + headRun + 4 {
                let idealMid = start.x + min(18, (end.x - start.x) / 2)
                for k in 0..<12 {
                    let sign: Double = k % 2 == 0 ? 1 : -1
                    let midX = idealMid + sign * Double((k + 1) / 2) * trackSpacing
                    guard midX > start.x + 4 && midX <= end.x - headRun else { continue }
                    let cand = [start, FlowPoint(x: midX, y: start.y), FlowPoint(x: midX, y: end.y), end]
                    if isClearRoute(cand, excludeA: dep.fromBar, excludeB: dep.toBar) && !sharesSegment(cand) {
                        return cand
                    }
                }
            }
            return nil
        }

        func bestDetourRoute(start: FlowPoint, end: FlowPoint, src: PlacedBar, dst: PlacedBar, dep: LanesModel.Dependency) -> [FlowPoint] {
            let gutterBase = dst.y >= src.y ? src.y + src.h + 7 : src.y - 7
            let touchesRight = barBoxes.indices.contains { idx in
                idx != dep.fromBar
                    && abs(barBoxes[idx].x0 - start.x) < 1.5
                    && barBoxes[idx].y0 < src.y + src.h
                    && barBoxes[idx].y1 > src.y
            }
            let exitStart = touchesRight
                ? FlowPoint(x: start.x, y: dst.y >= src.y ? src.y + src.h : src.y)
                : start
            let exitX = touchesRight
                ? start.x
                : freeVertX(start.x + 8, y0: start.y, y1: gutterBase, step: trackSpacing,
                            excludeA: dep.fromBar, excludeB: dep.toBar, minX: start.x + 2)
            let entryX = freeVertX(end.x - headRun, y0: gutterBase, y1: end.y, step: trackSpacing,
                                   excludeA: dep.fromBar, excludeB: dep.toBar, maxX: end.x - headRun)

            var yCandidates: [Double] = [gutterBase]
            if dst.y > src.y {
                yCandidates.append(dst.y - 7)
                yCandidates.append((src.y + src.h + dst.y) / 2)
            } else if src.y > dst.y {
                yCandidates.append(dst.y + dst.h + 7)
                yCandidates.append((dst.y + dst.h + src.y) / 2)
            }

            // If bars lie directly between source and target vertically, detour cleanly around their left or right side.
            let blocking = barBoxes.indices.filter { idx in
                idx != dep.fromBar && idx != dep.toBar
                    && barBoxes[idx].y0 < max(exitStart.y, end.y)
                    && barBoxes[idx].y1 > min(exitStart.y, end.y)
                    && barBoxes[idx].x0 < max(exitX, entryX) + 2
                    && barBoxes[idx].x1 > min(exitX, entryX) - 2
            }
            if !blocking.isEmpty {
                let minBlkX = blocking.map { barBoxes[$0].x0 }.min() ?? entryX
                let maxBlkX = blocking.map { barBoxes[$0].x1 }.max() ?? exitX
                let sideLeft = max(axis.left + 2, minBlkX - 8)
                let sideRight = maxBlkX + 8
                let orderedSides = abs(sideLeft - end.x) <= abs(sideRight - end.x) ? [sideLeft, sideRight] : [sideRight, sideLeft]
                for sideX in orderedSides {
                    let sX = freeVertX(sideX, y0: gutterBase, y1: end.y, step: trackSpacing, excludeA: dep.fromBar, excludeB: dep.toBar)
                    for baseY in yCandidates {
                        let tY = freeHorizY(baseY, x0: exitX, x1: sX, step: trackSpacing, excludeA: dep.fromBar, excludeB: dep.toBar)
                        if sX <= end.x - headRun {
                            let cand = touchesRight
                                ? [exitStart, FlowPoint(x: exitX, y: tY), FlowPoint(x: sX, y: tY), FlowPoint(x: sX, y: end.y), end]
                                : [exitStart, FlowPoint(x: exitX, y: exitStart.y), FlowPoint(x: exitX, y: tY),
                                   FlowPoint(x: sX, y: tY), FlowPoint(x: sX, y: end.y), end]
                            if isClearRoute(cand, excludeA: dep.fromBar, excludeB: dep.toBar) && !sharesSegment(cand) {
                                return cand
                            }
                        } else {
                            let lowerBase = end.y > src.y ? dst.y - 7 : dst.y + dst.h + 7
                            let lowerY = freeHorizY(lowerBase, x0: sX, x1: entryX, step: trackSpacing, excludeA: dep.fromBar, excludeB: dep.toBar)
                            let cand = touchesRight
                                ? [exitStart, FlowPoint(x: exitX, y: tY), FlowPoint(x: sX, y: tY),
                                   FlowPoint(x: sX, y: lowerY), FlowPoint(x: entryX, y: lowerY), FlowPoint(x: entryX, y: end.y), end]
                                : [exitStart, FlowPoint(x: exitX, y: exitStart.y), FlowPoint(x: exitX, y: tY),
                                   FlowPoint(x: sX, y: tY), FlowPoint(x: sX, y: lowerY),
                                   FlowPoint(x: entryX, y: lowerY), FlowPoint(x: entryX, y: end.y), end]
                            if isClearRoute(cand, excludeA: dep.fromBar, excludeB: dep.toBar) && !sharesSegment(cand) {
                                return cand
                            }
                        }
                    }
                }
            }

            for baseY in yCandidates {
                let trackY = freeHorizY(baseY, x0: entryX, x1: exitX, step: trackSpacing, excludeA: dep.fromBar, excludeB: dep.toBar)
                let cand = touchesRight
                    ? [exitStart, FlowPoint(x: exitX, y: trackY), FlowPoint(x: entryX, y: trackY), FlowPoint(x: entryX, y: end.y), end]
                    : [exitStart, FlowPoint(x: exitX, y: exitStart.y), FlowPoint(x: exitX, y: trackY),
                       FlowPoint(x: entryX, y: trackY), FlowPoint(x: entryX, y: end.y), end]
                if isClearRoute(cand, excludeA: dep.fromBar, excludeB: dep.toBar) && !sharesSegment(cand) {
                    return cand
                }
            }

            let trackY = freeHorizY(gutterBase, x0: entryX, x1: exitX, step: trackSpacing, excludeA: dep.fromBar, excludeB: dep.toBar)
            return touchesRight
                ? [exitStart, FlowPoint(x: exitX, y: trackY), FlowPoint(x: entryX, y: trackY), FlowPoint(x: entryX, y: end.y), end]
                : [exitStart, FlowPoint(x: exitX, y: exitStart.y), FlowPoint(x: exitX, y: trackY),
                   FlowPoint(x: entryX, y: trackY), FlowPoint(x: entryX, y: end.y), end]
        }

        var routes: [[FlowPoint]] = []
        routes.reserveCapacity(model.dependencies.count)
        for (depIdx, dep) in model.dependencies.enumerated() {
            let src = placedBars[dep.fromBar]
            let dst = placedBars[dep.toBar]
            let offsetY = Double((depIdx % 3) - 1) * 3.0
            let start = FlowPoint(x: src.x + src.w, y: src.y + src.h / 2 + offsetY)
            let end = FlowPoint(x: dst.x, y: dst.y + dst.h / 2 + offsetY)

            let pts = bestForwardRoute(start: start, end: end, dep: dep)
                ?? bestDetourRoute(start: start, end: end, src: src, dst: dst, dep: dep)
            record(pts)
            routes.append(pts)
        }
        return routes
    }

    // MARK: Mark Emission

    private static func appendGridAndAxis(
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

    private static func appendLaneRows(
        _ model: LanesModel, geo: RowGeometry, axis: Axis, states: [FlowItemState],
        marks: inout [FlowScene.Mark], stepMarks: inout [[FlowScene.MarkState]]
    ) {
        let laneGapNow = model.dependencies.isEmpty ? laneGap : 22.0
        for (i, lane) in model.lanes.enumerated() {
            let y = geo.laneY[i]
            let h = geo.laneHeights[i]
            let midY = y + h / 2
            // Subtle baseline separating adjacent lanes (omit after the final row when no signals follow).
            if i < model.lanes.count - 1 || !model.signals.isEmpty {
                let ruleY = y + h + laneGapNow / 2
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

    private static func appendMarkers(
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
                marks.append(FlowScene.Mark(role: .note, layer: .front, x: pm.x, y: pm.labelY, anchor: "middle"))
                for stepIdx in states.indices {
                    let on = pm.marker.enter <= stepIdx
                    stepMarks[stepIdx].append(FlowScene.MarkState(
                        on: on, dim: false, d: "", text: pm.marker.label, x: pm.x, y: pm.labelY, active: true
                    ))
                }
            }
        }
    }

    private static func appendSignals(
        _ model: LanesModel, placedSignals: [SignalGeometry], axis: Axis, geo: RowGeometry, states: [FlowItemState],
        marks: inout [FlowScene.Mark], stepMarks: inout [[FlowScene.MarkState]]
    ) {
        for (i, sig) in model.signals.enumerated() {
            let yTop = geo.signalY[i]
            let yBot = yTop + signalHeight
            let yMid = (yTop + yBot) / 2
            let labelX = axis.left - labelGap

            marks.append(FlowScene.Mark(role: .title, layer: .front, x: labelX, y: yMid, anchor: "end"))
            for stepIdx in states.indices {
                let st = states[stepIdx].items[sig.itemIndex]
                stepMarks[stepIdx].append(FlowScene.MarkState(
                    on: sig.enter <= stepIdx && st.visible, dim: st.dim, d: "", text: st.label,
                    x: labelX, y: yMid, tone: st.tone?.rawValue, active: st.active
                ))
            }

            let built = placedSignals[i]
            // Bus fills.
            if !built.busFill.isEmpty {
                marks.append(FlowScene.Mark(role: .band, layer: .back))
                for stepIdx in states.indices {
                    let st = states[stepIdx].items[sig.itemIndex]
                    let tone = st.tone?.rawValue ?? "n3"
                    stepMarks[stepIdx].append(FlowScene.MarkState(
                        on: sig.enter <= stepIdx && st.visible, dim: st.dim, d: built.busFill, tone: tone, active: st.active
                    ))
                }
            }
            // Crisp waveform line (binary + bus edges).
            marks.append(FlowScene.Mark(role: .line, layer: .front))
            for stepIdx in states.indices {
                let st = states[stepIdx].items[sig.itemIndex]
                stepMarks[stepIdx].append(FlowScene.MarkState(
                    on: sig.enter <= stepIdx && st.visible, dim: st.dim, d: built.linePath, tone: st.tone?.rawValue, active: st.active
                ))
            }
            // Bus labels.
            for busLabel in built.labels {
                marks.append(FlowScene.Mark(role: .value, layer: .front, x: busLabel.x, y: busLabel.y, anchor: "middle"))
                for stepIdx in states.indices {
                    let st = states[stepIdx].items[sig.itemIndex]
                    stepMarks[stepIdx].append(FlowScene.MarkState(
                        on: sig.enter <= stepIdx && st.visible, dim: st.dim, d: "", text: busLabel.text,
                        x: busLabel.x, y: busLabel.y, tone: st.tone?.rawValue, active: st.active
                    ))
                }
            }
        }
    }

    private struct SignalGeometry {
        var linePath: String
        var busFill: String
        var labels: [(x: Double, y: Double, width: Double, text: String)]
    }

    private static func buildSignalGeometry(_ sig: LanesModel.Signal, yTop: Double, yBot: Double, axis: Axis,
                                            measure: (String, Double, Bool) -> Double) -> SignalGeometry {
        let yMid = (yTop + yBot) / 2
        let slant = min(4.0, (axis.x(for: 1) - axis.x(for: 0)) * 0.2)
        var lineD = ""
        var fillD = ""
        var labels: [(x: Double, y: Double, width: Double, text: String)] = []

        var i = 0
        var prevLevel: Double?
        while i < sig.values.count {
            let val = sig.values[i]
            let isBin = val == "0" || val == "1"
            let x0 = axis.x(for: Double(i))

            if isBin {
                let y = val == "1" ? yTop : yBot
                let x1 = axis.x(for: Double(i + 1))
                if let prev = prevLevel {
                    if abs(prev - y) > 0.1 {
                        lineD += "V\(FlowScene.n(y))"
                    }
                    lineD += "H\(FlowScene.n(x1))"
                } else {
                    lineD += "M\(FlowScene.n(x0)),\(FlowScene.n(y))H\(FlowScene.n(x1))"
                }
                prevLevel = y
                i += 1
            } else {
                // Merge consecutive identical bus values into one hexagonal segment.
                var j = i + 1
                while j < sig.values.count && sig.values[j] == val { j += 1 }
                let x1 = axis.x(for: Double(j))
                let s = min(slant, (x1 - x0) / 4)
                let hex = "M\(FlowScene.n(x0)),\(FlowScene.n(yMid))"
                    + "L\(FlowScene.n(x0 + s)),\(FlowScene.n(yTop))"
                    + "H\(FlowScene.n(x1 - s))"
                    + "L\(FlowScene.n(x1)),\(FlowScene.n(yMid))"
                    + "L\(FlowScene.n(x1 - s)),\(FlowScene.n(yBot))"
                    + "H\(FlowScene.n(x0 + s))Z"
                lineD += hex
                fillD += hex
                let labelW = measure(val, 12, false)
                if labelW + 8 <= (x1 - x0) {
                    labels.append(((x0 + x1) / 2, yMid, labelW, val))
                } else {
                    labels.append(((x0 + x1) / 2, yTop - 8, labelW, val))
                }
                prevLevel = nil
                i = j
            }
        }
        return SignalGeometry(linePath: lineD, busFill: fillD, labels: labels)
    }

    private static func appendBars(
        _ model: LanesModel, placedBars: [PlacedBar], states: [FlowItemState],
        marks: inout [FlowScene.Mark], stepMarks: inout [[FlowScene.MarkState]]
    ) {
        for pb in placedBars {
            let rectD = LanesGeo.roundedRectPath(x: pb.x, y: pb.y, w: pb.w, h: pb.h, r: barRadius)
            let origLabel = model.doc.items[pb.bar.itemIndex].label
            // Band (fill) in .back
            marks.append(FlowScene.Mark(role: .band, layer: .back))
            for stepIdx in states.indices {
                let st = states[stepIdx].items[pb.bar.itemIndex]
                let on = pb.bar.enter <= stepIdx && st.visible
                let tone = st.tone?.rawValue ?? "n3"
                stepMarks[stepIdx].append(FlowScene.MarkState(on: on, dim: st.dim, d: rectD, tone: tone, active: st.active))
            }
            // Frame (border) in .front
            marks.append(FlowScene.Mark(role: .frame, layer: .front))
            for stepIdx in states.indices {
                let st = states[stepIdx].items[pb.bar.itemIndex]
                let on = pb.bar.enter <= stepIdx && st.visible
                stepMarks[stepIdx].append(FlowScene.MarkState(on: on, dim: st.dim, d: rectD, tone: st.tone?.rawValue, active: st.active))
            }
            // Label in .front
            marks.append(FlowScene.Mark(role: .value, layer: .front, x: pb.labelX, y: pb.labelY, anchor: pb.labelAnchor))
            for stepIdx in states.indices {
                let st = states[stepIdx].items[pb.bar.itemIndex]
                let on = pb.bar.enter <= stepIdx && st.visible
                let baseText = st.label != origLabel ? st.label : (pb.bar.customLabel ?? st.label)
                let text = st.tag.isEmpty ? baseText : "\(baseText) · \(st.tag)"
                stepMarks[stepIdx].append(FlowScene.MarkState(
                    on: on, dim: st.dim, d: "", text: text, x: pb.labelX, y: pb.labelY, tone: st.tone?.rawValue, active: st.active
                ))
            }
        }
    }

    private static func buildDependencyEdges(
        _ model: LanesModel, placedDeps: [[FlowPoint]], states: [FlowItemState]
    ) -> ([FlowScene.Edge], [[FlowScene.EdgeState]]) {
        var edges: [FlowScene.Edge] = []
        var stepEdges: [[FlowScene.EdgeState]] = Array(repeating: [], count: states.count)

        for (i, dep) in model.dependencies.enumerated() {
            let pts = placedDeps[i]
            edges.append(FlowScene.Edge(
                lineHi: FlowScene.line(pts, trimStart: false, trimEnd: true),
                lineLo: FlowScene.line(pts, trimStart: true, trimEnd: false),
                lineBoth: FlowScene.line(pts, trimStart: true, trimEnd: true),
                lineNone: FlowScene.line(pts, trimStart: false, trimEnd: false),
                headHi: FlowScene.head(pts, atEnd: true),
                headLo: FlowScene.head(pts, atEnd: false),
                lx: 0, ly: 0, anchor: "start", solid: true, inGroup: false
            ))
            let srcBar = model.bars[dep.fromBar]
            let dstBar = model.bars[dep.toBar]
            for stepIdx in states.indices {
                let sSt = states[stepIdx].items[srcBar.itemIndex]
                let dSt = states[stepIdx].items[dstBar.itemIndex]
                let on = dep.enter <= stepIdx && srcBar.enter <= stepIdx && dstBar.enter <= stepIdx && sSt.visible && dSt.visible
                let dim = sSt.dim && dSt.dim
                let live = sSt.tone == .accent || dSt.tone == .accent
                stepEdges[stepIdx].append(FlowScene.EdgeState(on: on, dim: dim, live: live, label: "", heads: "hi"))
            }
        }
        return (edges, stepEdges)
    }

    private static func appendStatic(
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
