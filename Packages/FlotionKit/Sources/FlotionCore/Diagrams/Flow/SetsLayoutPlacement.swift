import Foundation

/// Where one label or content block goes: next to a circle, inside its region, or outside with a leader.
extension SetsLayout {
    /// Sizes of a circle name and its tag, measured once.
    struct SetLabelMetrics {
        var lines: [String]
        var w: Double
        var h: Double
        var tag: String
        var tagW: Double
        var totalH: Double
        var totalW: Double
    }

    static func placeSetLabel(
        set: SetsSetDecl,
        allSets: [SetsSetDecl],
        circles: [SetsCircle],
        circleBounds: FlowRect,
        label: String,
        tag: String,
        nameBottom: Double?,
        occupied: inout [TextBox],
        measurer: inout Measurer
    ) -> SetPlacement {
        let lines = wrapText(label, maxWidth: maxLabelWidth, size: setFontSize, medium: true, measurer: &measurer)
        let w = lines.map { measurer.width($0, size: setFontSize, medium: true) }.max() ?? 0
        let h = Double(max(1, lines.count)) * lineHeight14
        let tagW = tag.isEmpty ? 0 : measurer.width(tag, size: smallFontSize, medium: false)
        let totalH = h + (tag.isEmpty ? 0 : lineHeight12 + 2)
        let metrics = SetLabelMetrics(lines: lines, w: w, h: h, tag: tag, tagW: tagW, totalH: totalH, totalW: max(w, tagW))

        let c = circles[set.index]
        if let enclosingIdx = enclosingCircle(of: set.index, circles: circles) {
            return placeInnerSetLabel(
                set: set, circle: c, enclosingIdx: enclosingIdx, metrics: metrics,
                circles: circles, circleBounds: circleBounds, occupied: &occupied
            )
        }
        return placeOuterSetLabel(
            set: set, allSets: allSets, circle: c, metrics: metrics, circles: circles, nameBottom: nameBottom, occupied: &occupied
        )
    }

    /// The first other circle that strictly contains circle `index`, if any: that circle makes it a subset.
    static func enclosingCircle(of index: Int, circles: [SetsCircle]) -> Int? {
        let c = circles[index]
        return circles.indices.first { j in
            guard j != index else { return false }
            let other = circles[j]
            let dist = ((c.cx - other.cx) * (c.cx - other.cx) + (c.cy - other.cy) * (c.cy - other.cy)).squareRoot()
            return dist + c.r < other.r - 1.0
        }
    }

    /// A subset's name goes just above its circle when that fits inside the enclosing circle.
    /// Otherwise it moves outside every circle, on the right, with a leader to the rim.
    static func placeInnerSetLabel(
        set: SetsSetDecl,
        circle c: SetsCircle,
        enclosingIdx: Int,
        metrics m: SetLabelMetrics,
        circles: [SetsCircle],
        circleBounds: FlowRect,
        occupied: inout [TextBox]
    ) -> SetPlacement {
        let candidateY = c.cy - c.r - 6 - m.totalH
        let candidateBox = TextBox(x: c.cx - m.w / 2, y: candidateY, w: m.w, h: m.h)
        let outer = circles[enclosingIdx]
        let fitsInsideOuter = candidateBox.perimeterSamples().allSatisfy { p in
            outer.contains(p, margin: 4) && c.outside(p, margin: 3)
        }
        let clearOfOthers = circles.indices.allSatisfy { j in
            if j == set.index || j == enclosingIdx { return true }
            return candidateBox.perimeterSamples().allSatisfy { p in circles[j].outside(p, margin: 3) }
        }
        let clearOfText = !occupied.contains { $0.intersects(candidateBox, pad: 4) }

        if fitsInsideOuter && clearOfOthers && clearOfText {
            occupied.append(candidateBox)
            let block = PlacedBlock(lines: m.lines, fontSize: setFontSize, anchor: "middle", anchorX: c.cx, topY: candidateY, box: candidateBox, leaderTarget: nil)
            var tagBlock: PlacedBlock?
            if !m.tag.isEmpty {
                let tb = TextBox(x: c.cx - m.tagW / 2, y: candidateBox.bottom + 1, w: m.tagW, h: lineHeight12)
                occupied.append(tb)
                tagBlock = PlacedBlock(lines: [m.tag], fontSize: smallFontSize, anchor: "middle", anchorX: c.cx, topY: tb.y, box: tb, leaderTarget: nil)
            }
            return SetPlacement(setIndex: set.index, block: block, tagBlock: tagBlock)
        }

        let x = circleBounds.x + circleBounds.w + 22
        var y = c.cy - m.totalH / 2
        var box = TextBox(x: x, y: y, w: m.w, h: m.h)
        while occupied.contains(where: { $0.intersects(box, pad: 6) }) {
            y += m.totalH + 10
            box.y = y
        }
        occupied.append(box)
        let rimTarget = FlowPoint(x: c.cx + c.r, y: c.cy)
        let block = PlacedBlock(lines: m.lines, fontSize: setFontSize, anchor: "start", anchorX: x, topY: y, box: box, leaderTarget: rimTarget)
        var tagBlock: PlacedBlock?
        if !m.tag.isEmpty {
            let tb = TextBox(x: x, y: box.bottom + 1, w: m.tagW, h: lineHeight12)
            occupied.append(tb)
            tagBlock = PlacedBlock(lines: [m.tag], fontSize: smallFontSize, anchor: "start", anchorX: x, topY: tb.y, box: tb, leaderTarget: nil)
        }
        return SetPlacement(setIndex: set.index, block: block, tagBlock: tagBlock)
    }

