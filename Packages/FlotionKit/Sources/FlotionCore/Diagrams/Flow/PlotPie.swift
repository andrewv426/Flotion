import Foundation

/// A pie chart: angle means share of a whole, starting at 12 o'clock and moving clockwise.
///
///     plot pie
///     unit h
///     Sleep = 8
///     Class = 5
///     Study = 4
///     Other = 7
///     mark Study: accent
public let plotPieForm = FlowForm(
    name: "plot pie",
    use: "parts of a whole as slices of a circle (2 to 12 slices)",
    example: "plot pie; unit h; Sleep = 8; Class = 5; Study = 4; Other = 7",
    guide: """
        plot pie
        unit <text>                 optional unit shown after every number
        id = <number>               a slice (2 to 12 slices, none negative, sum above zero)
        id: Label = <number>        a slice with a custom label
        mark id: accent|good|warn|bad|muted|none
        focus id, ...               dim all other slices for this step
        tag id: status              short note under the slice's label
        step "Title": caption       optional steps; set id = <number>, set id: Label, hide id, show id

        Example:
        plot pie
        unit h
        Sleep = 8
        Class = 5
        Study = 4
        Other = 7
        mark Study: accent
        """,
    scene: { body in
        PlotPie.build(body)
    },
    summary: { scene in
        ["slices": scene.marks.filter { $0.role == .area }.count]
    }
)

private enum PlotPie {
    static let minSlices = 2
    static let maxSlices = 12
    static let radius = 72.0
    static let labelGap = 18.0
    static let rowGap = 4.0
    static let singleLineHeight = 18.0
    static let taggedLineHeight = 32.0
    static let margin = 16.0
    static let leaderThreshold = 0.44 // ~25 degrees
    static let neutralShades = ["n1", "n2", "n3"]

    static func build(_ body: FlowBody) -> (scene: FlowScene?, issues: [FlowIssue]) {
        var headerIssues: [FlowIssue] = []
        if !body.args.isEmpty {
            headerIssues.append(FlowIssue(line: body.headerLine, message: "`plot pie` takes no extra words after the header, got `\(body.args)`"))
        }

        let doc = FlowItems.parse(
            body,
            maxItems: maxSlices,
            allowNumbers: true,
            allowGroups: false,
            validateNumbers: { id, nums, line, _ in
                if nums.count != 1 { return [FlowIssue(line: line, message: "slice `\(id)` takes one number")] }
                if nums[0] < 0 { return [FlowIssue(line: line, message: "slice `\(id)` cannot be negative (\(FlowSyntax.formatNumber(nums[0])))")] }
                return []
            },
            finish: { doc in
                for item in doc.items {
                    if item.numbers.isEmpty {
                        doc.fail(item.line, "slice `\(item.id)` needs a number, write `\(item.id) = 8`")
                    } else if item.numbers.count != 1 {
                        doc.fail(item.line, "slice `\(item.id)` takes one number")
                    } else if item.numbers[0] < 0 {
                        doc.fail(item.line, "slice `\(item.id)` cannot be negative (\(FlowSyntax.formatNumber(item.numbers[0])))")
                    }
                }
                if doc.items.count < minSlices {
                    let line = doc.items.last?.line ?? (body.headerLine > 0 ? body.headerLine : 1)
                    if doc.items.isEmpty {
                        doc.fail(line, "`plot pie` needs 2 to \(maxSlices) slices, write `Name = 8`")
                    } else {
                        doc.fail(line, "`plot pie` needs at least \(minSlices) slices")
                    }
                } else {
                    let initial = doc.items.filter { $0.enter < 0 }
                    let sumPool = initial.isEmpty ? doc.items : initial
                    let total = sumPool.reduce(0.0) { $0 + ($1.numbers.first ?? 0) }
                    if total <= 0 {
                        doc.fail(sumPool.first?.line ?? 1, "the slices must add up to more than 0")
                    }
                }
            }
        )

        let allIssues = headerIssues + doc.issues
        guard allIssues.isEmpty else { return (nil, allIssues) }

        return (layout(doc), [])
    }

    private struct LabelSlot {
        let index: Int
        let side: Double // 1 right, -1 left
        let mid: Double
        let span: Double
        let idealY: Double
        let height: Double
        let text: String
        let tag: String
        var x: Double = 0
        var y: Double = 0
        var pushed: Bool = false
    }

