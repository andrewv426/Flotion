import Foundation
import Testing
@testable import FlotionCore

@Suite struct FlowSyntaxTests {
    @Test func parsesNumbersRangesAndLists() {
        #expect(FlowSyntax.parseNumber("42") == .value(42))
        #expect(FlowSyntax.parseNumber("-3.5") == .value(-3.5))
        #expect(FlowSyntax.parseNumber("0") == .value(0))
        #expect(FlowSyntax.parseNumber("-0") == .value(0))
        #expect(FlowSyntax.parseNumber("1e12") == .value(1e12))
        #expect(FlowSyntax.parseNumber("-1e12") == .value(-1e12))

        for bad in ["", "nan", "NaN", "-nan", "inf", "-inf", "Infinity", "1e13", "-1e13", "1e309", "abc"] {
            if case .value = FlowSyntax.parseNumber(bad) {
                Issue.record("expected \(bad) to be rejected")
            }
        }

        let r1 = FlowSyntax.parseRange("-1.5..2.5")
        #expect(r1.error == nil && r1.range?.low == -1.5 && r1.range?.high == 2.5)
        let r2 = FlowSyntax.parseRange("0 .. 10")
        #expect(r2.error == nil && r2.range?.low == 0 && r2.range?.high == 10)
        #expect(FlowSyntax.parseRange("1..2..3").error != nil)
        #expect(FlowSyntax.parseRange("42").error != nil)
        #expect(FlowSyntax.parseRange("0..1e15").error != nil)

        #expect(FlowSyntax.parseList("a, normal(x, 0, 1), \"c, d\", e {k: 1, m: 2}") == [
            "a", "normal(x, 0, 1)", "\"c, d\"", "e {k: 1, m: 2}",
        ])
        #expect(FlowSyntax.formatNumber(8.0) == "8")
        #expect(FlowSyntax.formatNumber(8.25) == "8.25")
        #expect(FlowSyntax.formatNumber(8.20) == "8.2")
        #expect(FlowSyntax.formatNumber(123.456) == "123.46")
        #expect(FlowSyntax.formatNumber(0.01) == "0.01")
        #expect(FlowSyntax.formatNumber(0.004) == "0.004")
        #expect(FlowSyntax.formatNumber(0.004567) == "0.00457")
        #expect(FlowSyntax.formatNumber(-0.001) == "-0.001")
        #expect(FlowSyntax.formatNumber(0.0001234) == "0.000123")
        #expect(FlowSyntax.formatNumber(1e-6) == "0.000001")
        #expect(FlowSyntax.formatNumber(1.234e-6) == "0.00000123")
        #expect(FlowSyntax.formatNumber(5e-7) == "5e-7")
        #expect(FlowSyntax.formatNumber(-1.234e-7) == "-1.23e-7")
        #expect(FlowSyntax.formatNumber(1e-12) == "1e-12")
        #expect(FlowSyntax.formatNumber(1e-16) == "0")
        #expect(FlowSyntax.formatNumber(-0.0) == "0")
    }

    @Test func splitsFirstOutsideQuotesParensAndBraces() {
        let s = FlowSyntax.splitFirst("a: \"x = y\" = 8", on: ":")
        #expect(s?.head == "a" && s?.tail == "\"x = y\" = 8")
        let eq = FlowSyntax.splitFirst("\"x = y\" = 8", on: "=")
        #expect(eq?.head == "\"x = y\"" && eq?.tail == "8")
        #expect(FlowSyntax.splitFirst("a: \"x = y\"", on: "=") == nil)
    }

    @Test func closestMatchSuggestsNearOptionsOnly() {
        #expect(FlowSyntax.closest("plot pei", in: ["plot pie", "flow right", "flow down"]) == "plot pie")
        #expect(FlowSyntax.closest("zzzzz", in: ["plot pie", "flow right"]) == nil)
        #expect(FlowSyntax.closest(String(repeating: "a", count: 65), in: ["plot pie", "flow right"]) == nil)
        #expect(FlowSyntax.didYouMean("plot pie") == ", did you mean `plot pie`?")
        #expect(FlowSyntax.didYouMean(nil) == "")
    }

    @Test func veryLongLineValidatesQuickly() {
        let huge = String(repeating: "a", count: 400_000)
        let clock = ContinuousClock()
        let elapsed = clock.measure {
            let pieIssues = FlowForms.validate("plot pie\na = 1\nb = 2\nmark \(huge): accent")
            #expect(pieIssues.contains { $0.line == 4 && $0.message.contains("unknown item") })
            let headerIssues = FlowForms.validate("plot \(huge)")
            #expect(headerIssues.contains { $0.line == 1 && $0.message.contains("unknown form") })
            let flowIssues = FlowForms.validate("flow right\na: A\na -> \(huge)")
            #expect(flowIssues.contains { $0.line == 3 && $0.message.contains("unknown node") })
        }
        #expect(elapsed < .seconds(2), "validation took \(elapsed)")
    }
}

