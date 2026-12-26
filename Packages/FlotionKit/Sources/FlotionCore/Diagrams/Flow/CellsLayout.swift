import Foundation

extension Cells {
    // Pass 1: track pointer positions and moves across all steps.
    static func computePointerStates(model: Model, stepCount: Int) -> PointerStates {
        var pointerPosByStep: [[CellRef]] = []
        var currentPtrs = model.pointers.map(\.initialTarget)
        var ptrMovedInStep = Array(repeating: Set<Int>(), count: stepCount)
        var movesByStep: [[MoveOp]] = Array(repeating: [], count: stepCount)
        for mv in model.moves where mv.step >= 0 && mv.step < stepCount {
            movesByStep[mv.step].append(mv)
        }
        for s in 0..<stepCount {
            for mv in movesByStep[s] {
                if currentPtrs[mv.pointerIndex] != mv.target {
                    currentPtrs[mv.pointerIndex] = mv.target
                    ptrMovedInStep[s].insert(mv.pointerIndex)
                }
            }
            pointerPosByStep.append(currentPtrs)
        }
        return PointerStates(positionsByStep: pointerPosByStep, movedInStep: ptrMovedInStep)
    }

    // Pass 2: measure text, index, pointer stacks, strip widths, arc tracks, and proportional overflow labels.
    static func measureStripSizes(
        doc: FlowItemDoc,
        model: Model,
        states: [FlowItemState],
        pointerStates: PointerStates,
        measurer: inout WidthCache
    ) -> StripSizes {
        let unitSuffix = doc.unit.map { " \($0)" } ?? ""
        let (maxPtrStack, maxPtrLabelW) = measurePointerStacks(
            doc: doc, model: model, states: states, pointerStates: pointerStates, measurer: &measurer
        )
        let cellMetrics = measureCellTextAndFlags(doc: doc, model: model, states: states, measurer: &measurer)
        let rowIndices = model.strips.indices.filter { model.strips[$0].kind == .row }
        let colIndices = model.strips.indices.filter { model.strips[$0].kind == .column }

        let (matrixGroups, stripIsMatrixFollower) = groupMatrixRows(
            rowIndices: rowIndices, model: model, maxPtrStack: maxPtrStack
        )
        let (rowTotalW, rowCellW) = computeRowWidths(
            rowIndices: rowIndices, model: model, matrixGroups: matrixGroups,
            stripMaxTextW: cellMetrics.stripMaxTextW, stripMaxIndexW: cellMetrics.stripMaxIndexW,
            unitSuffix: unitSuffix, measurer: &measurer
        )
        let (arrowTrack, maxArcTracks) = assignSameStripArcTracks(model: model)
        let (overflowTop, overflowBottom, overflowLabels) = computeProportionalOverflow(
            rowIndices: rowIndices, model: model, rowTotalW: rowTotalW,
            unitSuffix: unitSuffix, measurer: &measurer
        )

        return StripSizes(
            unitSuffix: unitSuffix,
            maxPtrStack: maxPtrStack,
            maxPtrLabelW: maxPtrLabelW,
            stripHasTag: cellMetrics.stripHasTag,
            cellEverMarked: cellMetrics.cellEverMarked,
            cellEverFocused: cellMetrics.cellEverFocused,
            cellEverNonEmpty: cellMetrics.cellEverNonEmpty,
            stripEverEmpty: cellMetrics.stripEverEmpty,
            stripMaxTextW: cellMetrics.stripMaxTextW,
            stripMaxIndexW: cellMetrics.stripMaxIndexW,
            rowIndices: rowIndices,
            colIndices: colIndices,
            stripIsMatrixFollower: stripIsMatrixFollower,
            rowTotalW: rowTotalW,
            rowCellW: rowCellW,
            arrowTrack: arrowTrack,
            maxArcTracks: maxArcTracks,
            propRowOverflowTop: overflowTop,
            propRowOverflowBottom: overflowBottom,
            propRowLabels: overflowLabels
        )
    }

