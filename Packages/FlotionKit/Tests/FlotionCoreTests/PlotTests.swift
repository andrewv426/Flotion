import Foundation
import Testing
@testable import FlotionCore

@Suite struct FlowExprTests {
    private func eval(_ raw: String, x: Double = 0) throws -> Double {
        let parsed = FlowExpr.parse(raw, line: 1)
        #expect(parsed.issue == nil, "unexpected issue for `\(raw)`: \(String(describing: parsed.issue))")
        return try #require(parsed.expr).evaluate(x: x)
    }

    @Test func respectsPrecedenceAndAssociativity() throws {
        // -x^2 is -(x^2), not (-x)^2.
        #expect(abs(try eval("-x^2", x: 3) - (-9.0)) < 1e-12)
        #expect(abs(try eval("(-x)^2", x: 3) - 9.0) < 1e-12)
        // Right-associative ^.
        #expect(abs(try eval("2^3^2") - 512.0) < 1e-12)
        #expect(abs(try eval("2^-3") - 0.125) < 1e-12)
        #expect(abs(try eval("-2^-3") - (-0.125)) < 1e-12)
        #expect(abs(try eval("1 + 2 * 3 - 4 / 2") - 5.0) < 1e-12)
    }

    @Test func evaluatesConstantsAndAllListedFunctions() throws {
        #expect(abs(try eval("pi") - Double.pi) < 1e-12)
        #expect(abs(try eval("e") - exp(1.0)) < 1e-12)
        #expect(abs(try eval("exp(1)") - exp(1.0)) < 1e-12)
        #expect(abs(try eval("ln(e)") - 1.0) < 1e-12)
        #expect(abs(try eval("log2(8)") - 3.0) < 1e-12)
        #expect(abs(try eval("sqrt(9)") - 3.0) < 1e-12)
        #expect(abs(try eval("abs(-4.5)") - 4.5) < 1e-12)
        #expect(abs(try eval("sin(pi/2)") - 1.0) < 1e-12)
        #expect(abs(try eval("cos(0)") - 1.0) < 1e-12)
        #expect(abs(try eval("tan(0)")) < 1e-12)
        #expect(abs(try eval("floor(3.9)") - 3.0) < 1e-12)
        #expect(abs(try eval("min(3, -1)") - (-1.0)) < 1e-12)
        #expect(abs(try eval("max(3, -1)") - 3.0) < 1e-12)
        #expect(abs(try eval("fact(5)") - 120.0) < 1e-12)
        #expect(abs(try eval("fact(0)") - 1.0) < 1e-12)
        let n0 = 1.0 / (2.0 * Double.pi).squareRoot()
        #expect(abs(try eval("normal(0, 0, 1)") - n0) < 1e-12)
        #expect(abs(try eval("normal(x, 2, 0.5)", x: 2) - (n0 / 0.5)) < 1e-12)
    }

    @Test func returnsNonFiniteOnDomainErrors() throws {
        #expect(!(try eval("1/x", x: 0)).isFinite)
        #expect(!(try eval("ln(x)", x: 0)).isFinite)
        #expect(!(try eval("ln(x)", x: -2)).isFinite)
        #expect(!(try eval("log2(x)", x: -1)).isFinite)
        #expect(!(try eval("sqrt(x)", x: -1)).isFinite)
        #expect(!(try eval("fact(-1)")).isFinite)
        #expect(!(try eval("normal(x, 0, 0)", x: 0)).isFinite)
    }

    @Test(arguments: [
        ("2x", "2*x"),
        ("2(x + 1)", "2*(...)"),
        ("(x + 1)2", "*"),
        ("3pi", "3*pi"),
        ("foo(x)", "unknown function"),
        ("sinn(x)", "did you mean `sin`?"),
        ("sin(x, 1)", "1 argument"),
        ("min(1)", "2 arguments"),
        ("normal(x, 0)", "3 arguments"),
        ("sin", "parentheses"),
        ("unknown", "unknown name"),
        ("1 +", "unexpected end"),
        ("((x)", "missing `)`"),
    ] as [(String, String)])
    func rejectsBadExpressionsWithHelpfulErrors(raw: String, expected: String) {
        let parsed = FlowExpr.parse(raw, line: 4)
        #expect(parsed.expr == nil)
        #expect(parsed.issue?.line == 4)
        #expect(parsed.issue?.message.contains(expected) == true, "\(String(describing: parsed.issue))")
    }

