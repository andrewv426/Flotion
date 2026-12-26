import Foundation
import Testing
@testable import FlotionCore

@Suite struct FlowMindTests {
    static let memory = """
        flow mind
        Memory -> Paging, Segments
        Memory -> Allocation, Eviction
        Paging -> TLB, Faults
        Segments -> Base, Limit
        Allocation -> Buddy, Lists
        Eviction -> LRU, Clock
        TLB: Translation buffer
        mark Paging: accent
        """

    static let lopsided = """
        flow mind
        OS -> Virtual, IPC, Boot
        Virtual -> Pages, Frames, Swap
        Pages -> Tables, TLB
        Tables -> L1, L2, L3, L4
        L4 -> Entry, Flags, Dirty
        Entry -> Present, Writable
        IPC -> Pipes, Sockets
        Boot -> BIOS
        mark Tables: good
        mark L4: warn
        """

    static let longLabels = """
        flow mind
        core: Modern Operating System Design Principles
        core -> sched, mem, fs, io
        sched: Preemptive Multilevel Feedback Queue Scheduler
        mem: Copy on Write Virtual Memory Management
        fs: Journaling Log Structured File System
        io: Asynchronous Completion Based Device Drivers
        sched -> quantum
        quantum: Short interactive time slices with priority decay
        mem -> tlb_miss
        tlb_miss: Hardware page table walk on cache miss
        mark mem: accent
        """

    static let stepped = """
        flow mind
        Memory -> Paging, Segments
        Paging -> TLB, Faults
        step "Overview": Core memory layout.
          focus Paging
        step "Expand": Add page replacement and prefetching.
          Paging -> Prefetch
          Segments -> Guard
          mark Prefetch: good
          tag Paging: active
        step "Hide": Hide segments temporarily.
          hide Segments
          mark Paging: none
        step "Restore": Bring segments back.
          show Segments
        """

    static let examples: [(name: String, source: String)] = [
        ("memory", memory),
        ("lopsided", lopsided),
        ("long-labels", longLabels),
        ("stepped", stepped),
        ("chain-and-fanout", """
            flow mind
            Root -> A -> B, C
            Root -> D -> E -> F
            mark A: accent
            mark E: bad
            """),
        ("label-before-arrow", """
            flow mind
            mem: Virtual Memory
            tlb: Translation Lookaside Buffer
            mem -> paging, segs
            paging -> tlb, faults
            """),
        ("minimal", """
            flow mind
            Topic -> Idea
            """),
    ]

    @Test func everyExampleBuildsWithNoOverlapAndTextInsideBounds() throws {
        for (name, source) in Self.examples {
            let scene = try FlowScene(source: source)
            try assertTextClean(scene, name: "mind/\(name)")
            let encoded = try JSONEncoder().encode(scene)
            let decoded = try JSONDecoder().decode(FlowScene.self, from: encoded)
            #expect(decoded == scene)
            #expect(encoded.count < 2_000_000)
        }
    }

    @Test func guideExampleParses() {
        let example = guideExample(for: flowMindForm)
        #expect(FlowForms.validate(example).isEmpty, "\(FlowForms.validate(example))")
    }

    @Test func balancesRightAndLeftByLeafCountInSourceOrder() throws {
        let scene = try FlowScene(source: Self.memory)
        let texts = textMarks(in: scene, step: 0)
        let rootX = texts.first { $0.text == "Memory" }!.x
        let pagingX = texts.first { $0.text == "Paging" }!.x
        let segmentsX = texts.first { $0.text == "Segments" }!.x
        let allocX = texts.first { $0.text == "Allocation" }!.x
        let evictionX = texts.first { $0.text == "Eviction" }!.x
        let pagingY = texts.first { $0.text == "Paging" }!.y
        let segmentsY = texts.first { $0.text == "Segments" }!.y
        let allocY = texts.first { $0.text == "Allocation" }!.y
        let evictionY = texts.first { $0.text == "Eviction" }!.y

        // First two branches sit on the right, top to bottom.
        #expect(pagingX > rootX && segmentsX > rootX)
        #expect(pagingY < segmentsY)
        // Remaining two sit on the left, top to bottom.
        #expect(allocX < rootX && evictionX < rootX)
        #expect(allocY < evictionY)
    }

    @Test func markColorsSubtreeAndDeeperMarkOverrides() throws {
        let scene = try FlowScene(source: """
            flow mind
            Root -> Paging, Other
            Paging -> TLB, Faults
            TLB -> Entry
            mark Paging: accent
            mark TLB: good
            """)
        let st = scene.steps[0].marks
        func toneOfText(_ label: String) -> String? {
            guard let idx = scene.marks.indices.first(where: { (scene.marks[$0].role == .title || scene.marks[$0].role == .note) && st[$0].text == label }) else { return nil }
            return st[idx].tone
        }
        #expect(toneOfText("Root") == nil)
        #expect(toneOfText("Other") == nil)
        #expect(toneOfText("Paging") == "accent")
        #expect(toneOfText("Faults") == "accent")
        #expect(toneOfText("TLB") == "good")
        #expect(toneOfText("Entry") == "good")

        // Check branch line tones: Paging line is accent, Faults line is accent, TLB & Entry lines are good.
        let lineTones = scene.marks.indices.filter { scene.marks[$0].role == .line }.map { st[$0].tone }
        #expect(lineTones.filter { $0 == "accent" }.count == 2)
        #expect(lineTones.filter { $0 == "good" }.count == 2)
    }

    @Test func rootAndMainBranchesAreTitleRoleAndDeeperAreNoteRole() throws {
        let scene = try FlowScene(source: Self.memory)
        let st = scene.steps[0].marks
        for label in ["Memory", "Paging", "Segments", "Allocation", "Eviction"] {
            let idx = scene.marks.indices.first { st[$0].text == label }!
            #expect(scene.marks[idx].role == .title, "\(label) should be 14pt title")
        }
        for label in ["Translation buffer", "Faults", "Base", "Limit", "Buddy", "Lists", "LRU", "Clock"] {
            let idx = scene.marks.indices.first { st[$0].text == label }!
            #expect(scene.marks[idx].role == .note, "\(label) should be 12pt muted note")
        }
    }

