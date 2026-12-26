import Foundation

extension Cells {
    /// Half of the label halo: `.elabel` paints a 5 px stroke behind the text.
    private static let labelHalo = 2.5

    private struct ArrowGeometry {
        let segs: [[Seg]]
        let bboxes: [PlacedText]
        let headBoxes: [PlacedText]
        let lengths: [Double]
    }

    static func placeArrowLabels(
        model: Model,
        polylines: [[FlowPoint]],
        positions: StripPositions,
        doc: FlowItemDoc,
        states: [FlowItemState],
        pointerStates: PointerStates,
        measurer: inout WidthCache
    ) -> [(x: Double, y: Double, anchor: String)] {
        let count = model.arrows.count
        var result = Array(repeating: (x: 0.0, y: 0.0, anchor: "middle"), count: count)
        let labeledIndices = model.arrows.indices.filter { !model.arrows[$0].label.isEmpty }
        guard !labeledIndices.isEmpty else { return result }

        let geo = buildArrowGeometry(polylines: polylines)
        var obstacles = gatherLabelObstacles(
            model: model, positions: positions, doc: doc, states: states,
            pointerStates: pointerStates, measurer: &measurer
        )

        let order = labeledIndices.sorted { geo.lengths[$0] < geo.lengths[$1] }
        let labelH = 10.8

        for ai in order {
            let text = model.arrows[ai].label
            let lw = measurer.width(text, size: 12, medium: false)
            let candidates = labelCandidates(for: geo.segs[ai])
            if let chosen = pickBestLabelCandidate(
                arrowIndex: ai, candidates: candidates, lw: lw, labelH: labelH,
                geo: geo, obstacles: obstacles
            ) {
                result[ai] = (chosen.x, chosen.y, chosen.anchor)
                obstacles.append(chosen.rect)
            } else if let mid = polylines[ai].dropFirst().first {
                result[ai] = (mid.x, mid.y - 9, "middle")
            }
        }
        return result
    }

    private static func buildArrowGeometry(polylines: [[FlowPoint]]) -> ArrowGeometry {
        var arrowSegs: [[Seg]] = []
        var arrowBBoxes: [PlacedText] = []
        var arrowHeadBoxes: [PlacedText] = []
        var arrowLengths: [Double] = []
        for pts in polylines {
            var segs: [Seg] = []
            var total = 0.0
            var minX = Double.infinity, maxX = -Double.infinity
            var minY = Double.infinity, maxY = -Double.infinity
            for i in 0..<(pts.count - 1) {
                let s = Seg(x1: pts[i].x, y1: pts[i].y, x2: pts[i + 1].x, y2: pts[i + 1].y)
                segs.append(s)
                total += hypot(s.x2 - s.x1, s.y2 - s.y1)
                minX = min(minX, s.minX); maxX = max(maxX, s.maxX)
                minY = min(minY, s.minY); maxY = max(maxY, s.maxY)
            }
            arrowSegs.append(segs)
            arrowBBoxes.append(PlacedText(lx: minX, rx: maxX, ty: minY, by: maxY))
            arrowLengths.append(total)
            if pts.count >= 2 {
                let q = pts[pts.count - 1], f = pts[pts.count - 2]
                let len = max(hypot(q.x - f.x, q.y - f.y), 0.001)
                let ux = (q.x - f.x) / len, uy = (q.y - f.y) / len
                let tipX = q.x - ux * FlowMetrics.tipGap
                let tipY = q.y - uy * FlowMetrics.tipGap
                let baseX = tipX - ux * FlowMetrics.headLength
                let baseY = tipY - uy * FlowMetrics.headLength
                let h = FlowMetrics.headHalf
                let xs = [tipX, baseX - uy * h, baseX + uy * h]
                let ys = [tipY, baseY + ux * h, baseY - ux * h]
                arrowHeadBoxes.append(PlacedText(lx: xs.min()!, rx: xs.max()!, ty: ys.min()!, by: ys.max()!))
            } else {
                arrowHeadBoxes.append(PlacedText(lx: 0, rx: 0, ty: 0, by: 0))
            }
        }
        return ArrowGeometry(segs: arrowSegs, bboxes: arrowBBoxes, headBoxes: arrowHeadBoxes, lengths: arrowLengths)
    }

