import CoreText
import Foundation
import Synchronization

/// Ordered strips of cells (arrays, page tables, memory layouts, packet headers, stacks, matrices)
/// with optional index/address labels, moving pointers, and arrows between cells.
public let cellsForm = FlowForm(
    name: "cells",
    use: "arrays, memory layouts, page tables, stacks, packets, and matrices",
    example: "cells; row mem \"Memory\": 4, 8, _, 15; index mem = 0; pointer head \"head\" at mem[1]",
    guide: """
        cells
        row id "Title": a, b, _, c          horizontal strip (`_` is empty; `""` hides title)
        row id "Packet": A = 4, B = 12      `= size` makes cell widths proportional
        column id "Title": a, b, c          vertical strip
        index id = 0 [by 4]                 decimal or hex (`0x1000 by 4`) labels under rows / left of columns
        pointer id "Label" at mem[1]        marker pointing at a cell (id works in mark/hide/show/focus)
        mem[0] -> mem[3]: next              arrow between cells (same or different strips; works in steps)
        unit <text>                         optional unit shown after `= size` values
        Targets: `mem`, `mem[2]`, `mem[1..3]` in focus/tag/mark/hide/show; `set mem[2]: val` sets text.
        step "Title": caption               `move head to mem[2]` slides a pointer across steps.

        Example:
        cells
        row buf "Ring buffer": A, B, C, _
        index buf = 0
        pointer head "head" at buf[0]
        pointer tail "tail" at buf[3]
        step "Enqueue D": Write D at tail and advance tail.
          set buf[3]: D
          mark buf[3]: accent
          move tail to buf[0]
        """,
    scene: { body in
        Cells.build(body)
    },
    summary: { scene in
        [
            "cells": scene.marks.filter { $0.role == .title }.count,
            "arrows": scene.edges.count,
        ]
    }
)

enum Cells {
    static let maxStrips = 24
    static let maxCellsPerStrip = 64
    static let maxTotalCells = 256
    static let maxPointers = 16
    static let maxArrows = 40
    static let maxSceneMarks = 22_000
    static let maxIndexMagnitude = 1e12

    static let margin = 16.0
    static let minRowCellW = 40.0
    static let minColCellW = 54.0
    static let rowCellH = 34.0
    static let rowCellTaggedH = 48.0
    static let rowCellSizedH = 48.0
    static let colCellH = 32.0
    static let colCellTaggedH = 46.0
    static let colCellSizedH = 44.0
    static let cellPadX = 11.0
    static let stripTitleGap = 12.0
    static let colTitleH = 22.0
    static let indexH = 18.0
    static let indexGap = 5.0
    static let ptrArrowLen = 14.0
    static let ptrRowH = 16.0
    static let ptrGap = 5.0
    static let arcBase = 20.0
    static let arcStep = 14.0
    static let laneStep = 14.0
    static let arcLabeledStep = 26.0
    static let portSpacing = 12.0
    static let stubPad = 16.0
    static let segClearGap = 8.0
    static let rowGap = 24.0
    static let colGap = 32.0
    static let matrixRowGap = 0.0
    static let blockGap = 32.0
    static let minProportionalW = 340.0
    static let maxProportionalW = 580.0

    static let reservedKeywords: Set<String> = ["row", "column", "col", "index", "pointer", "move", "at", "to", "by"]

    enum StripKind { case row, column }

    struct CellSpec {
        let itemId: String
        let index: Int
        let text: String
        let isEmpty: Bool
        let size: Double?
        let line: Int
    }

    struct IndexSpec {
        let stripId: String
        let start: Double
        let step: Double
        let isHex: Bool
        let line: Int

        func label(at i: Int) -> String {
            let value = start + Double(i) * step
            if isHex && value.isFinite && abs(value) <= maxIndexMagnitude && value == value.rounded() {
                let intVal = Int64(value)
                if intVal < 0 {
                    return "-0x" + String(intVal.magnitude, radix: 16)
                }
                return "0x" + String(intVal, radix: 16)
            }
            return FlowSyntax.formatNumber(value)
        }
    }

    struct Strip {
        let id: String
        let title: String
        let kind: StripKind
        let isProportional: Bool
        let cells: [CellSpec]
        let enter: Int
        let line: Int
        var indexSpec: IndexSpec?
    }

    struct CellRef: Equatable, Hashable {
        let stripIndex: Int
        let cellIndex: Int
    }

    struct PointerSpec {
        let id: String
        let itemId: String
        let label: String
        let initialTarget: CellRef
        let enter: Int
        let line: Int
    }