    private struct CellMetrics {
        let stripHasTag: [Bool]
        let cellEverMarked: Set<CellRef>
        let cellEverFocused: Set<CellRef>
        let cellEverNonEmpty: Set<CellRef>
        let stripEverEmpty: [Bool]
        let stripMaxTextW: [Double]
        let stripMaxIndexW: [Double]
    }

    private static func measurePointerStacks(
        doc: FlowItemDoc,
        model: Model,
        states: [FlowItemState],
        pointerStates: PointerStates,
        measurer: inout WidthCache
    ) -> ([Int], [Double]) {
        var maxPtrStack = Array(repeating: 0, count: model.strips.count)
        var maxPtrLabelW = Array(repeating: 0.0, count: model.strips.count)
        for s in 0..<states.count {
            var counts: [CellRef: Int] = [:]
            for pIdx in model.pointers.indices {
                let itemIdx = doc.itemIndex(model.pointers[pIdx].itemId) ?? -1
                guard itemIdx >= 0, states[s].items[itemIdx].visible else { continue }
                let ref = pointerStates.positionsByStep[s][pIdx]
                counts[ref, default: 0] += 1
                let labelW = measurer.width(states[s].items[itemIdx].label, size: 12, medium: true)
                maxPtrLabelW[ref.stripIndex] = max(maxPtrLabelW[ref.stripIndex], labelW)
            }
            for (ref, cnt) in counts {
                maxPtrStack[ref.stripIndex] = max(maxPtrStack[ref.stripIndex], cnt)
            }
        }
        return (maxPtrStack, maxPtrLabelW)
    }

    private static func measureCellTextAndFlags(
        doc: FlowItemDoc,
        model: Model,
        states: [FlowItemState],
        measurer: inout WidthCache
    ) -> CellMetrics {
        var stripHasTag = Array(repeating: false, count: model.strips.count)
        var cellEverMarked = Set<CellRef>()
        var cellEverFocused = Set<CellRef>()
        var cellEverNonEmpty = Set<CellRef>()
        var stripEverEmpty = Array(repeating: false, count: model.strips.count)
        var stripMaxTextW = Array(repeating: 0.0, count: model.strips.count)
        var stripMaxIndexW = Array(repeating: 0.0, count: model.strips.count)

        let stepHasFocus = states.map { $0.items.contains { $0.visible && $0.dim } }
        for (si, strip) in model.strips.enumerated() {
            if let idxSpec = strip.indexSpec {
                for ci in 0..<strip.cells.count {
                    stripMaxIndexW[si] = max(stripMaxIndexW[si], measurer.width(idxSpec.label(at: ci), size: 12, medium: false))
                }
            }
            for (ci, cell) in strip.cells.enumerated() {
                let ref = CellRef(stripIndex: si, cellIndex: ci)
                guard let itemIdx = doc.itemIndex(cell.itemId) else { continue }
                for (stepIdx, state) in states.enumerated() {
                    let st = state.items[itemIdx]
                    if !st.tag.isEmpty { stripHasTag[si] = true }
                    if st.tone != nil { cellEverMarked.insert(ref) }
                    if st.visible && !st.dim && stepHasFocus[stepIdx] {
                        cellEverFocused.insert(ref)
                    }
                    let shown = st.label == "_" ? "" : st.label
                    if shown.isEmpty {
                        stripEverEmpty[si] = true
                        if !st.tag.isEmpty {
                            stripMaxTextW[si] = max(stripMaxTextW[si], measurer.width(st.tag, size: 12, medium: false))
                        }
                    } else {
                        cellEverNonEmpty.insert(ref)
                        let w = max(
                            measurer.width(shown, size: 14, medium: true),
                            measurer.width(st.tag, size: 12, medium: false)
                        )
                        stripMaxTextW[si] = max(stripMaxTextW[si], w)
                    }
                }
            }
        }
        return CellMetrics(
            stripHasTag: stripHasTag, cellEverMarked: cellEverMarked,
            cellEverFocused: cellEverFocused, cellEverNonEmpty: cellEverNonEmpty,
            stripEverEmpty: stripEverEmpty, stripMaxTextW: stripMaxTextW,
            stripMaxIndexW: stripMaxIndexW
        )
    }

