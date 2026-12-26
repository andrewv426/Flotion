import Foundation

extension SetsLayout {
    /// What one step shows: visible circles, and for each area slot the regions it fills.
    struct StepVisibility {
        var visibleSetMask: Int
        var masksBySlot: [Int: Set<Int>]
        var maskToneAtStep: [Int: String]
    }

    /// Cache key for region outlines: the same visible circles and regions give the same path.
    struct PathCacheKey: Hashable {
        var active: Int
        var masks: [Int]
    }

    static let areaTones = allTones + ["n2"] // n2 is the unfocused-dim / focused-neutral wash
}

extension SetsLayout.Context {
    /// The fixed mark list. Its order is the order every step fills, so no mark moves between steps.
    func allocateMarks(showBox: Bool) -> SetsLayout.MarkRefs {
        var marks: [FlowScene.Mark] = []
        // Area marks: every tone and n2, each normal and dimmed.
        for _ in 0..<(SetsLayout.areaTones.count * 2) {
            marks.append(.init(role: .area, layer: .back, anchor: "middle"))
        }

        var boxFrameIndex: Int?
        if showBox {
            boxFrameIndex = marks.count
            marks.append(.init(role: .frame, layer: .front, anchor: "start"))
        }

        let circleFrameStart = marks.count
        for _ in model.sets {
            marks.append(.init(role: .frame, layer: .front, anchor: "middle"))
        }

        var universeLabelIndex: Int?
        if showBox, model.universeLabel != nil {
            universeLabelIndex = marks.count
            marks.append(.init(role: .note, layer: .front, anchor: "start"))
        }

        var setRefs: [Int: SetsLayout.BlockMarkRefs] = [:]
        for sp in setPlacements {
            setRefs[sp.setIndex] = Self.blockRefs(
                for: sp.block, tagBlock: sp.tagBlock, hasLeader: sp.block.leaderTarget != nil,
                marks: &marks, smallRole: .note
            )
        }

        var regionRefs: [Int: SetsLayout.BlockMarkRefs] = [:]
        for reg in model.regions {
            guard let cp = contentPlacements[reg.index] else { continue }
            regionRefs[reg.index] = Self.blockRefs(
                for: cp.block, tagBlock: cp.tagBlock, hasLeader: cp.block.leaderTarget != nil,
                tagHasLeader: cp.tagBlock?.leaderTarget != nil, marks: &marks, smallRole: .value
            )
        }

        return SetsLayout.MarkRefs(
            marks: marks,
            boxFrameIndex: boxFrameIndex,
            universeLabelIndex: universeLabelIndex,
            circleFrameStart: circleFrameStart,
            setRefs: setRefs,
            regionRefs: regionRefs
        )
    }

    /// Marks for one labelled block: its leader and dot, its text lines and its tag lines.
    static func blockRefs(
        for block: SetsLayout.PlacedBlock,
        tagBlock: SetsLayout.PlacedBlock?,
        hasLeader: Bool,
        tagHasLeader: Bool = false,
        marks: inout [FlowScene.Mark],
        smallRole: FlowScene.Mark.Role
    ) -> SetsLayout.BlockMarkRefs {
        let leader = leaderPair(into: &marks, when: hasLeader)
        var lineIndices: [Int] = []
        let role = block.fontSize >= 14 ? FlowScene.Mark.Role.title : smallRole
        for _ in block.lines {
            lineIndices.append(marks.count)
            marks.append(.init(role: role, layer: .front, anchor: block.anchor))
        }
        var tagIndices: [Int] = []
        var tagLeader: (leader: Int?, dot: Int?) = (nil, nil)
        if let tb = tagBlock {
            tagLeader = leaderPair(into: &marks, when: tagHasLeader)
            for _ in tb.lines {
                tagIndices.append(marks.count)
                marks.append(.init(role: .note, layer: .front, anchor: tb.anchor))
            }
        }
        return SetsLayout.BlockMarkRefs(
            lineIndices: lineIndices,
            tagLineIndices: tagIndices,
            leaderIndex: leader.leader,
            dotIndex: leader.dot,
            tagLeaderIndex: tagLeader.leader,
            tagDotIndex: tagLeader.dot
        )
    }

