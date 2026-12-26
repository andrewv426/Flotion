import Foundation

/// A squarified treemap: rectangle area is proportional to value, optionally grouped one level deep.
/// Topology is frozen from initial sizes so step updates resize blocks smoothly without jumping.
public let cellsTreemapForm = FlowForm(
    name: "cells treemap",
    use: "hierarchical area sizes using a squarified treemap (up to 40 items)",
    example: "cells treemap; unit GB; Photos = 120; Apps = 60; Docs = 25",
    guide: """
        cells treemap
        unit <text>                 optional unit shown after every value
        group id "Title" { ... }    optional one-level group; marking a group colors its whole block
        id = <number>               an item (1 to 40 items, none negative, sum above zero)
        id: Label = <number>        an item with a custom label
        mark id: accent|good|warn|bad|muted|none
        focus id, ...               dim all other blocks for this step
        tag id: status              short note under the value when it fits
        step "Title": caption       `set id = <number>` resizes smoothly in place

        Example:
        cells treemap
        unit MB
        group kernel "Kernel" {
          text = 28
          buffers = 64
        }
        heap = 120
        stack = 16
        mapped = 48
        mark kernel: accent
        """,
    scene: { body in
        CellsTreemap.build(body)
    },
    summary: { scene in
        ["items": scene.marks.filter { $0.role == .area }.count]
    }
)

private enum CellsTreemap {
    static let maxItems = 40
    static let canvasW = 540.0
    static let canvasH = 290.0
    static let margin = 12.0
    static let groupHeaderH = 22.0
    static let groupPad = 3.0
    static let padX = 6.0
    static let padY = 6.0
    static let neutralShades = ["n1", "n2", "n3"]
    static let listRowH = 18.0
    static let listTopGap = 14.0
    static let listColGap = 18.0

    struct Rect {
        var x: Double
        var y: Double
        var w: Double
        var h: Double
        var midX: Double { x + w / 2 }
        var midY: Double { y + h / 2 }
    }

    /// A frozen squarified strip partition over child indices, reused across all steps for stable motion.
    struct Partition {
        let verticalCut: Bool
        let slices: [[Int]]
    }

    enum NodeKind {
        case item(Int)
        case group(Int)
    }

    struct Node {
        let kind: NodeKind
        let refWeight: Double
    }

    static func build(_ body: FlowBody) -> (scene: FlowScene?, issues: [FlowIssue]) {
        var headerIssues: [FlowIssue] = []
        if !body.args.isEmpty {
            headerIssues.append(FlowIssue(
                line: body.headerLine,
                message: "`cells treemap` takes no extra words after the header, got `\(body.args)`"
            ))
        }

        let doc = FlowItems.parse(
            body,
            maxItems: maxItems,
            allowNumbers: true,
            allowGroups: true,
            validateNumbers: { id, nums, line, _ in
                if nums.count != 1 { return [FlowIssue(line: line, message: "item `\(id)` takes one number")] }
                if nums[0] < 0 { return [FlowIssue(line: line, message: "item `\(id)` cannot be negative (\(FlowSyntax.formatNumber(nums[0])))")] }
                return []
            },
            finish: { doc in
                for item in doc.items {
                    if item.numbers.isEmpty {
                        doc.fail(item.line, "item `\(item.id)` needs a number, write `\(item.id) = 10`")
                    } else if item.numbers.count != 1 {
                        doc.fail(item.line, "item `\(item.id)` takes one number")
                    } else if item.numbers[0] < 0 {
                        doc.fail(item.line, "item `\(item.id)` cannot be negative (\(FlowSyntax.formatNumber(item.numbers[0])))")
                    }
                }
                if doc.items.isEmpty {
                    let line = body.headerLine > 0 ? body.headerLine : 1
                    doc.fail(line, "`cells treemap` needs 1 to \(maxItems) items, write `Name = 10`")
                } else {
                    let initial = doc.items.filter { $0.enter < 0 }
                    let pool = initial.isEmpty ? doc.items : initial
                    let sum = pool.reduce(0.0) { $0 + ($1.numbers.first ?? 0) }
                    if sum <= 0 {
                        doc.fail(pool.first?.line ?? 1, "the items must add up to more than 0")
                    }
                }
            }
        )

        let allIssues = headerIssues + doc.issues
        guard allIssues.isEmpty else { return (nil, allIssues) }

        return (layout(doc), [])
    }

