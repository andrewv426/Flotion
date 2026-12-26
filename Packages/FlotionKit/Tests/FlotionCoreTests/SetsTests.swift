import Foundation
import Testing
@testable import FlotionCore

@Suite struct SetsTests {
    static let evenPrime = """
        sets
        universe: Ω
        a: Even
        b: Prime
        a & b: 2
        a only: 4, 6, 8
        b only: 3, 5, 7
        outside: 1, 9
        mark a & b: accent
        """

    static let threeAllEight = """
        sets
        universe: U
        a: Math
        b: CS
        c: Physics
        a only: 1
        b only: 2
        c only: 3
        a & b only: 4
        a & c only: 5
        b & c only: 6
        a & b & c: 7
        outside: 8
        """

    static let conditionalProb = """
        sets
        universe: Ω
        a: Rain
        b: Umbrella
        a only: 0.1
        a & b: 0.2
        b only: 0.3
        outside: 0.4
        step "Given B": Restrict attention to event B (umbrella).
          mark b: muted
          focus b
        step "And A": Within B, highlight A and B (later mark wins).
          mark a & b: accent
          tag a & b: P(A|B) = 2/5
        """

    static let inclusionExclusion = """
        sets
        a: A
        b: B
        a only: 3
        a & b: 2
        b only: 4
        step "Count A": Add everything in A.
          mark a: accent
        step "Add B": Add B; A & B gets shaded without double shading.
          mark b: accent
        step "Subtract overlap": Highlight A & B to remove the double count.
          mark a & b: warn
        """

    static let deMorgan = """
        sets
        universe: Ω
        a: A
        b: B
        c: C
        a only: 1
        b only: 2
        c only: 3
        outside: 4
        mark outside a | b: accent
        """

    static let mutuallyExclusive = """
        sets
        universe: Ω
        a: Roll 2
        b: Roll 5
        a apart b
        a only: 1/6
        b only: 1/6
        outside: 4/6
        mark a: accent
        mark b: good
        """

    static let subset = """
        sets
        universe: Ω
        a: Squares
        b: Rectangles
        a in b
        a & b: x = y
        b only: x ≠ y
        outside: circle
        mark a: accent
        """

    static let longSetNames = """
        sets
        a: Students taking calculus
        b: Students taking algorithms
        a & b: 14
        a only: 28
        b only: 19
        mark a & b: accent
        """

    static let longSmallestRegion = """
        sets
        a: Alpha
        b: Beta
        c: Gamma
        a only: 1
        b only: 2
        c only: 3
        a & b only: 4
        a & c only: 5
        b & c only: 6
        a & b & c: P(A∩B∩C) = 0.042
        """

    static let universeNamed = """
        sets
        universe: Sample space Ω
        a: Event A
        b: Event B
        a only: 0.35
        a & b: 0.15
        b only: 0.25
        outside: 0.25
        mark outside: muted
        """

    static let compositeThreeSets = """
        sets
        a: A
        b: B
        c: C
        a & b: P(A∩B) = 0.20
        a & b & c: 0.05
        a only: 0.30
        b only: 0.15
        c only: 0.25
        outside: 0.05
        mark a & b: accent
        """

    static let allExamples: [(String, String)] = [
        ("even-prime", evenPrime),
        ("three-all-eight", threeAllEight),
        ("conditional-prob", conditionalProb),
        ("inclusion-exclusion", inclusionExclusion),
        ("de-morgan", deMorgan),
        ("mutually-exclusive", mutuallyExclusive),
        ("subset", subset),
        ("long-set-names", longSetNames),
        ("long-smallest-region", longSmallestRegion),
        ("universe-named", universeNamed),
        ("composite-three-sets", compositeThreeSets),
    ]

    // MARK: Basic & Registry Tests

    @Test func guideExampleParses() {
        let parts = setsForm.guide.components(separatedBy: "Example:\n")
        #expect(parts.count == 2)
        let example = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
        let issues = FlowForms.validate(example)
        #expect(issues.isEmpty, "guide example failed: \(issues)")
    }

    @Test func orderIndependentRegionNamesMatch() throws {
        let s1 = try FlowScene(source: """
            sets
            a: A
            b: B
            a & b: 2
            mark b & a: accent
            """)
        let s2 = try FlowScene(source: """
            sets
            a: A
            b: B
            b & a: 2
            mark a & b: accent
            """)
        #expect(s1 == s2)
    }

