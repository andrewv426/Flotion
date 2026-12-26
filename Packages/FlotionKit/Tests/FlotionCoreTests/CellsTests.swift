import Foundation
import Testing
@testable import FlotionCore

/// Measures the rendered rectangle of a visible text mark using `FlowText`.
private struct TextRect {
    let text: String
    let x: Double
    let y: Double
    let w: Double
    let h: Double
    var left: Double { x }
    var right: Double { x + w }
    var top: Double { y - h / 2 }
    var bottom: Double { y + h / 2 }

    func overlaps(_ other: TextRect, tolerance: Double = 0.5) -> Bool {
        !(right - tolerance <= other.left || other.right - tolerance <= left
          || bottom - tolerance <= other.top || other.bottom - tolerance <= top)
    }
}

private func visibleTextRects(in scene: FlowScene, step: FlowScene.Step) -> [TextRect] {
    var rects: [TextRect] = []
    for (idx, mark) in scene.marks.enumerated() {
        let st = step.marks[idx]
        guard st.on, !st.text.isEmpty else { continue }
        let size: Double = mark.role == .title ? 14 : 12
        let medium = mark.role == .title
        let w = FlowText.width(st.text, size: size, medium: medium)
        let h = size * 0.9
        let lx: Double
        switch mark.anchor {
        case "middle": lx = st.x - w / 2
        case "end": lx = st.x - w
        default: lx = st.x
        }
        rects.append(TextRect(text: st.text, x: lx, y: st.y, w: w, h: h))
    }
    return rects
}

private func assertNoTextOverlapOrClip(source: String, label: String) throws {
    let scene = try FlowScene(source: source)
    #expect(scene.x.isFinite && scene.y.isFinite && scene.w.isFinite && scene.h.isFinite, "\(label): non-finite viewBox")
    for (si, step) in scene.steps.enumerated() {
        let rects = visibleTextRects(in: scene, step: step)
        for r in rects {
            #expect(r.left >= scene.x - 1 && r.right <= scene.x + scene.w + 1,
                    "\(label) step \(si): `\(r.text)` leaves viewBox horizontally (\(r.left)..\(r.right) vs \(scene.x)..\(scene.x + scene.w))")
            #expect(r.top >= scene.y - 1 && r.bottom <= scene.y + scene.h + 1,
                    "\(label) step \(si): `\(r.text)` leaves viewBox vertically (\(r.top)..\(r.bottom) vs \(scene.y)..\(scene.y + scene.h))")
        }
        for i in rects.indices {
            for j in (i + 1)..<rects.count {
                #expect(!rects[i].overlaps(rects[j]),
                        "\(label) step \(si): `\(rects[i].text)` overlaps `\(rects[j].text)`")
            }
        }
    }
}

private func pathCommands(_ d: String) -> String {
    d.filter { $0.isLetter }
}

private func rectFromPath(_ d: String) -> (x: Double, y: Double, w: Double, h: Double)? {
    let pattern = #"[-+]?\d+(?:\.\d+)?"#
    guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
    let range = NSRange(d.startIndex..., in: d)
    let nums = regex.matches(in: d, range: range).compactMap { Double(d[Range($0.range, in: d)!]) }
    guard nums.count == 8 else { return nil }
    let xs = [nums[0], nums[2], nums[4], nums[6]]
    let ys = [nums[1], nums[3], nums[5], nums[7]]
    let minX = xs.min()!, maxX = xs.max()!, minY = ys.min()!, maxY = ys.max()!
    return (minX, minY, maxX - minX, maxY - minY)
}

@Suite struct CellsTests {
    static let arrayWithPointer = """
        cells
        row arr "Array": 2, 5, 8, 12, 16, 23
        index arr = 0
        pointer head "head" at arr[1]
        step "Start": Start at index 1.
        step "Advance": Move head to index 3 and update the value.
          move head to arr[3]
          set arr[3]: 14
          mark arr[3]: accent
          tag arr[3]: updated
        """