    private static func layout(_ doc: FlowItemDoc) -> FlowScene {
        let count = doc.items.count
        let states = doc.states()
        let unitSuffix = doc.unit.map { " \($0)" } ?? ""

        // Marks layout:
        //   0..<count            : slice wedge (.area, .back)
        //   count                : outer rim circle (.frame, .front)
        //   count+1 ..< 2*count+1: leader lines (.leader, .front)
        //   2*count+1 ..< 3*count+1: slice labels (.title, .front)
        //   3*count+1 ..< 4*count+1: slice tags (.note, .front)
        var marks: [FlowScene.Mark] = []
        marks.reserveCapacity(1 + count * 4)
        for _ in 0..<count { marks.append(.init(role: .area, layer: .back, anchor: "middle")) }
        marks.append(.init(role: .frame, layer: .front, anchor: "middle"))
        for _ in 0..<count { marks.append(.init(role: .leader, layer: .front, anchor: "middle")) }
        for _ in 0..<count { marks.append(.init(role: .title, layer: .front, anchor: "start")) }
        for _ in 0..<count { marks.append(.init(role: .note, layer: .front, anchor: "start")) }

        var minX = -radius, maxX = radius, minY = -radius, maxY = radius
        var stepMarks: [[FlowScene.MarkState]] = []
        stepMarks.reserveCapacity(states.count)
        // Track which sides each slice occupies across all steps so a slice that crosses 12/6 o'clock
        // still aligns cleanly on both sides with a single shared `Mark.anchor`.
        var sidesUsed = Array(repeating: Set<Int>(), count: count)
        var rawPlacements: [(slice: [FlowScene.MarkState], rim: FlowScene.MarkState, leader: [FlowScene.MarkState],
                             slots: [LabelSlot])] = []

        let rimPath = circlePath(cx: 0, cy: 0, r: radius)

        for state in states {
            let visibleIndices = state.items.indices.filter { state.items[$0].visible && (state.items[$0].numbers.first ?? 0) > 0 }
            let total = visibleIndices.reduce(0.0) { $0 + (state.items[$1].numbers.first ?? 0) }
            let neutral = assignShades(for: visibleIndices, items: state.items)

            var sliceStates = Array(repeating: FlowScene.MarkState(on: false), count: count)
            var leaderStates = Array(repeating: FlowScene.MarkState(on: false), count: count)

            var leftSlots: [LabelSlot] = []
            var rightSlots: [LabelSlot] = []

            if total > 0 {
                var angle = 0.0
                for idx in visibleIndices {
                    let item = state.items[idx]
                    let value = max(0, item.numbers.first ?? 0)
                    let fraction = value / total
                    let start = angle
                    let end = angle + fraction * 2 * .pi
                    let mid = (start + end) / 2
                    let span = end - start
                    angle = end

                    let d = wedgePath(cx: 0, cy: 0, r: radius, start: start, end: end, full: fraction >= 0.999999)
                    let tone = item.tone?.rawValue ?? neutral[idx]
                    sliceStates[idx] = FlowScene.MarkState(
                        on: true, dim: item.dim, d: d, text: "", x: 0, y: 0, tone: tone, active: item.active
                    )

                    let side: Double = sin(mid) >= -0.001 ? 1 : -1
                    sidesUsed[idx].insert(side > 0 ? 1 : -1)
                    let display = "\(item.label) \(FlowSyntax.formatNumber(value))\(unitSuffix)"
                    let height = item.tag.isEmpty ? singleLineHeight : taggedLineHeight
                    let idealY = -(radius + labelGap) * cos(mid)
                    let slot = LabelSlot(index: idx, side: side, mid: mid, span: span, idealY: idealY,
                                         height: height, text: display, tag: item.tag)
                    if side > 0 { rightSlots.append(slot) } else { leftSlots.append(slot) }
                }
            }

            placeLabels(&rightSlots, side: 1)
            placeLabels(&leftSlots, side: -1)

            let allSlots = rightSlots + leftSlots
            for slot in allSlots {
                let item = state.items[slot.index]
                let markTone = item.tone?.rawValue
                let labelWidth = FlowText.width(slot.text, size: 14, medium: true)
                let tagWidth = slot.tag.isEmpty ? 0 : FlowText.width(slot.tag, size: 12, medium: false)
                let widest = max(labelWidth, tagWidth)

                let needsLeader = slot.pushed || slot.span < leaderThreshold
                if needsLeader {
                    let rx = radius * sin(slot.mid), ry = -radius * cos(slot.mid)
                    let kx = (radius + 10) * sin(slot.mid), ky = -(radius + 10) * cos(slot.mid)
                    let ex = slot.x - slot.side * 5
                    let stubX = slot.x - slot.side * 12
                    // Horizontal final stub keeps crowded label stacks aligned cleanly.
                    let ld: String
                    if abs(ky - slot.y) <= 2 || (slot.side * (stubX - kx) <= 0) {
                        ld = "M\(FlowScene.n(rx)),\(FlowScene.n(ry))L\(FlowScene.n(ex)),\(FlowScene.n(slot.y))"
                    } else {
                        ld = "M\(FlowScene.n(rx)),\(FlowScene.n(ry))L\(FlowScene.n(stubX)),\(FlowScene.n(slot.y))L\(FlowScene.n(ex)),\(FlowScene.n(slot.y))"
                    }
                    leaderStates[slot.index] = FlowScene.MarkState(
                        on: true, dim: item.dim, d: ld, text: "", x: 0, y: 0, tone: markTone, active: item.active
                    )
                    minX = min(minX, rx, stubX, ex)
                    maxX = max(maxX, rx, stubX, ex)
                    minY = min(minY, ry, slot.y)
                    maxY = max(maxY, ry, slot.y)
                }

                let leftEdge = slot.side > 0 ? slot.x : slot.x - widest
                let rightEdge = slot.side > 0 ? slot.x + widest : slot.x
                minX = min(minX, leftEdge)
                maxX = max(maxX, rightEdge)
                minY = min(minY, slot.y - 10)
                maxY = max(maxY, slot.y + (slot.tag.isEmpty ? 10 : 25))
            }

            let rimState = FlowScene.MarkState(on: total > 0, dim: false, d: rimPath, text: "", x: 0, y: 0, tone: nil, active: true)
            rawPlacements.append((sliceStates, rimState, leaderStates, allSlots))
        }

        // Resolve final anchors and build label/tag states using the shared side information.
        for idx in 0..<count {
            let anchor = sidesUsed[idx] == [-1] ? "end" : "start"
            marks[count + 1 + count + idx].anchor = anchor
            marks[count + 1 + count * 2 + idx].anchor = anchor
        }
        for (stepIdx, placement) in rawPlacements.enumerated() {
            let state = states[stepIdx]
            var labelStates = Array(repeating: FlowScene.MarkState(on: false), count: count)
            var tagStates = Array(repeating: FlowScene.MarkState(on: false), count: count)
            for slot in placement.slots {
                let item = state.items[slot.index]
                let markTone = item.tone?.rawValue
                let flippedToLeft = sidesUsed[slot.index].count > 1 && slot.side < 0
                let labelX = flippedToLeft ? slot.x - FlowText.width(slot.text, size: 14, medium: true) : slot.x
                let tagX = flippedToLeft ? slot.x - FlowText.width(slot.tag, size: 12, medium: false) : slot.x
                labelStates[slot.index] = FlowScene.MarkState(
                    on: true, dim: item.dim, d: "", text: slot.text, x: labelX, y: slot.y, tone: markTone, active: item.active
                )
                if !slot.tag.isEmpty {
                    tagStates[slot.index] = FlowScene.MarkState(
                        on: true, dim: item.dim, d: "", text: slot.tag, x: tagX, y: slot.y + 15, tone: markTone, active: item.active
                    )
                }
            }
            stepMarks.append(placement.slice + [placement.rim] + placement.leader + labelStates + tagStates)
        }

        // Keep slices slightly symmetric horizontally when possible so a pie does not look off-balance.
        let halfW = max(abs(minX), abs(maxX)) + margin
        let bx = -halfW
        let bw = halfW * 2
        let by = (minY - margin).rounded(.down)
        let bh = ((maxY + margin) - by).rounded(.up)

        let steps = stepMarks.enumerated().map { i, ms in
            FlowScene.Step(
                title: i < doc.steps.count ? doc.steps[i].title : "",
                caption: i < doc.steps.count ? doc.steps[i].caption : "",
                marks: ms
            )
        }
        let titleWidth = doc.steps.map { FlowText.width($0.title, size: 12, medium: true) }.max() ?? 0
        return FlowScene(
            x: bx, y: by, w: bw, h: bh,
            stepped: !doc.steps.isEmpty,
            titleWidth: titleWidth,
            marks: marks,
            steps: steps
        )
    }