    /// Appends a leader and its dot when needed. Returns nil indices when there is no leader.
    static func leaderPair(into marks: inout [FlowScene.Mark], when needed: Bool) -> (leader: Int?, dot: Int?) {
        guard needed else { return (nil, nil) }
        let leader = marks.count
        marks.append(.init(role: .leader, layer: .front, anchor: "middle"))
        let dot = marks.count
        marks.append(.init(role: .dot, layer: .front, anchor: "middle"))
        return (leader, dot)
    }

    /// Mark states for every step, built from the shared FlowItems states.
    mutating func stepStates(
        refs: SetsLayout.MarkRefs,
        leaders: (sets: [Int: String], regions: [SetsLayout.LeaderSlot: SetsLayout.LeaderRoute]),
        frame: SetsLayout.Frame
    ) -> [FlowScene.Step] {
        let states = model.states
        let boxPath = frame.boxRect.map(SetsGeometry.rectPath) ?? ""
        let circlePaths = model.circles.map(SetsGeometry.circlePath)
        var regionPathCache: [SetsLayout.PathCacheKey: String] = [:]
        var sceneSteps: [FlowScene.Step] = []
        sceneSteps.reserveCapacity(states.count)

        for (stepIdx, state) in states.enumerated() {
            var ms = Array(repeating: FlowScene.MarkState(on: false), count: refs.marks.count)
            let vis = stepVisibility(state)
            fillAreas(&ms, vis: vis, boxPath: boxPath, frame: frame, cache: &regionPathCache)

            if let bIdx = refs.boxFrameIndex {
                ms[bIdx] = FlowScene.MarkState(on: true, dim: false, d: boxPath, text: "", x: 0, y: 0, tone: nil, active: true)
            }
            if let uIdx = refs.universeLabelIndex, let uPos = frame.universeTextPos, let uLabel = model.universeLabel {
                ms[uIdx] = FlowScene.MarkState(on: true, dim: false, d: "", text: uLabel, x: uPos.x, y: uPos.y, tone: nil, active: true)
            }

            fillSetMarks(&ms, state: state, vis: vis, refs: refs, circlePaths: circlePaths, leaderPaths: leaders.sets)
            fillRegionMarks(&ms, state: state, vis: vis, refs: refs, leaders: leaders.regions, step: stepIdx)

            let title = stepIdx < model.doc.steps.count ? model.doc.steps[stepIdx].title : ""
            let caption = stepIdx < model.doc.steps.count ? model.doc.steps[stepIdx].caption : ""
            sceneSteps.append(FlowScene.Step(title: title, caption: caption, marks: ms))
        }
        return sceneSteps
    }

    /// Which circles show, and which regions carry which tone at this step.
    /// Regions that touch a hidden circle are skipped, so `outside` never leaks into a hidden set.
    func stepVisibility(_ state: FlowItemState) -> SetsLayout.StepVisibility {
        var visibleSetMask = 0
        for st in model.sets {
            if let idx = model.doc.itemIndex(st.syntheticID), state.items[idx].visible {
                visibleSetMask |= (1 << st.index)
            }
        }

        let anyFocus = state.items.contains(where: \.dim)
        var masksBySlot: [Int: Set<Int>] = [:]
        var maskToneAtStep: [Int: String] = [:]
        for m in model.possibleMasks {
            guard let mIdx = model.doc.itemIndex(SetsForm.maskID(m)) else { continue }
            let mState = state.items[mIdx]
            guard mState.visible else { continue }
            if (m & ~visibleSetMask) != 0 { continue }
            if let tone = mState.tone?.rawValue {
                maskToneAtStep[m] = tone
                if let tIdx = SetsLayout.areaTones.firstIndex(of: tone) {
                    let slot = tIdx * 2 + (mState.dim ? 1 : 0)
                    masksBySlot[slot, default: []].insert(m)
                }
            } else if anyFocus && !mState.dim && m != 0 {
                // Focused but unmarked regions get a subtle wash, so focus is visible.
                masksBySlot[(SetsLayout.areaTones.count - 1) * 2, default: []].insert(m)
            }
        }
        return SetsLayout.StepVisibility(visibleSetMask: visibleSetMask, masksBySlot: masksBySlot, maskToneAtStep: maskToneAtStep)
    }