    private struct WidthCache {
        private var cache: [String: Double] = [:]
        mutating func width(_ text: String, size: Double, medium: Bool) -> Double {
            if text.isEmpty { return 0 }
            let key = "\(medium ? "m" : "r")\(Int(size)):\(text)"
            if let hit = cache[key] { return hit }
            let w = FlowText.width(text, size: size, medium: medium)
            cache[key] = w
            return w
        }
    }

    private static func layout(_ doc: FlowItemDoc) -> FlowScene {
        var measurer = WidthCache()
        let states = doc.states()
        let unitSuffix = doc.unit.map { " \($0)" } ?? ""
        let itemCount = doc.items.count
        let groupCount = doc.groups.count

        // Reference weight per item (first positive value seen across steps) freezes order & topology.
        var refWeight = Array(repeating: 0.0, count: itemCount)
        for i in 0..<itemCount {
            if let v = doc.items[i].numbers.first, v > 0 {
                refWeight[i] = v
            } else if let s = states.first(where: { ($0.items[i].numbers.first ?? 0) > 0 }),
                      let v = s.items[i].numbers.first {
                refWeight[i] = v
            }
        }

        // Build top-level nodes: non-empty groups + ungrouped items, sorted biggest first.
        var groupMembers: [[Int]] = Array(repeating: [], count: groupCount)
        var topNodes: [Node] = []
        for (gi, group) in doc.groups.enumerated() {
            let memberIndices = group.members.compactMap { doc.itemIndex($0) }
                .sorted { a, b in
                    if refWeight[a] != refWeight[b] { return refWeight[a] > refWeight[b] }
                    return a < b
                }
            groupMembers[gi] = memberIndices
            if !memberIndices.isEmpty {
                let sum = memberIndices.reduce(0.0) { $0 + refWeight[$1] }
                topNodes.append(Node(kind: .group(gi), refWeight: sum))
            }
        }
        for i in 0..<itemCount where doc.items[i].group == nil {
            topNodes.append(Node(kind: .item(i), refWeight: refWeight[i]))
        }
        topNodes.sort { a, b in
            if a.refWeight != b.refWeight { return a.refWeight > b.refWeight }
            switch (a.kind, b.kind) {
            case (.group(let x), .group(let y)): return x < y
            case (.item(let x), .item(let y)): return x < y
            case (.group, .item): return true
            case (.item, .group): return false
            }
        }

        let rootRect = Rect(x: 0, y: 0, w: canvasW, h: canvasH)
        let topPartition = computePartition(weights: topNodes.map(\.refWeight), rect: rootRect)
        var groupPartitions: [Partition] = []
        for gi in 0..<groupCount {
            let gWeights = groupMembers[gi].map { refWeight[$0] }
            groupPartitions.append(computePartition(weights: gWeights, rect: Rect(x: 0, y: 0, w: canvasW * 0.5, h: canvasH * 0.5)))
        }

        // Pre-allocate marks cleanly:
        // Groups (back band, front frame, front title)
        // Items (back area, front frame, front title, front value, front note tag)
        // Overflow list below treemap (swatch .area, text .note) for items that don't fit cleanly inside.
        var marks: [FlowScene.Mark] = []
        let gBandStart = marks.count
        for _ in 0..<groupCount { marks.append(.init(role: .band, layer: .back, anchor: "start")) }
        let gFrameStart = marks.count
        for _ in 0..<groupCount { marks.append(.init(role: .frame, layer: .front, anchor: "start")) }
        let gTitleStart = marks.count
        for _ in 0..<groupCount { marks.append(.init(role: .note, layer: .front, anchor: "start")) }

        let iAreaStart = marks.count
        for _ in 0..<itemCount { marks.append(.init(role: .area, layer: .back, anchor: "start")) }
        let iFrameStart = marks.count
        for _ in 0..<itemCount { marks.append(.init(role: .frame, layer: .front, anchor: "start")) }
        let iTitleStart = marks.count
        for _ in 0..<itemCount { marks.append(.init(role: .title, layer: .front, anchor: "start")) }
        let iValueStart = marks.count
        for _ in 0..<itemCount { marks.append(.init(role: .value, layer: .front, anchor: "start")) }
        let iTagStart = marks.count
        for _ in 0..<itemCount { marks.append(.init(role: .note, layer: .front, anchor: "start")) }

        let oSwatchStart = marks.count
        for _ in 0..<itemCount { marks.append(.init(role: .area, layer: .front, anchor: "start")) }
        let oTextStart = marks.count
        for _ in 0..<itemCount { marks.append(.init(role: .note, layer: .front, anchor: "start")) }
        let oNumberStart = marks.count
        for _ in 0..<itemCount { marks.append(.init(role: .value, layer: .front, anchor: "middle")) }
        let oBesideStart = marks.count
        for _ in 0..<itemCount { marks.append(.init(role: .value, layer: .front, anchor: "start")) }

        var maxY = canvasH
        var maxRight = canvasW
        var steps: [FlowScene.Step] = []
        steps.reserveCapacity(states.count)

        for (stepIdx, state) in states.enumerated() {
            var ms = Array(repeating: FlowScene.MarkState(on: false), count: marks.count)

            // Current weights per top-level node.
            let topWeights = topNodes.map { node -> Double in
                switch node.kind {
                case .item(let i):
                    return state.items[i].visible ? max(0, state.items[i].numbers.first ?? 0) : 0
                case .group(let gi):
                    return groupMembers[gi].reduce(0.0) { acc, i in
                        acc + (state.items[i].visible ? max(0, state.items[i].numbers.first ?? 0) : 0)
                    }
                }
            }
            let topRects = applyPartition(topPartition, weights: topWeights, rect: rootRect)
            var itemRects = Array(repeating: Rect(x: 0, y: 0, w: 0, h: 0), count: itemCount)
            var groupRects = Array(repeating: Rect(x: 0, y: 0, w: 0, h: 0), count: groupCount)
            var groupTone: [String?] = Array(repeating: nil, count: groupCount)

            for (ni, node) in topNodes.enumerated() {
                let r = topRects[ni]
                switch node.kind {
                case .item(let i):
                    itemRects[i] = r
                case .group(let gi):
                    groupRects[gi] = r
                    let members = groupMembers[gi]
                    let visMembers = members.filter { state.items[$0].visible && (state.items[$0].numbers.first ?? 0) > 0 }
                    // When all visible members share one non-nil tone, the whole group block takes that tone.
                    let tones = Set(visMembers.map { state.items[$0].tone?.rawValue })
                    if tones.count == 1, let only = tones.first, only != nil {
                        groupTone[gi] = only
                    }
                    let hasHeader = r.h >= 38 && r.w >= 36
                    let inner = Rect(
                        x: r.x + (hasHeader ? groupPad : 0),
                        y: r.y + (hasHeader ? groupHeaderH : 0),
                        w: max(0, r.w - (hasHeader ? 2 * groupPad : 0)),
                        h: max(0, r.h - (hasHeader ? groupHeaderH + groupPad : 0))
                    )
                    let mWeights = members.map { i -> Double in
                        state.items[i].visible ? max(0, state.items[i].numbers.first ?? 0) : 0
                    }
                    let mRects = applyPartition(groupPartitions[gi], weights: mWeights, rect: inner)
                    for (mi, i) in members.enumerated() {
                        itemRects[i] = mRects[mi]
                    }

                    let gState = state.groups[gi]
                    if gState.visible && r.w > 0.5 && r.h > 0.5 {
                        let gTone = groupTone[gi]
                        let headerRect = hasHeader ? Rect(x: r.x, y: r.y, w: r.w, h: groupHeaderH) : r
                        ms[gBandStart + gi] = FlowScene.MarkState(
                            on: true, dim: gState.dim, d: rectPath(gTone != nil ? headerRect : r),
                            tone: gTone ?? "n3", active: !gState.dim
                        )
                        ms[gFrameStart + gi] = FlowScene.MarkState(
                            on: true, dim: gState.dim, d: rectPath(r),
                            tone: gTone, active: !gState.dim
                        )
                        let title = doc.groups[gi].title
                        let tw = measurer.width(title, size: 12, medium: false)
                        if hasHeader && r.w >= tw + 12 {
                            ms[gTitleStart + gi] = FlowScene.MarkState(
                                on: true, dim: gState.dim, text: title,
                                x: r.x + 7, y: r.y + 11, tone: gTone, active: !gState.dim
                            )
                        }
                    }
                }
            }

            // Collect overflow items (those too small for full label+value inside) for the clean list below.
            // An item with no name inside its block gets its number there, and the same number in the list.
            var overflowItems: [(index: Int, text: String, tone: String, dim: Bool, active: Bool)] = []
            // A block too small for its number gets the number just to its right, at the same height.
            var besideItems: [(index: Int, rect: Rect, text: String, width: Double, tone: String?, dim: Bool, active: Bool)] = []

            for i in 0..<itemCount {
                let st = state.items[i]
                let value = max(0, st.numbers.first ?? 0)
                let r = itemRects[i]
                let isGroupMember = doc.items[i].group != nil
                let gTone = doc.items[i].group.flatMap { gid in doc.groupIndex(gid) }.flatMap { groupTone[$0] }
                let neutral = neutralShades[(i + (isGroupMember ? 1 : 0)) % neutralShades.count]
                let fillTone = st.tone?.rawValue ?? (gTone ?? neutral)
                let textTone = st.tone?.rawValue

                let on = st.visible && value > 0 && r.w > 0.5 && r.h > 0.5
                ms[iAreaStart + i] = FlowScene.MarkState(
                    on: on, dim: st.dim, d: rectPath(r), tone: fillTone, active: st.active
                )
                if let t = st.tone?.rawValue, gTone == nil, on {
                    ms[iFrameStart + i] = FlowScene.MarkState(
                        on: true, dim: st.dim, d: rectPath(r), tone: t, active: st.active
                    )
                }

                guard on else { continue }

                let valStr = FlowSyntax.formatNumber(value) + unitSuffix
                let nameW = measurer.width(st.label, size: 14, medium: true)
                let valW = measurer.width(valStr, size: 12, medium: false)
                let tagW = st.tag.isEmpty ? 0 : measurer.width(st.tag, size: 12, medium: false)

                let fitsAll = r.w >= max(nameW, valW, tagW) + 2 * padX && r.h >= (st.tag.isEmpty ? 42 : 58)
                let fitsNameVal = r.w >= max(nameW, valW) + 2 * padX && r.h >= 42
                let fitsNameOnly = r.w >= nameW + 2 * padX && r.h >= 24

                if fitsAll {
                    ms[iTitleStart + i] = FlowScene.MarkState(
                        on: true, dim: st.dim, text: st.label,
                        x: r.x + padX, y: r.y + padY + 8, tone: textTone, active: st.active
                    )
                    ms[iValueStart + i] = FlowScene.MarkState(
                        on: true, dim: st.dim, text: valStr,
                        x: r.x + padX, y: r.y + padY + 24, tone: textTone, active: st.active
                    )
                    if !st.tag.isEmpty {
                        ms[iTagStart + i] = FlowScene.MarkState(
                            on: true, dim: st.dim, text: st.tag,
                            x: r.x + padX, y: r.y + padY + 39, tone: textTone, active: st.active
                        )
                    }
                } else if fitsNameVal {
                    ms[iTitleStart + i] = FlowScene.MarkState(
                        on: true, dim: st.dim, text: st.label,
                        x: r.x + padX, y: r.y + padY + 8, tone: textTone, active: st.active
                    )
                    ms[iValueStart + i] = FlowScene.MarkState(
                        on: true, dim: st.dim, text: valStr,
                        x: r.x + padX, y: r.y + padY + 24, tone: textTone, active: st.active
                    )
                    if !st.tag.isEmpty {
                        overflowItems.append((i, "\(st.label) \(valStr) (\(st.tag))", fillTone, st.dim, st.active))
                    }
                } else if fitsNameOnly {
                    ms[iTitleStart + i] = FlowScene.MarkState(
                        on: true, dim: st.dim, text: st.label,
                        x: r.x + padX, y: r.y + r.h / 2, tone: textTone, active: st.active
                    )
                    let full = st.tag.isEmpty ? "\(st.label)  \(valStr)" : "\(st.label)  \(valStr) (\(st.tag))"
                    overflowItems.append((i, full, fillTone, st.dim, st.active))
                } else {
                    let full = st.tag.isEmpty ? "\(st.label)  \(valStr)" : "\(st.label)  \(valStr) (\(st.tag))"
                    let number = "\(i + 1)"
                    let numberW = measurer.width(number, size: 12, medium: false)
                    if r.w >= numberW + 4 && r.h >= 14 {
                        ms[oNumberStart + i] = FlowScene.MarkState(
                            on: true, dim: st.dim, text: number,
                            x: r.midX, y: r.midY, tone: textTone, active: st.active
                        )
                    } else {
                        besideItems.append((i, r, number, numberW, textTone, st.dim, st.active))
                    }
                    overflowItems.append((i, "\(number)  \(full)", fillTone, st.dim, st.active))
                }
            }

            var besideY = -Double.infinity
            for b in besideItems.sorted(by: { $0.rect.midY < $1.rect.midY }) {
                let y = max(b.rect.midY, besideY + 13)
                besideY = y
                let x = b.rect.x + b.rect.w + 4
                ms[oBesideStart + b.index] = FlowScene.MarkState(
                    on: true, dim: b.dim, text: b.text, x: x, y: y, tone: b.tone, active: b.active
                )
                maxRight = max(maxRight, x + b.width)
                maxY = max(maxY, y + 7)
            }

            // Lay out overflow list neatly below the treemap in wrapping rows (zero overlap, zero lost info).
            if !overflowItems.isEmpty {
                var lx = 0.0
                var ly = canvasH + listTopGap + 7
                for entry in overflowItems {
                    let tw = measurer.width(entry.text, size: 12, medium: false)
                    let itemW = 14 + tw
                    if lx > 0 && lx + itemW > canvasW {
                        lx = 0
                        ly += listRowH
                    }
                    let swatch = Rect(x: lx, y: ly - 4.5, w: 9, h: 9)
                    ms[oSwatchStart + entry.index] = FlowScene.MarkState(
                        on: true, dim: entry.dim, d: rectPath(swatch), tone: entry.tone, active: entry.active
                    )
                    ms[oTextStart + entry.index] = FlowScene.MarkState(
                        on: true, dim: entry.dim, text: entry.text,
                        x: lx + 14, y: ly, tone: nil, active: entry.active
                    )
                    lx += itemW + listColGap
                    maxY = max(maxY, ly + 10)
                }
            }

            steps.append(FlowScene.Step(
                title: stepIdx < doc.steps.count ? doc.steps[stepIdx].title : "",
                caption: stepIdx < doc.steps.count ? doc.steps[stepIdx].caption : "",
                marks: ms
            ))
        }

        let bx = -margin
        let by = -margin
        let bw = maxRight + 2 * margin
        let bh = maxY + 2 * margin
        let titleWidth = doc.steps.map { measurer.width($0.title, size: 12, medium: true) }.max() ?? 0
        return FlowScene(
            x: bx, y: by, w: bw, h: bh,
            stepped: !doc.steps.isEmpty,
            titleWidth: titleWidth,
            marks: marks,
            steps: steps
        )
    }