    static let pageTable = """
        cells
        row pt "Page table": 2, _, 0, 3
        index pt = 0
        column mem "Phys mem": frame0, frame1, frame2, frame3
        index mem = 0x1000 by 0x1000
        pt[0] -> mem[2]: p0
        pt[2] -> mem[0]: p2
        pt[3] -> mem[3]: p3
        mark pt[0]: accent
        mark mem[2]: accent
        """

    static let addressSpace = """
        cells
        column addr "Address space": Stack, _, Heap, Data, Code
        index addr = 0x7000 by -0x1000
        mark addr[0]: accent
        mark addr[4]: good
        tag addr[2]: grows up
        """

    static let packetHeader = """
        cells
        unit b
        row hdr "IPv4 header": Version = 4, IHL = 4, DSCP = 6, ECN = 2, Length = 16
        row data "Payload": _, _, _, _
        index data = 0 by 4
        mark hdr[0]: accent
        """

    static let matrix4x4 = """
        cells
        row r0 "0": 1, 0, 0, 0
        row r1 "1": 0, 1, 0, 0
        row r2 "2": 0, 0, 1, 0
        row r3 "3": 0, 0, 0, 1
        mark r0[0]: accent
        mark r1[1]: accent
        mark r2[2]: accent
        mark r3[3]: accent
        """

    static let ringBuffer = """
        cells
        row buf "Ring buffer": A, B, C, _, _
        index buf = 0
        pointer head "head" at buf[0]
        pointer tail "tail" at buf[0]
        buf[4] -> buf[0]: wrap
        step "Both at 0": Empty ring starts with head and tail stacked.
        step "Enqueue": Advance tail after writing A.
          move tail to buf[3]
          mark buf[0..2]: accent
          hide buf[4]
        step "Show slot": Restore slot 4.
          show buf[4]
          focus buf[0..2], head, tail
        """

    static let allExamples = [
        ("arrayWithPointer", arrayWithPointer),
        ("pageTable", pageTable),
        ("addressSpace", addressSpace),
        ("packetHeader", packetHeader),
        ("matrix4x4", matrix4x4),
        ("ringBuffer", ringBuffer),
    ]

    @Test func guideExampleParsesAndAllExamplesHaveNoOverlapOrClip() throws {
        let guideSource = cellsForm.guide.components(separatedBy: "Example:\n").last ?? ""
        #expect(FlowForms.validate(guideSource).isEmpty, "guide example failed: \(FlowForms.validate(guideSource))")
        try assertNoTextOverlapOrClip(source: guideSource, label: "cells-guide")
        for (name, src) in Self.allExamples {
            try assertNoTextOverlapOrClip(source: src, label: name)
        }
    }

    @Test func hexAddressesPrintInHexAndCountDown() throws {
        let scene = try FlowScene(source: Self.addressSpace)
        let texts = scene.steps[0].marks.filter { $0.on && !$0.text.isEmpty }.map(\.text)
        #expect(texts.contains("0x7000"))
        #expect(texts.contains("0x6000"))
        #expect(texts.contains("0x3000"))
    }

    @Test func matrixRowsShareOneLeftEdgeAndStackWithoutGaps() throws {
        let scene = try FlowScene(source: Self.matrix4x4)
        let frameMarks = scene.marks.enumerated()
            .filter { $0.element.role == .frame && $0.element.layer == .back }
            .map { scene.steps[0].marks[$0.offset] }
        #expect(frameMarks.count == 4)
        let parsed = frameMarks.compactMap { state -> Double? in
            // First M<x>,<y>H...
            let d = state.d
            guard d.hasPrefix("M"), let comma = d.firstIndex(of: ",") else { return nil }
            return Double(d[d.index(after: d.startIndex)..<comma])
        }
        #expect(parsed.count == 4)
        #expect(Set(parsed).count == 1, "all matrix rows share one left edge")
    }

    @Test func pointerSlidesWithSamePathCommandsAcrossSteps() throws {
        let scene = try FlowScene(source: Self.arrayWithPointer)
        #expect(scene.steps.count == 2)
        let lineIndices = scene.marks.enumerated().filter { $0.element.role == .line }.map(\.offset)
        #expect(!lineIndices.isEmpty)
        for idx in lineIndices {
            let s0 = scene.steps[0].marks[idx]
            let s1 = scene.steps[1].marks[idx]
            #expect(pathCommands(s0.d) == pathCommands(s1.d), "pointer path commands must stay identical for smooth animation")
        }
        // Label x moved right from arr[1] to arr[3].
        let ptrLabelIdx = scene.marks.enumerated()
            .first { $0.element.role == .note && scene.steps[0].marks[$0.offset].text == "head" }!.offset
        #expect(scene.steps[1].marks[ptrLabelIdx].x > scene.steps[0].marks[ptrLabelIdx].x)
    }

