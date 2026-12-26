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
            let encoded = try JSONEncoder().encode(scene)
            let decoded = try JSONDecoder().decode(FlowScene.self, from: encoded)
            #expect(decoded == scene)
            #expect(encoded.count < 2_000_000)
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
    var text: String
    var x: Double
    var y: Double
    var left: Double
    var right: Double
    var top: Double
    var bottom: Double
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
        return TextBox(
            text: st.text, x: st.x, y: st.y,
            left: left, right: left + w,
            top: st.y - h / 2, bottom: st.y + h / 2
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
    // Expects "Mx,yHx2Vy2HxZ"
    guard let vRange = d.range(of: "V"), let hRange = d.range(of: "H", range: vRange.upperBound..<d.endIndex),
          let mComma = d.range(of: ","), let firstH = d.range(of: "H") else { return 0 }
    let y1 = Double(d[mComma.upperBound..<firstH.lowerBound]) ?? 0
    let y2 = Double(d[vRange.upperBound..<hRange.lowerBound]) ?? 0
    return y2 - y1
}