    // MARK: - Squarified Partition (Bruls–Huizinga–van Wijk)

    private static func computePartition(weights: [Double], rect: Rect) -> Partition {
        let total = weights.reduce(0, +)
        guard !weights.isEmpty, total > 0 else {
            return Partition(verticalCut: rect.w >= rect.h, slices: [Array(weights.indices)])
        }

        let verticalCut = rect.w >= rect.h
        var remW = rect.w
        var remH = rect.h
        var slices: [[Int]] = []
        var current: [Int] = []
        var currentSum = 0.0
        var remSum = total

        func worstRatio(row: [Int], rowSum: Double, side: Double) -> Double {
            guard rowSum > 0, side > 0, remSum > 0 else { return .infinity }
            let areaTotal = remW * remH
            let rowArea = areaTotal * (rowSum / remSum)
            let thickness = rowArea / side
            guard thickness > 0 else { return .infinity }
            var worst = 0.0
            for idx in row {
                let w = weights[idx]
                guard w > 0 else { continue }
                let len = (areaTotal * (w / remSum)) / thickness
                if len > 0 {
                    let ratio = max(thickness / len, len / thickness)
                    worst = max(worst, ratio)
                }
            }
            return worst
        }

        for i in weights.indices {
            if weights[i] <= 0 {
                current.append(i)
                continue
            }
            let side = verticalCut ? remH : remW
            if current.isEmpty {
                current.append(i)
                currentSum += weights[i]
                continue
            }
            let curWorst = worstRatio(row: current, rowSum: currentSum, side: side)
            let nextWorst = worstRatio(row: current + [i], rowSum: currentSum + weights[i], side: side)
            if nextWorst <= curWorst {
                current.append(i)
                currentSum += weights[i]
            } else {
                slices.append(current)
                let frac = remSum > 0 ? currentSum / remSum : 0
                if verticalCut { remW = max(0, remW * (1 - frac)) }
                else { remH = max(0, remH * (1 - frac)) }
                remSum = max(0, remSum - currentSum)
                current = [i]
                currentSum = weights[i]
            }
        }
        if !current.isEmpty { slices.append(current) }
        return Partition(verticalCut: verticalCut, slices: slices)
    }

