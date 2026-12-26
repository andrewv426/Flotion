import Foundation

extension Cells {
    private struct CorridorPlanState {
        var rowGapCrossLanes: [Int: [Int]] = [:]
        var rowGapHasLabel: [Int: Bool] = [:]
        var topRowLanes: [Int] = []
        var topRowHasLabel = false
        var rowColLanes: [Int] = []
        var rowColHasLabel = false
        var rightOuterLanes: [Int] = []
        var colGapLanes: [Int: [Int]] = [:]
        var colGapHasLabel: [Int: Bool] = [:]
        var leftColLanes: [Int] = []
        var leftColHasLabel = false
        var rightColLanes: [Int] = []
        var rightColHasLabel = false
        var bottomOuterLanes: [Int] = []
        var sameRowHasLabel: [Int: Bool] = [:]
        var sameColHasLabel: [Int: Bool] = [:]
        var stripIsMatrixFollower: Set<Int>
    }

    // Pass 3a: classify arrows, plan corridor lanes, and size cells/gaps before placing boxes.
    static func planArrowCorridors(
        model: Model,
        sizes: StripSizes,
        measurer: inout WidthCache
    ) -> ArrowPlan {
        var rowPosOfStrip: [Int: Int] = [:]
        for (pos, si) in sizes.rowIndices.enumerated() { rowPosOfStrip[si] = pos }
        var colPosOfStrip: [Int: Int] = [:]
        for (pos, si) in sizes.colIndices.enumerated() { colPosOfStrip[si] = pos }

        var topologies: [ArrowTopology] = []
        var exitSides: [Side] = []
        var enterSides: [Side] = []
        var portsOnSide: [PortKey: Int] = [:]
        var corridors = CorridorPlanState(stripIsMatrixFollower: sizes.stripIsMatrixFollower)

        let lastRowPos = sizes.rowIndices.count - 1
        let lastColPos = sizes.colIndices.count - 1

        for (ai, arrow) in model.arrows.enumerated() {
            let (topo, exitSide, enterSide) = classifyArrow(
                ai: ai, arrow: arrow, model: model, sizes: sizes,
                rowPosOfStrip: rowPosOfStrip, colPosOfStrip: colPosOfStrip,
                lastRowPos: lastRowPos, lastColPos: lastColPos,
                corridors: &corridors
            )
            topologies.append(topo)
            exitSides.append(exitSide)
            enterSides.append(enterSide)
            portsOnSide[PortKey(cell: arrow.from, side: exitSide), default: 0] += 1
            portsOnSide[PortKey(cell: arrow.to, side: enterSide), default: 0] += 1
        }

        let (rowGapExtra, rowColGapNeed, colGapExtra) = computeCorridorGaps(
            model: model, corridors: corridors,
            lastRowPos: lastRowPos, lastColPos: lastColPos, measurer: &measurer
        )

        return ArrowPlan(
            topologies: topologies,
            exitSides: exitSides,
            enterSides: enterSides,
            rowPosOfStrip: rowPosOfStrip,
            colPosOfStrip: colPosOfStrip,
            portsOnSide: portsOnSide,
            stripIsMatrixFollower: corridors.stripIsMatrixFollower,
            rowGapExtra: rowGapExtra,
            rowGapCrossLanes: corridors.rowGapCrossLanes,
            rowGapHasLabel: corridors.rowGapHasLabel,
            topRowLanes: corridors.topRowLanes,
            topRowHasLabel: corridors.topRowHasLabel,
            rowColLanes: corridors.rowColLanes,
            rowColHasLabel: corridors.rowColHasLabel,
            rowColGapNeed: rowColGapNeed,
            rightOuterLanes: corridors.rightOuterLanes,
            colGapExtra: colGapExtra,
            colGapLanes: corridors.colGapLanes,
            colGapHasLabel: corridors.colGapHasLabel,
            leftColLanes: corridors.leftColLanes,
            leftColHasLabel: corridors.leftColHasLabel,
            rightColLanes: corridors.rightColLanes,
            rightColHasLabel: corridors.rightColHasLabel,
            bottomOuterLanes: corridors.bottomOuterLanes,
            arrowTrack: sizes.arrowTrack,
            maxArcTracks: sizes.maxArcTracks,
            sameRowHasLabel: corridors.sameRowHasLabel,
            sameColHasLabel: corridors.sameColHasLabel
        )
    }