    /// Fills the area slots and the universe box.
    func fillAreas(
        _ ms: inout [FlowScene.MarkState],
        vis: SetsLayout.StepVisibility,
        boxPath: String,
        frame: SetsLayout.Frame,
        cache: inout [SetsLayout.PathCacheKey: String]
    ) {
        for (slot, regionMasks) in vis.masksBySlot where !regionMasks.isEmpty {
            let cacheKey = SetsLayout.PathCacheKey(active: vis.visibleSetMask, masks: regionMasks.sorted())
            let d: String
            if let cached = cache[cacheKey] {
                d = cached
            } else {
                let built = SetsGeometry.regionPath(
                    for: regionMasks,
                    circles: model.circles,
                    activeMask: vis.visibleSetMask,
                    box: frame.boxRect
                )
                cache[cacheKey] = built
                d = built
            }
            guard !d.isEmpty else { continue }
            let tIdx = slot / 2
            let isDim = (slot % 2) == 1
            ms[slot] = FlowScene.MarkState(on: true, dim: isDim, d: d, text: "", x: 0, y: 0, tone: SetsLayout.areaTones[tIdx], active: !isDim)
        }
    }

    /// Circle outlines, their names with tags, and their leaders.
    mutating func fillSetMarks(
        _ ms: inout [FlowScene.MarkState],
        state: FlowItemState,
        vis: SetsLayout.StepVisibility,
        refs: SetsLayout.MarkRefs,
        circlePaths: [String],
        leaderPaths: [Int: String]
    ) {
        for sp in setPlacements {
            let st = model.sets[sp.setIndex]
            guard let itemIdx = model.doc.itemIndex(st.syntheticID) else { continue }
            let item = state.items[itemIdx]
            let frameIdx = refs.circleFrameStart + st.index

            // A circle border takes a tone only when every visible region inside it shares one tone.
            let setBit = 1 << st.index
            let setMasks = model.possibleMasks.filter { ($0 & setBit) != 0 && ($0 & vis.visibleSetMask) == $0 }
            let setTones = Set(setMasks.compactMap { vis.maskToneAtStep[$0] })
            let uniformTone: String? = (!setMasks.isEmpty && setTones.count == 1 && setMasks.allSatisfy { vis.maskToneAtStep[$0] != nil })
                ? setTones.first
                : nil

            ms[frameIdx] = FlowScene.MarkState(
                on: item.visible, dim: item.dim, d: circlePaths[st.index], text: "", x: 0, y: 0,
                tone: uniformTone, active: item.active
            )

            guard let blockRefs = refs.setRefs[st.index] else { continue }
            fillBlock(
                &ms, refs: blockRefs, block: sp.block, tagBlock: sp.tagBlock,
                text: item.label, tag: item.tag, visible: item.visible, dim: item.dim,
                tone: uniformTone, active: item.active
            )
            if let lIdx = blockRefs.leaderIndex, let path = leaderPaths[sp.setIndex], !path.isEmpty {
                ms[lIdx] = FlowScene.MarkState(on: item.visible && !item.label.isEmpty, dim: item.dim, d: path, text: "", x: 0, y: 0, tone: uniformTone, active: item.active)
            }
            // A dot is drawn only with its leader, so a name without a clear route shows no stray dot.
            if let dIdx = blockRefs.dotIndex, let target = sp.block.leaderTarget, leaderPaths[sp.setIndex] != nil {
                ms[dIdx] = Self.dotState(at: target, on: item.visible && !item.label.isEmpty, dim: item.dim, tone: uniformTone, active: item.active)
            }
        }
    }