    @Test func labelCanComeBeforeOrAfterArrowAndSecondLabelErrors() throws {
        let ok = try FlowScene(source: """
            flow mind
            a: Alpha Label
            a -> b
            b: Beta Label
            """)
        let labels = textMarks(in: ok, step: 0).map(\.text)
        #expect(labels.contains("Alpha Label") && labels.contains("Beta Label"))

        let dup = FlowForms.validate("""
            flow mind
            a: Alpha
            a -> b
            a: Again
            """)
        #expect(dup.contains { $0.line == 4 && $0.message.contains("already has a label declared on line 2") }, "\(dup)")
    }

    @Test func stepsKeepPositionsFixedAndAddNodesAtStep() throws {
        let scene = try FlowScene(source: Self.stepped)
        #expect(scene.stepped && scene.steps.count == 4)
        let prefetchIdx = scene.marks.indices.first { scene.steps[1].marks[$0].text == "Prefetch" }!
        #expect(scene.steps[0].marks[prefetchIdx].on == false)
        #expect(scene.steps[1].marks[prefetchIdx].on == true)
        #expect(scene.steps[1].marks[prefetchIdx].tone == "good")

        // Hide Segments also hides its child Guard.
        let segIdx = scene.marks.indices.first { scene.steps[0].marks[$0].text == "Segments" }!
        let guardIdx = scene.marks.indices.first { scene.steps[1].marks[$0].text == "Guard" }!
        #expect(scene.steps[2].marks[segIdx].on == false)
        #expect(scene.steps[2].marks[guardIdx].on == false)
        #expect(scene.steps[3].marks[segIdx].on == true)
        #expect(scene.steps[3].marks[guardIdx].on == true)

        // Paging text stays at the exact same coordinates across all steps.
        let pagingIdx = scene.marks.indices.first { scene.steps[0].marks[$0].text == "Paging" }!
        let p0 = (scene.steps[0].marks[pagingIdx].x, scene.steps[0].marks[pagingIdx].y)
        for s in 1..<scene.steps.count {
            let ps = (scene.steps[s].marks[pagingIdx].x, scene.steps[s].marks[pagingIdx].y)
            #expect(ps.0 == p0.0 && ps.1 == p0.1)
        }
    }

    @Test func branchesLeaveTheirLabelAtTheSameGapInEveryStep() throws {
        // A branch starts 8 pt from the real end of its parent's middle line, and ends 8 pt before
        // its child's text, in every step. The wrapped three-line label and the step that changes
        // a label's width are the cases that drift.
        let wrapped = """
            flow mind
            core: Modern Operating System Design Principles
            core -> sched, mem
            sched: Preemptive Multilevel Feedback Queue Scheduler
            mem: Copy on Write Virtual Memory Management
            sched -> quantum
            quantum: Short interactive time slices with priority decay
            step "Full": The long label.
            step "Shrink": Shorter labels.
              set sched: Queue
            """
        let cited = [("long-labels", Self.longLabels), ("steps", Self.stepped), ("wrapped", wrapped)]
        let gap = 8.0
        for (name, source) in Self.examples + cited {
            let scene = try FlowScene(source: source)
            for stepIdx in scene.steps.indices {
                let ms = scene.steps[stepIdx].marks
                let texts = textMarks(in: scene, step: stepIdx).filter { $0.x != 0 }
                for i in scene.marks.indices where scene.marks[i].role == .line && ms[i].on {
                    let nums = parsePathNumbers(ms[i].d)
                    guard nums.count >= 8 else { continue }
                    let x1 = nums[0], y1 = nums[1], x2 = nums[6], y2 = nums[7]
                    // The parent's label line nearest the branch's height. One line height is the reach.
                    let lineReach = 18.0
                    // Only labels beside the branch end count, so a far label at the same height does not.
                    let beside = 40.0
                    let parentSide = texts.filter { x1 > 0 && $0.realRight <= x1 + 0.5 && x1 - $0.realRight < beside }
                    let nearestParent = parentSide.filter { abs($0.y - y1) <= lineReach }
                        .min { abs($0.y - y1) < abs($1.y - y1) }
                    if let parent = nearestParent {
                        #expect(abs((x1 - parent.realRight) - gap) <= 1,
                                "\(name) step \(stepIdx): branch at y=\(y1) leaves `\(parent.text)` \(x1 - parent.realRight) pt away")
                    }
                    let childSide = texts.filter { x2 > 0 ? ($0.realLeft >= x2 - 0.5 && $0.realLeft - x2 < beside) : ($0.realRight <= x2 + 0.5 && x2 - $0.realRight < beside) }
                    let nearestChild = childSide.filter { abs($0.y - y2) <= lineReach }
                        .min { abs($0.y - y2) < abs($1.y - y2) }
                    if let child = nearestChild {
                        let end = x2 > 0 ? child.realLeft - x2 : x2 - child.realRight
                        #expect(abs(end - gap) <= 1,
                                "\(name) step \(stepIdx): branch to `\(child.text)` ends \(end) pt away")
                    }
                }
            }
        }
    }

    @Test func singleUseCloseNameIsAllowedButUnknownVerbTargetErrors() {
        let ok = FlowForms.validate("""
            flow mind
            Memory -> Paging, Pagng
            """)
        #expect(ok.isEmpty, "close single-use name in arrows should not error: \(ok)")

        let bad = FlowForms.validate("""
            flow mind
            Memory -> Paging
            mark Pagng: accent
            """)
        #expect(bad.contains { $0.line == 3 && $0.message.contains("did you mean `Paging`?") }, "\(bad)")
    }

    @Test(arguments: [
        ("flow mind", 1, "no nodes"),
        ("flow mind extra\na -> b", 1, "no extra words"),
        ("flow mind\na -> b\nc -> b", 3, "already has parent `a`"),
        ("flow mind\na -> b\nb -> a", 3, "cycle"),
        ("flow mind\na -> b\nb -> c\nc -> a", 4, "cycle"),
        ("flow mind\na -> a", 2, "cycle"),
        ("flow mind\na -> b\nc -> d", 3, "second root"),
        ("flow mind\n\"Node A\" -> b", 2, "quoted names are not supported"),
        ("flow mind\nunit MB\na -> b", 2, "`unit` is not used"),
        ("flow mind\na -> b\nstep \"S\"\n  send a -> b: hi", 4, "not supported in `flow mind`"),
        ("flow mind\na -> b\nmark c: accent", 3, "unknown item `c`"),
    ] as [(String, Int, String)])
    func reportsMindErrorsByLine(source: String, line: Int, expected: String) {
        let issues = FlowForms.validate(source)
        #expect(issues.contains { $0.line == line && $0.message.contains(expected) }, "\(issues)")
    }

    @Test func rejectsOverEightyNodesAndOverEightLevels() {
        var nodes = ["flow mind"]
        for i in 1...80 { nodes.append("n0 -> n\(i)") }
        let tooMany = FlowForms.validate(nodes.joined(separator: "\n"))
        #expect(tooMany.contains { $0.message.contains("at most 80 nodes") }, "\(tooMany)")

        var deep = ["flow mind"]
        for i in 0..<8 { deep.append("n\(i) -> n\(i + 1)") }
        let tooDeep = FlowForms.validate(deep.joined(separator: "\n"))
        #expect(tooDeep.contains { $0.message.contains("at most 8 levels") }, "\(tooDeep)")
    }
}