    private static func classifyArrow(
        ai: Int,
        arrow: ArrowSpec,
        model: Model,
        sizes: StripSizes,
        rowPosOfStrip: [Int: Int],
        colPosOfStrip: [Int: Int],
        lastRowPos: Int,
        lastColPos: Int,
        corridors: inout CorridorPlanState
    ) -> (ArrowTopology, Side, Side) {
        let sFrom = model.strips[arrow.from.stripIndex]
        let sTo = model.strips[arrow.to.stripIndex]
        let hasLbl = !arrow.label.isEmpty

        if arrow.from.stripIndex == arrow.to.stripIndex {
            if sFrom.kind == .row {
                let rp = rowPosOfStrip[arrow.from.stripIndex] ?? 0
                if hasLbl { corridors.sameRowHasLabel[arrow.from.stripIndex] = true }
                if rp < lastRowPos { corridors.stripIsMatrixFollower.remove(sizes.rowIndices[rp + 1]) }
                return (.sameRow(rowPos: rp), .bottom, .bottom)
            } else {
                let cp = colPosOfStrip[arrow.from.stripIndex] ?? 0
                if hasLbl { corridors.sameColHasLabel[arrow.from.stripIndex] = true }
                return (.sameCol(colPos: cp), .right, .right)
            }
        }
        if sFrom.kind == .row && sTo.kind == .row {
            let fp = rowPosOfStrip[arrow.from.stripIndex] ?? 0
            let tp = rowPosOfStrip[arrow.to.stripIndex] ?? 0
            if tp == fp + 1 {
                corridors.rowGapCrossLanes[fp, default: []].append(ai)
                if hasLbl { corridors.rowGapHasLabel[fp] = true }
                corridors.stripIsMatrixFollower.remove(sizes.rowIndices[tp])
                return (.adjRowDown(upperPos: fp), .bottom, .top)
            }
            if fp == tp + 1 {
                corridors.rowGapCrossLanes[tp, default: []].append(ai)
                if hasLbl { corridors.rowGapHasLabel[tp] = true }
                corridors.stripIsMatrixFollower.remove(sizes.rowIndices[fp])
                return (.adjRowUp(upperPos: tp), .top, .bottom)
            }
            corridors.rightOuterLanes.append(ai)
            if fp < lastRowPos {
                corridors.rowGapCrossLanes[fp, default: []].append(ai)
                if hasLbl { corridors.rowGapHasLabel[fp] = true }
                corridors.stripIsMatrixFollower.remove(sizes.rowIndices[fp + 1])
            } else {
                corridors.rowColLanes.append(ai)
                if hasLbl { corridors.rowColHasLabel = true }
            }
            if tp == 0 {
                corridors.topRowLanes.append(ai)
                if hasLbl { corridors.topRowHasLabel = true }
            } else {
                corridors.rowGapCrossLanes[tp - 1, default: []].append(ai)
                if hasLbl { corridors.rowGapHasLabel[tp - 1] = true }
                corridors.stripIsMatrixFollower.remove(sizes.rowIndices[tp])
            }
            return (.nonAdjRow(fromPos: fp, toPos: tp), .bottom, .top)
        }
        if sFrom.kind == .column && sTo.kind == .column {
            let fp = colPosOfStrip[arrow.from.stripIndex] ?? 0
            let tp = colPosOfStrip[arrow.to.stripIndex] ?? 0
            if tp == fp + 1 {
                corridors.colGapLanes[fp, default: []].append(ai)
                if hasLbl { corridors.colGapHasLabel[fp] = true }
                return (.adjColRight(leftPos: fp), .right, .left)
            }
            if fp == tp + 1 {
                corridors.colGapLanes[tp, default: []].append(ai)
                if hasLbl { corridors.colGapHasLabel[tp] = true }
                return (.adjColLeft(leftPos: tp), .left, .right)
            }
            corridors.bottomOuterLanes.append(ai)
            if fp < lastColPos {
                corridors.colGapLanes[fp, default: []].append(ai)
                if hasLbl { corridors.colGapHasLabel[fp] = true }
            } else {
                corridors.rightColLanes.append(ai)
                if hasLbl { corridors.rightColHasLabel = true }
            }
            if tp == 0 {
                corridors.leftColLanes.append(ai)
                if hasLbl { corridors.leftColHasLabel = true }
            } else {
                corridors.colGapLanes[tp - 1, default: []].append(ai)
                if hasLbl { corridors.colGapHasLabel[tp - 1] = true }
            }
            return (.nonAdjCol(fromPos: fp, toPos: tp), .right, .left)
        }
        if sFrom.kind == .row && sTo.kind == .column {
            let rp = rowPosOfStrip[arrow.from.stripIndex] ?? 0
            let cp = colPosOfStrip[arrow.to.stripIndex] ?? 0
            let enterRight = sTo.indexSpec != nil && sizes.maxPtrStack[arrow.to.stripIndex] == 0
            registerRowColCorridors(ai: ai, rp: rp, cp: cp, useRight: enterRight, hasLbl: hasLbl,
                                    sizes: sizes, lastRowPos: lastRowPos, lastColPos: lastColPos, corridors: &corridors)
            return (.rowToCol(rowPos: rp, colPos: cp, enterRight: enterRight), .bottom, enterRight ? .right : .left)
        }
        let cp = colPosOfStrip[arrow.from.stripIndex] ?? 0
        let rp = rowPosOfStrip[arrow.to.stripIndex] ?? 0
        let exitRight = sFrom.indexSpec != nil && sizes.maxPtrStack[arrow.from.stripIndex] == 0
        registerRowColCorridors(ai: ai, rp: rp, cp: cp, useRight: exitRight, hasLbl: hasLbl,
                                sizes: sizes, lastRowPos: lastRowPos, lastColPos: lastColPos, corridors: &corridors)
        return (.colToRow(colPos: cp, rowPos: rp, exitRight: exitRight), exitRight ? .right : .left, .bottom)
    }

