import Foundation

extension Plot2D {
    typealias Segment = (x0: Double, y0: Double, x1: Double, y1: Double)
    /// A curve or line segment with the index of the item that draws it; rules use -1.
    typealias OwnedSegment = (owner: Int, x0: Double, y0: Double, x1: Double, y1: Double)
    typealias DotObstacle = (x: Double, y: Double, r: Double)

    struct Bounds {
        var minX: Double
        var maxX: Double
        var minY: Double
        var maxY: Double
    }

    struct DynamicSlots {
        var primaryStart: Int
        var areaSlot: [Int: Int] = [:]
        var areaLeaderSlot: [Int: Int] = [:]
        var primarySlot: [Int: Int] = [:]
        var stairClosedSlot: [Int: Int] = [:]
        var stairOpenSlot: [Int: Int] = [:]
        var labelSlot: [Int: Int] = [:]
        var tagSlot: [Int: Int] = [:]
        var dynamicCount: Int = 0
    }

    // MARK: Scales across all steps

    static func payload(for numbers: [Double], in payloads: [Payload]) -> Payload? {
        guard let raw = numbers.first, raw.isFinite else { return nil }
        let idx = Int(raw)
        return payloads.indices.contains(idx) ? payloads[idx] : nil
    }

    static func resolveScales(_ model: inout PlotModel) -> (x: PlotAxes.Scale, y: PlotAxes.Scale)? {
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

    // MARK: Layout passes

    static func layout(_ model: PlotModel, xScale: PlotAxes.Scale, yScale: PlotAxes.Scale) -> FlowScene {
        let doc = model.doc
        let allStates = doc.states()

        let yTickTexts = yScale.ticks.map { PlotAxes.formatTick($0, step: yScale.step) }
        let maxYTickW = yTickTexts.map { FlowText.width($0, size: 12, medium: false) }.max() ?? 16
        let leftPad = max(44.0, maxYTickW + 14)
        let topPad = model.yAxis?.title != nil ? 34.0 : 18.0
        let plotRect = PlotAxes.Rect(x: leftPad, y: topPad, w: plotW, h: plotH)

        func mapX(_ x: Double) -> Double {
            plotRect.left + (x - xScale.min) / (xScale.max - xScale.min) * plotRect.w
        }
        func mapY(_ y: Double) -> Double {
            plotRect.bottom - (y - yScale.min) / (yScale.max - yScale.min) * plotRect.h
        }

        var marks: [FlowScene.Mark] = []
        var bounds = Bounds(minX: 0.0, maxX: plotRect.right + 16, minY: plotRect.top - 8, maxY: plotRect.bottom + 26)
        let staticPass = buildAxesAndGrid(
            model: model, xScale: xScale, yScale: yScale,
            plotRect: plotRect, mapX: mapX, mapY: mapY,
            marks: &marks, bounds: &bounds
        )
        let slots = allocateDynamicSlots(items: doc.items, kinds: model.kinds, marks: &marks)

        // Pick a primary untoned series index for crisp ink contrast.
        let firstStrokeIdx = doc.items.firstIndex {
            let k = model.kinds[$0.id]
            return k == .curve || k == .line || k == .stairs
        }

        var stepMarkLists: [[FlowScene.MarkState]] = []
        var prevAreaPlacements: [Int: AreaPlacement] = [:]
        var seriesCache: [Int: (state: FlowItemState.Item, output: SeriesOutput)] = [:]
        stepMarkLists.reserveCapacity(allStates.count)

        for stepState in allStates {
            let itemStates = stepState.items
            var dyn = Array(repeating: FlowScene.MarkState(on: false), count: slots.dynamicCount)
            var placedRects = staticPass.reservedRects
            let stateByID = Dictionary(uniqueKeysWithValues: zip(doc.items.map(\.id), itemStates))

            let areaLabels = layoutAreas(
                model: model, itemStates: itemStates, stateByID: stateByID,
                xScale: xScale, plotRect: plotRect, mapX: mapX, mapY: mapY,
                slots: slots, dyn: &dyn
            )
            let seriesPass = layoutSeries(
                model: model, itemStates: itemStates, firstStrokeIdx: firstStrokeIdx,
                xScale: xScale, yScale: yScale, plotRect: plotRect, mapX: mapX, mapY: mapY,
                slots: slots, dyn: &dyn, cache: &seriesCache
            )
            placeRightLabels(
                seriesPass.rightLabels, plotRect: plotRect,
                slots: slots, marks: &marks, dyn: &dyn, placedRects: &placedRects, bounds: &bounds
            )
            placeRuleLabels(
                seriesPass.ruleLabels, plotRect: plotRect,
                slots: slots, marks: &marks, dyn: &dyn, placedRects: &placedRects, bounds: &bounds
            )
            placeAreaLabels(
                areaLabels, plotRect: plotRect, mapX: mapX, mapY: mapY,
                strokeSegs: seriesPass.segs, gridSegs: staticPass.gridSegs, dots: seriesPass.dots,
                slots: slots, marks: &marks, dyn: &dyn, placedRects: &placedRects, bounds: &bounds,
                previous: &prevAreaPlacements
            )

            stepMarkLists.append(staticPass.states + dyn)
        }

        let bx = (bounds.minX - margin).rounded(.down)
        let by = (bounds.minY - margin).rounded(.down)
        let bw = ((bounds.maxX + margin) - bx).rounded(.up)
        let bh = ((bounds.maxY + margin) - by).rounded(.up)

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

    private static func buildAxesAndGrid(
        model: PlotModel,
        xScale: PlotAxes.Scale,
        yScale: PlotAxes.Scale,
        plotRect: PlotAxes.Rect,
        mapX: (Double) -> Double,
        mapY: (Double) -> Double,
        marks: inout [FlowScene.Mark],
        bounds: inout Bounds
    ) -> (states: [FlowScene.MarkState], reservedRects: [PlotAxes.Rect], gridSegs: [Segment]) {
        var staticStates: [FlowScene.MarkState] = []
        var reservedRects: [PlotAxes.Rect] = []
        var gridSegs: [Segment] = []

        // Horizontal gridlines.
        for tv in yScale.ticks {
            let py = mapY(tv)
            guard py >= plotRect.top - 0.5 && py <= plotRect.bottom + 0.5 else { continue }
            if abs(py - plotRect.bottom) < 0.5 { continue }
            let d = "M\(FlowScene.n(plotRect.left)),\(FlowScene.n(py))L\(FlowScene.n(plotRect.right)),\(FlowScene.n(py))"
            marks.append(.init(role: .grid, layer: .back))
            staticStates.append(.init(on: true, d: d, active: false))
            gridSegs.append((plotRect.left, py, plotRect.right, py))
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
            bounds.minX = min(bounds.minX, px - tw / 2)
            bounds.maxX = max(bounds.maxX, px + tw / 2)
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
            bounds.minX = min(bounds.minX, lx - tw)
            bounds.minY = min(bounds.minY, py - 8)
        }

        // Y axis title level above the axis.
        if let yTitle = model.yAxis?.title {
            let tx = max(margin, plotRect.left - 18)
            let ty = plotRect.top - 16
            let tw = FlowText.width(yTitle, size: 12, medium: false)
            marks.append(.init(role: .note, layer: .front, x: tx, y: ty, anchor: "start"))
            staticStates.append(.init(on: true, text: yTitle, x: tx, y: ty, active: false))
            reservedRects.append(.init(x: tx, y: ty - 8, w: tw, h: 16))
            bounds.minX = min(bounds.minX, tx)
            bounds.maxX = max(bounds.maxX, tx + tw)
            bounds.minY = min(bounds.minY, ty - 10)
        }

        // X axis title centered below ticks.
        if let xTitle = model.xAxis?.title {
            let tx = plotRect.left + plotRect.w / 2
            let ty = plotRect.bottom + 34
            let tw = FlowText.width(xTitle, size: 12, medium: false)
            marks.append(.init(role: .note, layer: .front, x: tx, y: ty, anchor: "middle"))
            staticStates.append(.init(on: true, text: xTitle, x: tx, y: ty, active: false))
            reservedRects.append(.init(x: tx - tw / 2, y: ty - 8, w: tw, h: 16))
            bounds.minX = min(bounds.minX, tx - tw / 2)
            bounds.maxX = max(bounds.maxX, tx + tw / 2)
            bounds.maxY = max(bounds.maxY, ty + 10)
        }

        return (staticStates, reservedRects, gridSegs)
    }

    private static func allocateDynamicSlots(
        items: [FlowItem],
        kinds: [String: Kind],
        marks: inout [FlowScene.Mark]
    ) -> DynamicSlots {
        var slots = DynamicSlots(primaryStart: marks.count)

        // Put area fills first (back layer) so curves always draw cleanly on top.
        for (i, item) in items.enumerated() where kinds[item.id] == .area {
            slots.areaSlot[i] = marks.count
            marks.append(.init(role: .band, layer: .back))
        }
        // Closed stair dots sit behind the line so each horizontal segment visibly joins its dot.
        for (i, item) in items.enumerated() where kinds[item.id] == .stairs {
            slots.stairClosedSlot[i] = marks.count
            marks.append(.init(role: .dot, layer: .front))
        }
        for (i, item) in items.enumerated() where kinds[item.id] != .area {
            let kind = kinds[item.id]!
            slots.primarySlot[i] = marks.count
            marks.append(.init(role: kind == .points ? .dot : .line, layer: .front))
        }
        for (i, item) in items.enumerated() where kinds[item.id] == .stairs {
            slots.stairOpenSlot[i] = marks.count
            marks.append(.init(role: .frame, layer: .front))
        }
        for (i, item) in items.enumerated() where kinds[item.id] == .area {
            slots.areaLeaderSlot[i] = marks.count
            marks.append(.init(role: .leader, layer: .front))
            marks.append(.init(role: .dot, layer: .front))
        }
        for i in items.indices {
            slots.labelSlot[i] = marks.count
            marks.append(.init(role: .title, layer: .front, anchor: "start"))
        }
        for i in items.indices {
            slots.tagSlot[i] = marks.count
            marks.append(.init(role: .note, layer: .front, anchor: "start"))
        }
        slots.dynamicCount = marks.count - slots.primaryStart
        return slots
    }

    private static func layoutAreas(
        model: PlotModel,
        itemStates: [FlowItemState.Item],
        stateByID: [String: FlowItemState.Item],
        xScale: PlotAxes.Scale,
        plotRect: PlotAxes.Rect,
        mapX: (Double) -> Double,
        mapY: (Double) -> Double,
        slots: DynamicSlots,
        dyn: inout [FlowScene.MarkState]
    ) -> [AreaCandidate] {
        var areaLabels: [AreaCandidate] = []
        for (i, item) in model.doc.items.enumerated() where model.kinds[item.id] == .area {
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
            guard !d.isEmpty, let slot = slots.areaSlot[i] else { continue }
            dyn[slot - slots.primaryStart] = .init(on: true, dim: rs.dim, d: d, tone: rs.tone?.rawValue, active: rs.active)

            let labelW = FlowText.width(rs.label, size: 14, medium: true)
            let tagW = rs.tag.isEmpty ? 0 : FlowText.width(rs.tag, size: 12, medium: false)
            let h = rs.tag.isEmpty ? 16.0 : 30.0
            let boundary = [firstID, secondID].compactMap { $0 }.compactMap { id in model.doc.items.firstIndex { $0.id == id } }
            areaLabels.append(AreaCandidate(
                seriesIdx: i, text: rs.label, tag: rs.tag, boundary: boundary,
                dim: rs.dim, tone: rs.tone?.rawValue, active: rs.active,
                height: h, width: max(labelW, tagW),
                upperPts: upperPts, lowerPts: lowerPts,
                clampedLo: clampedLo, clampedHi: clampedHi,
                anchorX: anchorX, anchorY: anchorY
            ))
        }
        return areaLabels
    }

    /// What one series draws in one step. A series whose state did not change since the last step reuses it.
    struct SeriesOutput {
        var marks: [(slot: Int, state: FlowScene.MarkState)] = []
        var rightLabels: [CandidateLabel] = []
        var ruleLabels: [CandidateLabel] = []
        var segs: [OwnedSegment] = []
        var dots: [DotObstacle] = []
    }

    private static func layoutSeries(
        model: PlotModel,
        itemStates: [FlowItemState.Item],
        firstStrokeIdx: Int?,
        xScale: PlotAxes.Scale,
        yScale: PlotAxes.Scale,
        plotRect: PlotAxes.Rect,
        mapX: (Double) -> Double,
        mapY: (Double) -> Double,
        slots: DynamicSlots,
        dyn: inout [FlowScene.MarkState],
        cache: inout [Int: (state: FlowItemState.Item, output: SeriesOutput)]
    ) -> SeriesOutput {
        var all = SeriesOutput()
        for (i, item) in model.doc.items.enumerated() where model.kinds[item.id] != .area {
            let rs = itemStates[i]
            let out: SeriesOutput
            if let hit = cache[i], hit.state == rs {
                out = hit.output
            } else {
                out = layoutItem(
                    i, kind: model.kinds[item.id]!, rs: rs, model: model, firstStrokeIdx: firstStrokeIdx,
                    xScale: xScale, yScale: yScale, plotRect: plotRect, mapX: mapX, mapY: mapY, slots: slots
                )
                cache[i] = (rs, out)
            }
            for m in out.marks { dyn[m.slot - slots.primaryStart] = m.state }
            all.rightLabels += out.rightLabels
            all.ruleLabels += out.ruleLabels
            all.segs += out.segs
            all.dots += out.dots
        }
        return all
    }

    private static func layoutItem(
        _ i: Int,
        kind: Kind,
        rs: FlowItemState.Item,
        model: PlotModel,
        firstStrokeIdx: Int?,
        xScale: PlotAxes.Scale,
        yScale: PlotAxes.Scale,
        plotRect: PlotAxes.Rect,
        mapX: (Double) -> Double,
        mapY: (Double) -> Double,
        slots: DynamicSlots
    ) -> SeriesOutput {
        var out = SeriesOutput()
        guard rs.visible, let slot = slots.primarySlot[i],
              let p = payload(for: rs.numbers, in: model.payloads) else { return out }
        let tone = rs.tone?.rawValue
        // Keep first untoned stroke series in ink so multiple series stay readable.
        let strokeActive = rs.active && (tone != nil || model.doc.steps.isEmpty ? (i == firstStrokeIdx || model.doc.items.count <= 2) : true)

        func setMark(_ s: Int, _ st: FlowScene.MarkState) { out.marks.append((s, st)) }
        func makeLabel(index i: Int, rs: FlowItemState.Item, idealX: Double, idealY: Double, isRightEdge: Bool) -> CandidateLabel {
            let w = max(FlowText.width(rs.label, size: 14, medium: true),
                        rs.tag.isEmpty ? 0 : FlowText.width(rs.tag, size: 12, medium: false))
            let h = rs.tag.isEmpty ? 16.0 : 30.0
            return CandidateLabel(
                seriesIdx: i, text: rs.label, tag: rs.tag,
                idealX: idealX, idealY: idealY, isRightEdge: isRightEdge,
                dim: rs.dim, tone: rs.tone?.rawValue, active: rs.active, height: h, width: w
            )
        }

        switch p {
        case .expr(let expr):
            let raw = (0..<curveSamples).map { k -> (x: Double, y: Double) in
                let x = xScale.min + (xScale.max - xScale.min) * Double(k) / Double(curveSamples - 1)
                return (x, expr.evaluate(x: x))
            }
            let runs = splitCurveRuns(raw, xScale: xScale, yScale: yScale, mapX: mapX, mapY: mapY, clipRect: plotRect)
            for run in runs {
                for k in 1..<run.count { out.segs.append((i, run[k - 1].x, run[k - 1].y, run[k].x, run[k].y)) }
            }
            let d = PlotAxes.polylinePath(runs)
            guard !d.isEmpty else { return out }
            setMark(slot, .init(on: true, dim: rs.dim, d: d, tone: tone, active: strokeActive))
            if let anchor = pickCurveLabelAnchor(runs: runs, plotRect: plotRect) {
                out.rightLabels.append(makeLabel(index: i, rs: rs, idealX: anchor.x, idealY: anchor.y, isRightEdge: true))
            }

        case .pts(let pts):
            switch kind {
            case .line:
                let mapped = pts.map { (mapX($0.x), mapY($0.y)) }
                let runs = PlotAxes.clipPolyline(mapped, to: plotRect)
                for run in runs {
                    for k in 1..<run.count { out.segs.append((i, run[k - 1].x, run[k - 1].y, run[k].x, run[k].y)) }
                }
                let d = PlotAxes.polylinePath(runs)
                guard !d.isEmpty else { return out }
                setMark(slot, .init(on: true, dim: rs.dim, d: d, tone: tone, active: strokeActive))
                if let anchor = pickCurveLabelAnchor(runs: runs, plotRect: plotRect) {
                    out.rightLabels.append(makeLabel(index: i, rs: rs, idealX: anchor.x, idealY: anchor.y, isRightEdge: true))
                }

            case .points:
                var d = ""
                var lastVisible: (x: Double, y: Double)?
                for p in pts {
                    let px = mapX(p.x), py = mapY(p.y)
                    guard PlotAxes.inside(px, py, rect: plotRect) else { continue }
                    d += PlotAxes.circlePath(cx: px, cy: py, r: scatterRadius)
                    out.dots.append((px, py, scatterRadius + 1))
                    if lastVisible == nil || px >= lastVisible!.x { lastVisible = (px, py) }
                }
                guard !d.isEmpty else { return out }
                setMark(slot, .init(on: true, dim: rs.dim, d: d, tone: tone, active: rs.active))
                if let lv = lastVisible {
                    out.rightLabels.append(makeLabel(index: i, rs: rs, idealX: plotRect.right + 8, idealY: lv.y, isRightEdge: true))
                }

            case .stairs:
                let stairs = stairPaths(pts, owner: i, mapX: mapX, mapY: mapY, plotRect: plotRect,
                                        obstacleSegs: &out.segs, obstacleDots: &out.dots)
                let d = PlotAxes.polylinePath(stairs.lineRuns)
                setMark(slot, .init(on: !d.isEmpty, dim: rs.dim, d: d, tone: tone, active: strokeActive))
                if let cSlot = slots.stairClosedSlot[i] {
                    setMark(cSlot, .init(on: !stairs.closedD.isEmpty, dim: rs.dim, d: stairs.closedD, tone: tone, active: rs.active))
                }
                if let oSlot = slots.stairOpenSlot[i] {
                    setMark(oSlot, .init(on: !stairs.openD.isEmpty, dim: rs.dim, d: stairs.openD, tone: tone, active: rs.active))
                }
                if let lastPt = stairs.last {
                    let ly = max(plotRect.top + 8, min(plotRect.bottom - 8, mapY(lastPt.y)))
                    out.rightLabels.append(makeLabel(index: i, rs: rs, idealX: plotRect.right + 8, idealY: ly, isRightEdge: true))
                }

            default:
                break
            }

        case .rule(let axis, let value):
            guard let rule = ruleGeometry(axis: axis, value: value, plotRect: plotRect, mapX: mapX, mapY: mapY) else { return out }
            out.segs.append((-1, rule.seg.x0, rule.seg.y0, rule.seg.x1, rule.seg.y1))
            setMark(slot, .init(on: true, dim: rs.dim, d: rule.d, tone: tone, active: false))
            let label = makeLabel(index: i, rs: rs, idealX: rule.lx, idealY: rule.ly, isRightEdge: rule.isRight)
            if rule.isRight { out.rightLabels.append(label) } else { out.ruleLabels.append(label) }

        case .area:
            break
        }
        return out
    }

    /// Stair steps as horizontal runs. Small series get a dot at each point and an open dot where a step jumps.
    private static func stairPaths(
        _ pts: [(x: Double, y: Double)],
        owner: Int,
        mapX: (Double) -> Double,
        mapY: (Double) -> Double,
        plotRect: PlotAxes.Rect,
        obstacleSegs: inout [OwnedSegment],
        obstacleDots: inout [DotObstacle]
    ) -> (lineRuns: [[(x: Double, y: Double)]], closedD: String, openD: String, last: (x: Double, y: Double)?) {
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
                            for m in 1..<run.count { obstacleSegs.append((owner, run[m - 1].x, run[m - 1].y, run[m].x, run[m].y)) }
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
                if k > 0 { stepPoly.append((px, mapY(sorted[k - 1].y))) }
                stepPoly.append((px, py))
            }
            lineRuns = PlotAxes.clipPolyline(stepPoly, to: plotRect)
            for run in lineRuns {
                for m in 1..<run.count { obstacleSegs.append((owner, run[m - 1].x, run[m - 1].y, run[m].x, run[m].y)) }
            }
        }
        return (lineRuns, closedD, openD, sorted.last)
    }