@Suite struct FlowSankeyTests {
    static let energy = """
        flow sankey
        unit MW
        Coal -> Plant = 60
        Gas -> Plant = 40
        Plant -> Power = 38
        Plant -> Heat = 62
        mark Power: accent
        """

    static let request = """
        flow sankey
        unit ms
        req: Request
        req -> dns = 18
        req -> tls = 32
        req -> app = 150
        app -> auth = 24
        app -> db = 88
        app -> render = 38
        db -> index = 28
        db -> scan = 60
        mark scan: warn
        mark db -> scan: bad
        """

    static let grades = """
        flow sankey
        a1: A (Term 1)
        b1: B (Term 1)
        c1: C (Term 1)
        a2: A (Term 2)
        b2: B (Term 2)
        c2: C (Term 2)
        a1 -> a2 = 24
        a1 -> b2 = 6
        b1 -> a2 = 12
        b1 -> b2 = 30
        b1 -> c2 = 8
        c1 -> b2 = 10
        c1 -> c2 = 18
        mark a1 -> a2: good
        mark b1 -> c2: warn
        """

    static let crowded = """
        flow sankey
        s1 -> m1 = 40
        s1 -> m2 = 25
        s1 -> m3 = 15
        s2 -> m1 = 20
        s2 -> m2 = 35
        s2 -> m4 = 30
        s3 -> m2 = 15
        s3 -> m3 = 40
        s3 -> m4 = 20
        m1 -> k1 = 30
        m1 -> k2 = 20
        m1 -> k3 = 10
        m2 -> k1 = 25
        m2 -> k2 = 30
        m2 -> k4 = 20
        m3 -> k2 = 25
        m3 -> k3 = 30
        m4 -> k3 = 20
        m4 -> k4 = 30
        k1 -> out1 = 55
        mark m2: accent
        """

    static let stepped = """
        flow sankey
        unit MW
        Coal -> Plant = 60
        Gas -> Plant = 40
        Plant -> Power = 38
        Plant -> Heat = 62
        step "Current": Coal dominates.
          focus Coal -> Plant
        step "Transition": Gas increases and coal drops.
          set Coal -> Plant = 30
          set Gas -> Plant = 70
          set Plant -> Power = 50
          set Plant -> Heat = 50
          mark Gas -> Plant: good
          mark Plant -> Power: accent
        step "Hide heat": Hide the heat band.
          hide Plant -> Heat
        step "Show heat": Bring heat back.
          show Plant -> Heat
        """

    static let examples: [(name: String, source: String)] = [
        ("energy", energy),
        ("request", request),
        ("grades", grades),
        ("crowded", crowded),
        ("stepped", stepped),
        ("skip-steps", """
            flow sankey
            unit GB
            Phone -> Cloud = 20
            Laptop -> Cloud = 30
            Cloud -> Storage = 50
            Phone -> Storage = 10
            step "Week 1": Phone backup starts.
              set Phone -> Storage = 40
            step "Week 2": Backup peaks.
              set Phone -> Storage = 90
            step "Week 3": Backup stops.
              set Phone -> Storage = 5
            """),
        ("steps-tagged", """
            flow sankey
            unit MW
            Coal -> Plant = 60
            Gas -> Plant = 40
            Plant -> Power = 38
            Plant -> Heat = 62
            step "Loss": Plant output drops below input.
              set Plant -> Heat = 30
              tag Plant: 20 MW loss
            """),
        ("fanout-and-chain", """
            flow sankey
            a -> b, c = 5
            b, c -> d = 5
            mark d: accent
            """),
        ("loss-node", """
            flow sankey
            unit kW
            Grid -> Inverter = 100
            Inverter -> Home = 88
            mark Inverter: warn
            """),
        ("zero-flow", """
            flow sankey
            a -> b = 10
            a -> c = 0
            """),
    ]

    @Test func everyExampleBuildsWithNoOverlapAndTextInsideBounds() throws {
        for (name, source) in Self.examples {
            let scene = try FlowScene(source: source)
            try assertTextClean(scene, name: "sankey/\(name)")
            try assertBandsClearOfBars(scene, name: "sankey/\(name)")
            try assertInnerLabelsBesideOwnBar(scene, name: "sankey/\(name)")
            try assertOuterLabelsCenteredOnBars(scene, name: "sankey/\(name)")
            // A label may lie over a band when neither side is clear, so only the ordinary examples must be clear.
            if name != "crowded" {
                try assertInnerLabelsClearOfBands(scene, name: "sankey/\(name)")
            }
            try assertBandsLeavingBarDoNotCross(scene, name: "sankey/\(name)")
            let encoded = try JSONEncoder().encode(scene)
            let decoded = try JSONDecoder().decode(FlowScene.self, from: encoded)
            #expect(decoded == scene)
            #expect(encoded.count < 2_000_000)
        }
    }