    @Test func sceneRoundTripsThroughJSON() throws {
        let scene = try FlowScene(source: Self.conditionalProb)
        let data = try JSONEncoder().encode(scene)
        let decoded = try JSONDecoder().decode(FlowScene.self, from: data)
        #expect(decoded == scene)
    }

    @Test func laterMarkWinsWithZeroDoubleShadingAndNoSeams() throws {
        let scene = try FlowScene(source: """
            sets
            a: A
            b: B
            mark a: accent
            mark a & b: good
            """)
        let areas = scene.marks.enumerated().filter { $0.element.role == .area }.map(\.offset)
        let step0 = scene.steps[0].marks
        let activeAreas = areas.filter { step0[$0].on }
        #expect(activeAreas.count == 2, "expected one merged path per winning tone")
        let tones = Set(activeAreas.compactMap { step0[$0].tone })
        #expect(tones == ["accent", "good"])

        // When mark a & b is overridden by mark b: accent, both merge into ONE accent path (zero seams).
        let merged = try FlowScene(source: """
            sets
            a: A
            b: B
            mark a: accent
            mark b: accent
            """)
        let mAreas = merged.marks.enumerated().filter { $0.element.role == .area }.map(\.offset)
        let mActive = mAreas.filter { merged.steps[0].marks[$0].on }
        #expect(mActive.count == 1, "adjacent masks with same tone must merge into one seam-free path")
        #expect(merged.steps[0].marks[mActive[0]].tone == "accent")
    }

    @Test func compositeThreeSetContentsSitOutsideWithRegionName() throws {
        let scene = try FlowScene(source: Self.compositeThreeSets)
        let textMarks = scene.steps[0].marks.filter { $0.on && !$0.text.isEmpty }
        let compositeText = textMarks.first { $0.text.contains("P(A∩B) = 0.20") }
        #expect(compositeText != nil)
        #expect(compositeText!.text.contains("a & b:"), "composite contents must name their region")

        // Verify composite text lies strictly outside all three circle frames.
        let circles = extractCircles(from: scene)
        #expect(circles.count == 3)
        let p = FlowPoint(x: compositeText!.x, y: compositeText!.y)
        for c in circles {
            #expect(c.outside(p, margin: 2), "composite label must sit outside circles, not inside one sub-region")
        }
    }

    @Test func stepsSupportAllSharedVerbsAndDynamicDeclarations() throws {
        let scene = try FlowScene(source: """
            sets
            a: Even
            step "Add Prime": Introduce set B and overlap.
              b: Prime
              a & b: 2
              mark a & b: accent
            step "Rename and tag": Update labels and tag.
              set a: Even numbers
              set a & b: 2 only
              tag a: divisible by 2
              focus a & b
            step "Hide and show": Hide then restore the overlap.
              hide a & b
            step "Restore": Bring it back and clear tone.
              show a & b
              mark a & b: none
            """)
        #expect(scene.stepped && scene.steps.count == 4)
        let texts0 = scene.steps[0].marks.filter { $0.on && !$0.text.isEmpty }.map(\.text)
        #expect(texts0.contains("Even") && texts0.contains("Prime") && texts0.contains("2"))
        let texts1 = scene.steps[1].marks.filter { $0.on && !$0.text.isEmpty }.map(\.text)
        #expect(texts1.contains("Even numbers") && texts1.contains("2 only") && texts1.contains("divisible by 2"))
        let texts2 = scene.steps[2].marks.filter { $0.on && !$0.text.isEmpty }.map(\.text)
        #expect(!texts2.contains("2 only"))
        let texts3 = scene.steps[3].marks.filter { $0.on && !$0.text.isEmpty }.map(\.text)
        #expect(texts3.contains("2 only"))
        let areaTones3 = scene.marks.enumerated()
            .filter { $0.element.role == .area && scene.steps[3].marks[$0.offset].on }
            .compactMap { scene.steps[3].marks[$0.offset].tone }
        #expect(!areaTones3.contains("accent"))
    }

    // MARK: Real Geometry Verification (Point Sampling of Every Filled Region)