    /// Groups consecutive non-proportional rows with equal cell counts so they align as matrices.
    private static func groupMatrixRows(
        rowIndices: [Int],
        model: Model,
        maxPtrStack: [Int]
    ) -> ([[Int]], Set<Int>) {
        var matrixGroups: [[Int]] = []
        for si in rowIndices {
            let strip = model.strips[si]
            if !strip.isProportional, let last = matrixGroups.last, let prev = last.last,
               !model.strips[prev].isProportional,
               model.strips[prev].cells.count == strip.cells.count,
               model.strips[prev].indexSpec == nil && strip.indexSpec == nil,
               maxPtrStack[prev] == 0 && maxPtrStack[si] == 0,
               prev == si - 1 {
                matrixGroups[matrixGroups.count - 1].append(si)
            } else {
                matrixGroups.append([si])
            }
        }
        var stripIsMatrixFollower = Set<Int>()
        for group in matrixGroups where group.count > 1 {
            for si in group.dropFirst() { stripIsMatrixFollower.insert(si) }
        }
        return (matrixGroups, stripIsMatrixFollower)
    }

    private static func computeRowWidths(
        rowIndices: [Int],
        model: Model,
        matrixGroups: [[Int]],
        stripMaxTextW: [Double],
        stripMaxIndexW: [Double],
        unitSuffix: String,
        measurer: inout WidthCache
    ) -> ([Int: Double], [Int: Double]) {
        var rawRowTotalW: [Int: Double] = [:]
        var baseRowCellW: [Int: Double] = [:]
        for si in rowIndices {
            let strip = model.strips[si]
            if strip.isProportional {
                let sumSizes = strip.cells.reduce(0.0) { $0 + max(0.001, $1.size ?? 1) }
                let neededWidths = strip.cells.compactMap { c -> Double? in
                    guard !c.isEmpty else { return nil }
                    let lw = measurer.width(c.text, size: 14, medium: true)
                    let sw = c.size.map { measurer.width(FlowSyntax.formatNumber($0) + unitSuffix, size: 12, medium: false) } ?? 0
                    return (max(lw, sw) + 8.5) / (max(0.001, c.size ?? 1) / sumSizes)
                }
                let fitWithinCap = neededWidths.filter { $0 <= maxProportionalW }.max() ?? minProportionalW
                let natural = min(maxProportionalW, max(minProportionalW, fitWithinCap))
                let idxNeed = strip.indexSpec != nil ? Double(strip.cells.count) * (stripMaxIndexW[si] + 10) : 0
                rawRowTotalW[si] = max(natural, idxNeed)
            } else {
                let w = max(minRowCellW, stripMaxTextW[si] + 2 * cellPadX, stripMaxIndexW[si] + 10)
                baseRowCellW[si] = w
                rawRowTotalW[si] = w * Double(strip.cells.count)
            }
        }
        for group in matrixGroups where group.count > 1 {
            let shared = group.compactMap { baseRowCellW[$0] }.max() ?? minRowCellW
            for si in group {
                baseRowCellW[si] = shared
                rawRowTotalW[si] = shared * Double(model.strips[si].cells.count)
            }
        }

        let maxRowTotalW = rowIndices.compactMap { rawRowTotalW[$0] }.max() ?? 0
        let hasProportionalRow = rowIndices.contains { model.strips[$0].isProportional }
        var rowTotalW: [Int: Double] = [:]
        var rowCellW: [Int: Double] = [:]
        for si in rowIndices {
            let strip = model.strips[si]
            let natural = rawRowTotalW[si] ?? minRowCellW
            if strip.isProportional {
                rowTotalW[si] = hasProportionalRow ? max(natural, maxRowTotalW) : natural
            } else if hasProportionalRow && maxRowTotalW / Double(strip.cells.count) <= 130 {
                let stretched = max(baseRowCellW[si] ?? minRowCellW, maxRowTotalW / Double(strip.cells.count))
                rowCellW[si] = stretched
                rowTotalW[si] = stretched * Double(strip.cells.count)
            } else {
                rowCellW[si] = baseRowCellW[si] ?? minRowCellW
                rowTotalW[si] = natural
            }
        }
        return (rowTotalW, rowCellW)
    }

