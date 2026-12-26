import Foundation
import Testing
@testable import FlotionCore

private enum LanesTestGeo {
    struct Seg {
        var a: FlowPoint
        var b: FlowPoint
    }

    static func parseSegments(_ d: String) -> [Seg] {
        var segs: [Seg] = []
        var cur = FlowPoint(x: 0, y: 0)
        var start = cur
        let pattern = /[MLHVQAZ]|-?(?:\d+\.?\d*|\.\d+)/
        let tokens = d.matches(of: pattern).map { String($0.0) }
        var i = 0
        var cmd = ""
        func num() -> Double? {
            guard i < tokens.count, let v = Double(tokens[i]) else { return nil }
            i += 1
            return v
        }
        while i < tokens.count {
            let t = tokens[i]
            if t.count == 1, let c = t.first, c.isLetter {
                cmd = t
                i += 1
                if cmd == "Z" {
                    if cur != start { segs.append(Seg(a: cur, b: start)) }
                    cur = start
                }
                continue
            }
            switch cmd {
            case "M":
                guard let x = num(), let y = num() else { return segs }
                cur = FlowPoint(x: x, y: y)
                start = cur
                cmd = "L"
            case "L":
                guard let x = num(), let y = num() else { return segs }
                let nxt = FlowPoint(x: x, y: y)
                segs.append(Seg(a: cur, b: nxt))
                cur = nxt
            case "H":
                guard let x = num() else { return segs }
                let nxt = FlowPoint(x: x, y: cur.y)
                segs.append(Seg(a: cur, b: nxt))
                cur = nxt
            case "V":
                guard let y = num() else { return segs }
                let nxt = FlowPoint(x: cur.x, y: y)
                segs.append(Seg(a: cur, b: nxt))
                cur = nxt
            case "A":
                guard let _ = num(), let _ = num(), let _ = num(), let _ = num(), let _ = num(),
                      let x = num(), let y = num() else { return segs }
                let nxt = FlowPoint(x: x, y: y)
                segs.append(Seg(a: cur, b: nxt))
                cur = nxt
            case "Q":
                guard let cx = num(), let cy = num(), let x = num(), let y = num() else { return segs }
                let p0 = cur, p1 = FlowPoint(x: cx, y: cy), p2 = FlowPoint(x: x, y: y)
                var prev = p0
                for s in 1...6 {
                    let u = Double(s) / 6.0
                    let inv = 1 - u
                    let pt = FlowPoint(
                        x: inv * inv * p0.x + 2 * inv * u * p1.x + u * u * p2.x,
                        y: inv * inv * p0.y + 2 * inv * u * p1.y + u * u * p2.y
                    )
                    segs.append(Seg(a: prev, b: pt))
                    prev = pt
                }
                cur = p2
            default:
                i += 1
            }
        }
        return segs
    }

    static func boxForMark(_ mark: FlowScene.Mark, _ state: FlowScene.MarkState) -> LanesGeo.Box {
        let size: Double = mark.role == .title ? 14 : 12
        let medium = mark.role == .title || mark.role == .value
        let w = FlowText.width(state.text, size: size, medium: medium)
        return LanesGeo.textBox(x: state.x, y: state.y, width: w, size: size, anchor: mark.anchor)
    }