    @Test func enforcesLengthAndDepthLimits() {
        let tooLong = String(repeating: "1+", count: 160) + "1"
        #expect(FlowExpr.parse(tooLong, line: 1).issue?.message.contains("too long") == true)

        let tooDeep = String(repeating: "(", count: 40) + "x" + String(repeating: ")", count: 40)
        #expect(FlowExpr.parse(tooDeep, line: 1).issue?.message.contains("too deeply") == true)
    }
}

@Suite struct PlotAxesTests {
    @Test func producesFourToSevenRoundTicksWithoutNoise() {
        for (lo, hi) in [(0.0, 10.0), (0.0, 0.45), (-3.0, 3.0), (12.0, 97.0), (0.001, 0.008)] {
            let sc = PlotAxes.scale(min: lo, max: hi, fixed: false)
            #expect((4...7).contains(sc.ticks.count), "range \(lo)..\(hi) gave \(sc.ticks.count) ticks: \(sc.ticks)")
            let labels = sc.ticks.map { PlotAxes.formatTick($0, step: sc.step) }
            for label in labels {
                #expect(!label.contains("000000") && !label.contains("999999"), "noisy tick: \(label)")
            }
        }
        #expect(PlotAxes.formatTick(-0.0, step: 0.1) == "0")
        #expect(PlotAxes.formatTick(0.30000000000000004, step: 0.1) == "0.3")
    }

    @Test func clipsSegmentsAndPolygonsToPlotRect() {
        let rect = PlotAxes.Rect(x: 10, y: 10, w: 100, h: 100)
        let seg = PlotAxes.clipSegment(x0: 0, y0: 60, x1: 200, y1: 60, to: rect)
        #expect(seg?.x0 == 10 && seg?.x1 == 110 && seg?.y0 == 60 && seg?.y1 == 60)
        #expect(PlotAxes.clipSegment(x0: 0, y0: 0, x1: 5, y1: 5, to: rect) == nil)

        let poly = PlotAxes.clipPolygon([(0, 0), (120, 0), (120, 120), (0, 120)], to: rect)
        #expect(poly.count == 4)
        for p in poly {
            #expect(p.x >= 10 && p.x <= 110 && p.y >= 10 && p.y <= 110)
        }
    }
}

/// Checks layout invariants visible to a reader: no two visible texts overlap, and no text leaves the viewBox.
private func assertReadableLayout(_ source: String, label: String) throws {
    let scene = try FlowScene(source: source)
    #expect(scene.x.isFinite && scene.y.isFinite && scene.w.isFinite && scene.h.isFinite, "\(label): non-finite bounds")
    #expect(scene.w > 0 && scene.h > 0, "\(label): empty bounds")

    for (stepIdx, step) in scene.steps.enumerated() {
        var rects: [(text: String, role: FlowScene.Mark.Role, rect: PlotAxes.Rect)] = []
        for (markIdx, m) in scene.marks.enumerated() {
            let st = step.marks[markIdx]
            guard st.on, !st.text.isEmpty else { continue }
            let size: Double = m.role == .title ? 14 : 12
            let medium = m.role == .title
            let w = FlowText.width(st.text, size: size, medium: medium)
            let h = size
            let x: Double
            switch m.anchor {
            case "end": x = st.x - w
            case "middle": x = st.x - w / 2
            default: x = st.x
            }
            let r = PlotAxes.Rect(x: x, y: st.y - h / 2, w: w, h: h)
            #expect(r.left >= scene.x - 1 && r.right <= scene.x + scene.w + 1,
                    "\(label) step \(stepIdx): `\(st.text)` leaves viewBox horizontally (\(r.left)..\(r.right) vs \(scene.x)..\(scene.x + scene.w))")
            #expect(r.top >= scene.y - 1 && r.bottom <= scene.y + scene.h + 1,
                    "\(label) step \(stepIdx): `\(st.text)` leaves viewBox vertically (\(r.top)..\(r.bottom) vs \(scene.y)..\(scene.y + scene.h))")
            rects.append((st.text, m.role, r))
        }
        for i in 0..<rects.count {
            for j in (i + 1)..<rects.count {
                let a = rects[i], b = rects[j]
                if a.rect.intersects(b.rect, pad: -0.5) {
                    Issue.record("\(label) step \(stepIdx): `\(a.text)` (\(a.role)) overlaps `\(b.text)` (\(b.role))")
                }
            }
        }
    }
}