    private static func assignSameStripArcTracks(model: Model) -> ([Int], [Int]) {
        var sameStripArrows: [Int: [Int]] = [:]
        for (ai, arrow) in model.arrows.enumerated() where arrow.from.stripIndex == arrow.to.stripIndex {
            sameStripArrows[arrow.from.stripIndex, default: []].append(ai)
        }
        var arrowTrack = Array(repeating: 0, count: model.arrows.count)
        var maxArcTracks = Array(repeating: 0, count: model.strips.count)
        for (si, aIndices) in sameStripArrows {
            let sorted = aIndices.sorted { a, b in
                let sa = abs(model.arrows[a].to.cellIndex - model.arrows[a].from.cellIndex)
                let sb = abs(model.arrows[b].to.cellIndex - model.arrows[b].from.cellIndex)
                return sa != sb ? sa < sb : a < b
            }
            var trackSpans: [[(Int, Int)]] = []
            for ai in sorted {
                let lo = min(model.arrows[ai].from.cellIndex, model.arrows[ai].to.cellIndex)
                let hi = max(model.arrows[ai].from.cellIndex, model.arrows[ai].to.cellIndex)
                var chosen = 0
                while chosen < trackSpans.count {
                    let overlaps = trackSpans[chosen].contains { span in !(hi < span.0 || lo > span.1) }
                    if !overlaps { break }
                    chosen += 1
                }
                if chosen == trackSpans.count { trackSpans.append([]) }
                trackSpans[chosen].append((lo, hi))
                arrowTrack[ai] = chosen
            }
            maxArcTracks[si] = trackSpans.count
        }
        return (arrowTrack, maxArcTracks)
    }

    private static func computeProportionalOverflow(
        rowIndices: [Int],
        model: Model,
        rowTotalW: [Int: Double],
        unitSuffix: String,
        measurer: inout WidthCache
    ) -> ([Int: Double], [Int: Double], [Int: [PlacedLabel]]) {
        var propRowOverflowTop: [Int: Double] = [:]
        var propRowOverflowBottom: [Int: Double] = [:]
        var propRowLabels: [Int: [PlacedLabel]] = [:]
        for si in rowIndices where model.strips[si].isProportional {
            let strip = model.strips[si]
            let totalW = rowTotalW[si] ?? minProportionalW
            let h = rowCellSizedH
            let sumSizes = strip.cells.reduce(0.0) { $0 + max(0.001, $1.size ?? 1) }
            var cx = 0.0
            var topItems: [PlacedLabel] = []
            var bottomItems: [PlacedLabel] = []
            let hasIndices = strip.indexSpec != nil
            for (ci, cell) in strip.cells.enumerated() {
                let cw = totalW * max(0.001, cell.size ?? 1) / sumSizes
                let lw = measurer.width(cell.text, size: 14, medium: true)
                let sub = cell.size.map { FlowSyntax.formatNumber($0) + unitSuffix } ?? ""
                let sw = measurer.width(sub, size: 12, medium: false)
                let fits = cell.isEmpty || (max(lw, sw) + 8 <= cw)
                if !fits {
                    let placeAbove = hasIndices || (topItems.count <= bottomItems.count)
                    let label = PlacedLabel(
                        cellIndex: ci, text: cell.text, subtext: sub, isAbove: placeAbove,
                        anchorX: cx + cw / 2, anchorY: placeAbove ? 0 : h,
                        x: cx + cw / 2, y: 0, w: max(lw, sw), h: sub.isEmpty ? 16 : 29
                    )
                    if placeAbove { topItems.append(label) } else { bottomItems.append(label) }
                }
                cx += cw
            }
            propRowOverflowTop[si] = packOverflowLabels(&topItems, totalW: totalW, isAbove: true)
            propRowOverflowBottom[si] = packOverflowLabels(&bottomItems, totalW: totalW, isAbove: false)
            propRowLabels[si] = topItems + bottomItems
        }
        return (propRowOverflowTop, propRowOverflowBottom, propRowLabels)
    }

