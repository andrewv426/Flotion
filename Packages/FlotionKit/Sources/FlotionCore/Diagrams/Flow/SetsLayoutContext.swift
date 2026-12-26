import Foundation

extension SetsLayout {
    typealias Texts = (longest: String, longestTag: String)
    typealias Overflow = (region: SetsRegionDecl, pole: FlowPoint)

    /// Mutable state of one layout run: what is placed so far, and the text measurer.
    /// The placement order is fixed, so every step sees the same boxes as before.
    struct Context {
        let model: SetsModel
        let fullMask: Int
        let circleBounds: FlowRect
        let atomicSamples: [Int: SetsRegionSample]
        /// Longest label and tag over every step, so placement never jumps between steps.
        let setTexts: [Texts]
        let regionTexts: [Texts]
        var measurer = Measurer()
        var occupied: [TextBox] = []
        var leaderAvoidBoxes: [TextBox] = []
        var setPlacements: [SetPlacement] = []
        var contentPlacements: [Int: ContentPlacement] = [:]
        var contentRect: FlowRect

        init(model: SetsModel) {
            self.model = model
            fullMask = (1 << model.sets.count) - 1
            atomicSamples = SetsGeometry.sampleAtomicRegions(circles: model.circles, activeMask: fullMask)
            circleBounds = SetsGeometry.circleBounds(model.circles)
            setTexts = model.sets.map { Context.longestTexts(model.doc, $0.syntheticID, fallback: $0.label) }
            regionTexts = model.regions.map { Context.longestTexts(model.doc, $0.syntheticID, fallback: $0.initialText) }
            contentRect = circleBounds
        }

        static func longestTexts(_ doc: FlowItemDoc, _ id: String, fallback: String) -> Texts {
            guard let idx = doc.itemIndex(id) else { return (fallback, "") }
            let item = doc.items[idx]
            let longest = item.labels.max(by: { $0.count < $1.count }) ?? fallback
            let longestTag = item.tags.max(by: { $0.count < $1.count }) ?? ""
            return (longest, longestTag)
        }

        /// Circle names, outside their own circle (see `placeSetLabel`).
        mutating func placeSetLabels() {
            for st in model.sets {
                let info = setTexts[st.index]
                let placement = SetsLayout.placeSetLabel(
                    set: st,
                    allSets: model.sets,
                    circles: model.circles,
                    circleBounds: circleBounds,
                    label: info.longest,
                    tag: info.longestTag,
                    occupied: &occupied,
                    measurer: &measurer
                )
                setPlacements.append(placement)
                leaderAvoidBoxes.append(placement.block.box)
                if let tb = placement.tagBlock?.box { leaderAvoidBoxes.append(tb) }
            }
        }

        /// Contents of atomic regions go inside their exact region when they fit.
        /// Returns the regions that did not fit: whole (`overflowing`) or only their tag (`tagOverflow`).
        mutating func placeAtomicContents() -> (overflowing: [Overflow], tagOverflow: [Overflow]) {
            var overflowing: [Overflow] = []
            var tagOverflow: [Overflow] = []
            for reg in model.regions where reg.masks != [0] && reg.isAtomic {
                guard let maskVal = reg.masks.first, let sample = atomicSamples[maskVal] else { continue }
                let info = regionTexts[reg.index]
                if let inside = SetsLayout.placeInsideAtomicRegion(
                    mask: maskVal, sample: sample, circles: model.circles, activeMask: fullMask,
                    text: info.longest, tag: info.longestTag, occupied: occupied, measurer: &measurer
                ) {
                    occupied.append(inside.block.box)
                    leaderAvoidBoxes.append(inside.block.box)
                    if let tb = inside.tagBlock?.box {
                        occupied.append(tb)
                        leaderAvoidBoxes.append(tb)
                    }
                    contentPlacements[reg.index] = ContentPlacement(block: inside.block, tagBlock: inside.tagBlock)
                } else if !info.longest.isEmpty, let valueOnly = SetsLayout.placeInsideAtomicRegion(
                    mask: maskVal, sample: sample, circles: model.circles, activeMask: fullMask,
                    text: info.longest, tag: "", occupied: occupied, measurer: &measurer
                ) {
                    // The value fits alone: it stays inside, and only the tag goes outside with its own leader.
                    occupied.append(valueOnly.block.box)
                    leaderAvoidBoxes.append(valueOnly.block.box)
                    contentPlacements[reg.index] = ContentPlacement(block: valueOnly.block, tagBlock: nil)
                    tagOverflow.append((reg, sample.pole))
                } else {
                    overflowing.append((reg, sample.pole))
                }
            }
            return (overflowing, tagOverflow)
        }