    @Test func skippingBandsStayClearOfOtherBarsAcrossGeneratedGraphsAndSteps() throws {
        // Explicit probe case that failed on d68b7d7.
        let skip = """
            flow sankey
            unit TB
            coal -> grid = 40
            gas -> grid = 25
            gas -> homes = 30
            solar -> grid = 5
            wind -> grid = 1
            grid -> homes = 30
            grid -> industry = 28
            grid -> loss = 13
            """
        try assertBandsClearOfBars(try FlowScene(source: skip), name: "sankey/skip-probe")
        try assertInnerLabelsBesideOwnBar(try FlowScene(source: skip), name: "sankey/skip-probe")
        try assertInnerLabelsClearOfBands(try FlowScene(source: skip), name: "sankey/skip-probe")

        // Deterministic generated DAGs with 1-, 2-, and 3-column skipping bands across multiple steps.
        var rng: UInt64 = 0x5A1C_E100_4242
        func next(_ bound: Int) -> Int {
            rng = rng &* 6364136223846793005 &+ 1442695040888963407
            return Int((rng >> 33) % UInt64(max(1, bound)))
        }

        for g in 0..<40 {
            let cols = 3 + (g % 4) // 3, 4, 5, or 6 columns
            var colNodes: [[String]] = []
            for c in 0..<cols {
                let count = 1 + next(3) // 1..3 nodes per column
                colNodes.append((0..<count).map { "c\(c)n\($0)" })
            }
            var lines = ["flow sankey"]
            var added = Set<String>()
            var skippingEdges: [(String, String)] = []

            // Chain adjacent columns so column depths are realized.
            for c in 0..<(cols - 1) {
                for u in colNodes[c] {
                    let v = colNodes[c + 1][next(colNodes[c + 1].count)]
                    let key = "\(u)->\(v)"
                    if added.insert(key).inserted {
                        lines.append("\(u) -> \(v) = \(5 + next(30))")
                    }
                }
                for v in colNodes[c + 1] where !added.contains(where: { $0.hasSuffix("->\(v)") }) {
                    let u = colNodes[c][next(colNodes[c].count)]
                    let key = "\(u)->\(v)"
                    if added.insert(key).inserted {
                        lines.append("\(u) -> \(v) = \(5 + next(30))")
                    }
                }
            }
            // Add 1 to 4 skipping edges across non-adjacent columns.
            let skipCount = 1 + next(4)
            for _ in 0..<(skipCount * 3) where skippingEdges.count < skipCount {
                let c1 = next(cols - 2)
                let c2 = c1 + 2 + next(cols - c1 - 2)
                let u = colNodes[c1][next(colNodes[c1].count)]
                let v = colNodes[c2][next(colNodes[c2].count)]
                let key = "\(u)->\(v)"
                if added.insert(key).inserted {
                    lines.append("\(u) -> \(v) = \(3 + next(25))")
                    skippingEdges.append((u, v))
                }
            }
            guard !skippingEdges.isEmpty else { continue }

            // Vary the skipping band across steps on half the graphs.
            if g % 2 == 0 {
                let (u, v) = skippingEdges[0]
                lines.append("step \"Grow\": Band grows.")
                lines.append("  set \(u) -> \(v) = \(20 + next(40))")
                lines.append("step \"Zero\": Band drops to zero.")
                lines.append("  set \(u) -> \(v) = 0")
                lines.append("step \"Return\": Band returns.")
                lines.append("  set \(u) -> \(v) = \(8 + next(20))")
            }

            let scene = try FlowScene(source: lines.joined(separator: "\n"))
            try assertBandsClearOfBars(scene, name: "sankey/gen-\(g)")
            try assertInnerLabelsBesideOwnBar(scene, name: "sankey/gen-\(g)")
            try assertOuterLabelsCenteredOnBars(scene, name: "sankey/gen-\(g)")
            try assertBandsLeavingBarDoNotCross(scene, name: "sankey/gen-\(g)")
            // Also verify identical SVG path command signatures across steps for every band.
            for bi in scene.marks.indices where scene.marks[bi].role == .band {
                let sigs = scene.steps.map { pathSignature($0.marks[bi].d) }
                #expect(Set(sigs).count == 1, "gen-\(g) band \(bi) path commands changed: \(sigs)")
            }
        }
    }

    @Test func guideExampleParses() {
        let example = guideExample(for: flowSankeyForm)
        #expect(FlowForms.validate(example).isEmpty, "\(FlowForms.validate(example))")
    }

    @Test func columnsFollowLongestPathLeftToRightAndTotalsMatch() throws {
        let scene = try FlowScene(source: Self.energy)
        let texts = textMarks(in: scene, step: 0)
        let coal = texts.first { $0.text == "Coal 60 MW" }!
        let gas = texts.first { $0.text == "Gas 40 MW" }!
        let plant = texts.first { $0.text == "Plant 100 MW" }!
        let power = texts.first { $0.text == "Power 38 MW" }!
        let heat = texts.first { $0.text == "Heat 62 MW" }!
        #expect(coal.x < plant.x && gas.x < plant.x)
        #expect(plant.x < power.x && plant.x < heat.x)
    }

    @Test func fanoutAppliesAmountToEachArrow() throws {
        let scene = try FlowScene(source: """
            flow sankey
            a -> b, c = 5
            b, c -> d = 5
            """)
        let texts = textMarks(in: scene, step: 0).map(\.text)
        #expect(texts.contains("a 10"))
        #expect(texts.contains("b 5"))
        #expect(texts.contains("c 5"))
        #expect(texts.contains("d 10"))
    }

    @Test func markingNodeColorsIncomingOrOutgoingBandsAndBandMarkOverrides() throws {
        let scene = try FlowScene(source: """
            flow sankey
            a -> b = 10
            c -> d = 10
            b -> e = 10
            d -> e = 10
            mark a: good
            mark e: accent
            mark d -> e: warn
            """)
        let st = scene.steps[0].marks
        let bandTones = scene.marks.indices.filter { scene.marks[$0].role == .band }.map { st[$0].tone }
        // a -> b gets good (a has no incoming), b -> e gets accent (into e), d -> e gets warn (explicit overrides e), c -> d neutral.
        #expect(bandTones.contains("good"))
        #expect(bandTones.contains("accent"))
        #expect(bandTones.contains("warn"))
    }