    /// Whether a circle's name goes under its circle: the bottom circle of a 3-set triangle.
    static func isBelowLabel(_ c: SetsCircle, setCount: Int, circles: [SetsCircle]) -> Bool {
        let centroidY = circles.reduce(0.0) { $0 + $1.cy } / Double(circles.count)
        return setCount == 3 && c.cy - centroidY > 20
    }

    /// The bottom line shared by every name above its circle, so side-by-side names stand on one line.
    /// It clears the highest circle top by 8 pt, and leaves room for a tag under the names when any set has one.
    static func sharedNameBottom(sets: [SetsSetDecl], circles: [SetsCircle], anyTag: Bool) -> Double? {
        var top: Double?
        for set in sets {
            let c = circles[set.index]
            guard enclosingCircle(of: set.index, circles: circles) == nil,
                  !isBelowLabel(c, setCount: sets.count, circles: circles) else { continue }
            top = min(top ?? c.cy - c.r, c.cy - c.r)
        }
        guard let top else { return nil }
        return top - 8 - (anyTag ? lineHeight12 + 2 : 0)
    }

    /// A circle's name sits above its circle, below it at the bottom of a 3-set triangle, or beside it.
    /// Names above share `nameBottom`, so they stand on one line; a tag hangs under its own name.
    static func placeOuterSetLabel(
        set: SetsSetDecl,
        allSets: [SetsSetDecl],
        circle c: SetsCircle,
        metrics m: SetLabelMetrics,
        circles: [SetsCircle],
        nameBottom: Double?,
        occupied: inout [TextBox]
    ) -> SetPlacement {
        let centroidX = circles.reduce(0.0) { $0 + $1.cx } / Double(circles.count)
        let dx = c.cx - centroidX
        let below = isBelowLabel(c, setCount: allSets.count, circles: circles)
        let aboveTop = (nameBottom ?? (c.cy - c.r - 8)) - m.h

        let anchor: String
        let anchorX: Double
        let topY: Double
        if below {
            anchor = "middle"
            anchorX = c.cx
            topY = c.cy + c.r + 8
        } else if abs(dx) < 8 {
            anchor = "middle"
            anchorX = c.cx
            topY = aboveTop
        } else if dx < 0 {
            anchor = "end"
            anchorX = c.cx - c.r * 0.25
            topY = aboveTop
        } else {
            anchor = "start"
            anchorX = c.cx + c.r * 0.25
            topY = aboveTop
        }

        let textLeftX: Double
        switch anchor {
        case "middle": textLeftX = anchorX - m.w / 2
        case "end": textLeftX = anchorX - m.w
        default: textLeftX = anchorX
        }
        var box = TextBox(x: textLeftX, y: topY, w: m.w, h: m.h)

        // Push the name away from every circle and every other label, one step at a time.
        var guardCount = 0
        while guardCount < 40 {
            let hitsCircle = circles.indices.contains { j in
                !box.padded(textClearance).perimeterSamples().allSatisfy { circles[j].outside($0, margin: 1.5) }
            }
            let hitsText = occupied.contains { $0.intersects(box, pad: 4) }
            if !hitsCircle && !hitsText { break }
            box.y += (below ? 4 : -4)
            guardCount += 1
        }

        occupied.append(box)
        let block = PlacedBlock(lines: m.lines, fontSize: setFontSize, anchor: anchor, anchorX: anchorX, topY: box.y, box: box, leaderTarget: nil)
        var tagBlock: PlacedBlock?
        if !m.tag.isEmpty {
            let tagLeftX: Double
            switch anchor {
            case "middle": tagLeftX = anchorX - m.tagW / 2
            case "end": tagLeftX = anchorX - m.tagW
            default: tagLeftX = anchorX
            }
            let tb = TextBox(x: tagLeftX, y: box.bottom + 1, w: m.tagW, h: lineHeight12)
            occupied.append(tb)
            tagBlock = PlacedBlock(lines: [m.tag], fontSize: smallFontSize, anchor: anchor, anchorX: anchorX, topY: tb.y, box: tb, leaderTarget: nil)
        }
        return SetPlacement(setIndex: set.index, block: block, tagBlock: tagBlock)
    }