    /// Geometry of a horizontal or vertical rule, or nil when it lies outside the plot.
    private static func ruleGeometry(
        axis: AxisDir,
        value: Double,
        plotRect: PlotAxes.Rect,
        mapX: (Double) -> Double,
        mapY: (Double) -> Double
    ) -> (d: String, lx: Double, ly: Double, isRight: Bool, seg: Segment)? {
        switch axis {
        case .x:
            let px = mapX(value)
            guard px >= plotRect.left - 0.5 && px <= plotRect.right + 0.5 else { return nil }
            let d = PlotAxes.dashedLinePath(x1: px, y1: plotRect.top, x2: px, y2: plotRect.bottom, dash: 4, gap: 4)
            return (d: d, lx: px, ly: plotRect.top - 10, isRight: false, seg: (px, plotRect.top, px, plotRect.bottom))
        case .y:
            let py = mapY(value)
            guard py >= plotRect.top - 0.5 && py <= plotRect.bottom + 0.5 else { return nil }
            let d = PlotAxes.dashedLinePath(x1: plotRect.left, y1: py, x2: plotRect.right, y2: py, dash: 4, gap: 4)
            return (d: d, lx: plotRect.right + 8, ly: py, isRight: true, seg: (plotRect.left, py, plotRect.right, py))
        }
    }