    static func assertTextInBoundsAndNoOverlap(_ scene: FlowScene, label: String) {
        for (stepIdx, step) in scene.steps.enumerated() {
            var boxes: [(text: String, box: LanesGeo.Box)] = []
            for (mi, mark) in scene.marks.enumerated() {
                let st = step.marks[mi]
                guard st.on, !st.text.isEmpty else { continue }
                let box = boxForMark(mark, st)
                #expect(box.x0 >= scene.x - 1 && box.x1 <= scene.x + scene.w + 1,
                        "\(label) step \(stepIdx): `\(st.text)` leaves bounds horizontally (\(box.x0)..\(box.x1) vs \(scene.x)..\(scene.x + scene.w))")
                #expect(box.y0 >= scene.y - 1 && box.y1 <= scene.y + scene.h + 1,
                        "\(label) step \(stepIdx): `\(st.text)` leaves bounds vertically (\(box.y0)..\(box.y1) vs \(scene.y)..\(scene.y + scene.h))")
                boxes.append((st.text, box))
            }
            for i in boxes.indices {
                for j in (i + 1)..<boxes.count {
                    #expect(!boxes[i].box.intersects(boxes[j].box, pad: -0.5),
                            "\(label) step \(stepIdx): text `\(boxes[i].text)` overlaps `\(boxes[j].text)`")
                }
            }
        }
    }

    /// Arrows never share a stretch, never run through a bar that is not their end, and never run along an `at` line.
    static func assertArrowsClear(_ scene: FlowScene, label: String) {
        let edgeSegs = scene.edges.map { parseSegments($0.lineNone) }
        for i in edgeSegs.indices {
            for j in (i + 1)..<edgeSegs.count {
                let joined = joinsOnOneHead(edgeSegs[i], edgeSegs[j])
                for s1 in edgeSegs[i] {
                    for s2 in edgeSegs[j] {
                        let shared = sharedStretchLength(s1, s2)
                        #expect(shared < 3.0 || joined, "\(label): dependency arrows \(i) and \(j) share a \(shared) pt stretch")
                    }
                }
            }
        }
        let barBoxes: [LanesGeo.Box] = scene.marks.indices.compactMap { bi in
            guard scene.marks[bi].role == .frame else { return nil }
            guard let f = frameBox(scene.steps.last!.marks[bi].d) else { return nil }
            return LanesGeo.Box(x0: f.x0 + 1, y0: f.y0 + 1, x1: f.x1 - 1, y1: f.y1 - 1)
        }
        let markerXs = scene.marks.filter { $0.role == .leader }.map(\.x)
        for (ei, segs) in edgeSegs.enumerated() {
            for seg in segs {
                // A vertical may pass behind a bar; a horizontal run never touches a bar except at its own ends.
                guard abs(seg.a.y - seg.b.y) < 0.5 else { continue }
                for bar in barBoxes {
                    #expect(!bar.intersectsSegment(seg.a, seg.b),
                            "\(label): dependency arrow \(ei) segment \(seg.a)->\(seg.b) passes through bar \(bar)")
                }
                if abs(seg.a.x - seg.b.x) < 0.5 {
                    for x in markerXs {
                        #expect(abs(seg.a.x - x) >= 1.5, "\(label): dependency arrow \(ei) runs along an at line at x \(x)")
                    }
                }
            }
        }
    }

    /// Two `lanes git` lines have the same origin when both start at the same commit. Only those may share a stretch.
    static func sameOrigin(_ a: [Seg], _ b: [Seg]) -> Bool {
        guard let p = a.first?.a, let q = b.first?.a else { return false }
        return hypot(p.x - q.x, p.y - q.y) < 1
    }

    /// The bounding box of a rounded bar outline, from every point its path names.
    static func frameBox(_ d: String) -> LanesGeo.Box? {
        let pts = parseSegments(d).flatMap { [$0.a, $0.b] }
        guard let x0 = pts.map(\.x).min(), let x1 = pts.map(\.x).max(),
              let y0 = pts.map(\.y).min(), let y1 = pts.map(\.y).max() else { return nil }
        return LanesGeo.Box(x0: x0, y0: y0, x1: x1, y1: y1)
    }

    static func barBoxes(_ scene: FlowScene) -> [LanesGeo.Box] {
        scene.marks.indices.compactMap { bi in
            guard scene.marks[bi].role == .frame else { return nil }
            return frameBox(scene.steps.last!.marks[bi].d)
        }
    }

    /// Where an arrow may start on a bar's top or bottom edge: within 24 pt of the right end, or in the right half of a bar
    /// narrower than 48 pt.
    static func startRange(_ b: LanesGeo.Box) -> ClosedRange<Double> {
        b.x1 - b.x0 < 48 ? (b.x0 + (b.x1 - b.x0) / 2)...b.x1 : (b.x1 - 24)...b.x1
    }

    /// Where an arrow may enter a bar's top or bottom edge: within 40 pt of the left end, or in the left half of a bar
    /// narrower than 48 pt.
    static func entryRange(_ b: LanesGeo.Box) -> ClosedRange<Double> {
        b.x1 - b.x0 < 48 ? b.x0...(b.x0 + (b.x1 - b.x0) / 2) : b.x0...(b.x0 + 40)
    }

    /// An arrow starts on the right edge of a bar, 4 pt clear of its corners, or on its top or bottom edge in `startRange`.
    static func startsOnRule(_ p: FlowPoint, _ bars: [LanesGeo.Box]) -> Bool {
        bars.contains { b in
            let onRight = abs(p.x - b.x1) < 0.5 && p.y >= b.y0 + 3.5 && p.y <= b.y1 - 3.5
            let onEdge = (abs(p.y - b.y0) < 0.5 || abs(p.y - b.y1) < 0.5) && startRange(b).contains(p.x)
            return onRight || onEdge
        }
    }

    /// An arrow enters a bar on its left edge, or on its top or bottom edge in `entryRange`.
    static func entersOnRule(_ p: FlowPoint, _ bars: [LanesGeo.Box]) -> Bool {
        bars.contains { b in
            let onLeft = abs(p.x - b.x0) < 0.5 && p.y > b.y0 && p.y < b.y1
            let onEdge = (abs(p.y - b.y0) < 0.5 || abs(p.y - b.y1) < 0.5) && entryRange(b).contains(p.x)
            return onLeft || onEdge
        }
    }

    /// The bar an arrow leaves, found from where it starts.
    static func sourceBar(_ start: FlowPoint, _ bars: [LanesGeo.Box]) -> Int? {
        bars.firstIndex { b in
            (abs(start.x - b.x1) < 0.5 && start.y > b.y0 && start.y < b.y1)
                || ((abs(start.y - b.y0) < 0.5 || abs(start.y - b.y1) < 0.5) && start.x > b.x0 && start.x <= b.x1)
        }
    }

    /// Crossings between arrows that leave the same bar.
    static func sameBarCrossings(_ scene: FlowScene) -> Int {
        let bars = barBoxes(scene)
        let arrows: [(bar: Int, segs: [Seg])] = scene.edges.compactMap { edge in
            let segs = parseSegments(edge.lineNone)
            guard let start = segs.first?.a, let bar = sourceBar(start, bars) else { return nil }
            return (bar, segs)
        }
        var count = 0
        for i in arrows.indices {
            for j in arrows.indices where j > i && arrows[j].bar == arrows[i].bar {
                for s1 in arrows[i].segs {
                    for s2 in arrows[j].segs where crossing(s1, s2) != nil { count += 1 }
                }
            }
        }
        return count
    }

    /// Arrowheads entering one bar along the same edge stay a head plus 1 pt apart. The named examples also keep 12 pt
    /// apart on a bar 60 pt wide or more. Two arrows on one head are only allowed when they join (see `joinStart`).
    static func assertArrowheadsApart(_ scene: FlowScene, label: String, wideBars: Bool) {
        let segs = scene.edges.map { parseSegments($0.lineNone) }
        for b in barBoxes(scene) {
            for side in [b.y0, b.y1] {
                let ends: [(x: Double, edge: Int)] = scene.edges.indices.compactMap { ei in
                    guard let end = segs[ei].last?.b else { return nil }
                    return abs(end.y - side) < 0.5 && end.x >= b.x0 && end.x <= b.x1 ? (end.x, ei) : nil
                }.sorted { $0.x < $1.x }
                for (p, q) in zip(ends, ends.dropFirst()) {
                    if abs(q.x - p.x) < 0.5 {
                        #expect(joinsOnOneHead(segs[p.edge], segs[q.edge]),
                                "\(label): arrows \(p.edge) and \(q.edge) end on one head without joining")
                        continue
                    }
                    #expect(q.x - p.x >= 7.8, "\(label): arrowheads at x \(p.x) and \(q.x) on one edge are \(q.x - p.x) pt apart")
                    if wideBars, b.x1 - b.x0 >= 60 {
                        #expect(q.x - p.x >= 11.5, "\(label): arrowheads at x \(p.x) and \(q.x) on a wide bar are \(q.x - p.x) pt apart")
                    }
                }
            }
        }
    }

    /// Two arrows may share a stretch only when they end on the same head and are one line from the first point they
    /// share to the end: every vertex of each route after that point lies on the other route.
    static func joinsOnOneHead(_ a: [Seg], _ b: [Seg]) -> Bool {
        guard let ea = a.last?.b, let eb = b.last?.b, samePoint(ea, eb) else { return false }
        return tailOnOther(a, b) && tailOnOther(b, a)
    }

    /// True when the vertices of `a` that lie on `b` are a non-empty tail of `a`, ending at its last vertex.
    static func tailOnOther(_ a: [Seg], _ b: [Seg]) -> Bool {
        guard let last = a.last?.b else { return false }
        let vertices = a.map(\.a) + [last]
        let on = vertices.map { p in b.contains { distance(p, $0) < 0.5 } }
        guard on.last == true, let first = on.firstIndex(of: true) else { return false }
        return on[first...].allSatisfy { $0 }
    }

    static func samePoint(_ p: FlowPoint, _ q: FlowPoint) -> Bool {
        abs(p.x - q.x) < 0.5 && abs(p.y - q.y) < 0.5
    }

    /// Every dependency arrow starts at the end of its source bar and enters its target at the start, or at a top or
    /// bottom edge of it, and never touches text (bar labels, outside labels, `at` labels).
    static func assertArrowsJoinBarsAndAvoidText(_ scene: FlowScene, label: String) {
        let step = scene.steps.last!
        let bars = barBoxes(scene)
        // Text inside a bar is drawn over the bar, so a vertical behind the bar may pass it unseen. Only other text counts.
        let texts: [LanesGeo.Box] = scene.marks.indices.compactMap { mi in
            let st = step.marks[mi]
            guard st.on, !st.text.isEmpty, scene.marks[mi].role != .title else { return nil }
            let box = boxForMark(scene.marks[mi], st)
            return bars.contains { $0.intersects(box) && box.x0 >= $0.x0 && box.x1 <= $0.x1 && box.y0 >= $0.y0 && box.y1 <= $0.y1 } ? nil : box
        }
        for (ei, edge) in scene.edges.enumerated() {
            let segs = parseSegments(edge.lineNone)
            guard let start = segs.first?.a, let end = segs.last?.b else {
                #expect(Bool(false), "\(label): arrow \(ei) has no route")
                continue
            }
            #expect(startsOnRule(start, bars), "\(label): arrow \(ei) does not start on a bar's right end or near it (\(start))")
            #expect(entersOnRule(end, bars), "\(label): arrow \(ei) does not enter a bar at its left end or near it (\(end))")
            for seg in segs {
                for box in texts {
                    #expect(!box.padded(-0.5).intersectsSegment(seg.a, seg.b),
                            "\(label): arrow \(ei) runs through text at \(box)")
                }
            }
        }
    }

    /// Grid and `at` lines never pass through text other than the text inside a bar.
    static func assertLinesAvoidText(_ scene: FlowScene, label: String) {
        for (stepIdx, step) in scene.steps.enumerated() {
            let textBoxes = scene.marks.enumerated().compactMap { mi, mark -> (String, LanesGeo.Box)? in
                let st = step.marks[mi]
                guard st.on, !st.text.isEmpty, mark.role != .tick else { return nil }
                return (st.text, LanesTestGeo.boxForMark(mark, st))
            }
            for (mi, mark) in scene.marks.enumerated() where mark.role == .grid || mark.role == .leader {
                let st = step.marks[mi]
                guard st.on, !st.d.isEmpty else { continue }
                for seg in LanesTestGeo.parseSegments(st.d) where abs(seg.a.x - seg.b.x) < 0.5 {
                    for (txt, box) in textBoxes {
                        // Allow horizontal lane separators and inside bar text (bars are opaque).
                        if box.intersectsSegment(seg.a, seg.b) {
                            // Only skip if this text is strictly inside a bar rectangle.
                            let insideBar = scene.marks.enumerated().contains { bi, bm in
                                guard bm.role == .frame, step.marks[bi].on else { return false }
                                guard let f = LanesTestGeo.frameBox(step.marks[bi].d) else { return false }
                                return box.x0 >= f.x0 && box.x1 <= f.x1 && box.y0 >= f.y0 && box.y1 <= f.y1
                            }
                            #expect(insideBar, "\(label) step \(stepIdx): vertical line passes through text `\(txt)`")
                        }
                    }
                }
            }
        }
    }

    /// An `at` line runs down from its own label, unbroken, and stays 4 pt clear of every other `at` label below it.
    static func assertAtLinesClearOfOtherLabels(_ scene: FlowScene, label: String) {
        let step = scene.steps.last!
        let leaders: [(x: Double, y: Double)] = scene.marks.indices.compactMap { mi in
            scene.marks[mi].role == .leader ? (step.marks[mi].x, step.marks[mi].y) : nil
        }
        let rows = Set(leaders.map { $0.y.rounded() })
        let notes: [(text: String, box: LanesGeo.Box)] = scene.marks.indices.compactMap { mi in
            let st = step.marks[mi]
            guard scene.marks[mi].role == .note, st.on, !st.text.isEmpty, rows.contains(st.y.rounded()) else { return nil }
            return (st.text, boxForMark(scene.marks[mi], st))
        }
        for leader in leaders {
            for note in notes where note.box.y1 > leader.y + 9 {
                let passes = leader.x > note.box.x0 - 4 && leader.x < note.box.x1 + 4
                #expect(!passes, "\(label): an at line at x \(leader.x) passes the label `\(note.text)`")
            }
        }
    }

    /// The point where two segments cross, when they meet inside both.
    static func crossing(_ s1: Seg, _ s2: Seg) -> FlowPoint? {
        let d1x = s1.b.x - s1.a.x, d1y = s1.b.y - s1.a.y
        let d2x = s2.b.x - s2.a.x, d2y = s2.b.y - s2.a.y
        let denom = d1x * d2y - d1y * d2x
        guard abs(denom) > 1e-9 else { return nil }
        let qx = s2.a.x - s1.a.x, qy = s2.a.y - s1.a.y
        let t = (qx * d2y - qy * d2x) / denom
        let u = (qx * d1y - qy * d1x) / denom
        guard t > 0.001, t < 0.999, u > 0.001, u < 0.999 else { return nil }
        return FlowPoint(x: s1.a.x + t * d1x, y: s1.a.y + t * d1y)
    }

    static func distance(_ p: FlowPoint, _ s: Seg) -> Double {
        let dx = s.b.x - s.a.x, dy = s.b.y - s.a.y
        let len2 = max(1e-9, dx * dx + dy * dy)
        let t = max(0, min(1, ((p.x - s.a.x) * dx + (p.y - s.a.y) * dy) / len2))
        return hypot(p.x - (s.a.x + t * dx), p.y - (s.a.y + t * dy))
    }

    static func isPerpendicular(_ s1: Seg, _ s2: Seg) -> Bool {
        let d1x = s1.b.x - s1.a.x, d1y = s1.b.y - s1.a.y
        let d2x = s2.b.x - s2.a.x, d2y = s2.b.y - s2.a.y
        let cos = (d1x * d2x + d1y * d2y) / max(1e-9, hypot(d1x, d1y) * hypot(d2x, d2y))
        return abs(cos) < 0.02
    }

    /// True when the gap between ticks is 1, 2 or 5 times a power of ten.
    static func isRoundStep(_ ticks: [Double]) -> Bool {
        guard ticks.count >= 2 else { return false }
        let step = ticks[1] - ticks[0]
        let power = pow(10, floor(log10(step)))
        let mantissa = step / power
        return [1.0, 2.0, 5.0].contains { abs(mantissa - $0) < 1e-6 }
    }

    static func sharedStretchLength(_ s1: Seg, _ s2: Seg) -> Double {
        let dx1 = s1.b.x - s1.a.x, dy1 = s1.b.y - s1.a.y
        let dx2 = s2.b.x - s2.a.x, dy2 = s2.b.y - s2.a.y
        let l1 = (dx1 * dx1 + dy1 * dy1).squareRoot()
        let l2 = (dx2 * dx2 + dy2 * dy2).squareRoot()
        if l1 < 0.5 || l2 < 0.5 { return 0 }
        // Check both horizontal.
        if abs(dy1) < 0.5 && abs(dy2) < 0.5 && abs(s1.a.y - s2.a.y) < 1.5 {
            let lo = max(min(s1.a.x, s1.b.x), min(s2.a.x, s2.b.x))
            let hi = min(max(s1.a.x, s1.b.x), max(s2.a.x, s2.b.x))
            return max(0, hi - lo)
        }
        // Check both vertical.
        if abs(dx1) < 0.5 && abs(dx2) < 0.5 && abs(s1.a.x - s2.a.x) < 1.5 {
            let lo = max(min(s1.a.y, s1.b.y), min(s2.a.y, s2.b.y))
            let hi = min(max(s1.a.y, s1.b.y), max(s2.a.y, s2.b.y))
            return max(0, hi - lo)
        }
        return 0
    }
}

