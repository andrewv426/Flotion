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
        /// Boxes of composite notes, placed under the universe box. They are not part of the box.
        var notes: [TextBox] = []
        /// Atomic regions whose contents (not their tag) sit outside the region, counted by the scale search.
        var outsideAtomicCount = 0
        /// Every region's contents use 12 pt when any of them does not fit inside at 14 pt, so one size shows.
        var smallContents = false
        /// Some contents did not fit inside at 14 pt, so the figure needs the smaller size.
        var needsSmallContents = false
        /// Regions whose leader has no clear route: their text sits under the figure as a note.
        var notedRegions: Set<Int> = []
        /// Leader routes of the final placement, read by the mark states.
        var setPaths: [Int: String] = [:]
        var regionRoutes: [SetsLayout.LeaderSlot: SetsLayout.LeaderRoute] = [:]

        init(model: SetsModel) {
            self.model = model
            fullMask = (1 << model.sets.count) - 1
            atomicSamples = SetsGeometry.sampleAtomicRegions(circles: model.circles, activeMask: fullMask)
            circleBounds = SetsGeometry.circleBounds(model.circles)
            setTexts = model.sets.map { Context.longestTexts(model.doc, $0.syntheticID, fallback: $0.label) }
            regionTexts = model.regions.map {
                Context.longestTexts(model.doc, $0.syntheticID, fallback: $0.initialText, skipPlaceholder: $0.declaredEmpty)
            }
            contentRect = circleBounds
        }

        /// The longest contents and tag over every step. A placeholder label (see `SetsRegionDecl.declaredEmpty`) is not contents.
        static func longestTexts(_ doc: FlowItemDoc, _ id: String, fallback: String, skipPlaceholder: Bool = false) -> Texts {
            guard let idx = doc.itemIndex(id) else { return (fallback, "") }
            let item = doc.items[idx]
            let labels = skipPlaceholder ? Array(item.labels.dropFirst()) : item.labels
            let longest = labels.max(by: { $0.count < $1.count }) ?? ""
            let longestTag = item.tags.max(by: { $0.count < $1.count }) ?? ""
            return (longest, longestTag)
        }

        /// Places every label, content and note, in the fixed order the layout relies on.
        /// A pass that finds contents outside at 14 pt, or a leader with no clear route, places again: first at
        /// 12 pt everywhere, then with the blocked regions moved to notes under the figure.
        /// With `routing` false the size search skips leader routes, which only the chosen size needs.
        mutating func placeAll(routing: Bool = true) {
            var small = false
            var noted: Set<Int> = []
            while true {
                resetPlacement(smallContents: small, notedRegions: noted)
                placeOnce()
                if !small && (needsSmallContents || !noted.isEmpty) {
                    small = true
                    continue
                }
                let blocked = routing ? routeLeaders() : []
                if blocked.isEmpty { return }
                noted.formUnion(blocked)
            }
        }

        /// Clears what one placement pass wrote, keeping the text measurer and the region samples.
        mutating func resetPlacement(smallContents: Bool, notedRegions: Set<Int>) {
            self.smallContents = smallContents
            self.notedRegions = notedRegions
            needsSmallContents = false
            occupied = []
            leaderAvoidBoxes = []
            setPlacements = []
            contentPlacements = [:]
            contentRect = circleBounds
            notes = []
            setPaths = [:]
            regionRoutes = [:]
        }

        mutating func placeOnce() {
            placeSetLabels()
            let atomic = placeAtomicContents()
            placeOverflowContents(atomic.overflowing, tagOverflow: atomic.tagOverflow)
            placeOutsideContents()
            let base = boxRect() ?? SetsLayout.unionRect(circleBounds, occupied)
            placeCompositeContents(below: base.y + base.h)
            // Only contents count: a tag that does not fit keeps its own leader at every size.
            outsideAtomicCount = atomic.overflowing.count
        }

        /// Circle names, outside their own circle (see `placeSetLabel`).
        mutating func placeSetLabels() {
            let anyTag = setTexts.contains { !$0.longestTag.isEmpty }
            let nameBottom = SetsLayout.sharedNameBottom(sets: model.sets, circles: model.circles, anyTag: anyTag)
            for st in model.sets {
                let info = setTexts[st.index]
                let placement = SetsLayout.placeSetLabel(
                    set: st,
                    allSets: model.sets,
                    circles: model.circles,
                    circleBounds: circleBounds,
                    label: info.longest,
                    tag: info.longestTag,
                    nameBottom: nameBottom,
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
            // Tried in order: first 24 pt clear beside a set name, so contents never read as one label with it;
            // only when nothing fits that way, 10 pt. The small size is used alone once contents need it.
            let tiers: [(beside: Double, sizes: [(Double, Double)], dense: Bool)] = smallContents
                ? [(10, [(smallFontSize, lineHeight12)], false)]
                : [(24, [(contentFontSize, lineHeight14)], true), (10, [(contentFontSize, lineHeight14)], false)]
            // Contents keep 14 pt from a set name above or below them.
            let nameBoxes = setPlacements.flatMap { sp in [sp.block.box] + (sp.tagBlock.map { [$0.box] } ?? []) }
            for reg in model.regions where reg.masks != [0] && reg.isAtomic && !notedRegions.contains(reg.index) {
                guard let maskVal = reg.masks.first, let sample = atomicSamples[maskVal] else { continue }
                let info = regionTexts[reg.index]
                // The whole block first, then the value alone (its tag gets its own leader), each tier in turn.
                var fit: (block: PlacedBlock, tagBlock: PlacedBlock?)?
                var valueOnly = false
                for tier in tiers where fit == nil {
                    fit = SetsLayout.placeInsideAtomicRegion(
                        mask: maskVal, sample: sample, circles: model.circles, activeMask: fullMask,
                        text: info.longest, tag: info.longestTag, sizes: tier.sizes, avoid: nameBoxes,
                        beside: tier.beside, dense: tier.dense, occupied: occupied, measurer: &measurer
                    )
                    if fit == nil, !info.longest.isEmpty, !info.longestTag.isEmpty {
                        fit = SetsLayout.placeInsideAtomicRegion(
                            mask: maskVal, sample: sample, circles: model.circles, activeMask: fullMask,
                            text: info.longest, tag: "", sizes: tier.sizes, avoid: nameBoxes,
                            beside: tier.beside, dense: tier.dense, occupied: occupied, measurer: &measurer
                        )
                        valueOnly = fit != nil
                    }
                }
                if let inside = fit, !valueOnly {
                    occupied.append(inside.block.box)
                    leaderAvoidBoxes.append(inside.block.box)
                    if let tb = inside.tagBlock?.box {
                        occupied.append(tb)
                        leaderAvoidBoxes.append(tb)
                    }
                    contentPlacements[reg.index] = ContentPlacement(block: inside.block, tagBlock: inside.tagBlock)
                } else if let valueOnlyFit = fit {
                    // The value fits alone: it stays inside, and only the tag goes outside with its own leader.
                    occupied.append(valueOnlyFit.block.box)
                    leaderAvoidBoxes.append(valueOnlyFit.block.box)
                    contentPlacements[reg.index] = ContentPlacement(block: valueOnlyFit.block, tagBlock: nil)
                    tagOverflow.append((reg, sample.pole))
                } else if info.longest.isEmpty {
                    // Only a tag, and it does not fit: it goes outside with its own leader to the region.
                    let empty = PlacedBlock(
                        lines: [], fontSize: SetsLayout.contentFontSize, anchor: "middle",
                        anchorX: sample.pole.x, topY: sample.pole.y,
                        box: TextBox(x: sample.pole.x, y: sample.pole.y, w: 0, h: 0), leaderTarget: nil
                    )
                    contentPlacements[reg.index] = ContentPlacement(block: empty, tagBlock: nil)
                    tagOverflow.append((reg, sample.pole))
                } else {
                    needsSmallContents = true
                    overflowing.append((reg, sample.pole))
                }
            }
            return (overflowing, tagOverflow)
        }

        /// Contents of an overlap (two or more sets) go centered above or below the circles, nearest the pole.
        /// Other regions go to the side the pole points to.
        func outerSide(for reg: SetsRegionDecl, pole: FlowPoint) -> Int {
            guard let mask = reg.masks.first, mask.nonzeroBitCount >= 2 else {
                return SetsLayout.chooseOuterSide(pole: pole, circleBounds: circleBounds, occupied: occupied)
            }
            return pole.y <= circleBounds.y + circleBounds.h / 2 ? 2 : 3
        }

        /// Whole regions that did not fit inside, then their tags, each with a leader to the region.
        mutating func placeOverflowContents(_ overflowing: [Overflow], tagOverflow: [Overflow]) {
            contentRect = SetsLayout.unionRect(circleBounds, occupied)

            var entries: [(reg: SetsRegionDecl, pole: FlowPoint, side: Int)] = overflowing.map { item in
                (item.region, item.pole, outerSide(for: item.region, pole: item.pole))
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
                let side = outerSide(for: item.region, pole: item.pole)
                let placed = SetsLayout.placeOutsideWithLeader(
                    side: side, pole: item.pole, text: info.longestTag, tag: "", maxWidth: .infinity,
                    circleBounds: circleBounds, contentRect: contentRect, occupied: &occupied, measurer: &measurer
                )
                contentRect = SetsLayout.unionRect(contentRect, [placed.block.box])
                contentPlacements[item.region.index]?.tagBlock = placed.block
            }
        }

        /// Contents of `outside` go strictly outside every circle, bottom-left of the box.
        mutating func placeOutsideContents() {
            var bottomY = max(circleBounds.y + circleBounds.h, contentRect.y + contentRect.h) + 14
            let span = horizontalSpan()
            let wrapWidth = max(240, span.right - span.left)

            for reg in model.regions where reg.masks == [0] {
                let info = regionTexts[reg.index]
                let text = info.longest
                // The same size and weight as every other region's contents.
                let size = smallContents ? SetsLayout.smallFontSize : SetsLayout.contentFontSize
                let lh = smallContents ? SetsLayout.lineHeight12 : SetsLayout.lineHeight14
                let medium = !smallContents
                let lines = text.isEmpty ? [] : SetsLayout.contentLines(text, maxWidth: wrapWidth, size: size, medium: medium, measurer: &measurer)
                let w = maxWidth(of: lines, size: size, medium: medium)
                let h = Double(max(0, lines.count)) * lh
                var y = bottomY
                let x = span.left
                var box = TextBox(x: x, y: y, w: w, h: max(h, lh))
                while occupied.contains(where: { $0.intersects(box, pad: 4) }) {
                    y += 10
                    box.y = y
                }
                occupied.append(box)
                let block = PlacedBlock(lines: lines, fontSize: size, anchor: "start", anchorX: x, topY: y, box: box, leaderTarget: nil)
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
        }

        /// Composite regions are noted under the universe box, under their expression with set names
        /// (`A & B: 0.20`), never inside the box, so they do not read as part of `outside`.
        mutating func placeCompositeContents(below boxBottom: Double) {
            let composites = model.regions.filter {
                ($0.masks != [0] && !$0.isAtomic) || notedRegions.contains($0.index)
            }
            guard !composites.isEmpty else { return }
            let span = horizontalSpan()
            let wrapWidth = max(240, span.right - span.left)
            var cy = boxBottom + 12

            for reg in composites {
                let info = regionTexts[reg.index]
                let full = SetsLayout.compositeNoteText(reg, contents: info.longest, sets: model.sets)
                let lines = full.isEmpty ? [] : SetsLayout.wrapText(full, maxWidth: wrapWidth, size: SetsLayout.smallFontSize, medium: false, measurer: &measurer)
                let w = maxWidth(of: lines, size: SetsLayout.smallFontSize, medium: false)
                let h = Double(max(1, lines.count)) * SetsLayout.lineHeight12
                var box = TextBox(x: span.left, y: cy, w: w, h: h)
                while notes.contains(where: { $0.intersects(box, pad: 4) }) {
                    cy += 8
                    box.y = cy
                }
                notes.append(box)
                let block = PlacedBlock(lines: lines, fontSize: SetsLayout.smallFontSize, anchor: "start", anchorX: span.left, topY: cy, box: box, leaderTarget: nil)
                var tagBlock: PlacedBlock?
                if !info.longestTag.isEmpty {
                    let tw = measurer.width(info.longestTag, size: SetsLayout.smallFontSize, medium: false)
                    let ty = box.bottom + 1
                    let tbox = TextBox(x: span.left, y: ty, w: tw, h: SetsLayout.lineHeight12)
                    notes.append(tbox)
                    tagBlock = PlacedBlock(lines: [info.longestTag], fontSize: SetsLayout.smallFontSize, anchor: "start", anchorX: span.left, topY: ty, box: tbox, leaderTarget: nil)
                    cy = tbox.bottom + 6
                } else {
                    cy = box.bottom + 6
                }
                contentPlacements[reg.index] = ContentPlacement(block: block, tagBlock: tagBlock)
            }
        }

        /// The universe box when shown, around the circles and every label placed so far (notes excluded).
        mutating func boxRect() -> FlowRect? {
            guard model.showBox else { return nil }
            let everythingRect = SetsLayout.unionRect(circleBounds, occupied)
            let label = model.universeLabel ?? ""
            let hasName = !label.isEmpty
            let nameW = hasName ? measurer.width(label, size: SetsLayout.smallFontSize, medium: false) : 0
            let topPad = hasName ? max(SetsLayout.boxPad, SetsLayout.boxTopBand) : SetsLayout.boxPad
            let bx = (everythingRect.x - SetsLayout.boxPad).rounded(.down)
            let by = (everythingRect.y - topPad).rounded(.down)
            let bw = max(everythingRect.w + SetsLayout.boxPad * 2, nameW + SetsLayout.boxPad * 2).rounded(.up)
            let bh = (everythingRect.h + topPad + SetsLayout.boxPad).rounded(.up)
            return FlowRect(x: bx, y: by, w: bw, h: bh)
        }

        /// The universe box (when shown) and the viewBox around everything placed, notes included.
        mutating func frame() -> Frame {
            let everythingRect = SetsLayout.unionRect(circleBounds, occupied)
            let box = boxRect()
            let universeTextPos = box.map { FlowPoint(x: $0.x + 12, y: $0.y + 13) }
            let contentBounds = SetsLayout.unionRect(box ?? everythingRect, notes)
            let margin = SetsLayout.outerMargin
            return Frame(
                boxRect: box,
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