    private static func placeRightLabels(
        _ rightLabels: [CandidateLabel],
        plotRect: PlotAxes.Rect,
        slots: DynamicSlots,
        marks: inout [FlowScene.Mark],
        dyn: inout [FlowScene.MarkState],
        placedRects: inout [PlotAxes.Rect],
        bounds: inout Bounds
    ) {
        var rightStack = rightLabels.enumerated().map {
            (index: $0.offset, idealY: $0.element.idealY, height: $0.element.height, y: $0.element.idealY)
        }
        PlotAxes.spreadVertical(&rightStack, minY: plotRect.top + 8, maxY: plotRect.bottom - 8, gap: 5)
        for item in rightStack {
            let c = rightLabels[item.index]
            let lx = plotRect.right + 8
            let ly = item.y
            marks[slots.labelSlot[c.seriesIdx]!].anchor = "start"
            marks[slots.tagSlot[c.seriesIdx]!].anchor = "start"
            dyn[slots.labelSlot[c.seriesIdx]! - slots.primaryStart] = .init(
                on: true, dim: c.dim, text: c.text, x: lx, y: ly, tone: c.tone, active: c.active
            )
            if !c.tag.isEmpty {
                dyn[slots.tagSlot[c.seriesIdx]! - slots.primaryStart] = .init(
                    on: true, dim: c.dim, text: c.tag, x: lx, y: ly + 14, tone: c.tone, active: c.active
                )
            }
            placedRects.append(.init(x: lx, y: ly - 8, w: c.width, h: c.height))
            bounds.maxX = max(bounds.maxX, lx + c.width)
            bounds.minY = min(bounds.minY, ly - 10)
            bounds.maxY = max(bounds.maxY, ly + c.height - 6)
        }
    }