@Suite struct LanesTests {
    static let roundRobin = """
        lanes
        unit ms
        cpu: CPU
        disk: Disk
        on cpu: P1 = 0..4, P2 = 4..7, P1 = 7..9
        on disk: Read = 5..7
        P1 -> Read
        signal clk: Clock = 0, 1, 0, 1, 0, 1, 0, 1, 0
        at 5: Deadline
        mark P1: accent
        """

    /// One bar, Infra, leaves for three bars: two above and below its row, one of them in a later row.
    static let projectTasks = """
        lanes
        unit day
        design: Design
        build: Build
        qa: QA
        ops: Ops
        on design: Spec = 0..3, Mockups = 3..6
        on build: API = 3..8, UI = 6..10
        on qa: Docs = 3..7, Tests = 10..12
        on ops: Infra = 0..3, Deploy = 12..13, Monitor = 13..15, Release = 15..16
        Spec -> Mockups
        Spec -> API
        Infra -> Docs
        Infra -> API
        Infra -> Deploy
        Mockups -> UI
        API -> Tests
        UI -> Tests
        Docs -> Tests
        Tests -> Deploy
        Deploy -> Monitor
        Monitor -> Release
        mark Release: good
        """

    static let ganttDates = """
        lanes
        design: Design
        build: Engineering
        launch: Launch
        on design: Spec = 2026-01-05..2026-01-12, Mockups = 2026-01-10..2026-01-18
        on build: Backend = 2026-01-13..2026-01-29, Frontend = 2026-01-19..2026-02-04
        on launch: QA = 2026-02-05..2026-02-12, Release = 2026-02-13..2026-02-15
        Spec -> Backend
        Mockups -> Frontend
        Backend -> QA
        Frontend -> QA
        QA -> Release
        at 2026-02-15: Ship day
        mark Release: good
        """