    private static func gatherLabelObstacles(
        model: Model,
        positions: StripPositions,
        doc: FlowItemDoc,
        states: [FlowItemState],
        pointerStates: PointerStates,
        measurer: inout WidthCache
    ) -> [PlacedText] {
        var obstacles: [PlacedText] = []
        for (si, strip) in model.strips.enumerated() {
            for b in positions.cellBoxes[si] {
                obstacles.append(PlacedText(lx: b.x, rx: b.right, ty: b.y, by: b.bottom))
            }
            if !strip.title.isEmpty {
                let tw = measurer.width(strip.title, size: 12, medium: false)
                let pos = positions.stripTitlePos[si]
                let lx = pos.anchor == "end" ? pos.x - tw : pos.x - tw / 2
                obstacles.append(PlacedText(lx: lx, rx: lx + tw, ty: pos.y - 7, by: pos.y + 7))
            }
            if let idxSpec = strip.indexSpec {
                for ci in strip.cells.indices {
                    let iw = measurer.width(idxSpec.label(at: ci), size: 12, medium: false)
                    let b = positions.cellBoxes[si][ci]
                    if strip.kind == .row {
                        let iy = b.bottom + indexGap + 7
                        obstacles.append(PlacedText(lx: b.midX - iw / 2, rx: b.midX + iw / 2, ty: iy - 7, by: iy + 7))
                    } else {
                        obstacles.append(PlacedText(lx: b.x - 8 - iw, rx: b.x - 8, ty: b.midY - 7, by: b.midY + 7))
                    }
                }
            }
        }
        for ov in positions.placedOverflowByRef.values {
            let bottom = ov.y + (ov.subtext.isEmpty ? 7 : 21)
            obstacles.append(PlacedText(lx: ov.x - ov.w / 2, rx: ov.x + ov.w / 2, ty: ov.y - 7, by: bottom))
        }
        for (stepIdx, state) in states.enumerated() {
            var stackByCell: [CellRef: [Int]] = [:]
            for pIdx in model.pointers.indices {
                guard let itemIdx = doc.itemIndex(model.pointers[pIdx].itemId), state.items[itemIdx].visible else { continue }
                stackByCell[pointerStates.positionsByStep[stepIdx][pIdx], default: []].append(pIdx)
            }
            for (ref, pIndices) in stackByCell {
                let strip = model.strips[ref.stripIndex]
                let box = positions.cellBoxes[ref.stripIndex][ref.cellIndex]
                let ovTop = positions.placedOverflowByRef[ref].flatMap { $0.isAbove ? ($0.h + 14) : nil } ?? 0
                for (slot, pIdx) in pIndices.enumerated() {
                    let lw = measurer.width(state.items[doc.itemIndex(model.pointers[pIdx].itemId)!].label, size: 12, medium: true)
                    if strip.kind == .row {
                        let ly = box.y - 2 - ovTop - ptrArrowLen - 6 - Double(slot) * ptrRowH
                        obstacles.append(PlacedText(lx: box.midX - lw / 2, rx: box.midX + lw / 2, ty: ly - 7, by: ly + 7))
                    } else {
                        let lx = box.right + 2 + ptrArrowLen + 5 + lw / 2
                        obstacles.append(PlacedText(lx: lx - lw / 2, rx: lx + lw / 2, ty: box.midY - 7, by: box.midY + 7))
                    }
                }
            }
        }
        return obstacles
    }

    private static func labelCandidates(for segs: [Seg]) -> [(x: Double, y: Double, anchor: String, pref: Int)] {
        var candidates: [(x: Double, y: Double, anchor: String, pref: Int)] = []
        for seg in segs {
            if seg.isH {
                let len = seg.maxX - seg.minX
                let midX = (seg.minX + seg.maxX) / 2
                let yAbove = seg.y1 - 9.0
                let yBelow = seg.y1 + 9.0
                if len >= 10 {
                    candidates.append((midX, yAbove, "middle", 0))
                    candidates.append((midX, yBelow, "middle", 1))
                    candidates.append((seg.minX + 4, yAbove, "start", 2))
                    candidates.append((seg.maxX - 4, yAbove, "end", 2))
                    candidates.append((seg.minX + 4, yBelow, "start", 3))
                    candidates.append((seg.maxX - 4, yBelow, "end", 3))
                    if len >= 40 {
                        for frac in [0.15, 0.3, 0.7, 0.85] {
                            let fx = seg.minX + len * frac
                            candidates.append((fx, yAbove, "middle", 2))
                            candidates.append((fx, yBelow, "middle", 3))
                        }
                    }
                }
                candidates.append((seg.maxX + 6, seg.y1, "start", 4))
                candidates.append((seg.minX - 6, seg.y1, "end", 4))
                candidates.append((seg.maxX + 6, yAbove, "start", 5))
                candidates.append((seg.minX - 6, yAbove, "end", 5))
                candidates.append((seg.maxX + 6, yBelow, "start", 5))
                candidates.append((seg.minX - 6, yBelow, "end", 5))
            } else if seg.isV {
                let len = seg.maxY - seg.minY
                let midY = (seg.minY + seg.maxY) / 2
                if len >= 12 {
                    candidates.append((seg.x1 + 6, midY, "start", 1))
                    candidates.append((seg.x1 - 6, midY, "end", 1))
                    if len >= 36 {
                        for frac in [0.18, 0.35, 0.65, 0.82] {
                            let fy = seg.minY + len * frac
                            candidates.append((seg.x1 + 6, fy, "start", 3))
                            candidates.append((seg.x1 - 6, fy, "end", 3))
                        }
                    }
                }
            }
        }
        return candidates
    }