    private static func registerRowColCorridors(
        ai: Int,
        rp: Int,
        cp: Int,
        useRight: Bool,
        hasLbl: Bool,
        sizes: StripSizes,
        lastRowPos: Int,
        lastColPos: Int,
        corridors: inout CorridorPlanState
    ) {
        corridors.rowColLanes.append(ai)
        if hasLbl { corridors.rowColHasLabel = true }
        if rp < lastRowPos {
            corridors.rowGapCrossLanes[rp, default: []].append(ai)
            corridors.rightOuterLanes.append(ai)
            corridors.stripIsMatrixFollower.remove(sizes.rowIndices[rp + 1])
        }
        if useRight {
            if cp < lastColPos {
                corridors.colGapLanes[cp, default: []].append(ai)
                if hasLbl { corridors.colGapHasLabel[cp] = true }
            } else {
                corridors.rightColLanes.append(ai)
                if hasLbl { corridors.rightColHasLabel = true }
            }
        } else {
            if cp == 0 {
                corridors.leftColLanes.append(ai)
                if hasLbl { corridors.leftColHasLabel = true }
            } else {
                corridors.colGapLanes[cp - 1, default: []].append(ai)
                if hasLbl { corridors.colGapHasLabel[cp - 1] = true }
            }
        }
    }