@Suite struct FlowFormsRegistryTests {
    @Test func routesHeadersAndRejectsUnknownSubforms() {
        if case .flow = FlowForms.match("flow right\na -> b") {} else { Issue.record("expected ordinary flow") }
        if case .flow = FlowForms.match("plot: Plot node\nplot -> api") {} else { Issue.record("node named plot stays flow") }
        if case .form(let form, let body) = FlowForms.match("plot pie\nA = 1\nB = 2") {
            #expect(form.name == "plot pie" && body.args.isEmpty && body.headerLine == 1 && body.lines.count == 2)
        } else {
            Issue.record("expected plot pie form")
        }
        if case .unknown(_, let line, let issue) = FlowForms.match("plot pei\nA = 1\nB = 2") {
            #expect(line == 1)
            #expect(issue.message.contains("plot pie"))
            #expect(issue.message.contains("did you mean `plot pie`?"))
        } else {
            Issue.record("expected unknown form error for plot pei")
        }
        if case .form(let form, let body) = FlowForms.match("plot") {
            #expect(form.name == "plot" && body.args.isEmpty)
        } else {
            Issue.record("expected bare plot to match plot form")
        }
        if case .unknown(_, let line, let issue) = FlowForms.match("plot bar") {
            #expect(line == 1 && issue.message.contains("did you mean `plot bars`?"))
        } else {
            Issue.record("expected unknown form error for plot bar")
        }
    }

    @Test func directionErrorIncludesRegisteredFlowSubforms() {
        let unchanged = FlowParser.directionIssue(for: "mnd", line: 1, flowFormNames: [])
        #expect(unchanged.message == "direction must be `right` or `down`")
        let aliasOnly = FlowParser.directionIssue(for: "LR", line: 1, flowFormNames: [])
        #expect(aliasOnly.message == "direction must be `right` or `down`, did you mean `flow right`?")

        let registered = ["flow mind", "flow sankey"]
        let mindGuess = FlowParser.directionIssue(for: "mnd", line: 1, flowFormNames: registered)
        #expect(mindGuess.message.contains("unknown form `flow mnd`"))
        #expect(mindGuess.message.contains("`flow mind`") && mindGuess.message.contains("`flow sankey`"))
        #expect(mindGuess.message.contains("did you mean `flow mind`?"))

        let sankeyGuess = FlowParser.directionIssue(for: "sanky", line: 1, flowFormNames: registered)
        #expect(sankeyGuess.message.contains("did you mean `flow sankey`?"))

        let lrGuess = FlowParser.directionIssue(for: "LR", line: 1, flowFormNames: registered)
        #expect(lrGuess.message.contains("did you mean `flow right`?"))

        let noGuess = FlowParser.directionIssue(for: "zzz", line: 1, flowFormNames: registered)
        #expect(noGuess.message.contains("unknown form `flow zzz`"))
        #expect(!noGuess.message.contains("did you mean"))

        let missing = FlowParser.directionIssue(for: "", line: 1, flowFormNames: registered)
        #expect(missing.message.contains("missing `flow` direction or form"))
    }
}