    private static func assignShades(for visible: [Int], items: [FlowItemState.Item]) -> [Int: String] {
        var out: [Int: String] = [:]
        for (pos, idx) in visible.enumerated() {
            var shade = neutralShades[pos % neutralShades.count]
            // Avoid matching the first slice's shade across the 12 o'clock seam.
            if pos == visible.count - 1, visible.count > 1, items[idx].tone == nil,
               items[visible[0]].tone == nil, shade == out[visible[0]] {
                shade = neutralShades[1]
            }
            out[idx] = shade
        }
        return out
    }

    private static func placeLabels(_ slots: inout [LabelSlot], side: Double) {
        guard !slots.isEmpty else { return }
        slots.sort { a, b in
            if a.idealY != b.idealY { return a.idealY < b.idealY }
            return a.index < b.index
        }

        var ys = slots.map(\.idealY)
        // Pass 1: push downward from idealY so no two labels overlap.
        for i in 1..<slots.count {
            let minY = ys[i - 1] + slots[i - 1].height / 2 + slots[i].height / 2 + rowGap
            if ys[i] < minY { ys[i] = minY }
        }
        // Only lift the stack if it ran past the bottom margin, keeping top labels near their slices.
        let softTop = -(radius + 24)
        let softBottom = radius + 28
        if ys[ys.count - 1] > softBottom {
            let excess = ys[ys.count - 1] - softBottom
            let maxLift = max(0, ys[0] - softTop)
            let lift = min(excess, maxLift)
            if lift > 0 {
                for i in ys.indices { ys[i] -= lift }
            }
        }
        // Wait: if bottom is still crowded, push upward from the bottom with minimum gap (allows top to move gently).
        if ys.count > 1, ys[ys.count - 1] > softBottom {
            ys[ys.count - 1] = min(ys[ys.count - 1], softBottom + Double(ys.count) * 2)
            for i in stride(from: ys.count - 2, through: 0, by: -1) {
                let maxY = ys[i + 1] - slots[i + 1].height / 2 - slots[i].height / 2 - rowGap
                if ys[i] > maxY { ys[i] = maxY }
            }
        }
        // Re-center only slightly when total displacement is symmetric and small.
        if ys[0] < softTop {
            let push = softTop - ys[0]
            for i in ys.indices { ys[i] += push }
        }

        let anyPushed = slots.indices.contains { abs(ys[$0] - slots[$0].idealY) > 6 }
        let columnX = radius + 24

        for i in slots.indices {
            let y = ys[i]
            slots[i].y = y
            slots[i].pushed = abs(y - slots[i].idealY) > 6
            let dy = abs(y)
            let clearance = radius + 16
            let arcX = dy < clearance ? (clearance * clearance - dy * dy).squareRoot() + 6 : 16
            let idealX = abs((radius + labelGap) * sin(slots[i].mid))
            let x = anyPushed ? max(arcX, columnX) : max(arcX, idealX)
            slots[i].x = side * x
        }
    }

    private static func wedgePath(cx: Double, cy: Double, r: Double, start: Double, end: Double, full: Bool) -> String {
        if full { return circlePath(cx: cx, cy: cy, r: r) }
        let x1 = cx + r * sin(start), y1 = cy - r * cos(start)
        let x2 = cx + r * sin(end), y2 = cy - r * cos(end)
        let large = (end - start) > .pi ? 1 : 0
        return "M\(FlowScene.n(cx)),\(FlowScene.n(cy))L\(FlowScene.n(x1)),\(FlowScene.n(y1))A\(FlowScene.n(r)),\(FlowScene.n(r)) 0 \(large) 1 \(FlowScene.n(x2)),\(FlowScene.n(y2))Z"
    }

    private static func circlePath(cx: Double, cy: Double, r: Double) -> String {
        let nr = FlowScene.n(r)
        return "M\(FlowScene.n(cx)),\(FlowScene.n(cy - r))A\(nr),\(nr) 0 1 1 \(FlowScene.n(cx)),\(FlowScene.n(cy + r))A\(nr),\(nr) 0 1 1 \(FlowScene.n(cx)),\(FlowScene.n(cy - r))Z"
    }
}