    private static func computeCorridorGaps(
        model: Model,
        corridors: CorridorPlanState,
        lastRowPos: Int,
        lastColPos: Int,
        measurer: inout WidthCache
    ) -> ([Int: Double], Double, [Int: Double]) {
        var rowGapExtra: [Int: Double] = [:]
        for rp in 0..<max(0, lastRowPos) {
            let count = corridors.rowGapCrossLanes[rp]?.count ?? 0
            if count > 0 {
                let labeled = corridors.rowGapHasLabel[rp] ?? false
                let step = labeled ? arcLabeledStep : laneStep
                let labelRoom = labeled ? 14.0 : 0.0
                rowGapExtra[rp] = max(0, (2 * stubPad + Double(count - 1) * step + labelRoom) - rowGap)
            }
        }
        let rowColCount = corridors.rowColLanes.count
        let rowColGapNeed: Double
        if rowColCount > 0 {
            let step = corridors.rowColHasLabel ? arcLabeledStep : laneStep
            let labelRoom = corridors.rowColHasLabel ? 14.0 : 0.0
            rowColGapNeed = 2 * stubPad + Double(rowColCount - 1) * step + labelRoom
        } else {
            rowColGapNeed = 0
        }

        var colGapExtra: [Int: Double] = [:]
        for cp in 0..<max(0, lastColPos) {
            let count = corridors.colGapLanes[cp]?.count ?? 0
            if count > 0 {
                let labeled = corridors.colGapHasLabel[cp] ?? false
                let step = labeled ? 20.0 : laneStep
                let maxLblW = labeled ? (corridors.colGapLanes[cp]!.map { measurer.width(model.arrows[$0].label, size: 12, medium: false) }.max() ?? 0) : 0
                let need = max(2 * stubPad + Double(count - 1) * step, maxLblW + 2 * stubPad)
                colGapExtra[cp] = max(0, need - colGap)
            }
        }
        return (rowGapExtra, rowColGapNeed, colGapExtra)
    }

    private struct LaneCoords {
        let topRowY: [Int: Double]
        let rowGapY: [Int: [Int: Double]]
        let rowColY: [Int: Double]
        let rightOuterX: [Int: Double]
        let colGapX: [Int: [Int: Double]]
        let leftColX: [Int: Double]
        let rightColX: [Int: Double]
        let bottomOuterY: [Int: Double]
    }

    /// Computes clean orthogonal routes with separate ports, unique lanes, crossing-minimizing order,
    /// FlowMetrics arrowheads, and unambiguous label placement.
    static func routeArrows(
        model: Model,
        sizes: StripSizes,
        plan: ArrowPlan,
        positions: StripPositions,
        doc: FlowItemDoc,
        states: [FlowItemState],
        pointerStates: PointerStates,
        measurer: inout WidthCache
    ) -> [ArrowRoute] {
        let count = model.arrows.count
        guard count > 0 else { return [] }

        let lanes = computeLaneCoordinates(model: model, plan: plan, positions: positions)
        let (startPts, endPts) = assignPorts(
            model: model, plan: plan, positions: positions, lanes: lanes, measurer: &measurer
        )
        var polylines = buildPolylines(
            model: model, sizes: sizes, plan: plan, positions: positions,
            lanes: lanes, startPts: startPts, endPts: endPts
        )
        straightenShortJogs(&polylines, model: model, cellBoxes: positions.cellBoxes)
        separateOverlappingStubs(polylines: &polylines, model: model, cellBoxes: positions.cellBoxes)

        let labels = placeArrowLabels(
            model: model, polylines: polylines, positions: positions,
            doc: doc, states: states, pointerStates: pointerStates,
            measurer: &measurer
        )

        var routes: [ArrowRoute] = []
        routes.reserveCapacity(count)
        for ai in 0..<count {
            let pts = polylines[ai]
            let lineD = FlowScene.line(pts, trimStart: false, trimEnd: true)
            let headD = FlowScene.head(pts, atEnd: true)
            let lbl = labels[ai]
            routes.append(ArrowRoute(
                points: pts, lineD: lineD, headD: headD,
                label: model.arrows[ai].label,
                labelX: lbl.x, labelY: lbl.y, labelAnchor: lbl.anchor
            ))
        }
        return routes
    }