    static let pipeline = """
        lanes
        unit cycle
        i1: Instr 1
        i2: Instr 2
        i3: Instr 3
        i4: Instr 4
        on i1: IF = 0..1, ID = 1..2, EX = 2..3, MEM = 3..4, WB = 4..5
        on i2: IF = 1..2, ID = 2..3, EX = 3..4, MEM = 4..5, WB = 5..6
        on i3: IF = 2..3, ID = 3..4, EX = 4..5, MEM = 5..6, WB = 6..7
        on i4: IF = 3..4, ID = 4..5, EX = 5..6, MEM = 6..7, WB = 7..8
        mark EX: accent
        """

    static let signals = """
        lanes
        unit ns
        signal clk: Clock = 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1
        signal en: Enable = 0, 0, 1, 1, 1, 1, 1, 1, 0, 0, 1, 1
        signal data: Data = IDLE, IDLE, A0, A0, D1, D1, D2, D2, IDLE, IDLE, A1, A1
        mark en: good
        mark data: accent
        """

    static let stepped = """
        lanes
        unit ms
        cpu: CPU
        io: I/O
        on cpu: Init = 0..2
        step "Dispatch": Start P1 on the CPU.
          on cpu: P1 = 2..5
          mark P1: accent
        step "Wait": P1 triggers disk read.
          on io: Read = 5..8
          P1 -> Read
          at 5: I/O wait
        step "Resume": P1 finishes after read.
          on cpu: P1 = 8..10
          focus P1
        """

    static let manyShortBars = """
        lanes
        unit ms
        w: Workers
        on w: T1 = 0..1, T2 = 1..2, T3 = 2..3, T4 = 3..4, T5 = 4..5, T6 = 5..6, T7 = 6..7, T8 = 7..8
        """

    static let longNames = """
        lanes
        unit min
        eng: Platform Engineering Team
        ops: Site Reliability Operations
        on eng: migration: Database Schema Migration = 0..40, audit: Security Compliance Audit = 30..70
        on ops: rollout: Production Traffic Cutover = 50..90
        migration -> rollout
        at 70: Freeze Window
        """

    static let overlapping = """
        lanes
        unit ms
        pool: Thread Pool
        on pool: A = 0..6, B = 2..8, C = 4..10, D = 6..12
        mark B: warn
        """

    @Test func allExamplesSatisfyLayoutInvariants() throws {
        let cases: [(String, String)] = [
            ("roundRobin", Self.roundRobin),
            ("ganttDates", Self.ganttDates),
            ("pipeline", Self.pipeline),
            ("signals", Self.signals),
            ("stepped", Self.stepped),
            ("manyShortBars", Self.manyShortBars),
            ("longNames", Self.longNames),
            ("overlapping", Self.overlapping),
        ]
        for (name, source) in cases {
            let scene = try FlowScene(source: source)
            LanesTestGeo.assertTextInBoundsAndNoOverlap(scene, label: name)

            LanesTestGeo.assertArrowsClear(scene, label: name)
            LanesTestGeo.assertArrowsJoinBarsAndAvoidText(scene, label: name)

            LanesTestGeo.assertLinesAvoidText(scene, label: name)
        }
    }

    @Test func dateAxisTicksAdaptToSpanAndValidateDates() throws {
        let week = LanesAxisMath.dateTicks(min: Double(LanesDate.parse("2026-01-01")!.days),
                                           max: Double(LanesDate.parse("2026-01-06")!.days))
        #expect(week.count >= 5 && week.first?.label == "Jan 1")

        let months = LanesAxisMath.dateTicks(min: Double(LanesDate.parse("2026-01-01")!.days),
                                             max: Double(LanesDate.parse("2026-06-30")!.days))
        #expect(months.contains { $0.label == "Feb" } && months.contains { $0.label == "Jun" })

        let years = LanesAxisMath.dateTicks(min: Double(LanesDate.parse("2024-01-01")!.days),
                                            max: Double(LanesDate.parse("2028-12-31")!.days))
        #expect(years.contains { $0.label == "2025" } && years.contains { $0.label == "2027" })

        // Leap year handling.
        #expect(LanesDate.parse("2024-02-29") != nil)
        #expect(LanesDate.parse("2025-02-29") == nil)
        #expect(LanesDate.parse("2026-02-30") == nil)
        #expect(LanesDate.parse("2026-13-01") == nil)
    }

    @Test func sameBarNameAppliesVerbsToAllOccurrences() throws {
        let scene = try FlowScene(source: Self.roundRobin)
        let p1LabelMarks = scene.marks.indices.filter {
            scene.marks[$0].role == .value && scene.steps[0].marks[$0].text == "P1"
        }
        #expect(p1LabelMarks.count == 2)
        for idx in p1LabelMarks {
            #expect(scene.steps[0].marks[idx].tone == "accent")
        }
    }

    @Test func nearestPairSelectsCausallyClosestBars() {
        let bars: [LanesModel.Bar] = [
            .init(id: "P1", itemIndex: 0, laneIndex: 0, customLabel: nil, start: 0, end: 2, enter: -1, line: 1),
            .init(id: "P1", itemIndex: 0, laneIndex: 0, customLabel: nil, start: 5, end: 8, enter: -1, line: 1),
            .init(id: "Read", itemIndex: 1, laneIndex: 1, customLabel: nil, start: 6, end: 8, enter: -1, line: 2),
        ]
        // Prefers non-negative gap (P1[0..2] -> Read[6..8], gap +4) over negative overlap (P1[5..8] -> Read[6..8], gap -2).
        let picked = LanesParser.pickNearestPair(from: [0, 1], to: [2], bars: bars)
        #expect(picked?.0 == 0 && picked?.1 == 2)

        // When no non-negative gap exists, picks smallest absolute gap.
        let barsOverlap: [LanesModel.Bar] = [
            .init(id: "P1", itemIndex: 0, laneIndex: 0, customLabel: nil, start: 0, end: 4, enter: -1, line: 1),
            .init(id: "P1", itemIndex: 0, laneIndex: 0, customLabel: nil, start: 7, end: 9, enter: -1, line: 1),
            .init(id: "Read", itemIndex: 1, laneIndex: 1, customLabel: nil, start: 2, end: 5, enter: -1, line: 2),
        ]
        let overlapPicked = LanesParser.pickNearestPair(from: [0, 1], to: [2], bars: barsOverlap)
        #expect(overlapPicked?.0 == 0 && overlapPicked?.1 == 2)
    }