    // Pass 3b: compute final cell boxes, strip title anchors, corridor bounds, and base bounds.
    static func placeStrips(
        model: Model,
        sizes: StripSizes,
        plan: ArrowPlan,
        measurer: inout WidthCache
    ) -> StripPositions {
        var cellBoxes: [[Box]] = Array(repeating: [], count: model.strips.count)
        var stripTitlePos: [(x: Double, y: Double, anchor: String)] = Array(repeating: (0, 0, "end"), count: model.strips.count)

        let (minPortCellW, minPortCellH) = computeMinPortCellSizes(model: model, sizes: sizes, plan: plan)

        let topGutterNeed: Double
        if !plan.topRowLanes.isEmpty {
            let step = plan.topRowHasLabel ? arcLabeledStep : laneStep
            topGutterNeed = 2 * stubPad + Double(plan.topRowLanes.count - 1) * step + (plan.topRowHasLabel ? 14 : 0)
        } else {
            topGutterNeed = 0
        }
        let topRowGutterTop = 0.0
        var cursorY = topGutterNeed
        var rowGapTops: [Int: Double] = [:]
        var rowGapBots: [Int: Double] = [:]

        for (idxPos, si) in sizes.rowIndices.enumerated() {
            let strip = model.strips[si]
            if idxPos > 0 {
                let prevPos = idxPos - 1
                if plan.stripIsMatrixFollower.contains(si) {
                    cursorY += matrixRowGap
                } else {
                    rowGapTops[prevPos] = cursorY
                    cursorY += rowGap + (plan.rowGapExtra[prevPos] ?? 0)
                    rowGapBots[prevPos] = cursorY
                }
            }

            let ptrNeed = sizes.maxPtrStack[si] > 0 ? (ptrArrowLen + Double(sizes.maxPtrStack[si]) * ptrRowH + ptrGap) : 0
            cursorY += ptrNeed + (sizes.propRowOverflowTop[si] ?? 0)

            let h = strip.isProportional ? rowCellSizedH : (sizes.stripHasTag[si] ? rowCellTaggedH : rowCellH)
            var boxes: [Box] = []
            if strip.isProportional {
                let totalW = sizes.rowTotalW[si] ?? minProportionalW
                let sumSizes = strip.cells.reduce(0.0) { $0 + max(0.001, $1.size ?? 1) }
                var cx = 0.0
                for cell in strip.cells {
                    let cw = totalW * max(0.001, cell.size ?? 1) / sumSizes
                    boxes.append(Box(x: cx, y: cursorY, w: cw, h: h))
                    cx += cw
                }
            } else {
                let cw = max(sizes.rowCellW[si] ?? minRowCellW, minPortCellW[si] ?? 0)
                for ci in strip.cells.indices {
                    boxes.append(Box(x: Double(ci) * cw, y: cursorY, w: cw, h: h))
                }
            }
            cellBoxes[si] = boxes
            stripTitlePos[si] = (-stripTitleGap, cursorY + h / 2, "end")

            let idxNeed = strip.indexSpec != nil ? (indexH + indexGap) : 0
            let arcTracks = plan.maxArcTracks[si]
            let arcStepNow = (plan.sameRowHasLabel[si] ?? false) ? arcLabeledStep : arcStep
            let arcNeed = arcTracks > 0 ? (arcBase + Double(arcTracks - 1) * arcStepNow + ((plan.sameRowHasLabel[si] ?? false) ? 20 : 12)) : 0
            let ovBot = sizes.propRowOverflowBottom[si] ?? 0
            cursorY += h + idxNeed + max(arcNeed, ovBot)
        }

        let rowColGutterTop = cursorY
        let rowColGutterBot = cursorY + plan.rowColGapNeed
        let colsTopY = sizes.rowIndices.isEmpty ? 0.0 : (rowColGutterBot + (plan.rowColGapNeed > 0 ? 10 : blockGap))

        var colCursorX = 0.0
        if !plan.leftColLanes.isEmpty {
            let step = plan.leftColHasLabel ? 20.0 : laneStep
            colCursorX += 2 * stubPad + Double(plan.leftColLanes.count - 1) * step
        }
        let leftColGutterRight = colCursorX
        var colGapLefts: [Int: Double] = [:]
        var colGapRights: [Int: Double] = [:]
        var maxColBottom = colsTopY

        for (pos, si) in sizes.colIndices.enumerated() {
            let strip = model.strips[si]
            let idxLeftW = strip.indexSpec != nil ? (sizes.stripMaxIndexW[si] + 10) : 0
            if pos > 0 {
                let prevPos = pos - 1
                colGapLefts[prevPos] = colCursorX
                colCursorX += colGap + (plan.colGapExtra[prevPos] ?? 0)
                colGapRights[prevPos] = colCursorX
            }
            colCursorX += idxLeftW

            let h = strip.isProportional ? colCellSizedH : max(sizes.stripHasTag[si] ? colCellTaggedH : colCellH, minPortCellH[si] ?? 0)
            let w = max(minColCellW, sizes.stripMaxTextW[si] + 2 * cellPadX)
            let titleTop = colsTopY + (strip.title.isEmpty ? 0 : colTitleH)
            var boxes: [Box] = []
            if strip.isProportional {
                let sumSizes = strip.cells.reduce(0.0) { $0 + max(0.001, $1.size ?? 1) }
                let minTotalH = max(140.0, Double(strip.cells.count) * 28.0)
                var cy = titleTop
                for cell in strip.cells {
                    let ch = minTotalH * max(0.001, cell.size ?? 1) / sumSizes
                    boxes.append(Box(x: colCursorX, y: cy, w: w, h: ch))
                    cy += ch
                }
            } else {
                for ci in strip.cells.indices {
                    boxes.append(Box(x: colCursorX, y: titleTop + Double(ci) * h, w: w, h: h))
                }
            }
            cellBoxes[si] = boxes
            stripTitlePos[si] = (colCursorX + w / 2, colsTopY + 10, "middle")
            if let lastB = boxes.last { maxColBottom = max(maxColBottom, lastB.bottom) }

            let ptrRightW = sizes.maxPtrStack[si] > 0 ? (ptrArrowLen + sizes.maxPtrLabelW[si] + 14) : 0
            let arcTracks = plan.maxArcTracks[si]
            let arcStepNow = (plan.sameColHasLabel[si] ?? false) ? 20.0 : arcStep
            let arcRightW = arcTracks > 0 ? (arcBase + Double(arcTracks - 1) * arcStepNow + 34) : 0
            colCursorX += w + max(ptrRightW, arcRightW)
        }
        let rightColGutterLeft = colCursorX

        var rightEdge = 0.0
        for (si, boxes) in cellBoxes.enumerated() {
            if model.strips[si].kind == .row {
                rightEdge = max(rightEdge, boxes.last?.right ?? 0)
            } else {
                let ptrW = sizes.maxPtrStack[si] > 0 ? (ptrArrowLen + sizes.maxPtrLabelW[si] + 14) : 0
                let arcTracks = plan.maxArcTracks[si]
                let arcW = arcTracks > 0 ? (arcBase + Double(arcTracks - 1) * 20.0 + 34) : 0
                rightEdge = max(rightEdge, (boxes.first?.right ?? 0) + max(ptrW, arcW))
            }
        }
        let rightOuterStartX = rightEdge + stubPad
        let bottomOuterGutterTop = maxColBottom + stubPad

        let (placedOverflowByRef, minX, maxX, minY, maxY) = computeBaseBounds(
            model: model, sizes: sizes, cellBoxes: cellBoxes, stripTitlePos: stripTitlePos, measurer: &measurer
        )

        return StripPositions(
            cellBoxes: cellBoxes, stripTitlePos: stripTitlePos,
            placedOverflowByRef: placedOverflowByRef,
            topRowGutterTop: topRowGutterTop,
            rowGapTops: rowGapTops, rowGapBots: rowGapBots,
            rowColGutterTop: rowColGutterTop, rowColGutterBot: rowColGutterBot,
            rightOuterStartX: rightOuterStartX,
            leftColGutterRight: leftColGutterRight,
            colGapLefts: colGapLefts, colGapRights: colGapRights,
            rightColGutterLeft: rightColGutterLeft,
            bottomOuterGutterTop: bottomOuterGutterTop,
            minX: minX, maxX: maxX, minY: minY, maxY: maxY
        )
    }