@Suite struct PlotFormTests {
    static let normalDensity = """
        plot
        x: z = -3..3
        y: Density = 0..0.45
        curve f: Normal = normal(x, 0, 1)
        area p: 68% = f, -1..1
        rule m: Mean = x 0
        mark p: accent
        """

    static let dieCDF = """
        plot
        x: Outcome = 0..7
        y: P(X <= x) = 0..1.1
        stairs c: CDF = (0, 0), (1, 0.167), (2, 0.333), (3, 0.5), (4, 0.667), (5, 0.833), (6, 1), (7, 1)
        """

    static let throughputKnee = """
        plot
        x: Load (req/s) = 0..10
        y: Throughput (req/s) = 0..100
        line t: Measured = (0, 0), (2, 32), (4, 62), (6, 86), (8, 92), (10, 88)
        rule k: Knee = x 6
        mark k: warn
        tag t: saturates near 6
        """

    static let scatterFit = """
        plot
        x: Context (KB) = 0..12
        y: Latency (ms) = 0..40
        points s: Runs = (1, 4), (2, 8), (4, 13), (5, 17), (7, 22), (9, 30), (11, 35)
        line fit: Fit = (0, 2), (12, 38)
        mark fit: accent
        step "Data": Measure latency across context sizes.
          hide fit
        step "Linear fit": Overlay the fitted line.
          show fit
          focus fit
        """

    static let areaBetween = """
        plot
        x: t = 0..4
        y: Value = 0..5
        curve f: Upper = 2 + 0.5*x
        curve g: Lower = 0.5 + 0.2*x
        area d: Gap = f, g, 1..3
        mark d: accent
        """

    static let steppedCurve = """
        plot
        x: z = -4..4
        y: Density = 0..0.5
        curve f: N(0, 1) = normal(x, 0, 1)
        step "Standard": Mean 0, standard deviation 1.
        step "Shifted": Shift the mean to 1.
          set f: N(1, 1) = normal(x, 1, 1)
          mark f: accent
        """

    @Test func allPlotExamplesRenderCleanlyWithoutOverlap() throws {
        for (name, src) in [
            ("normal", Self.normalDensity),
            ("dieCDF", Self.dieCDF),
            ("knee", Self.throughputKnee),
            ("scatter", Self.scatterFit),
            ("between", Self.areaBetween),
            ("steppedCurve", Self.steppedCurve),
        ] {
            try assertReadableLayout(src, label: name)
        }
    }

    @Test func curveBreaksAtVerticalAsymptoteAndDomainGap() throws {
        let recip = try FlowScene(source: """
            plot
            x: x = -4..4
            y: y = -5..5
            curve f: 1/x = 1/x
            """)
        let lineIdx = try #require(recip.marks.indices.first { recip.marks[$0].role == .line && recip.steps[0].marks[$0].d.filter({ $0 == "L" }).count > 2 })
        let d = recip.steps[0].marks[lineIdx].d
        let mCount = d.filter { $0 == "M" }.count
        #expect(mCount >= 2, "1/x should break across the asymptote at x=0, got \(mCount) subpaths")

        let logCurve = try FlowScene(source: """
            plot
            x: x = -2..4
            y: y = -3..2
            curve f: ln = ln(x)
            """)
        let logIdx = try #require(logCurve.marks.indices.first { logCurve.marks[$0].role == .line && logCurve.steps[0].marks[$0].d.filter({ $0 == "L" }).count > 2 })
        #expect(!logCurve.steps[0].marks[logIdx].d.isEmpty)
    }