    struct ArrowSpec {
        let from: CellRef
        let to: CellRef
        let label: String
        let enter: Int
        let line: Int
    }

    struct MoveOp {
        let step: Int
        let pointerIndex: Int
        let target: CellRef
        let line: Int
    }

    struct Model {
        var strips: [Strip] = []
        var stripAt: [String: Int] = [:]
        var pointers: [PointerSpec] = []
        var pointerAt: [String: Int] = [:]
        var arrows: [ArrowSpec] = []
        var moves: [MoveOp] = []
        var totalCells = 0
        var cellItemToRef: [String: CellRef] = [:]
        var pointerItemIds: Set<String> = []
    }

    struct Box {
        var x: Double
        var y: Double
        var w: Double
        var h: Double
        var midX: Double { x + w / 2 }
        var midY: Double { y + h / 2 }
        var right: Double { x + w }
        var bottom: Double { y + h }
    }

    struct PlacedLabel {
        let cellIndex: Int
        let text: String
        let subtext: String
        let isAbove: Bool
        let anchorX: Double
        let anchorY: Double
        var x: Double
        var y: Double
        let w: Double
        let h: Double
    }

    struct WidthCache {
        // CoreText font lookup dominates cold layout time; cache the three immutable fonts once.
        private static let fonts = Mutex<[Int: CTFont]>([:])
        private var cache: [String: Double] = [:]

        private static func font(size: Double, medium: Bool) -> CTFont {
            let key = Int(size) * 2 + (medium ? 1 : 0)
            return fonts.withLock { table in
                if let hit = table[key] { return hit }
                var f = CTFontCreateUIFontForLanguage(.system, size, nil) ?? CTFontCreateWithName("Helvetica Neue" as CFString, size, nil)
                if medium {
                    let traits = [kCTFontTraitsAttribute: [kCTFontWeightTrait: 0.23]] as CFDictionary
                    f = CTFontCreateWithFontDescriptor(CTFontDescriptorCreateCopyWithAttributes(CTFontCopyFontDescriptor(f), traits), size, nil)
                }
                table[key] = f
                return f
            }
        }

        mutating func width(_ text: String, size: Double, medium: Bool) -> Double {
            if text.isEmpty { return 0 }
            let key = "\(medium ? "m" : "r")\(Int(size)):\(text)"
            if let hit = cache[key] { return hit }
            let font = Self.font(size: size, medium: medium)
            let string = NSAttributedString(string: text, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
            let w = ceil(CTLineGetTypographicBounds(CTLineCreateWithAttributedString(string), nil, nil, nil) * 1.03)
            cache[key] = w
            return w
        }
    }

    struct PointerStates {
        let positionsByStep: [[CellRef]]
        let movedInStep: [Set<Int>]
    }

    struct StripSizes {
        let unitSuffix: String
        let maxPtrStack: [Int]
        let maxPtrLabelW: [Double]
        let stripHasTag: [Bool]
        let cellEverMarked: Set<CellRef>
        let cellEverFocused: Set<CellRef>
        let cellEverNonEmpty: Set<CellRef>
        let stripEverEmpty: [Bool]
        let stripMaxTextW: [Double]
        let stripMaxIndexW: [Double]
        let rowIndices: [Int]
        let colIndices: [Int]
        let stripIsMatrixFollower: Set<Int>
        let rowTotalW: [Int: Double]
        let rowCellW: [Int: Double]
        let arrowTrack: [Int]
        let maxArcTracks: [Int]
        let propRowOverflowTop: [Int: Double]
        let propRowOverflowBottom: [Int: Double]
        let propRowLabels: [Int: [PlacedLabel]]
    }

    enum Side: Hashable { case top, bottom, left, right }

    struct PortKey: Hashable {
        let cell: CellRef
        let side: Side
    }

    enum ArrowTopology {
        case sameRow(rowPos: Int)
        case sameCol(colPos: Int)
        case adjRowDown(upperPos: Int)
        case adjRowUp(upperPos: Int)
        case nonAdjRow(fromPos: Int, toPos: Int)
        case adjColRight(leftPos: Int)
        case adjColLeft(leftPos: Int)
        case nonAdjCol(fromPos: Int, toPos: Int)
        case rowToCol(rowPos: Int, colPos: Int, enterRight: Bool)
        case colToRow(colPos: Int, rowPos: Int, exitRight: Bool)
    }

