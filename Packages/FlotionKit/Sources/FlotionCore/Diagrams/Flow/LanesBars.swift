import Foundation

extension LanesLayout {
    // MARK: Bar Labels

    /// Places bars and their labels. `routes` are the arrows already drawn: outside labels keep off them.
    static func placeBars(_ model: LanesModel, axis: Axis, geo: RowGeometry, routes: [[FlowPoint]] = [],
                          measure: (String, Double, Bool) -> Double) -> [PlacedBar] {
        var placed: [PlacedBar] = []
        placed.reserveCapacity(model.bars.count)
        var allBarBoxes: [LanesGeo.Box] = []
        let arrowsIn = Set(model.dependencies.map(\.toBar))
        let arrowsOut = Set(model.dependencies.map(\.fromBar))
        for (i, bar) in model.bars.enumerated() {
            let sub = geo.barSubRow[i]
            let span = barSpan(bar, axis: axis)
            let x0 = span.x0
            let w = span.x1 - span.x0
            let y = geo.barY[i]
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
                for route in routes { for (a, b) in zip(route, route.dropFirst()) where box.intersectsSegment(a, b) { hits += 10 } }
                if cand.anchor == "middle" { hits += 2 }
                // Arrows enter a bar from the left and leave it on the right, so a label there would sit on them.
                if cand.anchor == "end", arrowsIn.contains(i) { hits += 10 }
                if cand.anchor == "start", arrowsOut.contains(i) { hits += 10 }
                if hits < bestScore {
                    bestScore = hits
                    chosen = cand
                    if hits == 0 { break }
                }
            }
            // If every standard spot collided (e.g. very packed short bars), search a small grid to the right of the bar.
            if bestScore >= 10 {
                let rightX = pb.x + pb.w + outsideLabelGap
                if let clear = findClearOffset(x: rightX, baseY: cy, width: pb.labelWidth, anchor: "start",
                                               bars: allBarBoxes, excludeBar: i, texts: occupiedTexts, routes: routes) {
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

    /// The first spot near `x` and `baseY` where the text clears every bar, every other text and every arrow.
    static func findClearOffset(
        x: Double, baseY: Double, width: Double, anchor: String,
        bars: [LanesGeo.Box], excludeBar: Int, texts: [LanesGeo.Box], routes: [[FlowPoint]]
    ) -> (x: Double, y: Double, anchor: String)? {
        for dx in [0.0, 8, 16, 24, 32, 48, 64] {
            for shift in [0.0, 16, -16, 28, -28, 40, -40] {
                let box = LanesGeo.textBox(x: x + dx, y: baseY + shift, width: width, size: 12, anchor: anchor)
                let barHit = bars.indices.contains { $0 != excludeBar && box.intersects(bars[$0], pad: 1) }
                let textHit = texts.contains { box.intersects($0, pad: 2) }
                let routeHit = routes.contains { route in
                    zip(route, route.dropFirst()).contains { box.intersectsSegment($0.0, $0.1) }
                }
                if !barHit && !textHit && !routeHit { return (x + dx, baseY + shift, anchor) }
            }
        }
        return nil
    }
    /// Bar fills, all in the front layer and ahead of every frame, label and note. An opaque fill then covers the
    /// arrows and grid lines behind it, and no arrow shows over a bar.
    static func appendBarFills(
        _ model: LanesModel, placedBars: [PlacedBar], states: [FlowItemState],
        marks: inout [FlowScene.Mark], stepMarks: inout [[FlowScene.MarkState]]
    ) {
        for pb in placedBars {
            let rectD = LanesGeo.roundedRectPath(x: pb.x, y: pb.y, w: pb.w, h: pb.h, r: barRadius)
            marks.append(FlowScene.Mark(role: .bar, layer: .front))
            for stepIdx in states.indices {
                let st = states[stepIdx].items[pb.bar.itemIndex]
                let on = pb.bar.enter <= stepIdx && st.visible
                let tone = st.tone?.rawValue ?? "n3"
                stepMarks[stepIdx].append(FlowScene.MarkState(on: on, dim: st.dim, d: rectD, tone: tone, active: st.active))
            }
        }
    }

    /// Bar frames and labels, after every bar fill.
    static func appendBarFrames(
        _ model: LanesModel, placedBars: [PlacedBar], states: [FlowItemState],
        marks: inout [FlowScene.Mark], stepMarks: inout [[FlowScene.MarkState]]
    ) {
        for pb in placedBars {
            let rectD = LanesGeo.roundedRectPath(x: pb.x, y: pb.y, w: pb.w, h: pb.h, r: barRadius)
            let origLabel = model.doc.items[pb.bar.itemIndex].label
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
}