    @Test func stepsKeepScaleAndMorphPathsHaveIdenticalCommands() throws {
        let scene = try FlowScene(source: Self.stepped)
        #expect(scene.stepped && scene.steps.count == 4)
        let bandIndices = scene.marks.indices.filter { scene.marks[$0].role == .band }
        for bi in bandIndices {
            let sigs = scene.steps.map { pathSignature($0.marks[bi].d) }
            #expect(Set(sigs).count == 1, "band \(bi) path commands changed between steps: \(sigs)")
        }
        // Step 1 updates totals.
        let s1Texts = textMarks(in: scene, step: 1).map(\.text)
        #expect(s1Texts.contains("Coal 30 MW") && s1Texts.contains("Gas 70 MW"))
        #expect(s1Texts.contains("Power 50 MW") && s1Texts.contains("Heat 50 MW"))
        // Step 2 hides Plant -> Heat, reducing Plant -> Heat bar visibility and Heat total.
        let s2Texts = textMarks(in: scene, step: 2).map(\.text)
        #expect(s2Texts.contains("Heat 0 MW"))
    }

    @Test func innerNodeWithUnbalancedInAndOutShowsLeftoverBar() throws {
        let scene = try FlowScene(source: """
            flow sankey
            Grid -> Inverter = 100
            Inverter -> Home = 88
            """)
        let texts = textMarks(in: scene, step: 0).map(\.text)
        #expect(texts.contains("Inverter 100"))
        #expect(texts.contains("Home 88"))
        // Inverter bar height > Home bar height.
        let barIndices = scene.marks.indices.filter { scene.marks[$0].role == .dot }
        #expect(barIndices.count == 3)
        let heights = barIndices.map { rectHeight(scene.steps[0].marks[$0].d) }
        #expect(heights[1] > heights[2])
        #expect(abs(heights[0] - heights[1]) < 0.2)
    }

    @Test(arguments: [
        ("flow sankey", 1, "at least one arrow"),
        ("flow sankey extra\na -> b = 5", 1, "no extra words"),
        ("flow sankey\na -> b", 2, "needs an amount"),
        ("flow sankey\na -> b = -5", 2, "cannot be negative"),
        ("flow sankey\na -> b = NaN", 2, "NaN"),
        ("flow sankey\na -> b = 1e15", 2, "too large"),
        ("flow sankey\na -> a = 5", 2, "cannot point at itself"),
        ("flow sankey\na -> b = 5\na -> b = 3", 3, "add the amounts up"),
        ("flow sankey\na -> b = 5\nb -> a = 3", 2, "cycle"),
        ("flow sankey\na -> b = 5\nb -> c = 5\nc -> a = 5", 2, "cycle"),
        ("flow sankey\n\"A\" -> b = 5", 2, "quoted names are not supported"),
        ("flow sankey\na -> b = 5\nmark c: accent", 3, "unknown node `c`"),
        ("flow sankey\na -> b = 5\nmark a -> c: accent", 3, "unknown band `a -> c`"),
        ("flow sankey\na -> b = 5\nstep \"S\"\n  set a = 10", 4, "only arrows take numbers"),
        ("flow sankey\na -> b = 5\nstep \"S\"\n  set a -> b = -1", 4, "cannot be negative"),
        ("flow sankey\na -> b = 5\nstep \"S\"\n  send a -> b: hi", 4, "not supported in `flow sankey`"),
    ] as [(String, Int, String)])
    func reportsSankeyErrorsByLine(source: String, line: Int, expected: String) {
        let issues = FlowForms.validate(source)
        #expect(issues.contains { $0.line == line && $0.message.contains(expected) }, "\(issues)")
    }

    @Test func rejectsOverFortyNodesAndOverHundredArrows() {
        var nodes = ["flow sankey"]
        for i in 1...40 { nodes.append("s0 -> n\(i) = 1") }
        let tooManyNodes = FlowForms.validate(nodes.joined(separator: "\n"))
        #expect(tooManyNodes.contains { $0.message.contains("at most 40 nodes") }, "\(tooManyNodes)")

        var edges = ["flow sankey"]
        var count = 0
        outer: for i in 0..<15 {
            for j in (i + 1)..<15 {
                edges.append("n\(i) -> n\(j) = 1")
                count += 1
                if count == 101 { break outer }
            }
        }
        let tooManyEdges = FlowForms.validate(edges.joined(separator: "\n"))
        #expect(tooManyEdges.contains { $0.message.contains("at most 100 arrows") }, "\(tooManyEdges)")
    }

    @Test func directionErrorListsFlowMindAndFlowSankey() {
        let bad = FlowForms.validate("flow mnd\na -> b")
        #expect(bad.contains { $0.line == 1 && $0.message.contains("`flow mind`") && $0.message.contains("`flow sankey`") && $0.message.contains("did you mean `flow mind`?") }, "\(bad)")
        let sanky = FlowForms.validate("flow sanky\na -> b = 1")
        #expect(sanky.contains { $0.line == 1 && $0.message.contains("did you mean `flow sankey`?") }, "\(sanky)")
    }