    @Test func sampledPointsMatchExactSetTheoryForFilledRegions() throws {
        let cases: [(name: String, source: String, expectedToneForMask: [Int: String])] = [
            ("2-set-a-and-b", """
                sets
                a: A
                b: B
                mark a & b: accent
                """, [0b11: "accent"]),
            ("2-set-a-only", """
                sets
                a: A
                b: B
                mark a only: good
                """, [0b01: "good"]),
            ("2-set-union", """
                sets
                a: A
                b: B
                mark a | b: warn
                """, [0b01: "warn", 0b10: "warn", 0b11: "warn"]),
            ("2-set-later-wins", """
                sets
                a: A
                b: B
                mark a: accent
                mark a & b: bad
                """, [0b01: "accent", 0b11: "bad"]),
            ("2-set-outside-complement", """
                sets
                universe: Ω
                a: A
                b: B
                mark outside a: muted
                """, [0b00: "muted", 0b10: "muted"]),
            ("3-set-de-morgan", Self.deMorgan, [0b000: "accent", 0b100: "accent"]),
            ("3-set-a-and-b-only", """
                sets
                a: A
                b: B
                c: C
                mark a & b only: accent
                """, [0b011: "accent"]),
            ("3-set-center", """
                sets
                a: A
                b: B
                c: C
                mark a & b & c: good
                """, [0b111: "good"]),
            ("3-set-a-and-b-whole", """
                sets
                a: A
                b: B
                c: C
                mark a & b: accent
                """, [0b011: "accent", 0b111: "accent"]),
            ("subset-b-only", """
                sets
                universe: Ω
                a: A
                b: B
                a in b
                mark b only: accent
                """, [0b10: "accent"]),
            ("3-set-one-apart", """
                sets
                a: A
                b: B
                c: C
                a apart b
                mark c: warn
                """, [0b100: "warn", 0b101: "warn", 0b110: "warn"]),
            ("3-set-a-inside-b", """
                sets
                a: A
                b: B
                c: C
                a in b
                mark a: good
                """, [0b011: "good", 0b111: "good"]),
            ("apart-both", """
                sets
                universe: Ω
                a: A
                b: B
                a apart b
                mark a: accent
                mark b: good
                """, [0b01: "accent", 0b10: "good"]),
        ]

        for (name, source, expected) in cases {
            let scene = try FlowScene(source: source)
            let circles = extractCircles(from: scene)
            let box = extractBox(from: scene)
            let areaPaths: [(tone: String, loops: [SVGPathLoop])] = scene.marks.enumerated()
                .filter { $0.element.role == .area && scene.steps[0].marks[$0.offset].on }
                .compactMap { idx, _ in
                    let st = scene.steps[0].marks[idx]
                    guard let tone = st.tone, !st.d.isEmpty else { return nil }
                    return (tone, parsePathLoops(st.d))
                }

            let bounds = box ?? FlowRect(x: scene.x + 8, y: scene.y + 8, w: scene.w - 16, h: scene.h - 16)
            var checked = 0
            var hits = 0
            let step = 4.0
            // Off the grid of arc vertices: a sample exactly on a vertex height makes the ray test ambiguous.
            var y = bounds.y + 2.37
            while y < bounds.y + bounds.h - 2 {
                var x = bounds.x + 2.37
                while x < bounds.x + bounds.w - 2 {
                    let p = FlowPoint(x: x, y: y)
                    // Skip points very close to a circle or box edge (0.6 pt rounding tolerance).
                    let nearCircle = circles.contains { abs($0.signedDistance(p)) < 0.8 }
                    let nearBox = box.map {
                        abs(p.x - $0.x) < 0.8 || abs(p.x - ($0.x + $0.w)) < 0.8 ||
                        abs(p.y - $0.y) < 0.8 || abs(p.y - ($0.y + $0.h)) < 0.8
                    } ?? false
                    if !nearCircle && !nearBox {
                        var mask = 0
                        for (i, c) in circles.enumerated() where c.contains(p) { mask |= (1 << i) }
                        let matchedTones = areaPaths.filter { winding(of: p, in: $0.loops) != 0 }.map(\.tone)
                        #expect(matchedTones.count <= 1, "\(name): double shading at (\(x), \(y)): \(matchedTones)")
                        let want = expected[mask]
                        let got = matchedTones.first
                        #expect(got == want, "\(name): at (\(x), \(y)) mask \(mask) expected \(String(describing: want)) got \(String(describing: got))")
                        if want != nil { hits += 1 }
                        checked += 1
                    }
                    x += step
                }
                y += step
            }
            #expect(checked > 500, "\(name): too few sample points (\(checked))")
            #expect(hits > 0, "\(name): expected at least one filled sample point")
        }
    }