    /// Tries each size in `sizes` in progressively narrower wraps, at every candidate point of the region.
    /// Returns nil when no whole block fits strictly inside its region, clear of `avoid` (set names).
    static func placeInsideAtomicRegion(
        mask: Int,
        sample: SetsRegionSample,
        circles: [SetsCircle],
        activeMask: Int,
        text: String,
        tag: String,
        sizes: [(Double, Double)],
        avoid: [TextBox],
        beside: Double,
        dense: Bool = false,
        occupied: [TextBox],
        measurer: inout Measurer
    ) -> (block: PlacedBlock, tagBlock: PlacedBlock?)? {
        guard !text.isEmpty || !tag.isEmpty else { return nil }

        for (size, lh) in sizes {
            let medium = size >= 14
            let widthsToTry = contentWidths(text, size: size, medium: medium, measurer: &measurer)
            for maxW in widthsToTry {
                let lines = text.isEmpty ? [] : contentLines(text, maxWidth: maxW, size: size, medium: medium, measurer: &measurer)
                if lines.count > maxLines { continue }
                let textW = lines.map { measurer.width($0, size: size, medium: medium) }.max() ?? 0
                let textH = Double(lines.count) * lh
                let tagW = tag.isEmpty ? 0 : measurer.width(tag, size: smallFontSize, medium: false)
                let tagH = tag.isEmpty ? 0 : lineHeight12 + 2
                let combinedW = max(textW, tagW)
                let combinedH = textH + tagH

                for center in (dense ? sample.dense : sample.candidates) {
                    let topY = center.y - combinedH / 2
                    let combinedBox = TextBox(x: center.x - combinedW / 2, y: topY, w: combinedW, h: combinedH)
                    guard boxFitsStrictlyInMask(combinedBox, mask: mask, circles: circles, activeMask: activeMask, margin: edgePad),
                          !occupied.contains(where: { $0.intersects(combinedBox, pad: 2) }),
                          avoid.allSatisfy({ clearOfSetName(combinedBox, $0, beside: beside) }) else { continue }
                    let textBox = TextBox(x: center.x - textW / 2, y: topY, w: textW, h: max(textH, lh))
                    let block = PlacedBlock(lines: lines, fontSize: size, anchor: "middle", anchorX: center.x, topY: topY, box: textBox, leaderTarget: nil)
                    var tagBlock: PlacedBlock?
                    if !tag.isEmpty {
                        let ty = topY + textH + 2
                        let tbox = TextBox(x: center.x - tagW / 2, y: ty, w: tagW, h: lineHeight12)
                        tagBlock = PlacedBlock(lines: [tag], fontSize: smallFontSize, anchor: "middle", anchorX: center.x, topY: ty, box: tbox, leaderTarget: nil)
                    }
                    return (block, tagBlock)
                }
            }
        }
        return nil
    }

    /// Contents keep 14 pt from a set name above or below it, and `beside` pt from one beside it.
    static func clearOfSetName(_ box: TextBox, _ name: TextBox, beside: Double) -> Bool {
        let gapX = max(0, max(name.x - box.right, box.x - name.right))
        let gapY = max(0, max(name.y - box.bottom, box.y - name.bottom))
        return gapX >= beside || gapY >= 14
    }

    /// The widths tried for region contents, widest first. A comma list also tries a width that holds its
    /// longest item, so each item can stand on its own line instead of breaking mid-item.
    static func contentWidths(_ text: String, size: Double, medium: Bool, measurer: inout Measurer) -> [Double] {
        var widths: [Double] = [1000]
        let items = text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        if items.count > 1 {
            let longest = items.map { measurer.width($0, size: size, medium: medium) }.max() ?? 0
            if longest > 92 { widths.append(ceil(longest) + 1) }
        }
        return widths + [92, 76, 60, 46, 36]
    }

    static func boxFitsStrictlyInMask(
        _ box: TextBox,
        mask: Int,
        circles: [SetsCircle],
        activeMask: Int,
        margin: Double
    ) -> Bool {
        for p in box.perimeterSamples(step: 4.0) {
            for i in circles.indices where (activeMask & (1 << i)) != 0 {
                let wantIn = (mask & (1 << i)) != 0
                if wantIn {
                    if !circles[i].contains(p, margin: margin) { return false }
                } else {
                    if !circles[i].outside(p, margin: margin) { return false }
                }
            }
        }
        return true
    }