    @Test func truncatedAndShuffledInputsNeverCrashOrOverflow() {
        let seeds = [
            FlowMindTests.memory,
            FlowMindTests.stepped,
            FlowSankeyTests.energy,
            FlowSankeyTests.stepped,
        ]
        var rng: UInt64 = 0xC0FF_EE42_9911
        func next() -> Int {
            rng = rng &* 6364136223846793005 &+ 1442695040888963407
            return Int((rng >> 33) & 0x7FFF_FFFF)
        }
        for seed in seeds {
            let lines = seed.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            for end in 0...lines.count {
                let slice = lines.prefix(end).joined(separator: "\n")
                let (scene, _, _) = FlowForms.parse(slice)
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

// MARK: - Shared visual assertions

private struct TextBox {
    var mark: Int
    var text: String
    var x: Double
    var y: Double
    var left: Double
    var right: Double
    var top: Double
    var bottom: Double
    /// The edges of the drawn text, without the slack that `left` and `right` include.
    var realLeft: Double
    var realRight: Double
}

private func textMarks(in scene: FlowScene, step: Int) -> [TextBox] {
    let ms = scene.steps[step].marks
    return scene.marks.indices.compactMap { i -> TextBox? in
        let meta = scene.marks[i]
        let st = ms[i]
        guard st.on, !st.text.isEmpty, meta.role == .title || meta.role == .note || meta.role == .value else {
            return nil
        }
        let size = meta.role == .title ? 14.0 : 12.0
        let medium = meta.role == .title
        let w = FlowText.width(st.text, size: size, medium: medium)
        let h = meta.role == .title ? 15.0 : 13.0
        let left: Double
        if meta.anchor == "middle" { left = st.x - w / 2 }
        else if meta.anchor == "end" { left = st.x - w }
        else { left = st.x }
        let adv = FlowText.advance(st.text, size: size, medium: medium)
        let realLeft: Double
        if meta.anchor == "middle" { realLeft = st.x - adv / 2 }
        else if meta.anchor == "end" { realLeft = st.x - adv }
        else { realLeft = st.x }
        return TextBox(
            mark: i, text: st.text, x: st.x, y: st.y,
            left: left, right: left + w,
            top: st.y - h / 2, bottom: st.y + h / 2,
            realLeft: realLeft, realRight: realLeft + adv
        )
    }
}

private func assertTextClean(_ scene: FlowScene, name: String) throws {
    #expect(scene.x.isFinite && scene.y.isFinite && scene.w.isFinite && scene.h.isFinite)
    for stepIdx in scene.steps.indices {
        let boxes = textMarks(in: scene, step: stepIdx)
        for b in boxes {
            #expect(b.left >= scene.x - 0.5 && b.right <= scene.x + scene.w + 0.5,
                    "\(name) step \(stepIdx): `\(b.text)` leaves horizontally (\(b.left)...\(b.right) vs \(scene.x)...\(scene.x + scene.w))")
            #expect(b.top >= scene.y - 0.5 && b.bottom <= scene.y + scene.h + 0.5,
                    "\(name) step \(stepIdx): `\(b.text)` leaves vertically (\(b.top)...\(b.bottom) vs \(scene.y)...\(scene.y + scene.h))")
        }
        for i in 0..<boxes.count {
            for j in (i + 1)..<boxes.count {
                let a = boxes[i], b = boxes[j]
                let overlapX = min(a.right, b.right) - max(a.left, b.left)
                let overlapY = min(a.bottom, b.bottom) - max(a.top, b.top)
                #expect(overlapX <= 0.5 || overlapY <= 0.5,
                        "\(name) step \(stepIdx): `\(a.text)` overlaps `\(b.text)` (\(overlapX)x\(overlapY))")
            }
        }
    }
}

private func guideExample(for form: FlowForm) -> String {
    guard let idx = form.guide.range(of: "Example:\n") else { return "" }
    return String(form.guide[idx.upperBound...])
}

private func pathSignature(_ d: String) -> String {
    d.filter(\.isLetter)
}

private func rectHeight(_ d: String) -> Double {
    guard let r = parseRect(d) else { return 0 }
    return r.bottom - r.top
}

private struct RectBox {
    var left: Double
    var right: Double
    var top: Double
    var bottom: Double
}

private struct Point {
    var x: Double
    var y: Double
}

private func parseRect(_ d: String) -> RectBox? {
    // Expects "Mx,yHx2Vy2HxZ"
    let nums = parsePathNumbers(d)
    guard nums.count >= 4 else { return nil }
    let x1 = nums[0], y1 = nums[1], x2 = nums[2], y2 = nums[3]
    return RectBox(left: min(x1, x2), right: max(x1, x2), top: min(y1, y2), bottom: max(y1, y2))
}

private func parsePathNumbers(_ d: String) -> [Double] {
    var out: [Double] = []
    var cur = ""
    func flush() {
        if let v = Double(cur) { out.append(v) }
        cur = ""
    }
    for c in d {
        if c.isNumber || c == "." || c == "-" || c == "e" || c == "E" {
            if c == "-", !cur.isEmpty, cur.last != "e", cur.last != "E" { flush() }
            cur.append(c)
        } else {
            flush()
        }
    }
    flush()
    return out
}

/// Samples a Sankey band outline (`M (C|H)* V (C|H)* Z`) into top and bottom `(x, y)` polylines left-to-right.
private func parseBandPolylines(_ d: String) -> (top: [Point], bottom: [Point])? {
    struct Cmd { var op: Character; var vals: [Double] }
    var cmds: [Cmd] = []
    var curOp: Character?
    var curBuf = ""
    func finishCmd() {
        if let op = curOp {
            cmds.append(Cmd(op: op, vals: parsePathNumbers(curBuf)))
        }
        curBuf = ""
    }
    for c in d {
        if c.isLetter && c != "e" && c != "E" {
            finishCmd()
            curOp = c
        } else {
            curBuf.append(c)
        }
    }
    finishCmd()

    guard let first = cmds.first, first.op == "M", first.vals.count >= 2 else { return nil }
    var top: [Point] = [Point(x: first.vals[0], y: first.vals[1])]
    var bottom: [Point] = []
    var cur = top[0]
    var inBottom = false

    func appendLine(to p: Point) {
        if inBottom { bottom.append(p) } else { top.append(p) }
        cur = p
    }
    func appendCubic(c1: Point, c2: Point, end: Point, steps: Int = 20) {
        let p0 = cur
        for k in 1...steps {
            let t = Double(k) / Double(steps)
            let mt = 1 - t
            let x = mt * mt * mt * p0.x + 3 * mt * mt * t * c1.x + 3 * mt * t * t * c2.x + t * t * t * end.x
            let y = mt * mt * mt * p0.y + 3 * mt * mt * t * c1.y + 3 * mt * t * t * c2.y + t * t * t * end.y
            let p = Point(x: x, y: y)
            if inBottom { bottom.append(p) } else { top.append(p) }
        }
        cur = end
    }

    for cmd in cmds.dropFirst() {
        switch cmd.op {
        case "C":
            guard cmd.vals.count >= 6 else { return nil }
            appendCubic(
                c1: Point(x: cmd.vals[0], y: cmd.vals[1]),
                c2: Point(x: cmd.vals[2], y: cmd.vals[3]),
                end: Point(x: cmd.vals[4], y: cmd.vals[5])
            )
        case "H":
            guard cmd.vals.count >= 1 else { return nil }
            let endX = cmd.vals[0]
            appendLine(to: Point(x: (cur.x + endX) / 2, y: cur.y))
            appendLine(to: Point(x: endX, y: cur.y))
        case "V":
            guard cmd.vals.count >= 1 else { return nil }
            let end = Point(x: cur.x, y: cmd.vals[0])
            inBottom = true
            bottom.append(end)
            cur = end
        case "Z":
            break
        default:
            return nil
        }
    }
    guard top.count >= 2, bottom.count >= 2 else { return nil }
    return (top, bottom.reversed())
}

/// Evaluates `y` along a monotonically-x-increasing polyline at `x`.
private func sampleY(_ poly: [Point], at x: Double) -> Double? {
    guard let first = poly.first, let last = poly.last else { return nil }
    if x < first.x - 1e-6 || x > last.x + 1e-6 { return nil }
    if x <= first.x { return first.y }
    if x >= last.x { return last.y }
    for i in 0..<(poly.count - 1) {
        let a = poly[i], b = poly[i + 1]
        if x >= a.x - 1e-9 && x <= b.x + 1e-9 {
            let span = b.x - a.x
            if abs(span) < 1e-9 { return a.y }
            let t = (x - a.x) / span
            return a.y + (b.y - a.y) * t
        }
    }
    return last.y
}

private func assertBandsClearOfBars(_ scene: FlowScene, name: String) throws {
    let bandIndices = scene.marks.indices.filter { scene.marks[$0].role == .band }
    let barIndices = scene.marks.indices.filter { scene.marks[$0].role == .dot }
    for stepIdx in scene.steps.indices {
        let ms = scene.steps[stepIdx].marks
        let bars: [(idx: Int, rect: RectBox)] = barIndices.compactMap { i in
            guard ms[i].on, let r = parseRect(ms[i].d), r.bottom > r.top else { return nil }
            return (i, r)
        }
        for bi in bandIndices {
            let st = ms[bi]
            guard st.on, let poly = parseBandPolylines(st.d) else { continue }
            guard let t0 = poly.top.first, let t1 = poly.top.last,
                  let b0 = poly.bottom.first, let b1 = poly.bottom.last else { continue }
            // Band's own ends: source bar touches left edge, target bar touches right edge.
            let srcBar = bars.first { abs($0.rect.right - t0.x) < 0.5 && $0.rect.top <= t0.y + 0.5 && $0.rect.bottom >= b0.y - 0.5 }?.idx
            let dstBar = bars.first { abs($0.rect.left - t1.x) < 0.5 && $0.rect.top <= t1.y + 0.5 && $0.rect.bottom >= b1.y - 0.5 }?.idx

            for bar in bars where bar.idx != srcBar && bar.idx != dstBar {
                if bar.rect.right <= t0.x + 0.05 || bar.rect.left >= t1.x - 0.05 { continue }
                let xs = [bar.rect.left, (bar.rect.left + bar.rect.right) / 2, bar.rect.right]
                for x in xs {
                    guard let yt = sampleY(poly.top, at: x), let yb = sampleY(poly.bottom, at: x) else { continue }
                    let overlapsY = yb > bar.rect.top - 0.1 && yt < bar.rect.bottom + 0.1
                    #expect(!overlapsY,
                            "\(name) step \(stepIdx): band \(bi) hits bar \(bar.idx) at x=\(x) (band \(yt)...\(yb) vs bar \(bar.rect.top)...\(bar.rect.bottom))")
                }
            }
        }
    }
}