    private static func computeMinPortCellSizes(
        model: Model,
        sizes: StripSizes,
        plan: ArrowPlan
    ) -> ([Int: Double], [Int: Double]) {
        var minPortCellW: [Int: Double] = [:]
        var minPortCellH: [Int: Double] = [:]
        for (key, count) in plan.portsOnSide where count > 1 {
            let si = key.cell.stripIndex
            let strip = model.strips[si]
            if strip.kind == .row && !strip.isProportional {
                let idxClear = (key.side == .bottom && strip.indexSpec != nil) ? (sizes.stripMaxIndexW[si] + 6) : 0
                let need = idxClear + Double(count - 1) * portSpacing + 14
                minPortCellW[si] = max(minPortCellW[si] ?? 0, need)
            } else if strip.kind == .column && !strip.isProportional {
                let need = Double(count - 1) * portSpacing + 12
                minPortCellH[si] = max(minPortCellH[si] ?? 0, need)
            }
        }
        return (minPortCellW, minPortCellH)
    }

    private static func computeBaseBounds(
        model: Model,
        sizes: StripSizes,
        cellBoxes: [[Box]],
        stripTitlePos: [(x: Double, y: Double, anchor: String)],
        measurer: inout WidthCache
    ) -> ([CellRef: PlacedLabel], Double, Double, Double, Double) {
        var minX = 0.0, maxX = 0.0, minY = 0.0, maxY = 0.0
        for (si, strip) in model.strips.enumerated() {
            if !strip.title.isEmpty {
                let tw = measurer.width(strip.title, size: 12, medium: false)
                let pos = stripTitlePos[si]
                let lx = pos.anchor == "end" ? pos.x - tw : pos.x - tw / 2
                let rx = pos.anchor == "end" ? pos.x : pos.x + tw / 2
                minX = min(minX, lx); maxX = max(maxX, rx)
                minY = min(minY, pos.y - 8); maxY = max(maxY, pos.y + 8)
            }
            for box in cellBoxes[si] {
                minX = min(minX, box.x); maxX = max(maxX, box.right)
                minY = min(minY, box.y); maxY = max(maxY, box.bottom)
            }
            if let idxSpec = strip.indexSpec {
                for ci in strip.cells.indices {
                    let iw = measurer.width(idxSpec.label(at: ci), size: 12, medium: false)
                    let box = cellBoxes[si][ci]
                    if strip.kind == .row {
                        minX = min(minX, box.midX - iw / 2); maxX = max(maxX, box.midX + iw / 2)
                        maxY = max(maxY, box.bottom + indexGap + indexH)
                    } else {
                        minX = min(minX, box.x - 8 - iw)
                    }
                }
            }
        }

        var placedOverflowByRef: [CellRef: PlacedLabel] = [:]
        for (si, labels) in sizes.propRowLabels {
            let box0 = cellBoxes[si][0]
            for lbl in labels {
                let box = cellBoxes[si][lbl.cellIndex]
                let ref = CellRef(stripIndex: si, cellIndex: lbl.cellIndex)
                var placed = lbl
                if lbl.isAbove {
                    placed.y = box0.y - 20 - lbl.y
                } else {
                    let idxOffset = model.strips[si].indexSpec != nil ? (indexH + indexGap) : 0
                    placed.y = box0.bottom + idxOffset + 16 + lbl.y
                }
                placedOverflowByRef[ref] = placed
                minX = min(minX, placed.x - placed.w / 2); maxX = max(maxX, placed.x + placed.w / 2)
                minY = min(minY, placed.y - 10, box.y); maxY = max(maxY, placed.y + (placed.subtext.isEmpty ? 10 : 22), box.bottom)
            }
        }
        return (placedOverflowByRef, minX, maxX, minY, maxY)
    }