    private static func computeLaneCoordinates(
        model: Model,
        plan: ArrowPlan,
        positions: StripPositions
    ) -> LaneCoords {
        let orderedTopRow = orderCorridor(plan.topRowLanes, model: model, cellBoxes: positions.cellBoxes, horizontal: true)
        var orderedRowGap: [Int: [Int]] = [:]
        for (rp, list) in plan.rowGapCrossLanes {
            orderedRowGap[rp] = orderCorridor(list, model: model, cellBoxes: positions.cellBoxes, horizontal: true)
        }
        let orderedRowCol = orderCorridor(plan.rowColLanes, model: model, cellBoxes: positions.cellBoxes, horizontal: true)
        let orderedRightOuter = orderVerticalCorridor(plan.rightOuterLanes, model: model, cellBoxes: positions.cellBoxes)
        var orderedColGap: [Int: [Int]] = [:]
        for (cp, list) in plan.colGapLanes {
            orderedColGap[cp] = orderVerticalCorridor(list, model: model, cellBoxes: positions.cellBoxes)
        }
        let orderedLeftCol = orderVerticalCorridor(plan.leftColLanes, model: model, cellBoxes: positions.cellBoxes)
        let orderedRightCol = orderVerticalCorridor(plan.rightColLanes, model: model, cellBoxes: positions.cellBoxes)
        let orderedBottomOuter = orderCorridor(plan.bottomOuterLanes, model: model, cellBoxes: positions.cellBoxes, horizontal: true)

        func laneYMap(_ list: [Int], top: Double, labeled: Bool) -> [Int: Double] {
            let step = labeled ? arcLabeledStep : laneStep
            var m: [Int: Double] = [:]
            for (rank, ai) in list.enumerated() { m[ai] = top + stubPad + Double(rank) * step }
            return m
        }
        func laneXMap(_ list: [Int], left: Double, labeled: Bool) -> [Int: Double] {
            let step = labeled ? 20.0 : laneStep
            var m: [Int: Double] = [:]
            for (rank, ai) in list.enumerated() { m[ai] = left + stubPad + Double(rank) * step }
            return m
        }

        let topRowY = laneYMap(orderedTopRow, top: positions.topRowGutterTop, labeled: plan.topRowHasLabel)
        var rowGapY: [Int: [Int: Double]] = [:]
        for (rp, list) in orderedRowGap {
            rowGapY[rp] = laneYMap(list, top: positions.rowGapTops[rp] ?? 0, labeled: plan.rowGapHasLabel[rp] ?? false)
        }
        let rowColY = laneYMap(orderedRowCol, top: positions.rowColGutterTop, labeled: plan.rowColHasLabel)
        var rightOuterX: [Int: Double] = [:]
        for (rank, ai) in orderedRightOuter.enumerated() {
            rightOuterX[ai] = positions.rightOuterStartX + Double(rank) * laneStep
        }
        var colGapX: [Int: [Int: Double]] = [:]
        for (cp, list) in orderedColGap {
            colGapX[cp] = laneXMap(list, left: positions.colGapLefts[cp] ?? 0, labeled: plan.colGapHasLabel[cp] ?? false)
        }
        var leftColX: [Int: Double] = [:]
        let leftStep = plan.leftColHasLabel ? 20.0 : laneStep
        for (rank, ai) in orderedLeftCol.enumerated() {
            leftColX[ai] = positions.leftColGutterRight - stubPad - Double(rank) * leftStep
        }
        let rightColX = laneXMap(orderedRightCol, left: positions.rightColGutterLeft, labeled: plan.rightColHasLabel)
        var bottomOuterY: [Int: Double] = [:]
        for (rank, ai) in orderedBottomOuter.enumerated() {
            bottomOuterY[ai] = positions.bottomOuterGutterTop + Double(rank) * laneStep
        }
        return LaneCoords(
            topRowY: topRowY, rowGapY: rowGapY, rowColY: rowColY, rightOuterX: rightOuterX,
            colGapX: colGapX, leftColX: leftColX, rightColX: rightColX, bottomOuterY: bottomOuterY
        )
    }