        /// Whole regions that did not fit inside, then their tags, each with a leader to the region.
        mutating func placeOverflowContents(_ overflowing: [Overflow], tagOverflow: [Overflow]) {
            contentRect = SetsLayout.unionRect(circleBounds, occupied)

            var entries: [(reg: SetsRegionDecl, pole: FlowPoint, side: Int)] = overflowing.map { item in
                (item.region, item.pole, SetsLayout.chooseOuterSide(pole: item.pole, circleBounds: circleBounds, occupied: occupied))
            }
            // Sort stably by pole y for left/right and pole x for top/bottom so leaders never cross unnecessarily.
            entries.sort { a, b in
                if a.side != b.side { return a.side < b.side }
                if a.side < 2 { return a.pole.y < b.pole.y }
                return a.pole.x < b.pole.x
            }
            for entry in entries {
                let info = regionTexts[entry.reg.index]
                let placed = SetsLayout.placeOutsideWithLeader(
                    side: entry.side, pole: entry.pole, text: info.longest, tag: info.longestTag,
                    circleBounds: circleBounds, contentRect: contentRect, occupied: &occupied, measurer: &measurer
                )
                let added = [placed.block.box] + (placed.tagBlock.map { [$0.box] } ?? [])
                contentRect = SetsLayout.unionRect(contentRect, added)
                contentPlacements[entry.reg.index] = ContentPlacement(block: placed.block, tagBlock: placed.tagBlock)
            }

            for item in tagOverflow {
                let info = regionTexts[item.region.index]
                guard !info.longestTag.isEmpty else { continue }
                let side = SetsLayout.chooseOuterSide(pole: item.pole, circleBounds: circleBounds, occupied: occupied)
                let placed = SetsLayout.placeOutsideWithLeader(
                    side: side, pole: item.pole, text: info.longestTag, tag: "", maxWidth: .infinity,
                    circleBounds: circleBounds, contentRect: contentRect, occupied: &occupied, measurer: &measurer
                )
                contentRect = SetsLayout.unionRect(contentRect, [placed.block.box])
                contentPlacements[item.region.index]?.tagBlock = placed.block
            }
        }

        /// Contents of `outside` go strictly outside every circle, bottom-left of the box.
        /// Returns the y below them, where composite regions start.
        mutating func placeOutsideContents() -> Double {
            var bottomY = max(circleBounds.y + circleBounds.h, contentRect.y + contentRect.h) + 14
            let span = horizontalSpan()
            let wrapWidth = max(240, span.right - span.left)

            for reg in model.regions where reg.masks == [0] {
                let info = regionTexts[reg.index]
                let text = info.longest
                let lines = text.isEmpty ? [] : SetsLayout.wrapText(text, maxWidth: wrapWidth, size: SetsLayout.contentFontSize, medium: true, measurer: &measurer)
                let w = maxWidth(of: lines, size: SetsLayout.contentFontSize, medium: true)
                let h = Double(max(0, lines.count)) * SetsLayout.lineHeight14
                var y = bottomY
                let x = span.left
                var box = TextBox(x: x, y: y, w: w, h: max(h, SetsLayout.lineHeight14))
                while occupied.contains(where: { $0.intersects(box, pad: 4) }) {
                    y += 10
                    box.y = y
                }
                occupied.append(box)
                let block = PlacedBlock(lines: lines, fontSize: SetsLayout.contentFontSize, anchor: "start", anchorX: x, topY: y, box: box, leaderTarget: nil)
                var tagBlock: PlacedBlock?
                if !info.longestTag.isEmpty {
                    let tw = measurer.width(info.longestTag, size: SetsLayout.smallFontSize, medium: false)
                    let ty = box.bottom + 2
                    let tbox = TextBox(x: x, y: ty, w: tw, h: SetsLayout.lineHeight12)
                    occupied.append(tbox)
                    tagBlock = PlacedBlock(lines: [info.longestTag], fontSize: SetsLayout.smallFontSize, anchor: "start", anchorX: x, topY: ty, box: tbox, leaderTarget: nil)
                    bottomY = tbox.bottom + 8
                } else {
                    bottomY = box.bottom + 8
                }
                contentPlacements[reg.index] = ContentPlacement(block: block, tagBlock: tagBlock)
            }
            return bottomY
        }