    private static func pickBestLabelCandidate(
        arrowIndex ai: Int,
        candidates: [(x: Double, y: Double, anchor: String, pref: Int)],
        lw: Double,
        labelH: Double,
        geo: ArrowGeometry,
        obstacles: [PlacedText]
    ) -> (x: Double, y: Double, anchor: String, rect: PlacedText)? {
        func rectsOverlap(_ a: PlacedText, _ b: PlacedText, pad: Double) -> Bool {
            !(a.rx + pad <= b.lx || b.rx + pad <= a.lx || a.by + pad <= b.ty || b.by + pad <= a.ty)
        }
        func segHitsRect(_ s: Seg, _ r: PlacedText, pad: Double) -> Bool {
            let lx = r.lx - pad, rx = r.rx + pad, ty = r.ty - pad, by = r.by + pad
            if s.isH { return s.y1 >= ty && s.y1 <= by && s.maxX >= lx && s.minX <= rx }
            if s.isV { return s.x1 >= lx && s.x1 <= rx && s.maxY >= ty && s.minY <= by }
            return false
        }
        func rectSegDist(_ r: PlacedText, _ s: Seg) -> Double {
            if segHitsRect(s, r, pad: 0) { return 0 }
            let dx: Double
            if s.maxX < r.lx { dx = r.lx - s.maxX }
            else if s.minX > r.rx { dx = s.minX - r.rx }
            else { dx = 0 }
            let dy: Double
            if s.maxY < r.ty { dy = r.ty - s.maxY }
            else if s.minY > r.by { dy = s.minY - r.by }
            else { dy = 0 }
            return hypot(dx, dy)
        }

        var bestChoice: (x: Double, y: Double, anchor: String, rect: PlacedText)?
        var bestKey = (clean: -1, nearer: -1, negOwn: -Double.infinity, margin: -Double.infinity, negPref: -999)

        for cand in candidates {
            let lx: Double = cand.anchor == "middle" ? cand.x - lw / 2 : (cand.anchor == "end" ? cand.x - lw : cand.x)
            let rect = PlacedText(lx: lx, rx: lx + lw, ty: cand.y - labelH / 2, by: cand.y + labelH / 2)

            var hitObstacle = false
            for obs in obstacles where rectsOverlap(rect, obs, pad: 1.0) { hitObstacle = true; break }
            var hitLine = false
            var ownDist = Double.infinity
            var otherDist = Double.infinity
            for (aj, sList) in geo.segs.enumerated() {
                if aj == ai {
                    for s in sList {
                        if segHitsRect(s, rect, pad: labelHalo + 0.8) { hitLine = true }
                        ownDist = min(ownDist, rectSegDist(rect, s))
                    }
                } else {
                    let bb = geo.bboxes[aj]
                    let bbDx = bb.rx < rect.lx ? rect.lx - bb.rx : (bb.lx > rect.rx ? bb.lx - rect.rx : 0)
                    let bbDy = bb.by < rect.ty ? rect.ty - bb.by : (bb.ty > rect.by ? bb.ty - rect.by : 0)
                    let bbDist = hypot(bbDx, bbDy)
                    if bbDist < otherDist || bbDist <= 1.0 {
                        for s in sList {
                            if segHitsRect(s, rect, pad: labelHalo + 0.8) { hitLine = true }
                            otherDist = min(otherDist, rectSegDist(rect, s))
                        }
                    }
                    if rectsOverlap(rect, geo.headBoxes[aj], pad: labelHalo + 1.0) { hitLine = true }
                }
            }
            if rectsOverlap(rect, geo.headBoxes[ai], pad: labelHalo + 0.8) { hitLine = true }

            let clean = (!hitObstacle && !hitLine) ? 1 : 0
            let nearer = (ownDist + 0.1 < otherDist) ? 1 : 0
            let key = (clean: clean, nearer: nearer, negOwn: -ownDist, margin: otherDist - ownDist, negPref: -cand.pref)
            if key > bestKey {
                bestKey = key
                bestChoice = (cand.x, cand.y, cand.anchor, rect)
            }
        }
        return bestChoice
    }
}
