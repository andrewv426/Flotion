import Foundation

extension Cells {
    // Pass 4: allocate mark slots in back-to-front draw order.
    static func allocateMarks(
        doc: FlowItemDoc,
        model: Model,
        states: [FlowItemState],
        sizes: StripSizes,
        positions: StripPositions
    ) -> ([FlowScene.Mark], MarkSlots) {
        var marks: [FlowScene.Mark] = []
        var slots = MarkSlots()

        for (si, strip) in model.strips.enumerated() {
            if sizes.stripEverEmpty[si] {
                slots.stripEmptyBandIdx[si] = marks.count
                marks.append(.init(role: .band, layer: .back, anchor: "start"))
            }
            for ci in strip.cells.indices {
                let ref = CellRef(stripIndex: si, cellIndex: ci)
                if sizes.cellEverMarked.contains(ref) {
                    slots.cellBandIdx[ref] = marks.count
                    marks.append(.init(role: .band, layer: .back, anchor: "start"))
                }
            }
        }

        for si in model.strips.indices {
            slots.stripGridFrameIdx[si] = marks.count
            marks.append(.init(role: .frame, layer: .back, anchor: "start"))
        }

        for ref in sizes.cellEverMarked.union(sizes.cellEverFocused).sorted(by: { ($0.stripIndex, $0.cellIndex) < ($1.stripIndex, $1.cellIndex) }) {
            slots.cellFrameIdx[ref] = marks.count
            marks.append(.init(role: .frame, layer: .front, anchor: "start"))
        }

        for (si, strip) in model.strips.enumerated() {
            if !strip.title.isEmpty {
                slots.stripTitleMarkIdx[si] = marks.count
                let pos = positions.stripTitlePos[si]
                marks.append(.init(role: .note, layer: .front, x: pos.x, y: pos.y, anchor: pos.anchor))
            }
            let overflowSet = Set((sizes.propRowLabels[si] ?? []).map(\.cellIndex))
            for (ci, cell) in strip.cells.enumerated() {
                let ref = CellRef(stripIndex: si, cellIndex: ci)
                let box = positions.cellBoxes[si][ci]
                if overflowSet.contains(ci) {
                    slots.propOverflowLeaderIdx[ref] = marks.count
                    marks.append(.init(role: .leader, layer: .front, anchor: "start"))
                    slots.propOverflowTitleIdx[ref] = marks.count
                    marks.append(.init(role: .title, layer: .front, x: box.midX, y: box.y, anchor: "middle"))
                    if cell.size != nil {
                        slots.propOverflowSubIdx[ref] = marks.count
                        marks.append(.init(role: .value, layer: .front, x: box.midX, y: box.y, anchor: "middle"))
                    }
                } else {
                    if sizes.cellEverNonEmpty.contains(ref) {
                        slots.cellValueIdx[ref] = marks.count
                        marks.append(.init(role: .title, layer: .front, x: box.midX, y: box.midY, anchor: "middle"))
                    }
                    if cell.size != nil && !cell.isEmpty {
                        slots.cellSubIdx[ref] = marks.count
                        marks.append(.init(role: .value, layer: .front, x: box.midX, y: box.midY + 8, anchor: "middle"))
                    }
                }
                if let itemIdx = doc.itemIndex(cell.itemId), states.contains(where: { !$0.items[itemIdx].tag.isEmpty }) {
                    slots.cellTagIdx[ref] = marks.count
                    marks.append(.init(role: .note, layer: .front, x: box.midX, y: box.midY + 10, anchor: "middle"))
                }
                if strip.indexSpec != nil {
                    slots.cellIndexMarkIdx[ref] = marks.count
                    let ix = strip.kind == .row ? box.midX : box.x - 8
                    let iy = strip.kind == .row ? box.bottom + indexGap + 7 : box.midY
                    marks.append(.init(role: .note, layer: .front, x: ix, y: iy, anchor: strip.kind == .row ? "middle" : "end"))
                }
            }
        }

        for _ in model.pointers {
            slots.ptrShaftIdx.append(marks.count)
            marks.append(.init(role: .line, layer: .front, anchor: "start"))
            slots.ptrHeadIdx.append(marks.count)
            marks.append(.init(role: .line, layer: .front, anchor: "start"))
            slots.ptrLabelIdx.append(marks.count)
            marks.append(.init(role: .note, layer: .front, anchor: "middle"))
        }

        return (marks, slots)
    }