    static func packOverflowLabels(_ labels: inout [PlacedLabel], totalW: Double, isAbove: Bool) -> Double {
        guard !labels.isEmpty else { return 0 }
        labels.sort { $0.anchorX < $1.anchorX }
        var shelfEnds: [Double] = []
        var shelfHeights: [Double] = []
        var assignments: [Int] = []
        let gapX = 10.0

        for i in labels.indices {
            let lbl = labels[i]
            let left = max(0, min(totalW - lbl.w, lbl.anchorX - lbl.w / 2))
            let right = left + lbl.w
            var placedShelf = -1
            for s in shelfEnds.indices {
                if left >= shelfEnds[s] + gapX {
                    placedShelf = s
                    break
                }
            }
            if placedShelf < 0 {
                placedShelf = shelfEnds.count
                shelfEnds.append(right)
                shelfHeights.append(lbl.h)
            } else {
                shelfEnds[placedShelf] = right
                shelfHeights[placedShelf] = max(shelfHeights[placedShelf], lbl.h)
            }
            labels[i].x = left + lbl.w / 2
            assignments.append(placedShelf)
        }

        var offsets: [Double] = []
        var y = 0.0
        for h in shelfHeights {
            offsets.append(y)
            y += h + 6
        }
        for i in labels.indices {
            let s = assignments[i]
            labels[i].y = offsets[s] + (isAbove && !labels[i].subtext.isEmpty ? 12 : 0)
        }
        return y + 12
    }