    /// Region contents, their tags and leaders. Each region's text is wrapped to its own box.
    /// A leader and its dot show only while their own text shows.
    mutating func fillRegionMarks(
        _ ms: inout [FlowScene.MarkState],
        state: FlowItemState,
        vis: SetsLayout.StepVisibility,
        refs: SetsLayout.MarkRefs,
        leaders: [SetsLayout.LeaderSlot: SetsLayout.LeaderRoute],
        step: Int
    ) {
        for reg in model.regions {
            guard let cp = contentPlacements[reg.index],
                  let blockRefs = refs.regionRefs[reg.index],
                  let itemIdx = model.doc.itemIndex(reg.syntheticID) else { continue }
            let item = state.items[itemIdx]
            // A region shows only when every set it names is visible.
            let needsSetsVisible = (reg.masks == [0]) || reg.masks.contains { ($0 & vis.visibleSetMask) == $0 }
            let isVisible = item.visible && needsSetsVisible

            let activeRegMasks = reg.masks.filter { ($0 & ~vis.visibleSetMask) == 0 }
            let regTones = Set(activeRegMasks.compactMap { vis.maskToneAtStep[$0] })
            let uniformTone: String? = (!activeRegMasks.isEmpty && activeRegMasks.allSatisfy { vis.maskToneAtStep[$0] != nil } && regTones.count == 1)
                ? regTones.first
                : item.tone?.rawValue

            let displayText = regionDisplayText(reg, label: item.label, step: step)
            let lines = wrappedLines(displayText, block: cp.block)
            let lh = cp.block.fontSize >= 14 ? SetsLayout.lineHeight14 : SetsLayout.lineHeight12
            let startY = cp.block.topY + max(0, (cp.block.box.h - Double(lines.count) * lh) / 2)
            fillLines(&ms, indices: blockRefs.lineIndices, lines: lines, block: cp.block, startY: startY, on: isVisible, dim: item.dim, tone: uniformTone, active: item.active)

            if let tb = cp.tagBlock {
                fillTag(&ms, indices: blockRefs.tagLineIndices, tag: item.tag, block: tb, on: isVisible, dim: item.dim, tone: uniformTone, active: item.active)
            }
            let valueShows = isVisible && !lines.isEmpty
            let tagShows = isVisible && !item.tag.isEmpty
            Self.fillLeader(
                &ms, leaderIndex: blockRefs.leaderIndex, dotIndex: blockRefs.dotIndex,
                route: leaders[SetsLayout.LeaderSlot(regionIndex: reg.index, isTag: false)],
                on: valueShows, dim: item.dim, tone: uniformTone, active: item.active
            )
            Self.fillLeader(
                &ms, leaderIndex: blockRefs.tagLeaderIndex, dotIndex: blockRefs.tagDotIndex,
                route: leaders[SetsLayout.LeaderSlot(regionIndex: reg.index, isTag: true)],
                on: tagShows, dim: item.dim, tone: uniformTone, active: item.active
            )
        }
    }

    /// One leader line and its dot, both on or both off.
    static func fillLeader(
        _ ms: inout [FlowScene.MarkState],
        leaderIndex: Int?,
        dotIndex: Int?,
        route: SetsLayout.LeaderRoute?,
        on: Bool,
        dim: Bool,
        tone: String?,
        active: Bool
    ) {
        guard let route else { return }
        if let lIdx = leaderIndex, !route.path.isEmpty {
            ms[lIdx] = FlowScene.MarkState(on: on, dim: dim, d: route.path, text: "", x: 0, y: 0, tone: tone, active: active)
        }
        if let dIdx = dotIndex {
            ms[dIdx] = dotState(at: route.target, on: on, dim: dim, tone: tone, active: active)
        }
    }