        /// Composite regions go outside the circles under their own region name, never inside one sub-region.
        mutating func placeCompositeContents(startY: Double, hasOutside: Bool) {
            let composites = model.regions.filter { $0.masks != [0] && !$0.isAtomic }
            guard !composites.isEmpty else { return }
            let span = horizontalSpan()
            let wrapWidth = max(240, span.right - span.left)
            var cy = max(startY + (hasOutside ? 6 : 0), max(circleBounds.y + circleBounds.h, contentRect.y + contentRect.h) + 14)

            for reg in composites {
                let info = regionTexts[reg.index]
                let full = info.longest.isEmpty ? "" : reg.rawExpr + ": " + info.longest
                let lines = full.isEmpty ? [] : SetsLayout.wrapText(full, maxWidth: wrapWidth, size: SetsLayout.smallFontSize, medium: false, measurer: &measurer)
                let w = maxWidth(of: lines, size: SetsLayout.smallFontSize, medium: false)
                let h = Double(max(1, lines.count)) * SetsLayout.lineHeight12
                var box = TextBox(x: span.left, y: cy, w: w, h: h)
                while occupied.contains(where: { $0.intersects(box, pad: 4) }) {
                    cy += 8
                    box.y = cy
                }
                occupied.append(box)
                let block = PlacedBlock(lines: lines, fontSize: SetsLayout.smallFontSize, anchor: "start", anchorX: span.left, topY: cy, box: box, leaderTarget: nil)
                var tagBlock: PlacedBlock?
                if !info.longestTag.isEmpty {
                    let tw = measurer.width(info.longestTag, size: SetsLayout.smallFontSize, medium: false)
                    let ty = box.bottom + 1
                    let tbox = TextBox(x: span.left, y: ty, w: tw, h: SetsLayout.lineHeight12)
                    occupied.append(tbox)
                    tagBlock = PlacedBlock(lines: [info.longestTag], fontSize: SetsLayout.smallFontSize, anchor: "start", anchorX: span.left, topY: ty, box: tbox, leaderTarget: nil)
                    cy = tbox.bottom + 6
                } else {
                    cy = box.bottom + 6
                }
                contentPlacements[reg.index] = ContentPlacement(block: block, tagBlock: tagBlock)
            }
        }

        /// The universe box (when shown) and the viewBox around everything placed.
        mutating func frame() -> Frame {
            let everythingRect = SetsLayout.unionRect(circleBounds, occupied)
            var boxRect: FlowRect?
            var universeTextPos: FlowPoint?
            if model.showBox {
                let label = model.universeLabel ?? ""
                let hasName = !label.isEmpty
                let nameW = hasName ? measurer.width(label, size: SetsLayout.smallFontSize, medium: false) : 0
                let topPad = hasName ? max(SetsLayout.boxPad, SetsLayout.boxTopBand) : SetsLayout.boxPad
                let bx = (everythingRect.x - SetsLayout.boxPad).rounded(.down)
                let by = (everythingRect.y - topPad).rounded(.down)
                let bw = max(everythingRect.w + SetsLayout.boxPad * 2, nameW + SetsLayout.boxPad * 2).rounded(.up)
                let bh = (everythingRect.h + topPad + SetsLayout.boxPad).rounded(.up)
                boxRect = FlowRect(x: bx, y: by, w: bw, h: bh)
                universeTextPos = FlowPoint(x: bx + 12, y: by + 13)
            }
            let contentBounds = boxRect ?? everythingRect
            let margin = SetsLayout.outerMargin
            return Frame(
                boxRect: boxRect,
                universeTextPos: universeTextPos,
                viewX: (contentBounds.x - margin).rounded(.down),
                viewY: (contentBounds.y - margin).rounded(.down),
                viewW: (contentBounds.w + margin * 2).rounded(.up),
                viewH: (contentBounds.h + margin * 2).rounded(.up)
            )
        }

        /// Left and right edges of everything placed so far, used to wrap outside text.
        func horizontalSpan() -> (left: Double, right: Double) {
            (
                min(circleBounds.x, contentRect.x),
                max(circleBounds.x + circleBounds.w, contentRect.x + contentRect.w)
            )
        }

        mutating func maxWidth(of lines: [String], size: Double, medium: Bool) -> Double {
            var widest = 0.0
            for line in lines {
                widest = max(widest, measurer.width(line, size: size, medium: medium))
            }
            return widest
        }
    }
}