    // Pass 5: build full MarkState and EdgeState arrays for every step and expand bounds for pointers.
    static func buildSteps(
        doc: FlowItemDoc,
        model: Model,
        states: [FlowItemState],
        pointerStates: PointerStates,
        sizes: StripSizes,
        positions: inout StripPositions,
        arrowRoutes: [ArrowRoute],
        slots: MarkSlots,
        marks: [FlowScene.Mark],
        measurer: inout WidthCache
    ) -> [FlowScene.Step] {
        var steps: [FlowScene.Step] = []
        steps.reserveCapacity(states.count)

        for (stepIdx, state) in states.enumerated() {
            var ms = Array(repeating: FlowScene.MarkState(on: false), count: marks.count)
            let anyFocus = state.items.contains { $0.visible && $0.dim }

            fillStripMarks(
                doc: doc, model: model, state: state, anyFocus: anyFocus,
                sizes: sizes, positions: positions, slots: slots, ms: &ms
            )
            fillPointerMarks(
                doc: doc, model: model, state: state, stepIdx: stepIdx,
                pointerStates: pointerStates, positions: &positions,
                slots: slots, measurer: &measurer, ms: &ms
            )
            let edgeStates = buildEdgeStates(
                doc: doc, model: model, state: state, stepIdx: stepIdx,
                anyFocus: anyFocus, arrowRoutes: arrowRoutes
            )

            steps.append(FlowScene.Step(
                title: stepIdx < doc.steps.count ? doc.steps[stepIdx].title : "",
                caption: stepIdx < doc.steps.count ? doc.steps[stepIdx].caption : "",
                edges: edgeStates,
                marks: ms
            ))
        }
        return steps
    }

    private static func fillStripMarks(
        doc: FlowItemDoc,
        model: Model,
        state: FlowItemState,
        anyFocus: Bool,
        sizes: StripSizes,
        positions: StripPositions,
        slots: MarkSlots,
        ms: inout [FlowScene.MarkState]
    ) {
        for (si, strip) in model.strips.enumerated() {
            let boxes = positions.cellBoxes[si]
            let visibleFlags = strip.cells.map { cell -> Bool in
                guard let itemIdx = doc.itemIndex(cell.itemId) else { return false }
                return state.items[itemIdx].visible
            }
            let stripVisible = visibleFlags.contains(true)
            let allVisibleDim = anyFocus && strip.cells.indices.allSatisfy { ci in
                !visibleFlags[ci] || (doc.itemIndex(strip.cells[ci].itemId).map { state.items[$0].dim } ?? true)
            }

            if let gIdx = slots.stripGridFrameIdx[si], stripVisible {
                let gridD = sharedGridPath(boxes: boxes, visible: visibleFlags, kind: strip.kind)
                ms[gIdx] = FlowScene.MarkState(on: true, dim: allVisibleDim, d: gridD, active: !anyFocus)
            }

            if let eIdx = slots.stripEmptyBandIdx[si], stripVisible {
                var emptyD = ""
                for (ci, cell) in strip.cells.enumerated() where visibleFlags[ci] {
                    let ref = CellRef(stripIndex: si, cellIndex: ci)
                    guard !sizes.cellEverMarked.contains(ref),
                          let itemIdx = doc.itemIndex(cell.itemId) else { continue }
                    let st = state.items[itemIdx]
                    let isEmptyNow = st.label == "_" || st.label.isEmpty
                    if isEmptyNow && st.tone == nil { emptyD += rectPath(boxes[ci]) }
                }
                if !emptyD.isEmpty {
                    ms[eIdx] = FlowScene.MarkState(on: true, dim: allVisibleDim, d: emptyD, tone: "n3", active: false)
                }
            }

            if let tIdx = slots.stripTitleMarkIdx[si], stripVisible {
                let pos = positions.stripTitlePos[si]
                ms[tIdx] = FlowScene.MarkState(
                    on: true, dim: allVisibleDim, text: strip.title,
                    x: pos.x, y: pos.y, tone: nil, active: !anyFocus
                )
            }

            for (ci, cell) in strip.cells.enumerated() {
                let ref = CellRef(stripIndex: si, cellIndex: ci)
                guard let itemIdx = doc.itemIndex(cell.itemId) else { continue }
                fillCellMarks(
                    strip: strip, cell: cell, ci: ci, ref: ref, box: boxes[ci],
                    st: state.items[itemIdx], anyFocus: anyFocus,
                    sizes: sizes, positions: positions, slots: slots, ms: &ms
                )
            }
        }
    }