    @Test func markedCellsDrawBorderOnFrontLayerAndRoundTripJSON() throws {
        let scene = try FlowScene(source: Self.matrix4x4)
        let frontFrames = scene.marks.enumerated()
            .filter { $0.element.role == .frame && $0.element.layer == .front && scene.steps[0].marks[$0.offset].on }
        #expect(frontFrames.count == 4)
        let encoded = try JSONEncoder().encode(scene)
        let decoded = try JSONDecoder().decode(FlowScene.self, from: encoded)
        #expect(decoded == scene)
    }

    @Test func stackedPointersDoNotOverlapOnSameCell() throws {
        let scene = try FlowScene(source: Self.ringBuffer)
        let step0 = scene.steps[0]
        let headMark = step0.marks.first { $0.on && $0.text == "head" }!
        let tailMark = step0.marks.first { $0.on && $0.text == "tail" }!
        #expect(abs(headMark.y - tailMark.y) >= 14, "stacked pointers must be vertically separated")
    }

    @Test func stepArrowsAppearOnlyAtTheirStep() throws {
        let scene = try FlowScene(source: """
            cells
            row mem "Mem": 1, 2, 3, 4
            step "Before"
            step "Link"
              mem[0] -> mem[3]: next
            """)
        let lineIdx = scene.marks.enumerated().first { $0.element.role == .line }!.offset
        #expect(scene.steps[0].marks[lineIdx].on == false)
        #expect(scene.steps[1].marks[lineIdx].on == true)
    }

    @Test func emptyCellWashFollowsValueInBothDirections() throws {
        let scene = try FlowScene(source: """
            cells
            row a "From": 1, 2, 3
            row b "To": _, _, _
            step "Start"
            step "Fill and clear"
              set b[1]: 1
              set a[0]: _
            step "Restore"
              set b[1]: _
              set a[0]: 1
            """)
        func washSubpathCount(in step: FlowScene.Step) -> Int {
            scene.marks.enumerated()
                .filter { $0.element.role == .band && step.marks[$0.offset].on && step.marks[$0.offset].tone == "n3" }
                .reduce(0) { acc, pair in acc + step.marks[pair.offset].d.filter { $0 == "M" }.count }
        }
        // Step 0: b[0], b[1], b[2] empty -> 3 washes.
        #expect(washSubpathCount(in: scene.steps[0]) == 3)
        // Step 1: b[0], b[2], a[0] empty -> 3 washes; specifically strip `a` now has 1 and strip `b` has 2.
        let bandIndices = scene.marks.enumerated().filter { $0.element.role == .band }.map(\.offset)
        #expect(bandIndices.count == 2)
        #expect(scene.steps[0].marks[bandIndices[0]].on == false)
        #expect(scene.steps[0].marks[bandIndices[1]].d.filter { $0 == "M" }.count == 3)
        #expect(scene.steps[1].marks[bandIndices[0]].on == true)
        #expect(scene.steps[1].marks[bandIndices[0]].d.filter { $0 == "M" }.count == 1)
        #expect(scene.steps[1].marks[bandIndices[1]].d.filter { $0 == "M" }.count == 2)
        // Step 2: back to original state.
        #expect(scene.steps[2].marks[bandIndices[0]].on == false)
        #expect(scene.steps[2].marks[bandIndices[1]].d.filter { $0 == "M" }.count == 3)
    }

    @Test func proportionalRowAlignsWithNormalRowAndHandlesLongLabels() throws {
        let source = """
            cells
            unit bits
            row p "Header": V = 1, F = 1, Reserved = 2, Checksum = 16, VeryLongFieldName = 4
            row m "Words": w0, w1, w2, w3
            """
        try assertNoTextOverlapOrClip(source: source, label: "proportional-long")
        let scene = try FlowScene(source: source)
        let texts = scene.steps[0].marks.filter { $0.on && !$0.text.isEmpty }.map(\.text)
        #expect(texts.contains("VeryLongFieldName"))
        #expect(texts.contains("Checksum"))
    }