/// Bands that leave the same bar keep their order from the bar until the nearer band reaches its target.
private func assertBandsLeavingBarDoNotCross(_ scene: FlowScene, name: String) throws {
    let bandIndices = scene.marks.indices.filter { scene.marks[$0].role == .band }
    let barIndices = scene.marks.indices.filter { scene.marks[$0].role == .dot }
    for stepIdx in scene.steps.indices {
        let ms = scene.steps[stepIdx].marks
        let bars: [(idx: Int, rect: RectBox)] = barIndices.compactMap { i in
            guard ms[i].on, let r = parseRect(ms[i].d), r.bottom > r.top else { return nil }
            return (i, r)
        }
        var leaving: [Int: [(bi: Int, top: [Point], bottom: [Point])]] = [:]
        for bi in bandIndices {
            guard ms[bi].on, let poly = parseBandPolylines(ms[bi].d),
                  let t0 = poly.top.first, let b0 = poly.bottom.first else { continue }
            guard let src = bars.first(where: { abs($0.rect.right - t0.x) < 0.5 && $0.rect.top <= t0.y + 0.5 && $0.rect.bottom >= b0.y - 0.5 })
            else { continue }
            leaving[src.idx, default: []].append((bi, poly.top, poly.bottom))
        }
        for (src, group) in leaving where group.count > 1 {
            let bar = bars.first { $0.idx == src }!.rect
            let x0 = bar.right + 0.5
            func center(_ b: (bi: Int, top: [Point], bottom: [Point]), _ x: Double) -> Double? {
                guard let yt = sampleY(b.top, at: x), let yb = sampleY(b.bottom, at: x) else { return nil }
                return (yt + yb) / 2
            }
            for i in group.indices {
                for j in group.indices where j > i {
                    let a = group[i], b = group[j]
                    // Up to the nearer of the two targets: past that, the targets may force a crossing.
                    let x1 = min(a.top.last?.x ?? x0, b.top.last?.x ?? x0) - 1
                    guard x1 > x0, let a0 = center(a, x0), let b0 = center(b, x0),
                          let a1 = center(a, x1), let b1 = center(b, x1) else { continue }
                    let before = a0 - b0, after = a1 - b1
                    #expect(!(before * after < 0 && abs(after) > 0.5 && abs(before) > 0.5),
                            "\(name) step \(stepIdx): bands \(a.bi) and \(b.bi) leaving bar \(src) cross just after it (\(before) then \(after))")
                }
            }
        }
    }
}