    private static func fillCellMarks(
        strip: Strip,
        cell: CellSpec,
        ci: Int,
        ref: CellRef,
        box: Box,
        st: FlowItemState.Item,
        anyFocus: Bool,
        sizes: StripSizes,
        positions: StripPositions,
        slots: MarkSlots,
        ms: inout [FlowScene.MarkState]
    ) {
        let isEmptyNow = st.label == "_" || st.label.isEmpty
        let tone = st.tone?.rawValue

        // Tint and frame keep the cell's box even while they do not show, so they turn on with the cell's text.
        if let bIdx = slots.cellBandIdx[ref], st.visible {
            let fillTone = tone ?? (isEmptyNow ? "n3" : nil)
            ms[bIdx] = FlowScene.MarkState(on: fillTone != nil, dim: st.dim, d: rectPath(box), tone: fillTone, active: st.active)
        }
        if let fIdx = slots.cellFrameIdx[ref], st.visible {
            let on = tone != nil || (anyFocus && !st.dim)
            ms[fIdx] = FlowScene.MarkState(on: on, dim: st.dim, d: rectPath(box), tone: tone, active: st.active)
        }

        if let ov = positions.placedOverflowByRef[ref] {
            if st.visible {
                if let lIdx = slots.propOverflowLeaderIdx[ref] {
                    let startY = ov.isAbove ? box.y : box.bottom
                    let endY = ov.isAbove ? ov.y + (ov.subtext.isEmpty ? 8 : 20) : ov.y - 8
                    let clampedX = min(max(ov.x, box.x + 2), box.right - 2)
                    let verticalHitsNeighbor = positions.placedOverflowByRef.contains { otherRef, other in
                        otherRef.stripIndex == ref.stripIndex
                            && otherRef.cellIndex != ref.cellIndex
                            && other.isAbove == ov.isAbove
                            && (ov.isAbove ? other.y > ov.y : other.y < ov.y)
                            && clampedX >= other.x - other.w / 2 - 2
                            && clampedX <= other.x + other.w / 2 + 2
                    }
                    let leaderStartX = verticalHitsNeighbor ? box.midX : clampedX
                    let leaderEndX = verticalHitsNeighbor ? ov.x : clampedX
                    let ld = "M\(FlowScene.n(leaderStartX)),\(FlowScene.n(startY))L\(FlowScene.n(leaderEndX)),\(FlowScene.n(endY))"
                    ms[lIdx] = FlowScene.MarkState(on: true, dim: st.dim, d: ld, tone: tone, active: st.active)
                }
                if let tIdx = slots.propOverflowTitleIdx[ref], !isEmptyNow {
                    ms[tIdx] = FlowScene.MarkState(on: true, dim: st.dim, text: st.label, x: ov.x, y: ov.y, tone: tone, active: st.active)
                }
                if let sIdx = slots.propOverflowSubIdx[ref], !ov.subtext.isEmpty {
                    ms[sIdx] = FlowScene.MarkState(on: true, dim: st.dim, text: ov.subtext, x: ov.x, y: ov.y + 14, tone: tone, active: st.active)
                }
            }
        } else {
            let hasSub = slots.cellSubIdx[ref] != nil && !isEmptyNow
            let hasTag = !st.tag.isEmpty
            let valueY: Double
            if hasTag && hasSub { valueY = box.midY - 9 }
            else if hasTag || hasSub { valueY = box.midY - 7 }
            else { valueY = box.midY }

            if let vIdx = slots.cellValueIdx[ref], st.visible, !isEmptyNow {
                ms[vIdx] = FlowScene.MarkState(on: true, dim: st.dim, text: st.label, x: box.midX, y: valueY, tone: tone, active: st.active)
            }
            if let sIdx = slots.cellSubIdx[ref], st.visible, !isEmptyNow, let sz = cell.size {
                let sub = FlowSyntax.formatValue(sz, unit: sizes.unit)
                ms[sIdx] = FlowScene.MarkState(on: true, dim: st.dim, text: sub, x: box.midX, y: valueY + 14, tone: tone, active: st.active)
            }
            if let gIdx = slots.cellTagIdx[ref], st.visible, hasTag {
                ms[gIdx] = FlowScene.MarkState(on: true, dim: st.dim, text: st.tag, x: box.midX, y: box.midY + (hasSub ? 15 : 9), tone: tone, active: st.active)
            }
        }

        if let iIdx = slots.cellIndexMarkIdx[ref], st.visible, let idxSpec = strip.indexSpec {
            let ix = strip.kind == .row ? box.midX : box.x - 8
            let iy = strip.kind == .row ? box.bottom + indexGap + 7 : box.midY
            ms[iIdx] = FlowScene.MarkState(on: true, dim: st.dim, text: idxSpec.label(at: ci), x: ix, y: iy, tone: nil, active: false)
        }
    }