@Suite struct FlowItemsTests {
    @Test func distinguishesLabelColonFromNumberEquals() {
        let body = FlowBody(form: "test", lines: FlowSyntax.lines("""
            unit GB
            a: 8
            b = 8
            c: Disk C = 4, 12
            d: "x = y"
            e: "Ratio 3:1" = 5
            f
            mark b: accent
            focus b
            tag c: fast
            step "Update": Change values.
              set b = 9
              set c: Fast Disk = 6, 14
              set a: Eight
            """))
        let doc = FlowItems.parse(body)
        #expect(doc.issues.isEmpty, "\(doc.issues)")
        #expect(doc.unit == "GB")
        #expect(doc.items.map(\.id) == ["a", "b", "c", "d", "e", "f"])
        #expect(doc.items[0].label == "8" && doc.items[0].numbers.isEmpty)
        #expect(doc.items[1].label == "b" && doc.items[1].numbers == [8])
        #expect(doc.items[2].label == "Disk C" && doc.items[2].numbers == [4, 12])
        #expect(doc.items[3].label == "x = y" && doc.items[3].numbers.isEmpty)
        #expect(doc.items[4].label == "Ratio 3:1" && doc.items[4].numbers == [5])
        #expect(doc.items[5].label == "f" && doc.items[5].numbers.isEmpty)

        let states = doc.states()
        #expect(states.count == 1)
        #expect(states[0].items[0].label == "Eight")
        #expect(states[0].items[1].numbers == [9] && states[0].items[1].tone == .accent)
        #expect(states[0].items[2].label == "Fast Disk" && states[0].items[2].numbers == [6, 14] && states[0].items[2].tag == "fast")
        #expect(states[0].items[1].dim == false && states[0].items[0].dim == true, "pre-step focus applies to step 0")
    }

    @Test func supportsCustomVerbAndTargetSyntaxWithoutEditingSharedCode() {
        // Simulates `cells` (mem[2], mem[1..3], move) and `sets` (a & b) hooks.
        var moves: [(step: Int, line: String)] = []
        let body = FlowBody(form: "custom", lines: FlowSyntax.lines("""
            cell_0: 4
            cell_1: 8
            cell_2: 15
            cell_3: 16
            step "Advance"
              move head to mem[2]
              mark mem[1..3]: accent
              set mem[2]: 9
            """))
        let doc = FlowItems.parse(
            body,
            allowNumbers: false,
            extraKeywords: ["move"],
            readLine: { line, step, doc in
                guard FlowSyntax.leadingWord(line.text) == "move" else { return false }
                moves.append((step, line.text))
                doc.appendOp(.custom(verb: "move", body: line.text, line: line.number), step: step)
                return true
            },
            resolveTarget: { token, _, _ in
                if token == "mem[2]" { return (["cell_2"], []) }
                if token == "mem[1..3]" { return (["cell_1", "cell_2", "cell_3"], []) }
                return nil
            }
        )
        #expect(doc.issues.isEmpty, "\(doc.issues)")
        #expect(moves.count == 1 && moves[0].step == 0)
        let state = doc.states()[0]
        #expect(state.items.map(\.tone) == [nil, .accent, .accent, .accent])
        #expect(state.items[2].label == "9")
    }

    @Test func rejectsInvalidPreStepVerbsAndSend() {
        let body = FlowBody(form: "test", lines: FlowSyntax.lines("""
            a = 1
            hide a
            send a -> a: hi
            """))
        let doc = FlowItems.parse(body)
        #expect(doc.issues.map(\.line) == [2, 3])
        #expect(doc.issues[0].message.contains("only works inside a step"))
        #expect(doc.issues[1].message.contains("only works in `flow` and `sequence`"))
    }

    @Test func treatsEqualsAsPlainTextInLabelsWhenNumbersDisabled() {
        let body = FlowBody(form: "text-only", lines: FlowSyntax.lines("""
            a: Initial
            note: x = 3
            step "Update"
              set a: state = 2
            """))
        let doc = FlowItems.parse(body, allowNumbers: false)
        #expect(doc.issues.isEmpty, "\(doc.issues)")
        #expect(doc.items[1].id == "note" && doc.items[1].label == "x = 3" && doc.items[1].numbers.isEmpty)
        #expect(doc.states()[0].items[0].label == "state = 2")

        let rejected = FlowItems.parse(FlowBody(form: "text-only", lines: FlowSyntax.lines("""
            a: Ok
            b = 3
            step "Update"
              set a = 2
            """)), allowNumbers: false)
        #expect(rejected.issues.map(\.line) == [2, 4])
    }