    @Test func keywordWordsAsBarIDsWorkAndLaneIDsGiveOneClearError() throws {
        let scene = try FlowScene(source: """
            lanes
            cpu: CPU
            disk: Disk
            on cpu: unit = 0..2
            on disk: at = 2..4
            unit -> at
            mark at: accent
            """)
        #expect(scene.edges.count == 1)

        let badLane = FlowForms.validate("""
            lanes
            unit: Unit
            on unit: A = 0..2
            """)
        #expect(badLane.contains { $0.line == 2 && $0.message.contains("reserved word") })
    }

    @Test func decimalRangesAndStepAdditionsWorkWithFixedAxis() throws {
        let scene = try FlowScene(source: Self.stepped)
        #expect(scene.stepped && scene.steps.count == 3)
        let depOn0 = scene.steps[0].edges[0].on
        let depOn1 = scene.steps[1].edges[0].on
        #expect(!depOn0 && depOn1)

        let dec = try FlowScene(source: """
            lanes
            unit s
            a: Timer
            on a: T1 = 0.25..1.5, T2 = 1.75..3.5
            """)
        #expect(dec.w > 0)
    }

    @Test(arguments: [
        ("lanes", 1, "at least one bar or signal"),
        ("lanes extra\ncpu: CPU\non cpu: A = 0..1", 1, "unknown form `lanes extra`"),
        ("lanes gti\non main: a", 1, "did you mean"),
        ("lanes\non cpu: A = 0..2", 2, "unknown lane"),
        ("lanes\ncpu: CPU\non cpu: A = 4..2", 3, "a < b"),
        ("lanes\ncpu: CPU\non cpu: A = 2026-01-01..2026-01-10\non cpu: B = 2..5", 4, "cannot mix"),
        ("lanes\ncpu: CPU\non cpu: A = 2026-02-30..2026-03-01", 3, "invalid date"),
        ("lanes\ncpu: CPU\non cpu: A = 2026-01-01..2026-01-10\nsignal clk = 0, 1", 4, "numeric axis"),
        ("lanes\ncpu: CPU\non cpu: A = 0..2\nA -> B", 4, "unknown bar"),
        ("lanes\ncpu: CPU\non cpu: A = 0..2\nA -> A", 4, "itself"),
        ("lanes\ncpu: CPU\non cpu: A = 0..2\nmark cpu.B: good", 4, "no bar `B` on lane `cpu`"),
        ("lanes\ncpu: CPU\non cpu: A = 0..2\nmark dsk.A: good", 4, "unknown lane `dsk`"),
        ("lanes\ncpu: CPU\non cpu: A = 0..2\ncpu.A -> cpu.Z", 4, "no bar `Z` on lane `cpu`"),
        ("lanes\ncpu: CPU\non cpu: A = 0..2\ncpu.A -> A.B", 4, "unknown lane `A`"),
        ("lanes\ncpu: CPU\non cpu: A = 0..1, B = 1..2, C = 2..3, D = 3..4, E = 4..5\nA -> B\nA -> C\nA -> D\nA -> E", 7, "at most 3 arrows out"),
        ("lanes\ncpu: CPU\non cpu: A = NaN..2", 3, "NaN"),
        ("lanes\ncpu: CPU\non cpu: A = 0..1e15", 3, "too large"),
        ("lanes\ncpu: CPU\non cpu: A = 0..2\nstep \"S\"\n  send A -> A: hi", 5, "only works in `flow` and `sequence`"),
    ] as [(String, Int, String)])
    func reportsLanesErrorsByLine(source: String, line: Int, expected: String) {
        let issues = FlowForms.validate(source)
        #expect(issues.contains { $0.line == line && $0.message.contains(expected) }, "\(issues)")
    }

    /// `lane.id` names one bar; a plain id still names every bar with that id.
    @Test func laneTargetsNameOneBarAndPlainIdsKeepAllBars() throws {
        let source = """
            lanes
            cpu: CPU
            ready: Ready
            on cpu: P1 = 0..2, P2 = 2..4
            on ready: P1 = 0..2, P2 = 2..4
            step "Wait": P1 waits.
              tag ready.P1: waiting
              mark cpu.P2: accent
            step "Both": Both P1 bars are good.
              mark P1: good
            """
        let scene = try FlowScene(source: source)
        let first = scene.steps[0].marks
        let labels = scene.marks.indices.filter { scene.marks[$0].role == .value }
        #expect(labels.filter { first[$0].text.contains("waiting") }.map { first[$0].text } == ["P1 · waiting"])
        #expect(labels.filter { first[$0].tone == "accent" }.map { first[$0].text } == ["P2"])

        let second = scene.steps[1].marks
        // The tag set in the first step carries forward, so the ready bar keeps its label.
        #expect(labels.filter { second[$0].tone == "good" }.map { second[$0].text } == ["P1", "P1 · waiting"])
    }

    /// Vertical grid lines run unbroken behind bars, including bars that only appear in a later step.
    @Test func gridLinesRunUnbrokenBehindBars() throws {
        let source = """
            lanes
            cpu: CPU
            on cpu: A = 0..4, B = 4..8
            step "Later": Another bar appears.
              on cpu: C = 8..10
            """
        let scene = try FlowScene(source: source)
        let verticals = scene.marks.indices
            .filter { scene.marks[$0].role == .grid }
            .map { scene.steps[0].marks[$0].d }
            .filter { $0.contains("V") && !$0.contains("H") }
        #expect(verticals.count >= 4)
        for d in verticals {
            #expect(d.filter { $0 == "M" }.count == 1, "\(d)")
        }
    }

    /// Random but repeatable schedules: touching and overlapping bars, several arrows in and out, and `at` lines.
    static func randomSchedule(seed: UInt64, dense: Bool = false) -> String {
        var state = seed &* 6364136223846793005 &+ 1442695040888963407
        func next(_ n: Int) -> Int {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Int((state >> 33) % UInt64(n))
        }
        var lines = ["lanes", "unit ms"]
        let laneCount = 2 + next(4)
        for l in 0..<laneCount { lines.append("l\(l): Lane \(l)") }
        var bars: [(id: String, start: Int, end: Int)] = []
        for l in 0..<laneCount {
            var t = next(3)
            var parts: [String] = []
            for _ in 0..<(1 + next(4)) {
                let len = 1 + next(5)
                let id = "b\(bars.count)"
                bars.append((id, t, t + len))
                parts.append("\(id) = \(t)..\(t + len)")
                t += len + next(2)
            }
            lines.append("on l\(l): " + parts.joined(separator: ", "))
        }
        var outs = Array(repeating: 0, count: bars.count)
        var ins = Array(repeating: 0, count: bars.count)
        let arrowTries = dense ? 30 + next(30) : 3 + next(10)
        let cap = 3
        for _ in 0..<arrowTries {
            let a = next(bars.count), b = next(bars.count)
            guard a != b, bars[b].start >= bars[a].end, outs[a] < cap, ins[b] < cap else { continue }
            outs[a] += 1
            ins[b] += 1
            lines.append("\(bars[a].id) -> \(bars[b].id)")
        }
        for _ in 0..<next(3) { lines.append("at \(next(30)): M") }
        return lines.joined(separator: "\n")
    }