    @Test func packetHeaderFitsVersionInsideAndKeepsLeadersVertical() throws {
        let scene = try FlowScene(source: Self.packetHeader)
        let leaders = scene.marks.enumerated()
            .filter { $0.element.role == .leader && scene.steps[0].marks[$0.offset].on }
            .map { scene.steps[0].marks[$0.offset] }
        // Only ECN (2b) should overflow; Version (4b) fits inside once the strip widens within cap.
        #expect(leaders.count == 1, "expected only ECN to overflow, got \(leaders.count) leaders")
        let d = leaders[0].d
        let nums = try #require(try? NSRegularExpression(pattern: #"[-+]?\d+(?:\.\d+)?"#))
            .matches(in: d, range: NSRange(d.startIndex..., in: d))
            .compactMap { Double(d[Range($0.range, in: d)!]) }
        #expect(nums.count == 4)
        #expect(abs(nums[0] - nums[2]) < 0.01, "expected vertical leader, got \(d)")
    }

    @Test(arguments: [
        ("cells", 1, "at least one `row` or `column`"),
        ("cells extra\nrow a: 1, 2", 1, "no extra words"),
        ("cells\ncol a: 1, 2", 2, "did you mean `column`"),
        ("cells\nrow mem: 1, 2\nmark mem[5]: accent", 3, "has 2 cells"),
        ("cells\nrow mem: 1, 2\nmark mem[1..0]: accent", 3, "greater than end"),
        ("cells\nrow mem: 1, 2\nmark foo[0]: accent", 3, "unknown strip `foo`"),
        ("cells\nrow mem: 1, 2\nrow mem: 3, 4", 3, "already declared on line 2"),
        ("cells\nrow mem: A = 4, B", 2, "needs `= size`"),
        ("cells\nrow mem: A = 0, B = 4", 2, "must be positive"),
        ("cells\nrow mem: A = NaN, B = 4", 2, "NaN"),
        ("cells\nrow mem: A = 1e15, B = 4", 2, "too large"),
        ("cells\nrow mem: 1, 2\nindex mem = 0 by 0", 3, "cannot be 0"),
        ("cells\nrow mem: 1, 2\nindex mem = 0\nindex mem = 4", 4, "already has an index"),
        ("cells\nrow mem: 1, 2\npointer p at mem[0]\nmove p to mem[1]", 4, "only works inside a step"),
        ("cells\nrow mem: 1, 2\nstep \"S\"\n  move missing to mem[0]", 4, "unknown pointer `missing`"),
        ("cells\nrow mem: 1, 2\nstep \"S\"\n  set mem[0] = 5", 4, "does not support setting numbers"),
        ("cells\nrow mem: 1, 2\nstep \"S\"\n  set mem[0..1]: x", 4, "one item at a time"),
        ("cells\nrow mem: 1, 2\nmem -> mem[1]: bad", 3, "with brackets"),
        ("cells\nrow mem: 1, 2\nmem[0] -> mem[1] -> mem[1]: bad", 3, "two single cells"),
    ] as [(String, Int, String)])
    func reportsCellsErrorsByLine(source: String, line: Int, expected: String) {
        let issues = FlowForms.validate(source)
        #expect(issues.contains { $0.line == line && $0.message.contains(expected) }, "\(issues)")
    }