    @Test func encodesMarkHaloOnlyWhenTrue() throws {
        let plain = FlowScene.Mark(role: .value)
        let plainJSON = String(decoding: try JSONEncoder().encode(plain), as: UTF8.self)
        #expect(!plainJSON.contains("halo"))
        #expect(try JSONDecoder().decode(FlowScene.Mark.self, from: Data(plainJSON.utf8)).halo == false)

        let haloed = FlowScene.Mark(role: .value, halo: true)
        let haloJSON = String(decoding: try JSONEncoder().encode(haloed), as: UTF8.self)
        #expect(haloJSON.contains("\"halo\":true"))
        #expect(try JSONDecoder().decode(FlowScene.Mark.self, from: Data(haloJSON.utf8)).halo == true)

        let scene = FlowScene(x: 0, y: 0, w: 40, h: 20, stepped: false, titleWidth: 0, marks: [haloed],
                              steps: [FlowScene.Step(title: "", caption: "", marks: [FlowScene.MarkState(text: "8", x: 10, y: 10)])])
        let html = DiagramTemplate.flowDocument(scene)
        #expect(html.contains(".mark.halo text"))
        #expect(html.contains("d.halo ? ' halo' : ''"))
    }

    @Test func supportsCustomSetValueHook() {
        var payloads: [String] = []
        let body = FlowBody(form: "expr", lines: FlowSyntax.lines("""
            f: Base
            step "Shift"
              set f: Shifted = x + 1
            step "Bad"
              set f = bad
            """))
        let doc = FlowItems.parse(
            body,
            readSetValue: { _, raw, line, _ in
                if raw == "bad" { return ([], [FlowIssue(line: line, message: "bad payload")]) }
                payloads.append(raw)
                return ([Double(payloads.count)], [])
            }
        )
        #expect(doc.issues.count == 1 && doc.issues[0].line == 5 && doc.issues[0].message == "bad payload")
        #expect(payloads == ["x + 1"])
        let state = doc.states()[0].items[0]
        #expect(state.label == "Shifted" && state.numbers == [1] && state.active)
    }
}

@Suite struct PlotPieTests {
    static let basic = """
        plot pie
        unit h
        Sleep = 8
        Class = 5
        Study = 4
        Other = 7
        mark Study: accent
        """

    static let stepped = """
        plot pie
        unit h
        sleep: Sleep = 8
        study: Study = 4
        other: Other = 12
        step "Start": A regular day.
          focus study
        step "Double": Study doubles and sleep drops.
          set sleep = 6
          set study = 8
          set other = 10
          mark study: accent
          tag study: +4 h
        step "Hide one": Hide the other slice.
          hide other
        step "Show again": Bring other back.
          show other
          mark study: none
        """

    @Test func buildsPieSceneWithMarksAndRoundTrips() throws {
        let scene = try FlowScene(source: Self.basic)
        #expect(!scene.stepped && scene.steps.count == 1)
        #expect(scene.nodes.isEmpty && scene.edges.isEmpty && scene.groups.isEmpty)
        let areas = scene.marks.enumerated().filter { $0.element.role == .area }.map(\.offset)
        #expect(areas.count == 4)
        #expect(scene.steps[0].marks[areas[2]].tone == "accent")
        #expect(scene.steps[0].marks[areas[0]].tone == "n1")
        #expect(scene.steps[0].marks[areas[1]].tone == "n2")
        #expect(scene.steps[0].marks[areas[3]].tone == "n2", "last slice avoids matching first slice across 12 o'clock")

        let encoded = try JSONEncoder().encode(scene)
        let decoded = try JSONDecoder().decode(FlowScene.self, from: encoded)
        #expect(decoded == scene)
    }

    @Test func ordinaryFlowOmitsMarksFromJSON() throws {
        let scene = try FlowScene(source: "a: A\nb: B\na -> b")
        let json = String(decoding: try JSONEncoder().encode(scene), as: UTF8.self)
        #expect(!json.contains("\"marks\""))
    }

    @Test func stepsUpdateValuesTagsFocusHideAndShow() throws {
        let scene = try FlowScene(source: Self.stepped)
        #expect(scene.stepped && scene.steps.count == 4)
        let titleIndices = scene.marks.enumerated().filter { $0.element.role == .title }.map(\.offset)
        let noteIndices = scene.marks.enumerated().filter { $0.element.role == .note }.map(\.offset)
        let areaIndices = scene.marks.enumerated().filter { $0.element.role == .area }.map(\.offset)

        // Step 0: focus study dims sleep and other.
        #expect(scene.steps[0].marks[areaIndices[0]].dim == true)
        #expect(scene.steps[0].marks[areaIndices[1]].dim == false)
        // Step 1: set changes numbers + tag + accent tone.
        #expect(scene.steps[1].marks[titleIndices[1]].text == "Study 8 h")
        #expect(scene.steps[1].marks[noteIndices[1]].text == "+4 h")
        #expect(scene.steps[1].marks[areaIndices[1]].tone == "accent")
        // Step 2: hide other removes its slice.
        #expect(scene.steps[2].marks[areaIndices[2]].on == false)
        // Step 3: show other brings it back and mark none clears accent.
        #expect(scene.steps[3].marks[areaIndices[2]].on == true)
        #expect(scene.steps[3].marks[areaIndices[1]].tone == "n2")
    }