    @Test func curveKeepsSamePathCommandsAcrossSteps() throws {
        let scene = try FlowScene(source: Self.steppedCurve)
        let curveSlot = try #require(scene.marks.indices.first { idx in
            scene.marks[idx].role == .line && scene.steps[0].marks[idx].d.filter({ $0 == "L" }).count > 50
        })
        let l0 = scene.steps[0].marks[curveSlot].d.filter { $0 == "M" || $0 == "L" }
        let l1 = scene.steps[1].marks[curveSlot].d.filter { $0 == "M" || $0 == "L" }
        #expect(l0 == l1, "continuous curve should keep identical path command structure for morphing")
    }

    @Test func stairsDrawsOpenAndClosedDotsWhenTwelveOrFewer() throws {
        let scene = try FlowScene(source: Self.dieCDF)
        let dots = scene.marks.indices.filter { scene.marks[$0].role == .dot && scene.steps[0].marks[$0].on }
        let opens = scene.marks.indices.filter { scene.marks[$0].role == .frame && scene.steps[0].marks[$0].on }
        #expect(dots.count == 1 && opens.count == 1)
        #expect(scene.steps[0].marks[dots[0]].d.filter({ $0 == "M" }).count == 8)
        #expect(scene.steps[0].marks[opens[0]].d.filter({ $0 == "M" }).count == 7)
    }

    @Test func clipsMarksOutsideFixedRangeInGeometry() throws {
        let scene = try FlowScene(source: """
            plot
            x: x = 0..10
            y: y = 0..10
            points p: Out = (-5, 5), (5, 5), (15, 5), (5, 20)
            """)
        let dotIdx = try #require(scene.marks.indices.first { scene.marks[$0].role == .dot })
        let d = scene.steps[0].marks[dotIdx].d
        #expect(d.filter({ $0 == "M" }).count == 1, "only the in-range point (5, 5) should draw")
    }

    @Test(arguments: [
        ("plot", 1, "at least one series"),
        ("plot\ncurve f = x^2", 2, "needs an x range"),
        ("plot\nx: X = 5..2\nline a = (0, 0), (1, 1)", 2, "must increase"),
        ("plot\narea p = missing, 0..1", 2, "unknown series"),
        ("plot\npoints p = (0, 1)\narea a = p, 0..1", 3, "curve` or `line"),
        ("plot\nx: X = 0..5\ncurve f = normal(x, 0, 1)\nstep \"S\"\n  set f = (0, 1), (2, 3)", 5, "math expression"),
        ("plot\nline a = (0, 1), (2, 3)\nstep \"S\"\n  set a = x^2", 4, "points written"),
        ("plot\nrule r = z 3", 2, "takes `x` or `y`"),
        ("plot\nline a = (0, 1)\nline a = (1, 2)", 3, "already declared"),
        ("plot\nline a = (0, 1)\nstep \"S\"\n  send a -> a: hi", 4, "only works in `flow` and `sequence`"),
    ] as [(String, Int, String)])
    func reportsPlotErrorsByLine(source: String, line: Int, expected: String) {
        let issues = FlowForms.validate(source)
        #expect(issues.contains { $0.line == line && $0.message.contains(expected) }, "\(issues)")
    }

    @Test func rejectsTooManySeriesAndPoints() {
        let nineSeries = (["plot"] + (1...9).map { "line s\($0) = (0, \($0)), (1, \($0))" }).joined(separator: "\n")
        #expect(FlowForms.validate(nineSeries).contains { $0.message.contains("at most 8 series") })

        let pts = (0...200).map { "(\($0), \($0))" }.joined(separator: ", ")
        #expect(FlowForms.validate("plot\npoints p = \(pts)").contains { $0.message.contains("at most 200 points") })
    }
}