    // MARK: Collision & Bounds Tests Across All Examples and Steps

    @Test func allExamplesHaveNoTextOverlapsNoLineCrossingsAndStayInBounds() throws {
        for (name, source) in Self.allExamples {
            let scene = try FlowScene(source: source)
            let circles = extractCircles(from: scene)
            for (stepIdx, step) in scene.steps.enumerated() {
                var boxes: [(text: String, x0: Double, y0: Double, x1: Double, y1: Double)] = []
                var leaders: [(idx: Int, pts: [FlowPoint])] = []

                for (idx, mark) in scene.marks.enumerated() {
                    let st = step.marks[idx]
                    guard st.on else { continue }
                    if mark.role == .leader, !st.d.isEmpty {
                        leaders.append((idx, parsePolyline(st.d)))
                    }
                    guard !st.text.isEmpty else { continue }
                    let isTitle = mark.role == .title
                    let fontSize = isTitle ? 14.0 : 12.0
                    let w = FlowText.width(st.text, size: fontSize, medium: isTitle)
                    let h = isTitle ? 14.0 : 12.0
                    let x0: Double
                    switch mark.anchor {
                    case "middle": x0 = st.x - w / 2
                    case "end": x0 = st.x - w
                    default: x0 = st.x
                    }
                    let y0 = st.y - h / 2
                    let x1 = x0 + w
                    let y1 = y0 + h

                    // 1. Inside viewBox.
                    #expect(x0 >= scene.x && x1 <= scene.x + scene.w && y0 >= scene.y && y1 <= scene.y + scene.h,
                            "\(name) step \(stepIdx): text '\(st.text)' leaves viewBox")

                    // 2. No circle line passes through any text box.
                    for (ci, c) in circles.enumerated() {
                        let cx = max(x0, min(c.cx, x1))
                        let cy = max(y0, min(c.cy, y1))
                        let closestDist = ((cx - c.cx) * (cx - c.cx) + (cy - c.cy) * (cy - c.cy)).squareRoot()
                        let corners = [
                            FlowPoint(x: x0, y: y0), FlowPoint(x: x1, y: y0),
                            FlowPoint(x: x1, y: y1), FlowPoint(x: x0, y: y1),
                        ]
                        var maxDist = 0.0
                        for pt in corners {
                            let dx = pt.x - c.cx, dy = pt.y - c.cy
                            let dist = (dx * dx + dy * dy).squareRoot()
                            if dist > maxDist { maxDist = dist }
                        }
                        let crosses = closestDist < c.r && maxDist > c.r
                        #expect(!crosses, "\(name) step \(stepIdx): circle \(ci) passes through '\(st.text)'")
                    }

                    boxes.append((st.text, x0, y0, x1, y1))
                }

                // 3. No two visible texts overlap.
                for i in boxes.indices {
                    for j in (i + 1)..<boxes.count {
                        let a = boxes[i], b = boxes[j]
                        let overlap = a.x0 < b.x1 && a.x1 > b.x0 && a.y0 < b.y1 && a.y1 > b.y0
                        #expect(!overlap, "\(name) step \(stepIdx): '\(a.text)' overlaps '\(b.text)'")
                    }
                }

                // 4. No leader line passes through any text box.
                for leader in leaders {
                    for s in 0..<max(0, leader.pts.count - 1) {
                        let a = leader.pts[s], b = leader.pts[s + 1]
                        for box in boxes {
                            let hit = segmentHitsRect(a, b, box.x0, box.y0, box.x1, box.y1)
                            #expect(!hit, "\(name) step \(stepIdx): leader \(leader.idx) crosses text '\(box.text)'")
                        }
                    }
                }
            }
        }
    }

    // MARK: Error Reporting Tests

    @Test(arguments: [
        ("sets", 1, "needs 2 or 3 sets"),
        ("sets extra\na: A\nb: B", 1, "takes no extra words"),
        ("sets\na: A", 2, "needs 2 or 3 sets"),
        ("sets\na: A\nb: B\nc: C\nd: D", 5, "at most 3 sets"),
        ("sets\na: A\na: B\nc: C", 3, "already declared on line 2"),
        ("sets\nonly: A\nb: B", 2, "reserved word"),
        ("sets\na: A\nb: B\nmark c: accent", 4, "unknown set `c`"),
        ("sets\na: A\nb: B\na apart b\na & b: 2", 5, "empty because `a` and `b` are apart"),
        ("sets\na: A\nb: B\na in b\na only: 2", 5, "empty because `a` is inside `b`"),
        ("sets\na: A\nb: B\na apart b\na in b", 5, "would have to be empty"),
        ("sets\na: A\nb: B\na in b\nb in a", 5, "each be inside the other"),
        ("sets\na: A\nb: B\na & b: 2\na & b: 3", 5, "already has contents"),
        ("sets\na: A\nb: B\na & b: 2\nb & a: 3", 5, "already has contents"),
        ("sets\na: A\nb: B\nmark a: green", 4, "did you mean `good`?"),
        ("sets\na: A\nb: B\nstep \"S\"\n  send a -> b: x", 5, "only works in `flow` and `sequence`"),
        ("sets\na: A\nb: B\nhide a", 4, "only works inside a step"),
        ("sets\na: A\nb: B\nstep \"S\"\n  set a & b: 2", 5, "has no contents yet"),
        ("sets\nuniverse: Ω\nuniverse: U\na: A\nb: B", 3, "already set"),
        ("sets\na: A\nb: B\na apart a", 4, "apart"),
        ("sets\na: A\nb: B\nunit %", 4, "not used in `sets`"),
        ("sets\na = 5\nb: B", 2, "does not take numbers"),
    ] as [(String, Int, String)])
    func reportsErrorsByLine(source: String, line: Int, expected: String) {
        let issues = FlowForms.validate(source)
        #expect(issues.contains { $0.line == line && $0.message.contains(expected) }, "got: \(issues)")
    }

    @Test func ordinaryWordUsedAsSetLabelWorks() throws {
        let scene = try FlowScene(source: """
            sets
            s1: only
            s2: outside
            s3: universe
            s1 & s2: ok
            """)
        let texts = scene.steps[0].marks.filter { $0.on && !$0.text.isEmpty }.map(\.text)
        #expect(texts.contains("only") && texts.contains("outside") && texts.contains("universe"))
    }

    // MARK: Fuzz & Security

    @Test func truncatedAndShuffledInputsNeverCrashOrOverflow() {
        var rng: UInt64 = 0x5E75_ABCD_1234
        func next() -> Int {
            rng = rng &* 6364136223846793005 &+ 1442695040888963407
            return Int((rng >> 33) & 0x7FFF_FFFF)
        }
        for (_, seed) in Self.allExamples {
            let lines = seed.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            for end in 0...lines.count {
                let (scene, _, _) = FlowForms.parse(lines.prefix(end).joined(separator: "\n"))
                if let scene {
                    #expect(scene.x.isFinite && scene.y.isFinite && scene.w.isFinite && scene.h.isFinite)
                }
            }
            for _ in 0..<20 {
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

    @Test func deeplyNestedAndHugeRegionExpressionsAreRejectedQuickly() {
        let deep = String(repeating: "(", count: 50) + "a" + String(repeating: ")", count: 50)
        let issues1 = FlowForms.validate("sets\na: A\nb: B\n\(deep): x")
        #expect(!issues1.isEmpty)

        let huge = Array(repeating: "a", count: 300).joined(separator: " & ")
        let issues2 = FlowForms.validate("sets\na: A\nb: B\n\(huge): x")
        #expect(!issues2.isEmpty)
    }

    // MARK: SVG Parsing Helpers for Real Geometry Tests

    private enum SVGSeg {
        case line(FlowPoint, FlowPoint)
        case arc(FlowPoint, FlowPoint, r: Double, largeArc: Int, sweep: Int)
    }
    private struct SVGPathLoop {
        var segments: [SVGSeg]
    }

    // MARK: Placement of Values, Tags and Leaders

    static let conditionalProbability = """
        sets
        universe: Ω
        a: Rain
        b: Umbrella
        a only: 0.1
        a & b: 0.2
        b only: 0.3
        outside: 0.4
        step "Given B": Restrict attention to event B (umbrella).
          mark b: muted
          focus b
        step "And A": Within B, highlight A and B (later mark wins).
          mark a & b: accent
          tag a & b: P(A|B) = 2/5
        """

    /// Center points of every visible mark with this text at this step.
    private func textCenters(_ scene: FlowScene, step: Int, text: String) -> [FlowPoint] {
        scene.marks.enumerated().compactMap { idx, _ in
            let st = scene.steps[step].marks[idx]
            guard st.on, st.text == text else { return nil }
            return FlowPoint(x: st.x, y: st.y)
        }
    }

    private func visibleLeaders(_ scene: FlowScene, step: Int) -> [[FlowPoint]] {
        scene.marks.enumerated().compactMap { idx, mark in
            let st = scene.steps[step].marks[idx]
            guard mark.role == .leader, st.on, !st.d.isEmpty else { return nil }
            return parsePolyline(st.d)
        }
    }

    /// Where the two circles cross, computed from the circle equations.
    private func crossingPoints(_ a: SetsCircle, _ b: SetsCircle) -> [FlowPoint] {
        let dx = b.cx - a.cx, dy = b.cy - a.cy
        let d = (dx * dx + dy * dy).squareRoot()
        guard d > 0, d < a.r + b.r, d > abs(a.r - b.r) else { return [] }
        let along = (a.r * a.r - b.r * b.r + d * d) / (2 * d)
        let h = (a.r * a.r - along * along).squareRoot()
        let bx = a.cx + along * dx / d, by = a.cy + along * dy / d
        return [FlowPoint(x: bx - h * dy / d, y: by + h * dx / d), FlowPoint(x: bx + h * dy / d, y: by - h * dx / d)]
    }

    private func distance(_ p: FlowPoint, toPolyline pts: [FlowPoint]) -> Double {
        var best = Double.greatestFiniteMagnitude
        for i in 0..<max(0, pts.count - 1) {
            let a = pts[i], b = pts[i + 1]
            let dx = b.x - a.x, dy = b.y - a.y
            let len2 = dx * dx + dy * dy
            let t = len2 > 0 ? max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / len2)) : 0
            best = min(best, ((p.x - a.x - t * dx) * (p.x - a.x - t * dx) + (p.y - a.y - t * dy) * (p.y - a.y - t * dy)).squareRoot())
        }
        return best
    }

    /// How many circle boundaries a polyline crosses, found by sampling the inside/outside state.
    private func boundaryCrossings(_ pts: [FlowPoint], circles: [SetsCircle]) -> Int {
        var crossings = 0
        var last: [Bool]?
        for i in 0..<max(0, pts.count - 1) {
            for s in 0...200 {
                let t = Double(s) / 200
                let p = FlowPoint(x: pts[i].x + (pts[i + 1].x - pts[i].x) * t, y: pts[i].y + (pts[i + 1].y - pts[i].y) * t)
                let inside = circles.map { $0.contains(p) }
                if let prev = last, prev != inside {
                    crossings += zip(prev, inside).filter { $0 != $1 }.count
                }
                last = inside
            }
        }
        return crossings
    }

    @Test func valueStaysInsideWhileOnlyItsTagMovesOutside() throws {
        let scene = try FlowScene(source: Self.conditionalProbability)
        let circles = extractCircles(from: scene)
        #expect(circles.count == 2)
        guard circles.count == 2 else { return }

        var values: [FlowPoint] = []
        for step in 0..<2 {
            let found = textCenters(scene, step: step, text: "0.2")
            #expect(found.count == 1, "step \(step): exactly one 0.2")
            guard let v = found.first else { continue }
            #expect(circles[0].contains(v, margin: 3) && circles[1].contains(v, margin: 3),
                    "step \(step): 0.2 stays inside both circles")
            values.append(v)
        }
        #expect(values.count == 2 && values[0].x == values[1].x && values[0].y == values[1].y,
                "0.2 does not jump between steps")

        let tag = textCenters(scene, step: 1, text: "P(A|B) = 2/5")
        #expect(tag.count == 1, "the tag is shown in step 2")
        if let t = tag.first {
            #expect(!circles[0].contains(t) && !circles[1].contains(t), "the tag sits outside both circles")
        }
        #expect(textCenters(scene, step: 0, text: "P(A|B) = 2/5").isEmpty, "the tag is not shown before its step")
        #expect(visibleLeaders(scene, step: 1).count == 1, "the tag has exactly one leader")
    }

    @Test func tagLeaderEndsInsideItsRegionAndSkirtsTheCircleCrossing() throws {
        let scene = try FlowScene(source: Self.conditionalProbability)
        let circles = extractCircles(from: scene)
        guard circles.count == 2, let leader = visibleLeaders(scene, step: 1).first, let end = leader.last else {
            Issue.record("expected two circles and one leader")
            return
        }
        #expect(circles[0].contains(end, margin: 2) && circles[1].contains(end, margin: 2),
                "the leader ends inside both circles, in the overlap")
        for crossing in crossingPoints(circles[0], circles[1]) {
            let d = distance(crossing, toPolyline: leader)
            #expect(d >= 4, "the leader passes \(d) pt from the circle crossing, expected at least 4")
        }
        #expect(boundaryCrossings(leader, circles: circles) <= 2,
                "the leader enters the overlap by at most one circle edge per circle")
    }

    @Test func longLabelsAndContentsAreReportedNotDrawn() {
        let long = String(repeating: "x", count: 250)
        let contents = FlowForms.validate("sets\na: A\nb: B\na only: \(long)")
        #expect(contents.contains { $0.line == 4 && $0.message.contains("too long") }, "got: \(contents)")
        let label = FlowForms.validate("sets\na: \(long)\nb: B")
        #expect(label.contains { $0.line == 2 && $0.message.contains("too long") }, "got: \(label)")
        let verb = FlowForms.validate("sets\na: A\nb: B\nstep \"S\"\n  tag a only: \(long)")
        #expect(verb.contains { $0.line == 5 && $0.message.contains("too long") }, "got: \(verb)")
    }

    @Test func outsideUniverseAndOnlyKeepTheirMeaningAsContentsAndNames() throws {
        // `outside` is a region, `universe` names the box, and `only` is reserved as a set id.
        let scene = try FlowScene(source: """
            sets
            universe: Sample Ω
            a: A
            b: B
            outside: 0.4
            a only: only
            """)
        #expect(textCenters(scene, step: 0, text: "0.4").count == 1)
        #expect(textCenters(scene, step: 0, text: "only").count == 1)
        #expect(scene.steps[0].marks.contains { $0.text == "Sample Ω" }, "the universe name is drawn")

        let issues = FlowForms.validate("sets\nonly: A\nb: B")
        #expect(issues.contains { $0.line == 2 && $0.message.contains("reserved word") }, "got: \(issues)")
    }

    private func extractCircles(from scene: FlowScene) -> [SetsCircle] {
        scene.marks.enumerated().compactMap { idx, mark in
            guard mark.role == .frame, mark.anchor == "middle" else { return nil }
            let d = scene.steps[0].marks[idx].d
            return parseCircle(d)
        }
    }

    private func extractBox(from scene: FlowScene) -> FlowRect? {
        guard let idx = scene.marks.firstIndex(where: { $0.role == .frame && $0.anchor == "start" }) else { return nil }
        let pts = parsePolyline(scene.steps[0].marks[idx].d)
        guard pts.count >= 4 else { return nil }
        let xs = pts.map(\.x), ys = pts.map(\.y)
        return FlowRect(x: xs.min()!, y: ys.min()!, w: xs.max()! - xs.min()!, h: ys.max()! - ys.min()!)
    }

    private func parseCircle(_ d: String) -> SetsCircle? {
        let nums = d.split(whereSeparator: { !$0.isNumber && $0 != "." && $0 != "-" }).compactMap { Double($0) }
        guard nums.count >= 8 else { return nil }
        // M cx,cy-r A r,r 0 1 1 cx,cy+r ...
        let cx = nums[0], topY = nums[1], r = nums[2]
        return SetsCircle(cx: cx, cy: topY + r, r: r)
    }

    private func parsePolyline(_ d: String) -> [FlowPoint] {
        let tokens = d.replacingOccurrences(of: "Z", with: "").split(whereSeparator: { $0 == "M" || $0 == "L" })
        return tokens.compactMap { part in
            let nums = part.split(separator: ",").compactMap { Double($0) }
            return nums.count == 2 ? FlowPoint(x: nums[0], y: nums[1]) : nil
        }
    }

    private func parsePathLoops(_ d: String) -> [SVGPathLoop] {
        var loops: [SVGPathLoop] = []
        var segs: [SVGSeg] = []
        var start = FlowPoint(x: 0, y: 0)
        var cur = FlowPoint(x: 0, y: 0)

        let scanner = Scanner(string: d)
        scanner.charactersToBeSkipped = CharacterSet(charactersIn: " ,\t\n\r")
        while !scanner.isAtEnd {
            let cmd = scanner.scanCharacters(from: CharacterSet(charactersIn: "MLAZ"))
            guard let cmd else { break }
            for ch in cmd {
                switch ch {
                case "M":
                    if let x = scanner.scanDouble(), let y = scanner.scanDouble() {
                        start = FlowPoint(x: x, y: y); cur = start; segs = []
                    }
                case "L":
                    if let x = scanner.scanDouble(), let y = scanner.scanDouble() {
                        let next = FlowPoint(x: x, y: y)
                        segs.append(.line(cur, next)); cur = next
                    }
                case "A":
                    if let rx = scanner.scanDouble(), let _ = scanner.scanDouble(),
                       let _ = scanner.scanDouble(), let la = scanner.scanInt(),
                       let sw = scanner.scanInt(), let x = scanner.scanDouble(), let y = scanner.scanDouble() {
                        let next = FlowPoint(x: x, y: y)
                        segs.append(.arc(cur, next, r: rx, largeArc: la, sweep: sw)); cur = next
                    }
                case "Z":
                    if cur.x != start.x || cur.y != start.y {
                        segs.append(.line(cur, start))
                    }
                    loops.append(SVGPathLoop(segments: segs)); segs = []
                default:
                    break
                }
            }
        }
        return loops
    }

    /// Standard winding number by flattening arcs into short chords.
    private func winding(of p: FlowPoint, in loops: [SVGPathLoop]) -> Int {
        var total = 0
        for loop in loops {
            for seg in loop.segments {
                switch seg {
                case .line(let a, let b):
                    total += edgeWinding(p, a, b)
                case .arc(let a, let b, let r, let la, let sw):
                    let pts = flattenArc(from: a, to: b, r: r, largeArc: la, sweep: sw)
                    for i in 0..<(pts.count - 1) {
                        total += edgeWinding(p, pts[i], pts[i + 1])
                    }
                }
            }
        }
        return total
    }

    private func edgeWinding(_ p: FlowPoint, _ a: FlowPoint, _ b: FlowPoint) -> Int {
        if a.y <= p.y {
            if b.y > p.y && cross(a, b, p) > 0 { return 1 }
        } else {
            if b.y <= p.y && cross(a, b, p) < 0 { return -1 }
        }
        return 0
    }

    private func cross(_ a: FlowPoint, _ b: FlowPoint, _ p: FlowPoint) -> Double {
        (b.x - a.x) * (p.y - a.y) - (p.x - a.x) * (b.y - a.y)
    }

    private func flattenArc(from a: FlowPoint, to b: FlowPoint, r: Double, largeArc: Int, sweep: Int) -> [FlowPoint] {
        let dx = b.x - a.x, dy = b.y - a.y
        let dist = (dx * dx + dy * dy).squareRoot()
        guard dist > 1e-6 else { return [a, b] }
        let rr = max(r, dist / 2)
        let midX = (a.x + b.x) / 2, midY = (a.y + b.y) / 2
        let h = max(0, rr * rr - (dist / 2) * (dist / 2)).squareRoot()
        let ux = -dy / dist, uy = dx / dist
        let sign = (largeArc == sweep) ? -1.0 : 1.0
        let cx = midX + sign * h * ux
        let cy = midY + sign * h * uy
        let a0 = atan2(a.y - cy, a.x - cx)
        var a1 = atan2(b.y - cy, b.x - cx)
        var delta = a1 - a0
        if sweep == 1 && delta <= 0 { delta += 2 * .pi }
        if sweep == 0 && delta >= 0 { delta -= 2 * .pi }
        a1 = a0 + delta
        let steps = max(8, Int(ceil(abs(delta) / 0.1)))
        return (0...steps).map { i in
            let t = a0 + (a1 - a0) * Double(i) / Double(steps)
            return FlowPoint(x: cx + rr * cos(t), y: cy + rr * sin(t))
        }
    }

    private func segmentHitsRect(_ a: FlowPoint, _ b: FlowPoint, _ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double) -> Bool {
        let dx = b.x - a.x, dy = b.y - a.y
        var t0 = 0.0, t1 = 1.0
        let p = [-dx, dx, -dy, dy]
        let q = [a.x - x0, x1 - a.x, a.y - y0, y1 - a.y]
        for i in 0..<4 {
            if abs(p[i]) < 1e-12 {
                if q[i] < 0 { return false }
            } else {
                let t = q[i] / p[i]
                if p[i] < 0 {
                    if t > t1 { return false }
                    if t > t0 { t0 = t }
                } else {
                    if t < t0 { return false }
                    if t < t1 { t1 = t }
                }
            }
        }
        return t0 <= t1
    }
}