    /// Dense schedules: many arrows into and out of the same bars. Every arrow is still drawn and kept clear.
    @Test func denseSchedulesKeepEveryArrowDrawnAndClear() throws {
        for seed in 0..<120 {
            let scene = try FlowScene(source: Self.randomSchedule(seed: UInt64(seed), dense: true))
            LanesTestGeo.assertArrowsClear(scene, label: "dense seed \(seed)")
            LanesTestGeo.assertArrowsJoinBarsAndAvoidText(scene, label: "dense seed \(seed)")
        }
    }

    /// A dependency written twice is one arrow, also when the bar already has its three arrows out.
    @Test func repeatedDependencyIsOneArrow() throws {
        let base = """
            lanes
            l0: Lane 0
            l1: Lane 1
            on l0: a = 0..2
            on l1: b = 3..4, c = 3..4, d = 3..4
            a -> b
            a -> c
            a -> d
            step "Later": Nothing new.
            """
        let repeated = """
            lanes
            l0: Lane 0
            l1: Lane 1
            on l0: a = 0..2
            on l1: b = 3..4, c = 3..4, d = 3..4
            a -> b
            a -> c
            a -> b
            a -> d
            step "Later": Nothing new.
            a -> b
            """
        let expected = try FlowScene(source: base)
        #expect(try FlowScene(source: repeated) == expected)
    }

    /// Bars that a dependency joins and that lie less than 30 pt apart go on different rows of their lane.
    @Test func closeDependentBarsGoOnSeparateRows() throws {
        let scene = try FlowScene(source: """
            lanes
            cpu: CPU
            on cpu: A = 0..100, B = 101..200
            A -> B
            """)
        let frames = scene.marks.indices.filter { scene.marks[$0].role == .frame }
            .compactMap { LanesTestGeo.frameBox(scene.steps.last!.marks[$0].d) }
        #expect(frames.count == 2)
        #expect(frames.count == 2 && abs(frames[0].y0 - frames[1].y0) > 20, "close dependent bars share a row")
        LanesTestGeo.assertArrowsJoinBarsAndAvoidText(scene, label: "close bars")
    }

    /// Labels of `at` lines sit beside their own line; no line passes through another line's label (SJF example).
    @Test func atLabelsNeverTouchAnotherLine() throws {
        let scene = try FlowScene(source: """
            lanes
            unit ms
            cpu: CPU
            ready: Ready queue
            on cpu: P1 = 0..6, P4 = 6..8, P3 = 8..11, P2 = 11..19
            on ready: P2 = 1..11, P3 = 2..8, P4 = 3..6
            at 1: P2 arrives
            at 2: P3 arrives
            at 3: P4 arrives
            tag ready.P2: waiting
            mark cpu.P4: accent
            """)
        LanesTestGeo.assertTextInBoundsAndNoOverlap(scene, label: "at labels")
        LanesTestGeo.assertLinesAvoidText(scene, label: "at labels")
        LanesTestGeo.assertAtLinesClearOfOtherLabels(scene, label: "at labels")
    }

    /// Lane bars are drawn with the opaque `bar` role, one mark per bar.
    @Test func laneBarsUseTheOpaqueBarRole() throws {
        let scene = try FlowScene(source: Self.roundRobin)
        let bars = scene.marks.filter { $0.role == .bar }.count
        let frames = scene.marks.filter { $0.role == .frame }.count
        #expect(bars > 0 && bars == frames, "lane bars use role \(bars) and frames \(frames)")
    }

    /// Bar fills sit in the front layer ahead of every frame, label and note, so no arrow shows over a bar.
    static func assertBarsPaintFirst(_ scene: FlowScene, label: String) {
        let bars = scene.marks.indices.filter { scene.marks[$0].role == .bar }
        let over = scene.marks.indices.filter { [.frame, .value, .note].contains(scene.marks[$0].role) }
        for bi in bars {
            #expect(scene.marks[bi].layer == .front, "\(label): bar fill \(bi) is drawn behind the arrows")
            for oi in over {
                #expect(bi < oi, "\(label): bar fill \(bi) comes after \(scene.marks[oi].role) \(oi)")
            }
        }
    }

    @Test func barFillsPaintFirstInFrontOfArrowsLabelsAndFrames() throws {
        let sources = [Self.roundRobin, Self.ganttDates, Self.pipeline, Self.signals, Self.stepped,
                       Self.manyShortBars, Self.longNames, Self.overlapping, Self.projectTasks]
        for (i, source) in sources.enumerated() {
            let scene = try FlowScene(source: source)
            Self.assertBarsPaintFirst(scene, label: "example \(i)")
        }
        for seed in 0..<40 {
            let scene = try FlowScene(source: Self.randomSchedule(seed: UInt64(seed)))
            Self.assertBarsPaintFirst(scene, label: "seed \(seed)")
        }
    }

    /// Arrows leaving one bar spread around its middle, and none of them cross when they can be kept apart.
    @Test func arrowsLeavingOneBarSpreadAndDoNotCross() throws {
        let scene = try FlowScene(source: Self.projectTasks)
        LanesTestGeo.assertArrowsJoinBarsAndAvoidText(scene, label: "project tasks")
        #expect(LanesTestGeo.sameBarCrossings(scene) == 0)
    }

    @Test func arrowheadsEnteringOneBarStayApart() throws {
        var sources: [(String, String, Bool)] = [("project tasks", Self.projectTasks, true), ("pipeline", Self.pipeline, true),
                                                 ("gantt", Self.ganttDates, true), ("overlapping", Self.overlapping, true)]
        sources += (0..<60).map { ("seed \($0)", Self.randomSchedule(seed: UInt64($0)), false) }
        for (label, source, named) in sources {
            let scene = try FlowScene(source: source)
            LanesTestGeo.assertArrowheadsApart(scene, label: label, wideBars: named)
        }
    }

    /// Negative tick labels use the true minus sign, as the plot axes do.
    @Test func negativeTicksUseTheTrueMinusSign() {
        let labels = LanesAxisMath.numberTicks(min: -4, max: 2, whole: true).map(\.label)
        #expect(labels.contains("\u{2212}4"), "\(labels)")
        #expect(labels.contains("0"), "\(labels)")
        #expect(!labels.contains { $0.contains("-") }, "\(labels)")
    }

    /// Whole values get whole ticks in steps of 1, 2 or 5 times a power of ten. Decimals may use smaller steps.
    @Test func axisTicksUseRoundStepsAndWholeValuesGetWholeTicks() {
        for top in [3.0, 7, 9, 16, 40, 130, 2400] {
            let ticks = LanesAxisMath.numberTicks(min: 0, max: top, whole: true).map(\.value)
            #expect(ticks.allSatisfy { $0 == $0.rounded() }, "0..\(top): \(ticks)")
            #expect(LanesTestGeo.isRoundStep(ticks), "0..\(top): \(ticks)")
        }
        let decimals = LanesAxisMath.numberTicks(min: 0, max: 0.4).map(\.value)
        #expect(decimals.count >= 3 && LanesTestGeo.isRoundStep(decimals), "0..0.4: \(decimals)")
    }