    @Test func hidingAllButOneSliceDrawsAFullCircle() throws {
        let scene = try FlowScene(source: """
            plot pie
            a = 5
            b = 5
            step "Both"
            step "Only A"
              hide b
            """)
        let areaIndices = scene.marks.enumerated().filter { $0.element.role == .area }.map(\.offset)
        #expect(scene.steps[1].marks[areaIndices[0]].on == true)
        #expect(scene.steps[1].marks[areaIndices[0]].d.components(separatedBy: "A").count - 1 == 2, "full circle uses two arcs")
        #expect(scene.steps[1].marks[areaIndices[1]].on == false)
    }

    @Test func twelveSlicesWithLongLabelsAndTinySlicesLayOutWithoutOverlap() throws {
        let source = """
            plot pie
            unit MB
            core: Core runtime library = 420
            s1: Tiny cache entry A = 3
            s2: Tiny cache entry B = 2
            s3: Tiny cache entry C = 4
            s4: Tiny cache entry D = 2
            s5: Tiny cache entry E = 3
            media: Photos and videos = 260
            logs: Diagnostic logs = 35
            index: Search index files = 48
            prefs: Preferences = 5
            tmp: Temporary files = 6
            other: Miscellaneous data = 80
            """
        let scene = try FlowScene(source: source)
        let labels = scene.marks.enumerated().filter { $0.element.role == .title }.map { ($0.offset, $0.element.anchor) }
        #expect(labels.count == 12)
        let stepMarks = scene.steps[0].marks
        // Check no two labels overlap vertically on the same side.
        var rightYs: [Double] = [], leftYs: [Double] = []
        for (idx, anchor) in labels {
            let m = stepMarks[idx]
            #expect(m.on)
            #expect(m.x.isFinite && m.y.isFinite)
            if anchor == "start" { rightYs.append(m.y) } else { leftYs.append(m.y) }
        }
        for side in [rightYs.sorted(), leftYs.sorted()] {
            for (a, b) in zip(side, side.dropFirst()) {
                #expect(b - a >= 18, "labels overlap vertically: \(a) and \(b)")
            }
        }
        // Check every slice label fits inside the viewBox.
        for (idx, anchor) in labels {
            let m = stepMarks[idx]
            let w = FlowText.width(m.text, size: 14, medium: true)
            let left = anchor == "start" ? m.x : m.x - w
            let right = anchor == "start" ? m.x + w : m.x
            #expect(left >= scene.x && right <= scene.x + scene.w, "\(m.text) leaves viewBox horizontally")
            #expect(m.y - 10 >= scene.y && m.y + 10 <= scene.y + scene.h, "\(m.text) leaves viewBox vertically")
        }
    }