    /// The text a region shows at one step. Contents show from the step they are declared in; a composite
    /// region also shows its expression, with set names, because its note is its name.
    func regionDisplayText(_ reg: SetsRegionDecl, label: String, step: Int) -> String {
        let contents = step >= reg.contentStep ? label : ""
        if (reg.isAtomic && !notedRegions.contains(reg.index)) || reg.masks == [0] {
            return contents
        }
        return SetsLayout.compositeNoteText(reg, contents: contents, sets: model.sets)
    }

    /// Lines for a region's contents: one line when it fits the placed box, else wrapped to the box width.
    mutating func wrappedLines(_ text: String, block: SetsLayout.PlacedBlock) -> [String] {
        let medium = block.fontSize >= 14
        let maxW = max(20, block.box.w + 4)
        if block.lines.count == 1 && !text.isEmpty && measurer.width(text, size: block.fontSize, medium: medium) <= maxW + 12 {
            return [text]
        }
        return text.isEmpty ? [] : SetsLayout.contentLines(text, maxWidth: maxW, size: block.fontSize, medium: medium, measurer: &measurer)
    }

    /// A set name, wrapped to the label width, with its tag.
    mutating func fillBlock(
        _ ms: inout [FlowScene.MarkState],
        refs: SetsLayout.BlockMarkRefs,
        block: SetsLayout.PlacedBlock,
        tagBlock: SetsLayout.PlacedBlock?,
        text: String,
        tag: String,
        visible: Bool,
        dim: Bool,
        tone: String?,
        active: Bool
    ) {
        let medium = block.fontSize >= 14
        let lines = SetsLayout.wrapText(text, maxWidth: SetsLayout.maxLabelWidth, size: block.fontSize, medium: medium, measurer: &measurer)
        fillLines(&ms, indices: refs.lineIndices, lines: lines, block: block, startY: block.topY, on: visible, dim: dim, tone: tone, active: active)
        if let tb = tagBlock {
            fillTag(&ms, indices: refs.tagLineIndices, tag: tag, block: tb, on: visible, dim: dim, tone: tone, active: active)
        }
    }

    /// One mark per text line, stacked from `startY` and centred on the block's anchor.
    func fillLines(
        _ ms: inout [FlowScene.MarkState],
        indices: [Int],
        lines: [String],
        block: SetsLayout.PlacedBlock,
        startY: Double,
        on: Bool,
        dim: Bool,
        tone: String?,
        active: Bool
    ) {
        let lh = block.fontSize >= 14 ? SetsLayout.lineHeight14 : SetsLayout.lineHeight12
        for (li, mIdx) in indices.enumerated() {
            let text = li < lines.count ? lines[li] : ""
            let y = startY + Double(li) * lh + lh / 2
            ms[mIdx] = FlowScene.MarkState(
                on: on && !text.isEmpty, dim: dim, d: "", text: text,
                x: block.anchorX, y: y, tone: tone, active: active
            )
        }
    }

    /// The tag sits on the first mark; any extra marks stay empty.
    func fillTag(
        _ ms: inout [FlowScene.MarkState],
        indices: [Int],
        tag: String,
        block: SetsLayout.PlacedBlock,
        on: Bool,
        dim: Bool,
        tone: String?,
        active: Bool
    ) {
        for (ti, mIdx) in indices.enumerated() {
            let text = ti == 0 ? tag : ""
            ms[mIdx] = FlowScene.MarkState(
                on: on && !text.isEmpty, dim: dim, d: "", text: text,
                x: block.anchorX, y: block.topY + SetsLayout.lineHeight12 / 2, tone: tone, active: active
            )
        }
    }

    /// A small ring at a leader's end.
    static func dotState(at target: FlowPoint, on: Bool, dim: Bool, tone: String?, active: Bool) -> FlowScene.MarkState {
        let dotC = SetsCircle(cx: target.x, cy: target.y, r: 2.2)
        return FlowScene.MarkState(on: on, dim: dim, d: SetsGeometry.circlePath(dotC), text: "", x: 0, y: 0, tone: tone, active: active)
    }
}