    struct ArrowPlan {
        let topologies: [ArrowTopology]
        let exitSides: [Side]
        let enterSides: [Side]
        let rowPosOfStrip: [Int: Int]
        let colPosOfStrip: [Int: Int]
        let portsOnSide: [PortKey: Int]
        let stripIsMatrixFollower: Set<Int>
        let rowGapExtra: [Int: Double]       // gap below rowPos (for non-last rows)
        let rowGapCrossLanes: [Int: [Int]]   // arrows using horizontal corridor below rowPos
        let rowGapHasLabel: [Int: Bool]
        let topRowLanes: [Int]               // arrows entering rowPos == 0 from top
        let topRowHasLabel: Bool
        let rowColLanes: [Int]               // arrows using horizontal corridor below last row
        let rowColHasLabel: Bool
        let rowColGapNeed: Double
        let rightOuterLanes: [Int]           // arrows using vertical corridor right of all rows
        let colGapExtra: [Int: Double]       // gap right of colPos (for non-last cols)
        let colGapLanes: [Int: [Int]]        // arrows using vertical corridor right of colPos
        let colGapHasLabel: [Int: Bool]
        let leftColLanes: [Int]              // arrows using vertical corridor left of col 0
        let leftColHasLabel: Bool
        let rightColLanes: [Int]             // arrows using vertical corridor right of last col
        let rightColHasLabel: Bool
        let bottomOuterLanes: [Int]          // nonAdjCol arrows using bottom gutter
        let arrowTrack: [Int]
        let maxArcTracks: [Int]
        let sameRowHasLabel: [Int: Bool]
        let sameColHasLabel: [Int: Bool]
    }

    struct StripPositions {
        let cellBoxes: [[Box]]
        let stripTitlePos: [(x: Double, y: Double, anchor: String)]
        let placedOverflowByRef: [CellRef: PlacedLabel]
        let topRowGutterTop: Double
        let rowGapTops: [Int: Double]      // top Y of corridor below rowPos (after indices/arcs)
        let rowGapBots: [Int: Double]      // bottom Y of corridor below rowPos (before next row's ptrs)
        let rowColGutterTop: Double
        let rowColGutterBot: Double
        let rightOuterStartX: Double
        let leftColGutterRight: Double
        let colGapLefts: [Int: Double]
        let colGapRights: [Int: Double]
        let rightColGutterLeft: Double
        let bottomOuterGutterTop: Double
        var minX: Double
        var maxX: Double
        var minY: Double
        var maxY: Double
    }

    struct MarkSlots {
        var stripEmptyBandIdx: [Int: Int] = [:]
        var stripGridFrameIdx: [Int: Int] = [:]
        var stripTitleMarkIdx: [Int: Int] = [:]
        var cellBandIdx: [CellRef: Int] = [:]
        var cellFrameIdx: [CellRef: Int] = [:]
        var cellValueIdx: [CellRef: Int] = [:]
        var cellSubIdx: [CellRef: Int] = [:]
        var cellTagIdx: [CellRef: Int] = [:]
        var cellIndexMarkIdx: [CellRef: Int] = [:]
        var propOverflowLeaderIdx: [CellRef: Int] = [:]
        var propOverflowTitleIdx: [CellRef: Int] = [:]
        var propOverflowSubIdx: [CellRef: Int] = [:]
        var ptrShaftIdx: [Int] = []
        var ptrHeadIdx: [Int] = []
        var ptrLabelIdx: [Int] = []
    }

    struct ArrowRoute {
        var points: [FlowPoint]
        let lineD: String
        let headD: String
        let label: String
        let labelX: Double
        let labelY: Double
        let labelAnchor: String
    }

    struct Seg {
        let x1, y1, x2, y2: Double
        var isH: Bool { abs(y1 - y2) < 0.25 && abs(x1 - x2) > 0.25 }
        var isV: Bool { abs(x1 - x2) < 0.25 && abs(y1 - y2) > 0.25 }
        var minX: Double { min(x1, x2) }
        var maxX: Double { max(x1, x2) }
        var minY: Double { min(y1, y2) }
        var maxY: Double { max(y1, y2) }
    }

    struct PlacedText { let lx, rx, ty, by: Double }

    static func cellItemId(strip: String, index: Int) -> String {
        "#cell:\(strip)[\(index)]"
    }

    static func pointerItemId(_ id: String) -> String {
        "#ptr:\(id)"
    }

    static func rectPath(_ b: Box) -> String {
        "M\(FlowScene.n(b.x)),\(FlowScene.n(b.y))L\(FlowScene.n(b.right)),\(FlowScene.n(b.y))L\(FlowScene.n(b.right)),\(FlowScene.n(b.bottom))L\(FlowScene.n(b.x)),\(FlowScene.n(b.bottom))Z"
    }