    private static func assignPorts(
        model: Model,
        plan: ArrowPlan,
        positions: StripPositions,
        lanes: LaneCoords,
        measurer: inout WidthCache
    ) -> ([FlowPoint], [FlowPoint]) {
        func approxDepth(_ ai: Int) -> Double {
            switch plan.topologies[ai] {
            case .sameRow, .sameCol: return Double(plan.arrowTrack[ai])
            case .adjRowDown(let u), .adjRowUp(let u): return lanes.rowGapY[u]?[ai] ?? 0
            case .adjColRight(let l), .adjColLeft(let l): return lanes.colGapX[l]?[ai] ?? 0
            case .nonAdjRow(let fp, _): return (lanes.rowGapY[fp]?[ai] ?? lanes.rowColY[ai] ?? 0)
            case .nonAdjCol(let fp, _): return (lanes.colGapX[fp]?[ai] ?? lanes.rightColX[ai] ?? 0)
            case .rowToCol, .colToRow: return lanes.rowColY[ai] ?? 0
            }
        }

        struct PortReq { let arrowIndex: Int; let isOut: Bool; let otherCoord: Double; let depth: Double }
        var requests: [PortKey: [PortReq]] = [:]
        for (ai, arrow) in model.arrows.enumerated() {
            let bFrom = positions.cellBoxes[arrow.from.stripIndex][arrow.from.cellIndex]
            let bTo = positions.cellBoxes[arrow.to.stripIndex][arrow.to.cellIndex]
            let exS = plan.exitSides[ai]
            let enS = plan.enterSides[ai]
            let d = approxDepth(ai)
            let fromOther = (exS == .top || exS == .bottom) ? bTo.midX : bTo.midY
            let toOther = (enS == .top || enS == .bottom) ? bFrom.midX : bFrom.midY
            requests[PortKey(cell: arrow.from, side: exS), default: []].append(PortReq(arrowIndex: ai, isOut: true, otherCoord: fromOther, depth: d))
            requests[PortKey(cell: arrow.to, side: enS), default: []].append(PortReq(arrowIndex: ai, isOut: false, otherCoord: toOther, depth: d))
        }

        let count = model.arrows.count
        var startPts = Array(repeating: FlowPoint(x: 0, y: 0), count: count)
        var endPts = Array(repeating: FlowPoint(x: 0, y: 0), count: count)

        for (key, reqs) in requests {
            let strip = model.strips[key.cell.stripIndex]
            let box = positions.cellBoxes[key.cell.stripIndex][key.cell.cellIndex]
            let isHorizEdge = (key.side == .top || key.side == .bottom)
            let mid = isHorizEdge ? box.midX : box.midY
            let sorted = reqs.sorted { a, b in
                let da = a.otherCoord - mid
                let db = b.otherCoord - mid
                let sa = abs(da) < 0.5 ? 0 : (da < 0 ? -1 : 1)
                let sb = abs(db) < 0.5 ? 0 : (db < 0 ? -1 : 1)
                if sa != sb { return sa < sb }
                if sa == -1 { return a.depth != b.depth ? a.depth < b.depth : a.arrowIndex < b.arrowIndex }
                if sa == 1 { return a.depth != b.depth ? a.depth > b.depth : a.arrowIndex < b.arrowIndex }
                if a.arrowIndex == b.arrowIndex { return a.isOut && !b.isOut }
                return a.arrowIndex < b.arrowIndex
            }

            let coords: [Double]
            if isHorizEdge {
                let pad = min(6.0, box.w * 0.15)
                let lo = box.x + pad
                let hi = box.right - pad
                if key.side == .bottom, let idxSpec = strip.indexSpec {
                    let iw = measurer.width(idxSpec.label(at: key.cell.cellIndex), size: 12, medium: false)
                    let idxL = box.midX - iw / 2 - 3
                    let idxR = box.midX + iw / 2 + 3
                    if sorted.count == 1 {
                        if idxR + 3 <= hi { coords = [min(hi, idxR + 3)] }
                        else if idxL - 3 >= lo { coords = [max(lo, idxL - 3)] }
                        else { coords = [box.midX] }
                    } else {
                        let leftCount = sorted.count / 2
                        let rightCount = sorted.count - leftCount
                        coords = distribute(lo: lo, hi: max(lo, idxL - 2), n: leftCount)
                            + distribute(lo: min(hi, idxR + 2), hi: hi, n: rightCount)
                    }
                } else {
                    coords = distribute(lo: lo, hi: hi, n: sorted.count)
                }
            } else {
                let pad = min(5.0, box.h * 0.15)
                coords = distribute(lo: box.y + pad, hi: box.bottom - pad, n: sorted.count)
            }

            for (i, req) in sorted.enumerated() {
                let p: FlowPoint
                switch key.side {
                case .top: p = FlowPoint(x: coords[i], y: box.y)
                case .bottom: p = FlowPoint(x: coords[i], y: box.bottom)
                case .left: p = FlowPoint(x: box.x, y: coords[i])
                case .right: p = FlowPoint(x: box.right, y: coords[i])
                }
                if req.isOut { startPts[req.arrowIndex] = p } else { endPts[req.arrowIndex] = p }
            }
        }
        return (startPts, endPts)
    }

