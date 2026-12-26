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
    for (idx, edge) in scene.edges.enumerated() {
        let st = step.edges[idx]
        guard st.on, !st.label.isEmpty else { continue }
        let w = FlowText.width(st.label, size: 12, medium: false)
        let h = 12 * 0.9
        let lx: Double
        switch edge.anchor {
        case "middle": lx = edge.lx - w / 2
        case "end": lx = edge.lx - w
        default: lx = edge.lx
        }
        rects.append(TextRect(text: st.label, x: lx, y: edge.ly, w: w, h: h))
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

private struct GeoSeg {
    let x1, y1, x2, y2: Double
    var isHorizontal: Bool { abs(y1 - y2) < 0.25 && abs(x1 - x2) > 0.25 }
    var isVertical: Bool { abs(x1 - x2) < 0.25 && abs(y1 - y2) > 0.25 }
    var minX: Double { min(x1, x2) }
    var maxX: Double { max(x1, x2) }
    var minY: Double { min(y1, y2) }
    var maxY: Double { max(y1, y2) }
}

private struct ArrowGeo {
    let segments: [GeoSeg]
    let start: (x: Double, y: Double)
    let tip: (x: Double, y: Double)
    let headPts: [(x: Double, y: Double)]
    let label: String
    let labelRect: TextRect?
}

private func parseNumbers(in s: String) -> [Double] {
    var out: [Double] = []
    var i = s.startIndex
    while i < s.endIndex {
        let c = s[i]
        if c == "-" || c == "+" || c.isNumber {
            let start = i
            i = s.index(after: i)
            while i < s.endIndex && (s[i].isNumber || s[i] == ".") { i = s.index(after: i) }
            if let v = Double(s[start..<i]) { out.append(v) }
        } else {
            i = s.index(after: i)
        }
    }
    return out
}

private func parsePathSegments(_ d: String) -> ([GeoSeg], (x: Double, y: Double)?, (x: Double, y: Double)?) {
    // Rebuild unrounded corner points from M, L, H, V, and Q control points so collinear overlaps
    // near rounded corners (like colcol.flow) are caught too.
    var corners: [(Double, Double)] = []
    var cur: (Double, Double)?
    var i = d.startIndex
    while i < d.endIndex {
        while i < d.endIndex && (d[i] == " " || d[i] == ",") { i = d.index(after: i) }
        guard i < d.endIndex, d[i].isLetter else { break }
        let cmd = d[i]
        i = d.index(after: i)
        let argStart = i
        while i < d.endIndex && !d[i].isLetter { i = d.index(after: i) }
        let nums = parseNumbers(in: String(d[argStart..<i]))
        switch cmd {
        case "M":
            if nums.count >= 2 {
                let p = (nums[0], nums[1])
                corners.append(p); cur = p
            }
        case "L":
            if nums.count >= 2 {
                let p = (nums[0], nums[1])
                corners.append(p); cur = p
            }
        case "H":
            if let x = nums.first, let c = cur {
                let p = (x, c.1)
                corners.append(p); cur = p
            }
        case "V":
            if let y = nums.first, let c = cur {
                let p = (c.0, y)
                corners.append(p); cur = p
            }
        case "Q":
            if nums.count >= 4 {
                corners.append((nums[0], nums[1]))
                let p = (nums[2], nums[3])
                corners.append(p); cur = p
            }
        default: break
        }
    }
    // Collapse collinear intermediate points (from rounded corner entry/exit stubs).
    var simplified: [(Double, Double)] = []
    for p in corners {
        if let last = simplified.last, hypot(p.0 - last.0, p.1 - last.1) < 0.05 { continue }
        if simplified.count >= 2 {
            let prev = simplified[simplified.count - 2]
            let last = simplified[simplified.count - 1]
            let sameY = abs(prev.1 - last.1) < 0.25 && abs(last.1 - p.1) < 0.25
            let sameX = abs(prev.0 - last.0) < 0.25 && abs(last.0 - p.0) < 0.25
            if sameX || sameY {
                simplified[simplified.count - 1] = p
                continue
            }
        }
        simplified.append(p)
    }
    var segs: [GeoSeg] = []
    for idx in 0..<max(0, simplified.count - 1) {
        let a = simplified[idx], b = simplified[idx + 1]
        if hypot(b.0 - a.0, b.1 - a.1) > 0.25 {
            segs.append(GeoSeg(x1: a.0, y1: a.1, x2: b.0, y2: b.1))
        }
    }
    return (segs, simplified.first, simplified.last)
}

private func extractArrows(in scene: FlowScene, step: FlowScene.Step) -> [ArrowGeo] {
    var out: [ArrowGeo] = []
    if !scene.edges.isEmpty {
        for (i, edge) in scene.edges.enumerated() {
            let st = step.edges[i]
            guard st.on else { continue }
            let (segs, first, last) = parsePathSegments(edge.lineHi)
            let hNums = parseNumbers(in: edge.headHi)
            let headPts: [(Double, Double)] = stride(from: 0, to: hNums.count - 1, by: 2).map { (hNums[$0], hNums[$0 + 1]) }
            let tip = headPts.first ?? last ?? (0, 0)
            let lblRect: TextRect? = st.label.isEmpty ? nil : {
                let w = FlowText.width(st.label, size: 12, medium: false)
                let h = 12 * 0.9
                let lx: Double = edge.anchor == "middle" ? edge.lx - w / 2 : (edge.anchor == "end" ? edge.lx - w : edge.lx)
                return TextRect(text: st.label, x: lx, y: edge.ly, w: w, h: h)
            }()
            out.append(ArrowGeo(segments: segs, start: first ?? (0, 0), tip: tip, headPts: headPts, label: st.label, labelRect: lblRect))
        }
        return out
    }
    // Fallback for old mark-based arrows so this test can verify the old code fails.
    let headIndices = scene.marks.enumerated().filter { $0.element.role == .dot }.map(\.offset)
    for hIdx in headIndices {
        guard step.marks[hIdx].on else { continue }
        let lineIdx = hIdx - 1
        guard lineIdx >= 0 else { continue }
        let (segs, first, last) = parsePathSegments(step.marks[lineIdx].d)
        let hNums = parseNumbers(in: step.marks[hIdx].d)
        let headPts: [(Double, Double)] = stride(from: 0, to: hNums.count - 1, by: 2).map { (hNums[$0], hNums[$0 + 1]) }
        let tip = headPts.first ?? last ?? (0, 0)
        var lbl = ""
        var lblRect: TextRect?
        if hIdx + 1 < scene.marks.count && scene.marks[hIdx + 1].role == .note {
            let ls = step.marks[hIdx + 1]
            if ls.on && !ls.text.isEmpty {
                lbl = ls.text
                let w = FlowText.width(ls.text, size: 12, medium: false)
                let h = 12 * 0.9
                let anchor = scene.marks[hIdx + 1].anchor
                let lx: Double = anchor == "middle" ? ls.x - w / 2 : (anchor == "end" ? ls.x - w : ls.x)
                lblRect = TextRect(text: ls.text, x: lx, y: ls.y, w: w, h: h)
            }
        }
        out.append(ArrowGeo(segments: segs, start: first ?? (0, 0), tip: tip, headPts: headPts, label: lbl, labelRect: lblRect))
    }
    return out
}

private func segPointDist(_ s: GeoSeg, _ px: Double, _ py: Double) -> Double {
    let dx = s.x2 - s.x1, dy = s.y2 - s.y1
    let lenSq = dx * dx + dy * dy
    if lenSq < 1e-9 { return hypot(px - s.x1, py - s.y1) }
    let t = max(0, min(1, ((px - s.x1) * dx + (py - s.y1) * dy) / lenSq))
    return hypot(px - (s.x1 + t * dx), py - (s.y1 + t * dy))
}

private func rectSegDist(_ r: TextRect, _ s: GeoSeg) -> Double {
    if segIntersectsRect(s, r) { return 0 }
    let corners = [(r.left, r.top), (r.right, r.top), (r.right, r.bottom), (r.left, r.bottom)]
    var best = corners.map { segPointDist(s, $0.0, $0.1) }.min() ?? .infinity
    for (px, py) in [(s.x1, s.y1), (s.x2, s.y2)] {
        let cx = max(r.left, min(r.right, px))
        let cy = max(r.top, min(r.bottom, py))
        best = min(best, hypot(px - cx, py - cy))
    }
    return best
}

private func segIntersectsRect(_ s: GeoSeg, _ r: TextRect, pad: Double = 0) -> Bool {
    let lx = r.left - pad, rx = r.right + pad, ty = r.top - pad, by = r.bottom + pad
    if s.isHorizontal {
        return s.y1 >= ty && s.y1 <= by && s.maxX >= lx && s.minX <= rx
    } else if s.isVertical {
        return s.x1 >= lx && s.x1 <= rx && s.maxY >= ty && s.minY <= by
    }
    // Check 20 samples along non-axis-aligned segment.
    for k in 0...10 {
        let t = Double(k) / 10.0
        let px = s.x1 + t * (s.x2 - s.x1)
        let py = s.y1 + t * (s.y2 - s.y1)
        if px >= lx && px <= rx && py >= ty && py <= by { return true }
    }
    return false
}

private func segIntersectsTri(_ s: GeoSeg, _ pts: [(x: Double, y: Double)], pad: Double = 0.5) -> Bool {
    guard pts.count >= 3 else { return false }
    let minX = pts.map(\.x).min()! - pad
    let maxX = pts.map(\.x).max()! + pad
    let minY = pts.map(\.y).min()! - pad
    let maxY = pts.map(\.y).max()! + pad
    let r = TextRect(text: "", x: minX, y: (minY + maxY) / 2, w: maxX - minX, h: maxY - minY)
    return segIntersectsRect(s, r)
}

/// Half of the `.elabel` halo (5 px stroke, painted behind the text).
private let arrowLabelHalo = 2.5

private func checkArrowGeometry(source: String, label: String) throws -> [String] {
    let scene = try FlowScene(source: source)
    var errs: [String] = []
    for (si, step) in scene.steps.enumerated() {
        let arrows = extractArrows(in: scene, step: step)
        // 1. Distinct ports (start and tip).
        var endpoints: [(Double, Double, String)] = []
        for (ai, a) in arrows.enumerated() {
            endpoints.append((a.start.x, a.start.y, "arrow \(ai) start"))
            endpoints.append((a.tip.x, a.tip.y, "arrow \(ai) tip"))
        }
        for i in endpoints.indices {
            for j in (i + 1)..<endpoints.count {
                if hypot(endpoints[i].0 - endpoints[j].0, endpoints[i].1 - endpoints[j].1) < 1.0 {
                    errs.append("\(label) s\(si): shared port between \(endpoints[i].2) and \(endpoints[j].2) at (\(endpoints[i].0), \(endpoints[i].1))")
                }
            }
        }
        // 2. No shared collinear stretches; all crossings right-angle; no segment hits another arrowhead.
        for i in arrows.indices {
            for j in (i + 1)..<arrows.count {
                for sa in arrows[i].segments {
                    for sb in arrows[j].segments {
                        if !((sa.isHorizontal && sb.isVertical) || (sa.isVertical && sb.isHorizontal) || (sa.isHorizontal && sb.isHorizontal) || (sa.isVertical && sb.isVertical)) {
                            errs.append("\(label) s\(si): non-orthogonal arrow segment between \(i) and \(j)")
                        }
                        if sa.isHorizontal && sb.isHorizontal && abs(sa.y1 - sb.y1) < 0.5 {
                            let overlap = min(sa.maxX, sb.maxX) - max(sa.minX, sb.minX)
                            if overlap > 0.5 {
                                errs.append("\(label) s\(si): arrows \(i) and \(j) share horizontal stretch y=\(sa.y1) len=\(overlap)")
                            }
                        }
                        if sa.isVertical && sb.isVertical && abs(sa.x1 - sb.x1) < 0.5 {
                            let overlap = min(sa.maxY, sb.maxY) - max(sa.minY, sb.minY)
                            if overlap > 0.5 {
                                errs.append("\(label) s\(si): arrows \(i) and \(j) share vertical stretch x=\(sa.x1) len=\(overlap)")
                            }
                        }
                    }
                }
            }
            for j in arrows.indices where j != i {
                for sa in arrows[i].segments {
                    if segIntersectsTri(sa, arrows[j].headPts) {
                        errs.append("\(label) s\(si): arrow \(i) line touches arrow \(j) arrowhead")
                    }
                }
            }
        }
        // 3. Arrowhead dimensions match FlowMetrics.
        for (ai, a) in arrows.enumerated() where a.headPts.count == 3 {
            let tip = a.headPts[0], b1 = a.headPts[1], b2 = a.headPts[2]
            let midBx = (b1.x + b2.x) / 2, midBy = (b1.y + b2.y) / 2
            let len = hypot(tip.x - midBx, tip.y - midBy)
            let half = hypot(b1.x - b2.x, b1.y - b2.y) / 2
            if abs(len - FlowMetrics.headLength) > 0.3 || abs(half - FlowMetrics.headHalf) > 0.3 {
                errs.append("\(label) s\(si): arrow \(ai) head size \(String(format: "%.2f", len))x\(String(format: "%.2f", half)) != \(FlowMetrics.headLength)x\(FlowMetrics.headHalf)")
            }
        }
        // 5. No S-shaped jog shorter than 8 pt: a short step between two parallel legs reads as a kink.
        for (ai, a) in arrows.enumerated() where a.segments.count >= 3 {
            let segs = a.segments
            for k in 1..<(segs.count - 1) {
                let s = segs[k], before = segs[k - 1], after = segs[k + 1]
                let len = hypot(s.x2 - s.x1, s.y2 - s.y1)
                let parallel = (before.isVertical && after.isVertical) || (before.isHorizontal && after.isHorizontal)
                if parallel && len < 8 {
                    errs.append("\(label) s\(si): arrow \(ai) `\(a.label)` has a \(String(format: "%.1f", len)) pt jog")
                }
            }
        }
        // 4. Arrow labels, with their halo, touch no line and are nearer to their own arrow than any other.
        for (ai, a) in arrows.enumerated() {
            guard let rect = a.labelRect else { continue }
            var ownDist = Double.infinity
            for s in a.segments {
                if segIntersectsRect(s, rect, pad: arrowLabelHalo + 0.5) {
                    errs.append("\(label) s\(si): label `\(a.label)` on arrow \(ai) touches its own line")
                }
                ownDist = min(ownDist, rectSegDist(rect, s))
            }
            for (aj, other) in arrows.enumerated() where aj != ai {
                var otherDist = Double.infinity
                for s in other.segments {
                    if segIntersectsRect(s, rect, pad: arrowLabelHalo + 0.5) {
                        errs.append("\(label) s\(si): label `\(a.label)` on arrow \(ai) touches arrow \(aj) line")
                    }
                    otherDist = min(otherDist, rectSegDist(rect, s))
                }
                if otherDist + 0.01 < ownDist {
                    errs.append("\(label) s\(si): label `\(a.label)` on arrow \(ai) is closer to arrow \(aj) (\(String(format: "%.1f", otherDist)) < \(String(format: "%.1f", ownDist)))")
                }
            }
        }
    }
    return errs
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
        #expect(scene.edges.count == 1)
        #expect(scene.steps[0].edges[0].on == false)
        #expect(scene.steps[1].edges[0].on == true)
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
        ("cells extra\nrow a: 1, 2", 1, "unknown form `cells extra`"),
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

    @Test func arrowsNeverShareLinesOrTouchHeadsAndLabelsStayClear() throws {
        let cases: [(String, String)] = [
            ("probe-colcol", """
                cells
                column virt "Virtual": Page 0, Page 1, Page 2, Page 3
                column phys "Physical": Frame 0, Frame 1, Frame 2, Frame 3, Frame 4
                virt[0] -> phys[3]
                virt[1] -> phys[0]
                virt[3] -> phys[4]
                mark phys[3]: accent
                """),
            ("probe-linked", """
                cells
                row heap "Heap": A, B, C, D, E, F
                index heap = 0
                heap[0] -> heap[3]: next
                heap[3] -> heap[1]: next
                heap[1] -> heap[5]
                mark heap[0], heap[3], heap[1], heap[5]: accent
                """),
            ("probe-rowrow", """
                cells
                row dir "Page directory": 0, 1, 2, 3
                row tab "Page table": 0x10, 0x11, _, 0x13, 0x14
                row mem "Memory": a, b, c, d, e, f
                dir[1] -> tab[0]: base
                tab[3] -> mem[4]: frame
                """),
            ("two-level-page-table", """
                cells
                row pd "Page dir": p0, p1, p2, p3
                row pt "Page table": t0, t1, _, t3, t4
                row mem "Frames": f0, f1, f2, f3, f4, f5
                index mem = 0x1000 by 0x1000
                pd[0] -> pt[1]: dir0
                pd[2] -> pt[3]: dir2
                pt[1] -> mem[4]: pfn4
                pt[3] -> mem[2]: pfn2
                pd[1] -> mem[0]: huge
                """),
            ("col-to-col-many", """
                cells
                column v "Virtual": V0, V1, V2, V3, V4, V5
                column p "Physical": F0, F1, F2, F3, F4, F5
                v[0] -> p[3]: m0
                v[1] -> p[0]: m1
                v[2] -> p[5]: m2
                v[3] -> p[2]: m3
                v[4] -> p[4]: m4
                v[5] -> p[1]: m5
                """),
            ("col-to-col-nonadj", """
                cells
                column a "A": a0, a1, a2
                column b "B": b0, b1, b2
                column c "C": c0, c1, c2
                a[0] -> c[2]: far
                a[1] -> b[0]: mid
                b[2] -> c[0]: hop
                c[1] -> a[2]: back
                """),
            ("row-to-col-and-col-to-row", """
                cells
                row r "Row": r0, r1, r2, r3
                column c "Col": c0, c1, c2, c3
                r[0] -> c[2]: down
                r[2] -> c[0]: up
                c[1] -> r[3]: ret
                c[3] -> r[1]: ret2
                """),
            ("same-strip-col", """
                cells
                column st "List": N0, N1, N2, N3, N4
                st[0] -> st[3]: next
                st[3] -> st[1]: next
                st[1] -> st[4]: next
                """),
            ("multi-arrows-per-cell", """
                cells
                row a "Src": x, y, z, w
                row b "Dst": p, q, r, s
                a[1] -> b[0]: e0
                a[1] -> b[1]: e1
                a[1] -> b[2]: e2
                a[1] -> b[3]: e3
                b[1] -> a[1]: back
                a[0] -> a[0]: self
                """),
            ("page-table-existing", Self.pageTable),
            ("ring-buffer-existing", Self.ringBuffer),
        ]
        var allErrs: [String] = []
        for (name, src) in cases {
            try assertNoTextOverlapOrClip(source: src, label: name)
            allErrs.append(contentsOf: try checkArrowGeometry(source: src, label: name))
        }
        // Generated stress cases across all strip topologies, multiple arrows per cell, and indices.
        var rng: UInt64 = 0xA220_5EED_0042
        func next(_ upper: Int) -> Int {
            rng = rng &* 6364136223846793005 &+ 1442695040888963407
            return Int((rng >> 33) % UInt64(max(1, upper)))
        }
        for g in 0..<24 {
            let numRows = g % 3 == 0 ? 3 : (g % 2 == 0 ? 2 : 1)
            let numCols = g % 3 == 1 ? 3 : (g % 2 == 1 ? 2 : 0)
            var lines = ["cells"]
            var refs: [String] = []
            for r in 0..<numRows {
                let n = 3 + next(4)
                let cells = (0..<n).map { "r\(r)_\($0)" }.joined(separator: ", ")
                lines.append("row r\(r) \"R\(r)\": \(cells)")
                if next(2) == 0 { lines.append("index r\(r) = 0") }
                for c in 0..<n { refs.append("r\(r)[\(c)]") }
            }
            for k in 0..<numCols {
                let n = 3 + next(4)
                let cells = (0..<n).map { "c\(k)_\($0)" }.joined(separator: ", ")
                lines.append("column c\(k) \"C\(k)\": \(cells)")
                if next(2) == 0 { lines.append("index c\(k) = 0") }
                for i in 0..<n { refs.append("c\(k)[\(i)]") }
            }
            let numArrows = 3 + next(6)
            for a in 0..<numArrows {
                let from = refs[next(refs.count)]
                let to = refs[next(refs.count)]
                let lbl = next(2) == 0 ? ": e\(a)" : ""
                lines.append("\(from) -> \(to)\(lbl)")
            }
            let src = lines.joined(separator: "\n")
            allErrs.append(contentsOf: try checkArrowGeometry(source: src, label: "gen-\(g)"))
        }
        #expect(allErrs.isEmpty, "Arrow geometry violations:\n\(allErrs.joined(separator: "\n"))")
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
        try assertNoTextOverlapOrClip(source: Self.manyTinyItems, label: "treemap-many-tiny")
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

    static let manyTinyItems = """
        cells treemap
        unit KB
        main: Kernel image = 900
        t1: Timer A = 9
        t2: Timer B = 8
        t3: IRQ table = 7
        t4: Boot args = 6
        t5: Symbol map = 5
        t6: Ring 1 = 4
        t7: Ring 2 = 4
        t8: Pool A = 3
        t9: Pool B = 3
        t10: Lock 1 = 2
        t11: Lock 2 = 2
        t12: Lock 3 = 2
        step "Shrink": set t1 = 1
        """

    @Test func unnamedTinyBlocksCarryTheirNumberAndTheListRepeatsIt() throws {
        let scene = try FlowScene(source: Self.manyTinyItems)
        // The number is the item's place in the source, so it stays the same in every step.
        let expected = ["Timer A": "2", "Timer B": "3", "IRQ table": "4", "Boot args": "5", "Symbol map": "6",
                        "Ring 1": "7", "Ring 2": "8", "Pool A": "9", "Pool B": "10", "Lock 1": "11", "Lock 2": "12", "Lock 3": "13"]
        let blockIdx = scene.marks.indices.filter { scene.marks[$0].role == .area && scene.marks[$0].layer == .back }
        for (si, step) in scene.steps.enumerated() {
            let blockNumbers = step.marks.filter { $0.on && !$0.text.isEmpty && $0.text.allSatisfy(\.isNumber) }
            for m in blockNumbers {
                // Either inside its block, or just to the right of it at the block's height.
                let placed = blockIdx.contains { idx in
                    guard step.marks[idx].on, let r = rectFromPath(step.marks[idx].d) else { return false }
                    let inside = m.x >= r.x && m.x <= r.x + r.w && m.y >= r.y && m.y <= r.y + r.h
                    let beside = abs(m.x - (r.x + r.w + 4)) < 0.5 && m.y >= r.y - 7 && m.y <= r.y + r.h + 7
                    return inside || beside
                }
                #expect(placed, "step \(si): number \(m.text) is not in or beside a visible block")
            }
            #expect(blockNumbers.count == 12, "step \(si): expected 12 numbered blocks, got \(blockNumbers.count)")
            let listed = step.marks.filter { $0.on && ($0.text.first?.isNumber ?? false) && $0.text.contains("  ") }
            for entry in listed {
                let number = String(entry.text.prefix { $0.isNumber })
                let name = expected.keys.first { entry.text.contains($0) }
                #expect(name.map { expected[$0] } == number, "step \(si): list entry `\(entry.text)` has the wrong number")
            }
            #expect(Set(blockNumbers.map(\.text)) == Set(listed.map { String($0.text.prefix { $0.isNumber }) }),
                    "step \(si): block numbers and list numbers differ")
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