    @Test func leadersNeverCrossInsideCircleOnCrowdedPies() throws {
        let cases: [(name: String, source: String)] = [
            ("six-oclock-right", """
                plot pie
                unit MB
                core: Core runtime library = 420
                s1: Tiny cache entry alpha = 3
                s2: Tiny cache entry beta = 2
                s3: Tiny cache entry gamma = 4
                s4: Tiny cache entry delta = 2
                s5: Tiny cache entry epsilon = 3
                media: Photos and videos = 260
                logs: Diagnostic log files = 35
                index: Search index storage = 48
                prefs: User preferences = 5
                tmp: Temporary scratch files = 6
                other: Miscellaneous assets = 80
                """),
            ("twelve-oclock-right", """
                plot pie
                s1: Tiny 1 = 1
                s2: Tiny 2 = 1
                s3: Tiny 3 = 1
                s4: Tiny 4 = 1
                s5: Tiny 5 = 1
                s6: Tiny 6 = 1
                s7: Tiny 7 = 1
                s8: Tiny 8 = 1
                s9: Tiny 9 = 1
                bigR: Big right = 180
                bigL: Big left = 180
                """),
            ("twelve-oclock-left", """
                plot pie
                bigR: Big right = 180
                bigL: Big left = 170
                s1: Tiny 1 = 1
                s2: Tiny 2 = 1
                s3: Tiny 3 = 1
                s4: Tiny 4 = 1
                s5: Tiny 5 = 1
                s6: Tiny 6 = 1
                s7: Tiny 7 = 1
                s8: Tiny 8 = 1
                s9: Tiny 9 = 1
                """),
            ("six-oclock-left", """
                plot pie
                bigR: Big right = 180
                s1: Tiny 1 = 1
                s2: Tiny 2 = 1
                s3: Tiny 3 = 1
                s4: Tiny 4 = 1
                s5: Tiny 5 = 1
                s6: Tiny 6 = 1
                s7: Tiny 7 = 1
                s8: Tiny 8 = 1
                s9: Tiny 9 = 1
                bigL: Big left = 170
                """),
            ("three-oclock-cluster", """
                plot pie
                topR: Top right = 85
                s1: Mid 1 = 1
                s2: Mid 2 = 1
                s3: Mid 3 = 1
                s4: Mid 4 = 1
                s5: Mid 5 = 1
                s6: Mid 6 = 1
                s7: Mid 7 = 1
                s8: Mid 8 = 1
                botR: Bot right = 85
                left: Left = 180
                """),
            ("nine-oclock-cluster", """
                plot pie
                right: Right = 180
                botL: Bot left = 85
                s1: Mid 1 = 1
                s2: Mid 2 = 1
                s3: Mid 3 = 1
                s4: Mid 4 = 1
                s5: Mid 5 = 1
                s6: Mid 6 = 1
                s7: Mid 7 = 1
                s8: Mid 8 = 1
                topL: Top left = 85
                """),
            ("top-and-bottom-right", """
                plot pie
                t1: Top 1 = 1
                t2: Top 2 = 1
                t3: Top 3 = 1
                t4: Top 4 = 1
                t5: Top 5 = 1
                mid: Middle = 170
                b1: Bot 1 = 1
                b2: Bot 2 = 1
                b3: Bot 3 = 1
                b4: Bot 4 = 1
                b5: Bot 5 = 1
                left: Left = 180
                """),
        ]

        func parsePoints(_ d: String) -> [(Double, Double)] {
            d.split(whereSeparator: { $0 == "M" || $0 == "L" }).compactMap { part in
                let nums = part.split(separator: ",").compactMap { Double($0) }
                return nums.count == 2 ? (nums[0], nums[1]) : nil
            }
        }

        let radius = 72.0
        for (name, source) in cases {
            let scene = try FlowScene(source: source)
            let leaderIndices = scene.marks.enumerated().filter { $0.element.role == .leader }.map(\.offset)
            let labelIndices = scene.marks.enumerated().filter { $0.element.role == .title }.map { ($0.offset, $0.element.anchor) }
            let stepMarks = scene.steps[0].marks

            var checkedLeaders = 0
            for idx in leaderIndices where stepMarks[idx].on {
                checkedLeaders += 1
                let pts = parsePoints(stepMarks[idx].d)
                #expect(pts.count >= 2, "\(name): leader \(idx) had unreadable path \(stepMarks[idx].d)")
                for seg in 0..<(pts.count - 1) {
                    let a = pts[seg], b = pts[seg + 1]
                    for sample in 1...40 {
                        let t = Double(sample) / 40.0
                        let x = a.0 + (b.0 - a.0) * t
                        let y = a.1 + (b.1 - a.1) * t
                        let dist = (x * x + y * y).squareRoot()
                        // Allow 0.1 for FlowScene.n rounding at the rim start point.
                        #expect(dist >= radius - 0.1, "\(name): leader \(idx) segment \(seg) entered circle (dist \(dist) at \(x),\(y))")
                    }
                    #expect(a.0 >= scene.x && a.0 <= scene.x + scene.w && a.1 >= scene.y && a.1 <= scene.y + scene.h, "\(name): leader point leaves viewBox")
                }
            }
            #expect(checkedLeaders > 0, "\(name): expected at least one leader")

            var rightYs: [Double] = [], leftYs: [Double] = []
            for (idx, anchor) in labelIndices {
                let m = stepMarks[idx]
                if anchor == "start" { rightYs.append(m.y) } else { leftYs.append(m.y) }
            }
            for side in [rightYs.sorted(), leftYs.sorted()] {
                for (a, b) in zip(side, side.dropFirst()) {
                    #expect(b - a >= 18, "\(name): labels overlap vertically (\(a), \(b))")
                }
            }
        }
    }