    static func build(_ body: FlowBody) -> (scene: FlowScene?, issues: [FlowIssue]) {
        var headerIssues: [FlowIssue] = []
        if !body.args.isEmpty {
            let guess = FlowSyntax.closest("cells \(body.args)", in: ["cells treemap"])
            headerIssues.append(FlowIssue(
                line: body.headerLine,
                message: "`cells` takes no extra words after the header, got `\(body.args)`" + FlowSyntax.didYouMean(guess)
            ))
        }

        var model = Model()

        let doc = FlowItems.parse(
            body,
            maxItems: maxTotalCells + maxPointers,
            allowNumbers: false,
            allowGroups: false,
            extraKeywords: reservedKeywords,
            readLine: { line, step, doc in
                readLine(line, step: step, model: &model, doc: &doc)
            },
            resolveTarget: { token, line, _ in
                resolveTarget(token, line: line, model: model)
            },
            finish: { doc in
                if model.strips.isEmpty {
                    let line = body.headerLine > 0 ? body.headerLine : 1
                    doc.fail(line, "`cells` needs at least one `row` or `column`, write `row mem \"Memory\": 4, 8, _, 15`")
                }
            }
        )

        let allIssues = headerIssues + doc.issues
        guard allIssues.isEmpty else { return (nil, allIssues) }

        let scene = layout(doc: doc, model: model)
        let totalMarks = scene.marks.count * max(1, scene.steps.count)
        if totalMarks > maxSceneMarks {
            let line = body.headerLine > 0 ? body.headerLine : 1
            return (nil, [FlowIssue(
                line: line,
                message: "this figure is too large (\(scene.marks.count) marks across \(max(1, scene.steps.count)) steps, limit \(maxSceneMarks)). Reduce cells, index labels, or steps"
            )])
        }
        return (scene, [])
    }

    static func layout(doc: FlowItemDoc, model: Model) -> FlowScene {
        var measurer = WidthCache()
        let states = doc.states()
        let pointerStates = computePointerStates(model: model, stepCount: states.count)
        let sizes = measureStripSizes(doc: doc, model: model, states: states, pointerStates: pointerStates, measurer: &measurer)
        let plan = planArrowCorridors(model: model, sizes: sizes, measurer: &measurer)
        var positions = placeStrips(model: model, sizes: sizes, plan: plan, measurer: &measurer)
        let arrowRoutes = routeArrows(
            model: model, sizes: sizes, plan: plan, positions: positions,
            doc: doc, states: states, pointerStates: pointerStates,
            measurer: &measurer
        )
        let (marks, slots) = allocateMarks(
            doc: doc, model: model, states: states, sizes: sizes, positions: positions
        )
        var edges: [FlowScene.Edge] = []
        edges.reserveCapacity(arrowRoutes.count)
        for route in arrowRoutes {
            for pt in route.points {
                positions.minX = min(positions.minX, pt.x); positions.maxX = max(positions.maxX, pt.x)
                positions.minY = min(positions.minY, pt.y); positions.maxY = max(positions.maxY, pt.y)
            }
            if !route.label.isEmpty {
                let lw = measurer.width(route.label, size: 12, medium: false)
                let lx = route.labelAnchor == "end" ? route.labelX - lw : (route.labelAnchor == "start" ? route.labelX : route.labelX - lw / 2)
                let rx = lx + lw
                positions.minX = min(positions.minX, lx); positions.maxX = max(positions.maxX, rx)
                positions.minY = min(positions.minY, route.labelY - 8); positions.maxY = max(positions.maxY, route.labelY + 8)
            }
            edges.append(FlowScene.Edge(
                lineHi: route.lineD, lineLo: "", lineBoth: "", lineNone: "",
                headHi: route.headD, headLo: "",
                lx: route.labelX, ly: route.labelY, anchor: route.labelAnchor,
                solid: true, inGroup: false
            ))
        }
        let steps = buildSteps(
            doc: doc, model: model, states: states, pointerStates: pointerStates,
            sizes: sizes, positions: &positions, arrowRoutes: arrowRoutes,
            slots: slots, marks: marks, measurer: &measurer
        )

        let bx = (positions.minX - margin).rounded(.down)
        let by = (positions.minY - margin).rounded(.down)
        let bw = ((positions.maxX + margin) - bx).rounded(.up)
        let bh = ((positions.maxY + margin) - by).rounded(.up)
        let titleWidth = doc.steps.map { measurer.width($0.title, size: 12, medium: true) }.max() ?? 0
        return FlowScene(
            x: bx, y: by, w: bw, h: bh,
            stepped: !doc.steps.isEmpty,
            titleWidth: titleWidth,
            edges: edges,
            marks: marks,
            steps: steps
        )
    }
}