    private static func applyPartition(_ partition: Partition, weights: [Double], rect: Rect) -> [Rect] {
        var out = Array(repeating: Rect(x: rect.x, y: rect.y, w: 0, h: 0), count: weights.count)
        let total = weights.reduce(0, +)
        guard total > 0, rect.w > 0, rect.h > 0 else { return out }

        var offset = partition.verticalCut ? rect.x : rect.y
        for slice in partition.slices {
            let sliceSum = slice.reduce(0.0) { $0 + max(0, weights[$1]) }
            let sliceShare = sliceSum / total
            let thickness = (partition.verticalCut ? rect.w : rect.h) * sliceShare
            var inner = partition.verticalCut ? rect.y : rect.x
            let innerSpan = partition.verticalCut ? rect.h : rect.w

            for idx in slice {
                let w = max(0, weights[idx])
                let len = sliceSum > 0 ? innerSpan * (w / sliceSum) : 0
                if partition.verticalCut {
                    out[idx] = Rect(x: offset, y: inner, w: thickness, h: len)
                } else {
                    out[idx] = Rect(x: inner, y: offset, w: len, h: thickness)
                }
                inner += len
            }
            offset += thickness
        }
        return out
    }

    private static func rectPath(_ r: Rect) -> String {
        "M\(FlowScene.n(r.x)),\(FlowScene.n(r.y))L\(FlowScene.n(r.x + r.w)),\(FlowScene.n(r.y))L\(FlowScene.n(r.x + r.w)),\(FlowScene.n(r.y + r.h))L\(FlowScene.n(r.x)),\(FlowScene.n(r.y + r.h))Z"
    }
}