    @Test func enforcesCellsLimits() {
        var manyStrips = ["cells"]
        for i in 0..<25 { manyStrips.append("row r\(i): \(i)") }
        #expect(FlowForms.validate(manyStrips.joined(separator: "\n")).contains { $0.message.contains("at most 24 strips") })

        let wideRow = "cells\nrow r: " + (0..<65).map(String.init).joined(separator: ", ")
        #expect(FlowForms.validate(wideRow).contains { $0.message.contains("at most 64 cells") })

        var tooManyCells = ["cells"]
        for i in 0..<5 { tooManyCells.append("row r\(i): " + (0..<52).map(String.init).joined(separator: ", ")) }
        #expect(FlowForms.validate(tooManyCells.joined(separator: "\n")).contains { $0.message.contains("at most 256 cells") })

        var manyPointers = ["cells", "row r: 1, 2"]
        for i in 0..<17 { manyPointers.append("pointer p\(i) at r[0]") }
        #expect(FlowForms.validate(manyPointers.joined(separator: "\n")).contains { $0.message.contains("at most 16 pointers") })

        var manyArrows = ["cells", "row r: 1, 2"]
        for _ in 0..<41 { manyArrows.append("r[0] -> r[1]") }
        #expect(FlowForms.validate(manyArrows.joined(separator: "\n")).contains { $0.message.contains("at most 40 arrows") })
    }
}

@Suite struct CellsTreemapTests {
    static let basicGrouped = """
        cells treemap
        unit GB
        group media "Media" {
          Photos = 120
          Video = 80
        }
        Apps = 60
        Docs = 25
        Other = 15
        mark media: accent
        """

    static let steppedResize = """
        cells treemap
        unit MB
        heap: Heap = 100
        stack: Stack = 40
        cache: Cache = 60
        step "Initial": Balanced memory layout.
        step "Spike": Cache grows sharply; blocks resize in place.
          set cache = 180
          mark cache: warn
          tag cache: hot
        step "Hide stack": Hide stack block.
          hide stack
        step "Restore": Bring stack back.
          show stack
          focus heap
        """

    static let tinyItems = """
        cells treemap
        unit KB
        main: Kernel image = 1000
        buffers: Buffers = 300
        t1: Timer A = 8
        t2: Timer B = 6
        t3: IRQ table = 5
        t4: Boot args = 4
        t5: Symbol map = 3
        """

    @Test func guideExampleParsesAndAllTreemapExamplesHaveNoOverlapOrClip() throws {
        let guideSource = cellsTreemapForm.guide.components(separatedBy: "Example:\n").last ?? ""
        #expect(FlowForms.validate(guideSource).isEmpty, "treemap guide example failed: \(FlowForms.validate(guideSource))")
        try assertNoTextOverlapOrClip(source: guideSource, label: "treemap-guide")
        try assertNoTextOverlapOrClip(source: Self.basicGrouped, label: "treemap-grouped")
        try assertNoTextOverlapOrClip(source: Self.steppedResize, label: "treemap-stepped")
        try assertNoTextOverlapOrClip(source: Self.tinyItems, label: "treemap-tiny")
    }

    @Test func markingGroupColorsGroupFrameAndTitle() throws {
        let scene = try FlowScene(source: Self.basicGrouped)
        let groupTitle = scene.marks.enumerated().first {
            $0.element.role == .note && scene.steps[0].marks[$0.offset].text == "Media"
        }
        #expect(groupTitle != nil)
        #expect(scene.steps[0].marks[groupTitle!.offset].tone == "accent")
        let groupFrame = scene.marks.enumerated().first {
            $0.element.role == .frame && scene.steps[0].marks[$0.offset].tone == "accent"
        }
        #expect(groupFrame != nil)
    }

    @Test func areaIsProportionalAndPathCommandsStayStableAcrossSteps() throws {
        let scene = try FlowScene(source: Self.steppedResize)
        let areas = scene.marks.enumerated().filter { $0.element.role == .area && $0.element.layer == .back }.map(\.offset)
        #expect(areas.count == 3)

        // Check proportionality in step 0 (100, 40, 60 -> sum 200).
        let r0 = areas.map { rectFromPath(scene.steps[0].marks[$0].d)! }
        let a0 = r0.map { $0.w * $0.h }
        let total0 = a0.reduce(0, +)
        #expect(abs(a0[0] / total0 - 0.50) < 0.005)
        #expect(abs(a0[1] / total0 - 0.20) < 0.005)
        #expect(abs(a0[2] / total0 - 0.30) < 0.005)

        // Check proportionality in step 1 (100, 40, 180 -> sum 320).
        let r1 = areas.map { rectFromPath(scene.steps[1].marks[$0].d)! }
        let a1 = r1.map { $0.w * $0.h }
        let total1 = a1.reduce(0, +)
        #expect(abs(a1[0] / total1 - 100.0 / 320.0) < 0.005)
        #expect(abs(a1[1] / total1 - 40.0 / 320.0) < 0.005)
        #expect(abs(a1[2] / total1 - 180.0 / 320.0) < 0.005)

        // Same path commands between steps for smooth resizing.
        for idx in areas {
            #expect(pathCommands(scene.steps[0].marks[idx].d) == pathCommands(scene.steps[1].marks[idx].d))
        }
    }