private func assertInnerLabelsClearOfBands(_ scene: FlowScene, name: String) throws {
    let bandIndices = scene.marks.indices.filter { scene.marks[$0].role == .band }
    let barIndices = scene.marks.indices.filter { scene.marks[$0].role == .dot }
    for stepIdx in scene.steps.indices {
        let ms = scene.steps[stepIdx].marks
        let bars: [RectBox] = barIndices.compactMap { i in
            guard ms[i].on, let r = parseRect(ms[i].d), r.bottom > r.top else { return nil }
            return r
        }
        let bands: [(top: [Point], bottom: [Point])] = bandIndices.compactMap { bi in
            guard ms[bi].on else { return nil }
            return parseBandPolylines(ms[bi].d)
        }
        // Inner labels have anchor == "middle".
        let innerLabels = textMarks(in: scene, step: stepIdx).filter { tb in
            scene.marks.indices.contains { i in
                scene.marks[i].anchor == "middle" && (scene.marks[i].role == .title || scene.marks[i].role == .note) && ms[i].on && ms[i].text == tb.text && ms[i].x == tb.x && ms[i].y == tb.y
            }
        }
        for lbl in innerLabels {
            for bar in bars {
                let ox = min(lbl.right, bar.right) - max(lbl.left, bar.left)
                let oy = min(lbl.bottom, bar.bottom) - max(lbl.top, bar.top)
                #expect(ox <= 0.1 || oy <= 0.1,
                        "\(name) step \(stepIdx): inner label `\(lbl.text)` hits bar (\(ox)x\(oy))")
            }
            for (bi, poly) in bands.enumerated() {
                guard let t0 = poly.top.first, let t1 = poly.top.last else { continue }
                let lo = max(lbl.left, t0.x), hi = min(lbl.right, t1.x)
                guard hi >= lo else { continue }
                for k in 0...6 {
                    let x = lo + (hi - lo) * Double(k) / 6.0
                    guard let yt = sampleY(poly.top, at: x), let yb = sampleY(poly.bottom, at: x) else { continue }
                    let overlaps = yb > lbl.top + 0.1 && yt < lbl.bottom - 0.1
                    #expect(!overlaps,
                            "\(name) step \(stepIdx): inner label `\(lbl.text)` overlaps band \(bi) at x=\(x) (label \(lbl.top)...\(lbl.bottom) vs band \(yt)...\(yb))")
                }
            }
        }
    }
}

/// Label marks follow the bars: the label of node `u` is at `edgeCount + nodeCount + u` and its bar
/// at `edgeCount + u` (see `FlowSankeyLayout.makeMarks`).
private func barIndex(ofLabel mark: Int, in scene: FlowScene) -> Int {
    let edgeCount = scene.marks.filter { $0.role == .band }.count
    let nodeCount = scene.marks.filter { $0.role == .dot }.count
    return edgeCount + (mark - edgeCount - nodeCount)
}

/// Every inner label sits a few points from its own bar, nearer to it than to any other bar,
/// and overlaps no bar. Checked in every step.
private func assertInnerLabelsBesideOwnBar(_ scene: FlowScene, name: String) throws {
    let edgeCount = scene.marks.filter { $0.role == .band }.count
    let nodeCount = scene.marks.filter { $0.role == .dot }.count
    for stepIdx in scene.steps.indices {
        let ms = scene.steps[stepIdx].marks
        let bars: [RectBox?] = (0..<nodeCount).map { u in parseRect(ms[edgeCount + u].d) }
        let shownBars = (0..<nodeCount).compactMap { u -> RectBox? in
            ms[edgeCount + u].on ? bars[u] : nil
        }
        for lbl in textMarks(in: scene, step: stepIdx) where scene.marks[lbl.mark].role == .title && scene.marks[lbl.mark].anchor == "middle" {
            let own = barIndex(ofLabel: lbl.mark, in: scene) - edgeCount
            guard let ownBar = bars[own] else {
                Issue.record("\(name) step \(stepIdx): inner label `\(lbl.text)` has no bar path")
                continue
            }
            // Distance from the label's box to a bar, zero when they touch or overlap.
            func gap(_ r: RectBox) -> Double { max(0, lbl.top - r.bottom, r.top - lbl.bottom) }
            let ownGap = gap(ownBar)
            #expect(ownGap <= 7.5, "\(name) step \(stepIdx): inner label `\(lbl.text)` is \(ownGap) pt from its own bar")
            // Bars in the same column are the ones a label could be mistaken for.
            for (v, other) in bars.enumerated() where v != own {
                guard let other, abs(other.left - ownBar.left) < 0.5 else { continue }
                #expect(gap(other) > ownGap + 0.5,
                        "\(name) step \(stepIdx): inner label `\(lbl.text)` is as near bar \(v) (\(gap(other)) pt) as its own (\(ownGap) pt)")
            }
            for r in shownBars {
                let ox = min(lbl.right, r.right) - max(lbl.left, r.left)
                let oy = min(lbl.bottom, r.bottom) - max(lbl.top, r.top)
                #expect(ox <= 0.1 || oy <= 0.1 || r.bottom <= r.top,
                        "\(name) step \(stepIdx): inner label `\(lbl.text)` overlaps a bar")
            }
        }
    }
}

/// An outer label is centered on its bar, with its tag below it, in every step.
private func assertOuterLabelsCenteredOnBars(_ scene: FlowScene, name: String) throws {
    let edgeCount = scene.marks.filter { $0.role == .band }.count
    let nodeCount = scene.marks.filter { $0.role == .dot }.count
    for stepIdx in scene.steps.indices {
        let ms = scene.steps[stepIdx].marks
        let boxes = textMarks(in: scene, step: stepIdx)
        for lbl in boxes where scene.marks[lbl.mark].role == .title && scene.marks[lbl.mark].anchor != "middle" {
            let u = lbl.mark - edgeCount - nodeCount
            guard let bar = parseRect(ms[edgeCount + u].d) else { continue }
            let tag = boxes.first { scene.marks[$0.mark].role == .note && $0.x == lbl.x && abs($0.y - lbl.y - 15) < 0.5 }
            let center = tag.map { (lbl.y + $0.y) / 2 } ?? lbl.y
            let barCenter = (bar.top + bar.bottom) / 2
            #expect(abs(center - barCenter) <= 0.5,
                    "\(name) step \(stepIdx): outer label `\(lbl.text)` is \(center - barCenter) pt off its bar's center")
        }
    }
}