    private static func buildPolylines(
        model: Model,
        sizes: StripSizes,
        plan: ArrowPlan,
        positions: StripPositions,
        lanes: LaneCoords,
        startPts: [FlowPoint],
        endPts: [FlowPoint]
    ) -> [[FlowPoint]] {
        let count = model.arrows.count
        var polylines: [[FlowPoint]] = Array(repeating: [], count: count)
        let lastRowPos = sizes.rowIndices.count - 1
        let lastColPos = sizes.colIndices.count - 1

        for (ai, arrow) in model.arrows.enumerated() {
            let sFrom = model.strips[arrow.from.stripIndex]
            let sp = startPts[ai]
            let ep = endPts[ai]
            let track = plan.arrowTrack[ai]
            let pts: [FlowPoint]

            switch plan.topologies[ai] {
            case .sameRow:
                let idxOff = sFrom.indexSpec != nil ? (indexH + indexGap) : 0
                let stepNow = (plan.sameRowHasLabel[arrow.from.stripIndex] ?? false) ? arcLabeledStep : arcStep
                let arcY = sp.y + idxOff + arcBase + Double(track) * stepNow
                pts = [sp, FlowPoint(x: sp.x, y: arcY), FlowPoint(x: ep.x, y: arcY), ep]
            case .sameCol:
                let ptrOff = sizes.maxPtrStack[arrow.from.stripIndex] > 0 ? (ptrArrowLen + sizes.maxPtrLabelW[arrow.from.stripIndex] + 14) : 0
                let stepNow = (plan.sameColHasLabel[arrow.from.stripIndex] ?? false) ? 20.0 : arcStep
                let arcX = sp.x + ptrOff + arcBase + Double(track) * stepNow
                pts = [sp, FlowPoint(x: arcX, y: sp.y), FlowPoint(x: arcX, y: ep.y), ep]
            case .adjRowDown(let u), .adjRowUp(let u):
                let ly = lanes.rowGapY[u]?[ai] ?? ((sp.y + ep.y) / 2)
                pts = [sp, FlowPoint(x: sp.x, y: ly), FlowPoint(x: ep.x, y: ly), ep]
            case .nonAdjRow(let fp, let tp):
                let sy = fp < lastRowPos ? (lanes.rowGapY[fp]?[ai] ?? sp.y + stubPad) : (lanes.rowColY[ai] ?? sp.y + stubPad)
                let rx = lanes.rightOuterX[ai] ?? positions.rightOuterStartX
                let ty = tp == 0 ? (lanes.topRowY[ai] ?? ep.y - stubPad) : (lanes.rowGapY[tp - 1]?[ai] ?? ep.y - stubPad)
                pts = [sp, FlowPoint(x: sp.x, y: sy), FlowPoint(x: rx, y: sy), FlowPoint(x: rx, y: ty), FlowPoint(x: ep.x, y: ty), ep]
            case .adjColRight(let l), .adjColLeft(let l):
                let lx = lanes.colGapX[l]?[ai] ?? ((sp.x + ep.x) / 2)
                pts = [sp, FlowPoint(x: lx, y: sp.y), FlowPoint(x: lx, y: ep.y), ep]
            case .nonAdjCol(let fp, let tp):
                let sx = fp < lastColPos ? (lanes.colGapX[fp]?[ai] ?? sp.x + stubPad) : (lanes.rightColX[ai] ?? sp.x + stubPad)
                let by = lanes.bottomOuterY[ai] ?? positions.bottomOuterGutterTop
                let tx = tp == 0 ? (lanes.leftColX[ai] ?? ep.x - stubPad) : (lanes.colGapX[tp - 1]?[ai] ?? ep.x - stubPad)
                pts = [sp, FlowPoint(x: sx, y: sp.y), FlowPoint(x: sx, y: by), FlowPoint(x: tx, y: by), FlowPoint(x: tx, y: ep.y), ep]
            case .rowToCol(let rp, let cp, let enterRight):
                let gy = lanes.rowColY[ai] ?? positions.rowColGutterTop + stubPad
                let ex: Double
                if enterRight {
                    ex = cp < lastColPos ? (lanes.colGapX[cp]?[ai] ?? ep.x + stubPad) : (lanes.rightColX[ai] ?? ep.x + stubPad)
                } else {
                    ex = cp == 0 ? (lanes.leftColX[ai] ?? ep.x - stubPad) : (lanes.colGapX[cp - 1]?[ai] ?? ep.x - stubPad)
                }
                if rp < lastRowPos {
                    let sy = lanes.rowGapY[rp]?[ai] ?? sp.y + stubPad
                    let rx = lanes.rightOuterX[ai] ?? positions.rightOuterStartX
                    pts = [sp, FlowPoint(x: sp.x, y: sy), FlowPoint(x: rx, y: sy), FlowPoint(x: rx, y: gy), FlowPoint(x: ex, y: gy), FlowPoint(x: ex, y: ep.y), ep]
                } else {
                    pts = [sp, FlowPoint(x: sp.x, y: gy), FlowPoint(x: ex, y: gy), FlowPoint(x: ex, y: ep.y), ep]
                }
            case .colToRow(let cp, let rp, let exitRight):
                let gy = lanes.rowColY[ai] ?? positions.rowColGutterTop + stubPad
                let ex: Double
                if exitRight {
                    ex = cp < lastColPos ? (lanes.colGapX[cp]?[ai] ?? sp.x + stubPad) : (lanes.rightColX[ai] ?? sp.x + stubPad)
                } else {
                    ex = cp == 0 ? (lanes.leftColX[ai] ?? sp.x - stubPad) : (lanes.colGapX[cp - 1]?[ai] ?? sp.x - stubPad)
                }
                if rp < lastRowPos {
                    let rx = lanes.rightOuterX[ai] ?? positions.rightOuterStartX
                    let ty = lanes.rowGapY[rp]?[ai] ?? ep.y + stubPad
                    pts = [sp, FlowPoint(x: ex, y: sp.y), FlowPoint(x: ex, y: gy), FlowPoint(x: rx, y: gy), FlowPoint(x: rx, y: ty), FlowPoint(x: ep.x, y: ty), ep]
                } else {
                    pts = [sp, FlowPoint(x: ex, y: sp.y), FlowPoint(x: ex, y: gy), FlowPoint(x: ep.x, y: gy), ep]
                }
            }
            polylines[ai] = simplifyOrthogonal(pts)
        }
        return polylines
    }
}