    /// Draws the neutral borders of all visible cells in a strip with ZERO doubled shared lines.
    static func sharedGridPath(boxes: [Box], visible: [Bool], kind: StripKind) -> String {
        var d = ""
        if kind == .row {
            var i = 0
            while i < boxes.count {
                if !visible[i] { i += 1; continue }
                var j = i
                while j + 1 < boxes.count && visible[j + 1] { j += 1 }
                let x0 = FlowScene.n(boxes[i].x), x1 = FlowScene.n(boxes[j].right)
                let y0 = FlowScene.n(boxes[i].y), y1 = FlowScene.n(boxes[i].bottom)
                d += "M\(x0),\(y0)H\(x1)M\(x0),\(y1)H\(x1)"
                for k in i...j {
                    let xk = FlowScene.n(boxes[k].x)
                    d += "M\(xk),\(y0)V\(y1)"
                }
                let xEnd = FlowScene.n(boxes[j].right)
                d += "M\(xEnd),\(y0)V\(y1)"
                i = j + 1
            }
        } else {
            var i = 0
            while i < boxes.count {
                if !visible[i] { i += 1; continue }
                var j = i
                while j + 1 < boxes.count && visible[j + 1] { j += 1 }
                let y0 = FlowScene.n(boxes[i].y), y1 = FlowScene.n(boxes[j].bottom)
                let x0 = FlowScene.n(boxes[i].x), x1 = FlowScene.n(boxes[i].right)
                d += "M\(x0),\(y0)V\(y1)M\(x1),\(y0)V\(y1)"
                for k in i...j {
                    let yk = FlowScene.n(boxes[k].y)
                    d += "M\(x0),\(yk)H\(x1)"
                }
                let yEnd = FlowScene.n(boxes[j].bottom)
                d += "M\(x0),\(yEnd)H\(x1)"
                i = j + 1
            }
        }
        return d
    }
}