    /// A dependency whose target starts before its source ends is still drawn, with its arrow on the bars.
    @Test func dependencyIntoBarThatStartsEarlierIsStillDrawn() throws {
        let scene = try FlowScene(source: """
            lanes
            unit ms
            cpu: CPU
            disk: Disk
            on cpu: P1 = 0..4, P2 = 4..7, P1 = 7..9
            on disk: Read = 2..5
            P1 -> Read
            """)
        #expect(scene.edges.count == 1)
        LanesTestGeo.assertArrowsJoinBarsAndAvoidText(scene, label: "early target")
    }

    /// Generated schedules keep every arrow clear of other bars, of each other, and of `at` lines.
    @Test func generatedSchedulesKeepArrowsClear() throws {
        for seed in 0..<300 {
            let source = Self.randomSchedule(seed: UInt64(seed))
            // Every dependency is drawn: no schedule is refused because of routing.
            let scene = try FlowScene(source: source)
            LanesTestGeo.assertArrowsClear(scene, label: "seed \(seed)")
            LanesTestGeo.assertArrowsJoinBarsAndAvoidText(scene, label: "seed \(seed)")
        }
    }

    @Test func laneTargetConnectsOneLanesBarToAnother() throws {
        let source = """
            lanes
            cpu: CPU
            disk: Disk
            on cpu: P1 = 0..4, P2 = 4..7
            on disk: Read = 5..7, P1 = 0..1
            cpu.P1 -> disk.Read
            """
        let scene = try FlowScene(source: source)
        #expect(scene.edges.count == 1)
    }
}

/// Random but repeatable histories: branches from any commit, branches from branches, and merges back into main.
enum LanesGitHistory {
    static func random(seed: UInt64, dense: Bool = false) -> String {
        var state = seed &* 2862933555777941757 &+ 3037000493
        func next(_ n: Int) -> Int {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Int((state >> 33) % UInt64(n))
        }
        var lines = ["lanes git", "on main: c0, c1"]
        var commits = ["c0", "c1"]
        var counter = 2
        let branches = dense ? 6 + next(4) : 2 + next(4)
        for b in 0..<branches {
            let from = commits[next(commits.count)]
            let count = 1 + next(3)
            let ids = (0..<count).map { "f\(b)x\($0)" }
            lines.append("branch f\(b) from \(from): " + ids.joined(separator: ", "))
            commits += ids
            if next(2) == 0 {
                lines.append("on main: c\(counter)")
                commits.append("c\(counter)")
                counter += 1
            }
            lines.append("on main: merge f\(b), c\(counter)")
            commits.append("c\(counter)")
            counter += 1
        }
        return lines.joined(separator: "\n")
    }
}

@Suite struct LanesGitTests {
    static let featureBranch = """
        lanes git
        on main: a, b
        branch feature from b: c, d
        on main: merge feature, e
        mark feature: accent
        mark merge-feature: good
        """

    static let twoBranches = """
        lanes git
        on main: a, b
        branch feat1 from b: c, d
        branch feat2 from b: e, f
        on main: merge feat2, g, merge feat1, h
        mark feat1: accent
        mark feat2: warn
        """

    static let branchFromBranch = """
        lanes git
        on main: a, b
        branch feature from b: c, d
        branch subfix from c: e, f
        on feature: merge subfix, g
        on main: merge feature, h
        mark subfix: bad
        """

    static let stepped = """
        lanes git
        on main: a, b
        step "Branch": Start feature work.
          branch feature from b: c
          mark feature: accent
        step "Continue": Add another commit.
          on feature: d
        step "Merge": Land feature on main.
          on main: merge feature as m1, e
          mark m1: good
        """

    static let longHistory: String = {
        var lines = ["lanes git", "on main: c1, c2, c3"]
        lines.append("branch feat-a from c2: a1, a2, a3, a4")
        lines.append("on main: c4, c5, merge feat-a, c6, c7")
        lines.append("branch feat-b from c5: b1, b2, b3")
        lines.append("on main: c8, merge feat-b, c9, c10, c11, c12")
        lines.append("mark feat-a: accent")
        return lines.joined(separator: "\n")
    }()

    @Test func allGitExamplesSatisfyLayoutInvariants() throws {
        let cases: [(String, String)] = [
            ("featureBranch", Self.featureBranch),
            ("twoBranches", Self.twoBranches),
            ("branchFromBranch", Self.branchFromBranch),
            ("stepped", Self.stepped),
            ("longHistory", Self.longHistory),
        ]
        for (name, source) in cases {
            let scene = try FlowScene(source: source)
            LanesTestGeo.assertTextInBoundsAndNoOverlap(scene, label: name)

            // Verify no two branch/fork/merge line segments share a collinear stretch.
            let lineMarks = scene.marks.indices.filter { scene.marks[$0].role == .line }
            let segGroups = lineMarks.map { LanesTestGeo.parseSegments(scene.steps.last!.marks[$0].d) }
            for i in segGroups.indices {
                for j in (i + 1)..<segGroups.count {
                    for s1 in segGroups[i] {
                        for s2 in segGroups[j] {
                            let shared = LanesTestGeo.sharedStretchLength(s1, s2)
                            let origin = LanesTestGeo.sameOrigin(segGroups[i], segGroups[j])
                            #expect(shared < 3.0 || origin, "\(name): git lines \(i) and \(j) share a \(shared) pt stretch")
                        }
                    }
                }
            }
        }
    }

    /// Lines of `lanes git` never share a stretch, never touch a commit they do not belong to, and cross only at right angles.
    static func assertGitLinesClear(_ scene: FlowScene, label: String) {
        let marks = scene.steps[0].marks
        var dots: [FlowPoint] = []
        var lines: [[LanesTestGeo.Seg]] = []
        for (i, mark) in scene.marks.enumerated() {
            if mark.role == .dot, let first = LanesTestGeo.parseSegments(marks[i].d).first {
                let r = 5.0
                dots.append(FlowPoint(x: first.a.x, y: first.a.y + r))
            } else if mark.role == .line {
                lines.append(LanesTestGeo.parseSegments(marks[i].d))
            }
        }
        for i in lines.indices {
            for j in lines.indices where j > i {
                for s1 in lines[i] {
                    for s2 in lines[j] {
                        let shared = LanesTestGeo.sharedStretchLength(s1, s2)
                        let origin = LanesTestGeo.sameOrigin(lines[i], lines[j])
                        #expect(shared < 3.0 || origin, "\(label): lines \(i) and \(j) share a \(shared) pt stretch")
                        if let p = LanesTestGeo.crossing(s1, s2) {
                            let onDot = dots.contains { hypot($0.x - p.x, $0.y - p.y) < 7 }
                            let perpendicular = LanesTestGeo.isPerpendicular(s1, s2)
                            #expect(onDot || perpendicular, "\(label): lines \(i) and \(j) cross at a shallow angle at \(p)")
                        }
                    }
                }
            }
        }
        // No git line runs through a commit label; a label may sit at its own commit's dot only.
        let labels: [LanesGeo.Box] = scene.marks.indices.compactMap { mi in
            let st = marks[mi]
            guard scene.marks[mi].role == .value, st.on, !st.text.isEmpty else { return nil }
            return LanesTestGeo.boxForMark(scene.marks[mi], st)
        }
        for (i, segs) in lines.enumerated() {
            for seg in segs {
                for box in labels {
                    #expect(!box.padded(-0.5).intersectsSegment(seg.a, seg.b), "\(label): line \(i) runs through a commit label at \(box)")
                }
            }
        }
        for (i, segs) in lines.enumerated() {
            for seg in segs {
                for dot in dots where hypot(dot.x - seg.a.x, dot.y - seg.a.y) > 0.5 && hypot(dot.x - seg.b.x, dot.y - seg.b.y) > 0.5 {
                    let d = LanesTestGeo.distance(dot, seg)
                    #expect(d > 6.5, "\(label): line \(i) passes \(d) pt from a commit at \(dot)")
                }
            }
        }
    }