    @Test(arguments: [
        ("", 1, "no nodes"),
        ("plot pie", 1, "needs 2 to 12 slices"),
        ("plot pie\nOnlyOne = 5", 2, "at least 2 slices"),
        ("plot pie extra\nA = 1\nB = 2", 1, "takes no extra words"),
        ("plot pie\nA: 8\nB = 4", 2, "needs a number"),
        ("plot pie\nA = -3\nB = 5", 2, "cannot be negative"),
        ("plot pie\nA = 0\nB = 0", 2, "more than 0"),
        ("plot pie\nA = NaN\nB = 5", 2, "NaN"),
        ("plot pie\nA = inf\nB = 5", 2, "finite"),
        ("plot pie\nA = 1e15\nB = 5", 2, "too large"),
        ("plot pie\nA = 5\nA = 6\nB = 7", 3, "already declared on line 2"),
        ("plot pie\nA = 5\nB = 5\nmark C: accent", 4, "unknown item `C`"),
        ("plot pie\nA = 5\nB = 5\nmark A: green", 4, "did you mean `good`?"),
        ("plot pie\nA = 5\nB = 5\nstep \"S\"\n  set A = -1", 5, "cannot be negative"),
        ("plot pie\nA = 5\nB = 5\nstep \"S\"\n  send A -> B: x", 5, "only works in `flow` and `sequence`"),
        ("plot pei\nA = 5\nB = 5", 1, "did you mean `plot pie`?"),
    ] as [(String, Int, String)])
    func reportsPieErrorsByLine(source: String, line: Int, expected: String) {
        let issues = FlowForms.validate(source)
        #expect(issues.contains { $0.line == line && $0.message.contains(expected) }, "\(issues)")
    }

    @Test func rejectsThirteenSlices() {
        var lines = ["plot pie"]
        for i in 1...13 { lines.append("s\(i) = \(i)") }
        let issues = FlowForms.validate(lines.joined(separator: "\n"))
        #expect(issues.contains { $0.line == 14 && $0.message.contains("at most 12 items") }, "\(issues)")
    }
}

@Suite struct FlowDocsTests {
    @Test func everyExampleInFlowDocsParses() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let doc = try String(contentsOf: root.appendingPathComponent("docs/flow.md"), encoding: .utf8)
        let examples = doc.components(separatedBy: "```flow\n").dropFirst()
            .map { $0.components(separatedBy: "```")[0] }
        #expect(examples.count >= 3)
        for source in examples {
            let issues = FlowForms.validate(source)
            #expect(issues.isEmpty, "doc example failed: \(issues)\n\(source)")
        }
    }
}

@Suite struct FlowSecurityAndFuzzTests {
    @Test func untrustedTextIsEscapedInSceneScriptTag() throws {
        let payload = "</script><img src=x onerror=alert(1)>"
        let scene = try FlowScene(source: """
            plot pie
            unit "\(payload)"
            a: "\(payload)" = 5
            b: Normal = 5
            tag a: "\(payload)"
            """)
        let doc = DiagramTemplate.flowDocument(scene)
        #expect(doc.contains("Content-Security-Policy") && doc.contains("default-src 'none'"))
        #expect(!doc.contains("</script><img"))
        #expect(doc.contains(#"\u003c\/script>"#))
    }

    @Test func truncatedAndShuffledInputsNeverCrashOrOverflow() {
        let seeds = [
            PlotPieTests.basic,
            PlotPieTests.stepped,
            """
            flow right
            a: Alpha
            b: Beta
            a -> b: call
            step "One": Send it.
              send a -> b: hi
              mark b: good
            """,
        ]
        var rng: UInt64 = 0x5EED_1234_5678
        func next() -> Int {
            rng = rng &* 6364136223846793005 &+ 1442695040888963407
            return Int((rng >> 33) & 0x7FFF_FFFF)
        }
        for seed in seeds {
            let lines = seed.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            // Every line prefix truncation.
            for end in 0...lines.count {
                let slice = lines.prefix(end).joined(separator: "\n")
                let (scene, _, _) = FlowForms.parse(slice)
                if let scene {
                    #expect(scene.x.isFinite && scene.y.isFinite && scene.w.isFinite && scene.h.isFinite)
                }
            }
            // Random character truncations and line shuffles.
            for _ in 0..<25 {
                let cut = next() % max(1, seed.count)
                let prefix = String(seed.prefix(cut))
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
}