    private static func fillPointerMarks(
        doc: FlowItemDoc,
        model: Model,
        state: FlowItemState,
        stepIdx: Int,
        pointerStates: PointerStates,
        positions: inout StripPositions,
        slots: MarkSlots,
        measurer: inout WidthCache,
        ms: inout [FlowScene.MarkState]
    ) {
        var stackByCell: [CellRef: [Int]] = [:]
        for pIdx in model.pointers.indices {
            let itemIdx = doc.itemIndex(model.pointers[pIdx].itemId) ?? -1
            guard itemIdx >= 0, state.items[itemIdx].visible else { continue }
            stackByCell[pointerStates.positionsByStep[stepIdx][pIdx], default: []].append(pIdx)
        }
        for (ref, pIndices) in stackByCell {
            let strip = model.strips[ref.stripIndex]
            let box = positions.cellBoxes[ref.stripIndex][ref.cellIndex]
            let ovTop = positions.placedOverflowByRef[ref].flatMap { $0.isAbove ? ($0.h + 14) : nil } ?? 0
            for (slot, pIdx) in pIndices.enumerated() {
                let itemIdx = doc.itemIndex(model.pointers[pIdx].itemId)!
                let st = state.items[itemIdx]
                let tone = st.tone?.rawValue
                let active = st.active || pointerStates.movedInStep[stepIdx].contains(pIdx)
                let lw = measurer.width(st.label, size: 12, medium: true)

                if strip.kind == .row {
                    let tipY = box.y - 2 - ovTop
                    let baseArrowY = tipY - ptrArrowLen
                    let labelY = baseArrowY - 6 - Double(slot) * ptrRowH
                    let shaftStartY = slot == 0 ? labelY + 7 : labelY + 6
                    let shaftEndY = slot == 0 ? tipY - 1 : labelY + 7
                    let shaftD = "M\(FlowScene.n(box.midX)),\(FlowScene.n(shaftStartY))L\(FlowScene.n(box.midX)),\(FlowScene.n(shaftEndY))"
                    let headY = slot == 0 ? tipY : shaftEndY
                    let headSpan = slot == 0 ? 3.5 : 0.0
                    let headD = "M\(FlowScene.n(box.midX - headSpan)),\(FlowScene.n(headY - headSpan * 1.15))L\(FlowScene.n(box.midX)),\(FlowScene.n(headY))L\(FlowScene.n(box.midX + headSpan)),\(FlowScene.n(headY - headSpan * 1.15))"
                    ms[slots.ptrShaftIdx[pIdx]] = FlowScene.MarkState(on: slot == 0, dim: st.dim, d: shaftD, tone: tone, active: active)
                    ms[slots.ptrHeadIdx[pIdx]] = FlowScene.MarkState(on: slot == 0, dim: st.dim, d: headD, tone: tone, active: active)
                    ms[slots.ptrLabelIdx[pIdx]] = FlowScene.MarkState(on: true, dim: st.dim, text: st.label, x: box.midX, y: labelY, tone: tone, active: active)
                    positions.minX = min(positions.minX, box.midX - lw / 2); positions.maxX = max(positions.maxX, box.midX + lw / 2)
                    positions.minY = min(positions.minY, labelY - 9)
                } else {
                    let tipX = box.right + 2
                    let baseArrowX = tipX + ptrArrowLen
                    var lx = baseArrowX + 5 + lw / 2
                    if slot > 0 {
                        let prevLabelWidths = pIndices.prefix(slot).reduce(0.0) { acc, pi in
                            let piIdx = doc.itemIndex(model.pointers[pi].itemId)!
                            return acc + measurer.width(state.items[piIdx].label, size: 12, medium: true) + 10
                        }
                        lx += prevLabelWidths
                    }
                    let shaftStartX = slot == 0 ? lx - lw / 2 - 4 : lx - lw / 2 - 2
                    let shaftEndX = slot == 0 ? tipX + 1 : lx - lw / 2 - 2
                    let shaftD = "M\(FlowScene.n(shaftStartX)),\(FlowScene.n(box.midY))L\(FlowScene.n(shaftEndX)),\(FlowScene.n(box.midY))"
                    let headSpan = slot == 0 ? 3.5 : 0.0
                    let headD = "M\(FlowScene.n(tipX + headSpan * 1.15)),\(FlowScene.n(box.midY - headSpan))L\(FlowScene.n(tipX)),\(FlowScene.n(box.midY))L\(FlowScene.n(tipX + headSpan * 1.15)),\(FlowScene.n(box.midY + headSpan))"
                    ms[slots.ptrShaftIdx[pIdx]] = FlowScene.MarkState(on: slot == 0, dim: st.dim, d: shaftD, tone: tone, active: active)
                    ms[slots.ptrHeadIdx[pIdx]] = FlowScene.MarkState(on: slot == 0, dim: st.dim, d: headD, tone: tone, active: active)
                    ms[slots.ptrLabelIdx[pIdx]] = FlowScene.MarkState(on: true, dim: st.dim, text: st.label, x: lx, y: box.midY, tone: tone, active: active)
                    positions.maxX = max(positions.maxX, lx + lw / 2)
                    positions.minY = min(positions.minY, box.midY - 9); positions.maxY = max(positions.maxY, box.midY + 9)
                }
            }
        }
    }

    private static func buildEdgeStates(
        doc: FlowItemDoc,
        model: Model,
        state: FlowItemState,
        stepIdx: Int,
        anyFocus: Bool,
        arrowRoutes: [ArrowRoute]
    ) -> [FlowScene.EdgeState] {
        var edgeStates: [FlowScene.EdgeState] = []
        edgeStates.reserveCapacity(model.arrows.count)
        for (ai, arrow) in model.arrows.enumerated() {
            let fromItem = doc.itemIndex(model.strips[arrow.from.stripIndex].cells[arrow.from.cellIndex].itemId)
            let toItem = doc.itemIndex(model.strips[arrow.to.stripIndex].cells[arrow.to.cellIndex].itemId)
            let fromOn = fromItem.map { state.items[$0].visible } ?? false
            let toOn = toItem.map { state.items[$0].visible } ?? false
            let on = arrow.enter <= stepIdx && fromOn && toOn
            let dim = anyFocus && ((fromItem.map { state.items[$0].dim } ?? true) && (toItem.map { state.items[$0].dim } ?? true))
            let route = arrowRoutes[ai]
            edgeStates.append(FlowScene.EdgeState(on: on, dim: dim, live: false, label: route.label, heads: "hi"))
        }
        return edgeStates
    }
}