@Suite struct PlotBarsTests {
    static let binomial = """
        plot bars
        unit %
        k0: 0 = 1.6
        k1: 1 = 9.4
        k2: 2 = 23.4
        k3: 3 = 31.3
        k4: 4 = 23.4
        k5: 5 = 9.4
        k6: 6 = 1.6
        mark k3: accent
        """

    static let groupedDisk = """
        plot bars
        unit ms
        axes Read, Write
        a: Disk = 8, 12
        b: SSD = 1, 2
        mark b: accent
        """

    static let negativeDelta = """
        plot bars
        unit %
        a: Cache = 14
        b: Syscall = -6
        c: Page = -11
        d: Idle = 8
        mark b: bad
        mark a: good
        """

    static let longLabels = """
        plot bars
        unit ms
        l1: L1 instruction cache hit = 1
        l2: L2 unified cache hit = 4
        dram: Main memory DRAM read = 80
        ssd: NVMe SSD page read = 2000
        """

    static let steppedBars = """
        plot bars
        unit h
        sleep: Sleep = 8
        study: Study = 4
        other: Other = 12
        step "Normal": Regular weekday.
        step "Exam week": Study rises.
          set study = 9
          set sleep = 5
          mark study: accent
        """

    @Test func allBarExamplesRenderCleanlyWithoutOverlap() throws {
        for (name, src) in [
            ("binomial", Self.binomial),
            ("grouped", Self.groupedDisk),
            ("negative", Self.negativeDelta),
            ("longLabels", Self.longLabels),
            ("steppedBars", Self.steppedBars),
        ] {
            try assertReadableLayout(src, label: name)
        }
    }

    @Test func longCategoryNamesSwitchToHorizontalBars() throws {
        let scene = try FlowScene(source: Self.longLabels)
        let titleAnchors = scene.marks.filter { $0.role == .title }.map(\.anchor)
        #expect(titleAnchors.allSatisfy { $0 == "end" }, "horizontal bars anchor category labels on the right")
    }

    @Test func barPathsKeepFourVerticesForAnimation() throws {
        let scene = try FlowScene(source: Self.steppedBars)
        let barIdx = try #require(scene.marks.indices.first { scene.marks[$0].role == .area })
        for step in scene.steps {
            let d = step.marks[barIdx].d
            #expect(d.filter({ $0 == "L" }).count == 3 && d.hasSuffix("Z"))
        }
    }

    @Test(arguments: [
        ("plot bars", 1, "at least one item"),
        ("plot bars\naxes Read, Write\na: Disk = 8", 3, "takes 2 numbers"),
        ("plot bars\nSleep: 8", 2, "needs a number"),
    ] as [(String, Int, String)])
    func reportsBarErrors(source: String, line: Int, expected: String) {
        let issues = FlowForms.validate(source)
        #expect(issues.contains { $0.line == line && $0.message.contains(expected) }, "\(issues)")
    }
}

@Suite struct PlotRadarTests {
    static let laptops = """
        plot radar 0..5
        axes Speed, Memory, Battery, Screen, Ports
        a: Laptop A = 4, 3, 5, 3, 2
        b: Laptop B = 3, 5, 2, 4, 4
        mark a: accent
        """

    static let steppedRadar = """
        plot radar 0..5
        axes Speed, Memory, Battery, Screen
        a: Node A = 3, 4, 2, 5
        step "Initial"
        step "Upgraded": Double memory score.
          set a = 5, 5, 3, 5
          mark a: good
        """

    @Test func allRadarExamplesRenderCleanlyWithoutOverlap() throws {
        try assertReadableLayout(Self.laptops, label: "laptops")
        try assertReadableLayout(Self.steppedRadar, label: "steppedRadar")
    }