    /// Picks the side of the diagram (0 left, 1 right, 2 top, 3 bottom) for an outside label,
    /// preferring the side the pole points to and a side with a clear straight leader.
    static func chooseOuterSide(pole: FlowPoint, circleBounds: FlowRect, occupied: [TextBox]) -> Int {
        let centerX = circleBounds.x + circleBounds.w / 2
        let centerY = circleBounds.y + circleBounds.h / 2
        let dx = pole.x - centerX
        let dy = pole.y - centerY
        let preferredOrder: [Int]
        if abs(dx) < 16 && abs(dy) < 16 {
            // Near the center of a 3-set diagram, straight horizontal routes pass cleanly between the side pockets.
            preferredOrder = [1, 0, 2, 3]
        } else if abs(dy) > abs(dx) * 1.15 {
            preferredOrder = dy < 0 ? [2, 1, 0, 3] : [3, 1, 0, 2]
        } else {
            preferredOrder = dx < 0 ? [0, 1, 2, 3] : [1, 0, 2, 3]
        }
        // The pole usually sits inside its own value box, which is not an obstacle for its own leader.
        let obstacles = occupied.filter { !$0.contains(pole) }
        return preferredOrder.first { side in
            let probe: FlowPoint
            switch side {
            case 0: probe = FlowPoint(x: circleBounds.x - 20, y: pole.y)
            case 1: probe = FlowPoint(x: circleBounds.x + circleBounds.w + 20, y: pole.y)
            case 2: probe = FlowPoint(x: pole.x, y: circleBounds.y - 20)
            default: probe = FlowPoint(x: pole.x, y: circleBounds.y + circleBounds.h + 20)
            }
            return !obstacles.contains { segmentIntersectsRect(pole, probe, $0.padded(2.5)) }
        } ?? preferredOrder[0]
    }

    /// A label outside every circle, on the given side, with its leader ending at the pole.
    /// The label moves away from anything already placed.
    static func placeOutsideWithLeader(
        side: Int,
        pole: FlowPoint,
        text: String,
        tag: String,
        maxWidth: Double = 140,
        circleBounds: FlowRect,
        contentRect: FlowRect,
        occupied: inout [TextBox],
        measurer: inout Measurer
    ) -> (block: PlacedBlock, tagBlock: PlacedBlock?) {
        let size = smallFontSize
        let lh = lineHeight12
        let lines = contentLines(text, maxWidth: maxWidth, size: size, medium: false, measurer: &measurer)
        let w = lines.map { measurer.width($0, size: size, medium: false) }.max() ?? 0
        let h = Double(max(1, lines.count)) * lh
        let tagW = tag.isEmpty ? 0 : measurer.width(tag, size: smallFontSize, medium: false)
        let totalW = max(w, tagW)
        let totalH = h + (tag.isEmpty ? 0 : lineHeight12 + 2)
        let padOut = 24.0

        let anchor: String
        var x: Double
        var y: Double
        switch side {
        case 0: // left
            anchor = "end"
            x = min(circleBounds.x, contentRect.x) - padOut
            y = pole.y - totalH / 2
        case 1: // right
            anchor = "start"
            x = max(circleBounds.x + circleBounds.w, contentRect.x + contentRect.w) + padOut
            y = pole.y - totalH / 2
        case 2: // top
            anchor = "middle"
            x = pole.x
            y = min(circleBounds.y, contentRect.y) - padOut - totalH
        default: // bottom
            anchor = "middle"
            x = pole.x
            y = max(circleBounds.y + circleBounds.h, contentRect.y + contentRect.h) + padOut
        }

        func boxAt(_ ax: Double, _ topY: Double, width: Double, height: Double) -> TextBox {
            switch anchor {
            case "end": TextBox(x: ax - width, y: topY, w: width, h: height)
            case "middle": TextBox(x: ax - width / 2, y: topY, w: width, h: height)
            default: TextBox(x: ax, y: topY, w: width, h: height)
            }
        }

        var combined = boxAt(x, y, width: totalW, height: totalH)
        var guardCount = 0
        while guardCount < 40 && occupied.contains(where: { $0.intersects(combined, pad: 6) }) {
            if side == 2 {
                y -= 10
            } else {
                y += 10
            }
            combined = boxAt(x, y, width: totalW, height: totalH)
            guardCount += 1
        }
        let textBox = boxAt(x, y, width: w, height: h)
        occupied.append(textBox)
        let block = PlacedBlock(lines: lines, fontSize: size, anchor: anchor, anchorX: x, topY: y, box: textBox, leaderTarget: pole)
        var tagBlock: PlacedBlock?
        if !tag.isEmpty {
            let tbox = boxAt(x, textBox.bottom + 2, width: tagW, height: lineHeight12)
            occupied.append(tbox)
            tagBlock = PlacedBlock(lines: [tag], fontSize: smallFontSize, anchor: anchor, anchorX: x, topY: tbox.y, box: tbox, leaderTarget: nil)
        }
        return (block, tagBlock)
    }
}