    /// Forks from one commit keep the normal column width: no column is pushed apart to make room for a line.
    @Test func forkedHistoryKeepsNormalColumnWidth() throws {
        let scene = try FlowScene(source: """
            lanes git
            on main: a, b
            branch f1 from b: c
            branch f2 from b: d
            branch f3 from b: e
            branch f4 from b: g
            branch f5 from b: h
            on main: merge f1, merge f2, merge f3
            """)
        // Each commit dot starts its circle at x - radius, so the first point of every dot path gives its column.
        let xs = Set(scene.marks.indices.filter { scene.marks[$0].role == .dot }.compactMap { i in
            LanesTestGeo.parseSegments(scene.steps.last!.marks[i].d).first?.a.x.rounded()
        }).sorted()
        let steps = zip(xs, xs.dropFirst()).map { $1 - $0 }
        #expect(!steps.isEmpty && (steps.max() ?? 0) <= 57, "columns pushed apart: steps \(steps)")
    }

    /// Every history is drawn: no fork or merge is refused, and no line shares a stretch with another origin.
    @Test func generatedHistoriesKeepLinesClear() throws {
        for seed in 0..<200 {
            let scene = try FlowScene(source: LanesGitHistory.random(seed: UInt64(seed)))
            Self.assertGitLinesClear(scene, label: "history \(seed)")
        }
    }

    @Test func denseHistoriesKeepLinesClear() throws {
        for seed in 0..<80 {
            let scene = try FlowScene(source: LanesGitHistory.random(seed: UInt64(seed), dense: true))
            Self.assertGitLinesClear(scene, label: "dense history \(seed)")
        }
    }

    @Test func mergeNamingAndExplicitOverrideWork() throws {
        let scene = try FlowScene(source: """
            lanes git
            on main: a, b
            branch feat from b: c
            on main: merge feat, d
            on feat: e
            on main: merge feat as m2
            mark merge-feat: accent
            mark m2: good
            """)
        let dots = scene.marks.indices.filter { scene.marks[$0].role == .dot }
        #expect(dots.count == 7)
        let texts = scene.steps[0].marks.filter { !$0.text.isEmpty }.map(\.text)
        #expect(texts.contains("merge"))
        #expect(texts.contains("m2"))
    }

    @Test func commitToneOverridesBranchToneAndFocusWorks() throws {
        let scene = try FlowScene(source: """
            lanes git
            on main: a, b
            branch feat from b: c, d
            mark feat: accent
            mark c: good
            focus feat
            """)
        let dotMarks = scene.marks.indices.filter { scene.marks[$0].role == .dot }
        #expect(scene.steps[0].marks[dotMarks[0]].dim == true) // a on main
        #expect(scene.steps[0].marks[dotMarks[2]].tone == "good" && scene.steps[0].marks[dotMarks[2]].dim == false) // c overridden
        #expect(scene.steps[0].marks[dotMarks[3]].tone == "accent" && scene.steps[0].marks[dotMarks[3]].dim == false) // d inherits feat
    }

    @Test(arguments: [
        ("lanes git", 1, "at least one commit"),
        ("lanes git extra\non main: a", 1, "takes no extra words"),
        ("lanes git\nbranch f from nope: a", 2, "unknown commit"),
        ("lanes git\non main: merge main", 2, "into itself"),
        ("lanes git\non main: merge missing", 2, "unknown branch"),
        ("lanes git\non main: a, a", 2, "already declared"),
        ("lanes git\non main: a\nbranch main from a: b", 3, "already declared"),
    ] as [(String, Int, String)])
    func reportsGitErrorsByLine(source: String, line: Int, expected: String) {
        let issues = FlowForms.validate(source)
        #expect(issues.contains { $0.line == line && $0.message.contains(expected) }, "\(issues)")
    }
}

@Suite struct LanesSecurityAndFuzzTests {
    @Test func fuzzTruncatedAndShuffledInputsNeverCrash() {
        let seeds = [LanesTests.roundRobin, LanesTests.ganttDates, LanesTests.stepped, LanesGitTests.twoBranches, LanesGitTests.stepped]
        var rng: UInt64 = 0xCAFE_BABE_1234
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
            for _ in 0..<20 {
                let prefix = String(seed.prefix(next() % max(1, seed.count)))
                _ = FlowForms.parse(prefix)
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

    @Test func untrustedLabelsAreEscapedInHTML() throws {
        let payload = "</script><img src=x onerror=alert(1)>"
        let scene = try FlowScene(source: """
            lanes
            cpu: "\(payload)"
            on cpu: a: "\(payload)" = 0..5
            at 2: "\(payload)"
            """)
        let html = DiagramTemplate.flowDocument(scene)
        #expect(!html.contains("</script><img"))
        #expect(html.contains(#"\u003c\/script>"#))
    }

    @Test func largestScenesStayUnder2MB() throws {
        let lanesScene = try FlowScene(source: LanesBudgetsFixture.largestLanes())
        let lanesBytes = try JSONEncoder().encode(lanesScene).count
        #expect(lanesBytes < 2_000_000, "largest lanes JSON was \(lanesBytes) bytes")

        let gitScene = try FlowScene(source: LanesBudgetsFixture.largestGit())
        let gitBytes = try JSONEncoder().encode(gitScene).count
        #expect(gitBytes < 2_000_000, "largest lanes git JSON was \(gitBytes) bytes")
    }
}

enum LanesBudgetsFixture {
    static func largestLanes() -> String {
        var lines = ["lanes", "unit ms"]
        for i in 0..<16 { lines.append("l\(i): Lane \(i)") }
        for i in 0..<80 {
            let lane = i % 16
            let start = (i / 16) * 10
            lines.append("on l\(lane): b\(i) = \(start)..\(start + 6)")
        }
        for i in 0..<40 {
            lines.append("b\(i) -> b\((i + 17) % 80)")
        }
        for i in 0..<12 {
            let samples = (0..<32).map { ($0 + i) % 2 == 0 ? "0" : "1" }.joined(separator: ", ")
            lines.append("signal s\(i): Sig \(i) = \(samples)")
        }
        for i in 0..<12 {
            lines.append("at \(i * 4): M\(i)")
        }
        for s in 0..<30 {
            lines.append("step \"S\(s)\": Step \(s).")
            lines.append("  mark b\(s % 80): accent")
        }
        return lines.joined(separator: "\n")
    }

    static func largestGit() -> String {
        var lines = ["lanes git", "on main: c0, c1, c2"]
        for b in 1..<12 {
            lines.append("branch br\(b) from c\((b - 1) % 3): f\(b)a, f\(b)b, f\(b)c, f\(b)d")
        }
        lines.append("on main: merge br1, merge br2, merge br3")
        for s in 0..<40 {
            lines.append("step \"S\(s)\": Step \(s).")
            lines.append("  mark br\((s % 11) + 1): accent")
        }
        return lines.joined(separator: "\n")
    }
}