    @Test func radarRingsCapAtSix() throws {
        let scene = try FlowScene(source: """
            plot radar 0..100
            axes A, B, C, D
            s: One = 20, 40, 60, 80
            """)
        // Rings are back-layer .grid marks with closed Z polygons.
        let rings = scene.marks.indices.filter { scene.marks[$0].role == .grid && scene.steps[0].marks[$0].d.hasSuffix("Z") }
        #expect(rings.count <= 6 && rings.count >= 4)
    }

    @Test(arguments: [
        ("plot radar\naxes A, B, C\ns = 1, 2, 3", 1, "write a range"),
        ("plot radar 5..0\naxes A, B, C\ns = 1, 2, 3", 1, "must increase"),
        ("plot radar 0..5\naxes A, B\ns = 1, 2", 2, "3 to 10 axes"),
        ("plot radar 0..5\naxes A, B, C\ns = 1, 2, 6", 3, "outside the range"),
        ("plot radar 0..5\naxes A, B, C\ns = 1, 2", 3, "takes 3 values"),
        ("plot radar 0..5\ns = 1, 2, 3", 1, "needs an `axes` line"),
    ] as [(String, Int, String)])
    func reportsRadarErrors(source: String, line: Int, expected: String) {
        let issues = FlowForms.validate(source)
        #expect(issues.contains { $0.line == line && $0.message.contains(expected) }, "\(issues)")
    }
}

@Suite struct PlotQuadrantTests {
    static let tasks = """
        plot quadrant
        x: Not urgent .. Urgent
        y: Not important .. Important
        exam: Exam tomorrow = 0.8, 0.85
        start: Start the project = 0.22, 0.75
        email: Most email = 0.75, 0.3
        tidy: Tidy folders = 0.2, 0.2
        mark exam: accent
        """

    static let steppedTasks = """
        plot quadrant
        x: Not urgent .. Urgent
        y: Not important .. Important
        lab: OS Lab 3 = 0.3, 0.8
        reading: Chapter 5 = 0.6, 0.4
        step "Monday"
        step "Thursday": Lab deadline moves closer.
          set lab = 0.85, 0.85
          mark lab: warn
        """

    @Test func allQuadrantExamplesRenderCleanlyWithoutOverlap() throws {
        try assertReadableLayout(Self.tasks, label: "tasks")
        try assertReadableLayout(Self.steppedTasks, label: "steppedTasks")
    }

    @Test(arguments: [
        ("plot quadrant", 1, "1 to 40 points"),
        ("plot quadrant\na = 1.2, 0.5", 2, "between 0 and 1"),
        ("plot quadrant\na = -0.1, 0.5", 2, "between 0 and 1"),
        ("plot quadrant\na = 0.5", 2, "two numbers"),
        ("plot quadrant\nx: OnlyOne\na = 0.5, 0.5", 2, "Low Label .. High Label"),
    ] as [(String, Int, String)])
    func reportsQuadrantErrors(source: String, line: Int, expected: String) {
        let issues = FlowForms.validate(source)
        #expect(issues.contains { $0.line == line && $0.message.contains(expected) }, "\(issues)")
    }
}

@Suite struct PlotGuidesAndFuzzTests {
    @Test func everyPlotFormGuideExampleParses() {
        for form in [plotForm, plotBarsForm, plotRadarForm, plotQuadrantForm] {
            let parts = form.guide.components(separatedBy: "\nExample:\n")
            #expect(parts.count == 2, "\(form.name) guide missing Example section")
            let example = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
            let issues = FlowForms.validate(example)
            #expect(issues.isEmpty, "\(form.name) guide example failed: \(issues)")
        }
    }

    @Test func truncatedAndShuffledPlotInputsNeverCrash() {
        let seeds = [
            PlotFormTests.normalDensity,
            PlotFormTests.dieCDF,
            PlotBarsTests.groupedDisk,
            PlotRadarTests.laptops,
            PlotQuadrantTests.tasks,
        ]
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
}