    private static func placeRuleLabels(
        _ ruleLabels: [CandidateLabel],
        plotRect: PlotAxes.Rect,
        slots: DynamicSlots,
        marks: inout [FlowScene.Mark],
        dyn: inout [FlowScene.MarkState],
        placedRects: inout [PlotAxes.Rect],
        bounds: inout Bounds
    ) {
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
            marks[slots.labelSlot[c.seriesIdx]!].anchor = "middle"
            marks[slots.tagSlot[c.seriesIdx]!].anchor = "middle"
            dyn[slots.labelSlot[c.seriesIdx]! - slots.primaryStart] = .init(
                on: true, dim: c.dim, text: c.text, x: cx, y: cy, tone: c.tone, active: c.active
            )
            if !c.tag.isEmpty {
                dyn[slots.tagSlot[c.seriesIdx]! - slots.primaryStart] = .init(
                    on: true, dim: c.dim, text: c.tag, x: cx, y: cy + 14, tone: c.tone, active: c.active
                )
            }
            bounds.minX = min(bounds.minX, rect.left)
            bounds.maxX = max(bounds.maxX, rect.right)
            bounds.minY = min(bounds.minY, rect.top)
            bounds.maxY = max(bounds.maxY, rect.bottom)
        }
    }

    private static func placeAreaLabels(
        _ areaLabels: [AreaCandidate],
        plotRect: PlotAxes.Rect,
        mapX: (Double) -> Double,
        mapY: (Double) -> Double,
        strokeSegs: [OwnedSegment],
        gridSegs: [Segment],
        dots: [DotObstacle],
        slots: DynamicSlots,
        marks: inout [FlowScene.Mark],
        dyn: inout [FlowScene.MarkState],
        placedRects: inout [PlotAxes.Rect],
        bounds: inout Bounds,
        previous: inout [Int: AreaPlacement]
    ) {
        guard !areaLabels.isEmpty else { return }
        let occupancy = Occupancy(segs: strokeSegs, grid: gridSegs, dots: dots, plot: plotRect)
        for a in areaLabels {
            let obs = AreaObstacles(segs: strokeSegs, occupancy: occupancy, dots: dots, placed: placedRects, plot: plotRect)
            let placed = placeAreaLabel(a, obs: obs, mapX: mapX, mapY: mapY, prev: previous[a.seriesIdx])
            previous[a.seriesIdx] = placed
            placedRects.append(placed.rect)
            let cx = placed.rect.left + a.width / 2
            let cy = placed.rect.top + a.height / 2 - (a.tag.isEmpty ? 0 : 7)
            marks[slots.labelSlot[a.seriesIdx]!].anchor = "middle"
            marks[slots.tagSlot[a.seriesIdx]!].anchor = "middle"
            dyn[slots.labelSlot[a.seriesIdx]! - slots.primaryStart] = .init(
                on: true, dim: a.dim, text: a.text, x: cx, y: cy, tone: a.tone, active: a.active
            )
            if !a.tag.isEmpty {
                dyn[slots.tagSlot[a.seriesIdx]! - slots.primaryStart] = .init(
                    on: true, dim: a.dim, text: a.tag, x: cx, y: cy + 14, tone: a.tone, active: a.active
                )
            }
            if let end = placed.end, let lSlot = slots.areaLeaderSlot[a.seriesIdx] {
                dyn[lSlot - slots.primaryStart] = .init(
                    on: true, dim: a.dim,
                    d: "M\(FlowScene.n(placed.anchor.x)),\(FlowScene.n(placed.anchor.y))L\(FlowScene.n(end.x)),\(FlowScene.n(end.y))",
                    tone: a.tone, active: a.active
                )
                dyn[lSlot + 1 - slots.primaryStart] = .init(
                    on: true, dim: a.dim,
                    d: PlotAxes.circlePath(cx: placed.anchor.x, cy: placed.anchor.y, r: leaderDotRadius),
                    tone: a.tone, active: a.active
                )
            }
            bounds.minX = min(bounds.minX, placed.rect.left)
            bounds.maxX = max(bounds.maxX, placed.rect.right)
            bounds.minY = min(bounds.minY, placed.rect.top)
            bounds.maxY = max(bounds.maxY, placed.rect.bottom)
        }
    }

    // MARK: Sampling & geometry helpers

    static func normalizeStairs(_ pts: [(x: Double, y: Double)]) -> [(x: Double, y: Double)] {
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

    static func sampleSeries(_ payload: Payload, from lo: Double, to hi: Double, samples: Int) -> [(x: Double, y: Double)] {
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

    static func interpolate(_ pts: [(x: Double, y: Double)], x: Double) -> Double {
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
    static func splitCurveRuns(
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

    static func buildAreaRuns(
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

    static func pickCurveLabelAnchor(runs: [[(x: Double, y: Double)]], plotRect: PlotAxes.Rect) -> (x: Double, y: Double)? {
        guard let lastRun = runs.last, let endPt = lastRun.last else { return nil }
        let y = max(plotRect.top + 8, min(plotRect.bottom - 8, endPt.y))
        return (plotRect.right + 8, y)
    }
}