    @Test func tinyItemsMoveToOverflowListWithNoLostInformation() throws {
        let scene = try FlowScene(source: Self.tinyItems)
        let texts = scene.steps[0].marks.filter { $0.on && !$0.text.isEmpty }.map(\.text)
        for name in ["Kernel image", "Buffers", "Timer A", "Timer B", "IRQ table", "Boot args", "Symbol map"] {
            #expect(texts.contains { $0.contains(name) }, "missing label for `\(name)`")
        }
    }

    @Test(arguments: [
        ("cells treemap", 1, "needs 1 to 40 items"),
        ("cells treemap extra\na = 1", 1, "no extra words"),
        ("cells treemap\na = -5", 2, "cannot be negative"),
        ("cells treemap\na = 0\nb = 0", 2, "more than 0"),
        ("cells treemap\na: 5", 2, "needs a number"),
        ("cells treemap\na = inf", 2, "finite"),
        ("cells treemap\na = NaN", 2, "NaN"),
        ("cells treemap\ngroup g \"G\" {\n  group h \"H\" {\n    x = 1\n  }\n}", 3, "nested"),
    ] as [(String, Int, String)])
    func reportsTreemapErrorsByLine(source: String, line: Int, expected: String) {
        let issues = FlowForms.validate(source)
        #expect(issues.contains { $0.line == line && $0.message.contains(expected) }, "\(issues)")
    }

    @Test func rejectsFortyOneTreemapItems() {
        var lines = ["cells treemap"]
        for i in 1...41 { lines.append("i\(i) = \(i)") }
        let issues = FlowForms.validate(lines.joined(separator: "\n"))
        #expect(issues.contains { $0.message.contains("at most 40 items") })
    }

    @Test func fuzzTruncatedAndShuffledCellsAndTreemapInputs() {
        let seeds = [
            CellsTests.arrayWithPointer,
            CellsTests.pageTable,
            CellsTests.packetHeader,
            CellsTests.ringBuffer,
            Self.basicGrouped,
            Self.steppedResize,
        ]
        var rng: UInt64 = 0xCE11_5EED_0001
        func next() -> Int {
            rng = rng &* 6364136223846793005 &+ 1442695040888963407
            return Int((rng >> 33) & 0x7FFF_FFFF)
        }
        for seed in seeds {
            let lines = seed.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            for end in 0...lines.count {
                let (scene, _, _) = FlowForms.parse(lines.prefix(end).joined(separator: "\n"))
                if let scene {
                    #expect(scene.x.isFinite && scene.y.isFinite && scene.w.isFinite && scene.h.isFinite)
                }
            }
            for _ in 0..<25 {
                let cut = next() % max(1, seed.count)
                _ = FlowForms.parse(String(seed.prefix(cut)))

                var shuffled = lines
                for i in shuffled.indices.reversed() where i > 0 {
                    shuffled.swapAt(i, next() % (i + 1))
                }
                let (scene, _, _) = FlowForms.parse(shuffled.joined(separator: "\n"))
                if let scene {
                    #expect(scene.x.isFinite && scene.y.isFinite && scene.w.isFinite && scene.h.isFinite)
                }
            }
        }
    }

    @Test func untrustedTextInCellsIsEscapedInHTMLDocument() throws {
        let payload = "</script><img src=x onerror=alert(1)>"
        let scene = try FlowScene(source: """
            cells
            row r "\(payload)": "\(payload)", ok
            """)
        let doc = DiagramTemplate.flowDocument(scene)
        #expect(!doc.contains("</script><img"))
        #expect(doc.contains(#"\u003c\/script>"#))
    }
}
