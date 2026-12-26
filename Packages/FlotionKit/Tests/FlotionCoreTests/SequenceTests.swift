import Foundation
import Testing
@testable import FlotionCore

@Suite struct SequenceTests {
    static let basic = """
        sequence
        user: Browser {shape: pill}
        api: API
        db: Database {shape: database}
        user -> api: GET /notes
        api -> api: Check the token
        group retry "Until it succeeds" {
          api -> db: SELECT
        }
        db -> api: rows {style: dashed}
        note api: Cached for 60 s
        """

    static let stepped = """
        sequence
        client: Client {shape: pill}
        api: API
        cache: Redis {shape: database}
        db: Postgres {shape: database}
        step "Request": Client asks for the feed.
          client -> api: GET /feed
        step "Fan out": API checks cache and database together.
          api -> cache: get feed:42
          api -> db: SELECT * FROM notes
          tag cache: miss
          mark cache: warn
        step "Focus API and DB": Inspect the database call.
          focus api, db
        step "Reply": Return rows and cache them.
          db -> api: rows {style: dashed}
          send api -> client: 200 OK {style: dashed}
          note api: Cached for 60 s
          mark client: good
        step "Hide cache": Hide the cache lifeline.
          hide cache
        step "Show cache": Bring cache back and rename API.
          show cache
          set api: Notes API
          mark cache: none
        """

    static let groupInStep = """
        sequence
        user: Browser
        api: API
        db: Postgres {shape: database}
        step "Call": User hits the API.
          user -> api: POST /notes
        step "Retry": Retry block appears during this step.
          group retry "Until it succeeds" {
            api -> db: INSERT
          }
        step "Done": Confirm to the browser.
          db -> api: ok {style: dashed}
          api -> user: 201 Created {style: dashed}
        """

    static let allEdgeTypesAndShapes = """
        sequence
        a: Start {shape: pill}
        b: Gate {shape: diamond}
        c: Hub {shape: circle}
        d: Store {shape: database}
        e: Worker {shape: box}
        a -> b: forward
        b -> c: backward {type: backward}
        c -> d: bidirectional {type: bidirectional}
        d -> e: undirected {type: undirected}
        e -> a: reply {style: dashed}
        """

    static let multiHop = """
        sequence
        user: Browser
        dns: DNS
        proxy: Proxy
        server: Server
        user -> server: GET /index.html
        server -> dns: resolve
        dns -> user: 203.0.113.10 {style: dashed}
        user -> server: Very long payload header that spans across intermediate lifelines
        """

    static let crowdedSelfAndLongLabels = """
        sequence
        a: Authentication Service {shape: circle}
        b: API Gateway
        c: Primary Database {shape: database}
        a -> a: Validate signed JWT token claims
        a -> b: Forward authenticated request context headers
        b -> c: SELECT id, title, updated_at FROM notes
        c -> c: Check WAL buffer and flush index
        note a: Token expires in 15 min
        note c: Read replica lag under 5 ms
        """

    static let minimal = """
        sequence
        solo: Worker
        solo -> solo: tick
        """

    static let tonedAndPreOps = """
        sequence
        a: Client
        b: Server
        c: Audit
        a -> b: request
        b -> c: log event
        b -> a: 200 OK {style: dashed}
        mark b: accent
        tag c: async
        focus a, b
        """

    static let allExamples = [
        basic, stepped, groupInStep, allEdgeTypesAndShapes, multiHop,
        crowdedSelfAndLongLabels, minimal, tonedAndPreOps,
    ]

    @Test func guideExampleParses() {
        let lines = sequenceForm.guide.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard let start = lines.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "Example:" }) else {
            Issue.record("sequence guide has no Example: section")
            return
        }
        let example = lines.dropFirst(start + 1).joined(separator: "\n")
        let issues = FlowForms.validate(example)
        #expect(issues.isEmpty, "guide example failed: \(issues)\n\(example)")
    }

    @Test func buildsBasicSceneAndRoundTrips() throws {
        let scene = try FlowScene(source: Self.basic)
        #expect(!scene.stepped && scene.steps.count == 1)
        #expect(scene.nodes.count == 3)
        #expect(scene.edges.count == 4)
        #expect(scene.groups.isEmpty)
        #expect(scene.marks.count == 3 + 2 + 2) // 3 lifelines, 1 group (frame + title), 1 note (frame + text)
        #expect(scene.nodes[0].x < scene.nodes[1].x && scene.nodes[1].x < scene.nodes[2].x)
        #expect(scene.edges[0].ly < scene.edges[1].ly && scene.edges[1].ly < scene.edges[2].ly && scene.edges[2].ly < scene.edges[3].ly)
        #expect(scene.edges[3].solid == false, "dashed reply")

        let encoded = try JSONEncoder().encode(scene)
        let decoded = try JSONDecoder().decode(FlowScene.self, from: encoded)
        #expect(decoded == scene)
    }

    @Test func sendRecordsExplicitSenderEvenNextToTallShape() throws {
        let scene = try FlowScene(source: """
            sequence
            a: A
            b: Authentication Service {shape: circle}
            step "Send"
              a -> b: hi
              b -> a: ok {style: dashed}
            """)
        let sends = scene.steps[0].sends
        #expect(sends == [
            FlowScene.Send(edge: 0, forward: true, to: 1, from: 0),
            FlowScene.Send(edge: 1, forward: true, to: 0, from: 1),
        ])
        let json = String(decoding: try JSONEncoder().encode(scene), as: UTF8.self)
        #expect(json.contains("\"from\":0"))
        #expect(json.contains("\"from\":1"))
    }

    @Test func stepsSendFocusHideShowTagMarkAndSet() throws {
        let scene = try FlowScene(source: Self.stepped)
        #expect(scene.stepped && scene.steps.count == 6)

        // Step 0: only client -> api travels; only client & api are active.
        #expect(scene.steps[0].sends.count == 1)
        #expect(scene.steps[0].sends[0].from == 0 && scene.steps[0].sends[0].to == 1)
        #expect(scene.steps[0].nodes.map(\.active) == [true, true, false, false])

        // Step 1: two messages travel concurrently.
        #expect(scene.steps[1].sends.count == 2)
        #expect(scene.steps[1].edges[1].on && scene.steps[1].edges[1].live)
        #expect(scene.steps[1].edges[2].on && scene.steps[1].edges[2].live)
        #expect(scene.steps[1].nodes[2].tag == "miss" && scene.steps[1].nodes[2].tone == "warn")

        // Step 2: focus api, db dims client, cache, and messages outside (api, db).
        #expect(scene.steps[2].nodes.map(\.dim) == [true, false, true, false])
        #expect(scene.steps[2].edges[0].dim == true, "client -> api dimmed")
        #expect(scene.steps[2].edges[1].dim == true, "api -> cache dimmed")
        #expect(scene.steps[2].edges[2].dim == false, "api -> db stays bright")

        // Step 3: reply and send both travel; note appears.
        #expect(scene.steps[3].sends.count == 2)
        #expect(scene.edges[3].solid == false)
        #expect(scene.edges[4].solid == false)
        #expect(scene.steps[3].nodes[0].tone == "good")
        let noteTextIdx = scene.marks.indices.first { scene.marks[$0].role == .note }!
        #expect(scene.steps[2].marks[noteTextIdx].on == false)
        #expect(scene.steps[3].marks[noteTextIdx].on == true)

        // Step 4: hide cache hides participant, its lifeline (mark 2), and messages touching cache.
        #expect(scene.steps[4].nodes[2].on == false)
        #expect(scene.steps[4].marks[2].on == false)
        #expect(scene.steps[4].edges[1].on == false)

        // Step 5: show cache restores it, set renames api, mark none clears tone.
        #expect(scene.steps[5].nodes[2].on == true)
        #expect(scene.steps[5].marks[2].on == true)
        #expect(scene.steps[5].nodes[1].label == "Notes API")
        #expect(scene.steps[5].nodes[2].tone == nil)
    }

    @Test func groupInsideStepAppearsWithItsMessage() throws {
        let scene = try FlowScene(source: Self.groupInStep)
        let groupTitleIdx = scene.marks.indices.first { scene.marks[$0].role == .note }!
        #expect(scene.steps[0].marks[groupTitleIdx].on == false)
        #expect(scene.steps[1].marks[groupTitleIdx].on == true)
        #expect(scene.steps[1].marks[groupTitleIdx].text == "Until it succeeds")
        #expect(scene.steps[2].marks[groupTitleIdx].on == true)
    }

    @Test func edgeTypesResolveExpectedArrowheadsAndSendDirection() throws {
        let scene = try FlowScene(source: """
            sequence
            a: A
            b: B
            c: C
            d: D
            e: E
            step "All"
              a -> b: fwd
              b -> c: bwd {type: backward}
              c -> d: bi {type: bidirectional}
              d -> e: link {type: undirected}
            """)
        let edges = scene.steps[0].edges
        #expect(edges.map(\.heads) == ["hi", "lo", "both", "none"])
        #expect(scene.steps[0].sends[1] == FlowScene.Send(edge: 1, forward: false, to: 1, from: 2))
    }

    @Test func longMessageAndSelfLoopPushParticipantsApart() throws {
        let scene = try FlowScene(source: """
            sequence
            a: A
            b: B
            a -> a: Check the token carefully
            a -> b: Very long label that must widen the gap between A and B
            """)
        let gap = scene.nodes[1].x - scene.nodes[0].x
        let msgW = FlowText.width("Very long label that must widen the gap between A and B", size: 12, medium: true)
        #expect(gap >= msgW + 20)
        // Self-loop label must end inside the drawing bounds and left of B's lifeline.
        let selfLabelEnd = scene.edges[0].lx + FlowText.width("Check the token carefully", size: 12, medium: true)
        #expect(selfLabelEnd < scene.nodes[1].x)
        #expect(selfLabelEnd <= scene.x + scene.w)
    }

    @Test func lifelinesBreakAroundNotesAndGroupTitles() throws {
        let scene = try FlowScene(source: Self.basic)
        // api is participant index 1; lifeline mark index 1.
        let apiLifeline = scene.steps[0].marks[1].d
        #expect(apiLifeline.components(separatedBy: "M").count - 1 >= 2, "api lifeline breaks behind its note")
    }

    @Test func noTextsOverlapOrLeaveBoundsAcrossAllExamplesAndSteps() throws {
        struct Box { let text: String; let x0: Double; let y0: Double; let x1: Double; let y1: Double }
        func overlaps(_ a: Box, _ b: Box) -> Bool {
            a.x0 < b.x1 && b.x0 < a.x1 && a.y0 < b.y1 && b.y0 < a.y1
        }
        func textBox(text: String, x: Double, y: Double, anchor: String, size: Double, medium: Bool) -> Box {
            let w = FlowText.width(text, size: size, medium: medium)
            let h = size * 1.15
            let x0: Double = switch anchor {
            case "middle": x - w / 2
            case "end": x - w
            default: x
            }
            return Box(text: text, x0: x0, y0: y - h / 2, x1: x0 + w, y1: y + h / 2)
        }

        for (exIdx, source) in Self.allExamples.enumerated() {
            let scene = try FlowScene(source: source)
            #expect(scene.x.isFinite && scene.y.isFinite && scene.w.isFinite && scene.h.isFinite)
            for (sIdx, step) in scene.steps.enumerated() {
                var boxes: [Box] = []
                for (i, ns) in step.nodes.enumerated() where ns.on {
                    let n = scene.nodes[i]
                    let ly = n.y + n.sink + (ns.tag.isEmpty ? 0 : -8)
                    boxes.append(textBox(text: ns.label, x: n.x, y: ly, anchor: "middle", size: 14, medium: true))
                    if !ns.tag.isEmpty {
                        boxes.append(textBox(text: ns.tag, x: n.x, y: n.y + n.sink + 10, anchor: "middle", size: 12, medium: false))
                    }
                }
                for (i, es) in step.edges.enumerated() where es.on && !es.label.isEmpty {
                    let e = scene.edges[i]
                    boxes.append(textBox(text: es.label, x: e.lx, y: e.ly, anchor: e.anchor, size: 12, medium: true))
                }
                for (i, ms) in step.marks.enumerated() where ms.on && !ms.text.isEmpty {
                    let m = scene.marks[i]
                    let size = m.role == .title ? 14.0 : 12.0
                    let medium = m.role == .title
                    boxes.append(textBox(text: ms.text, x: ms.x, y: ms.y, anchor: m.anchor, size: size, medium: medium))
                }
                for b in boxes {
                    #expect(b.x0 >= scene.x - 1 && b.x1 <= scene.x + scene.w + 1,
                            "ex \(exIdx) step \(sIdx): '\(b.text)' leaves horizontal bounds")
                    #expect(b.y0 >= scene.y - 1 && b.y1 <= scene.y + scene.h + 1,
                            "ex \(exIdx) step \(sIdx): '\(b.text)' leaves vertical bounds")
                }
                for i in 0..<boxes.count {
                    for j in (i + 1)..<boxes.count {
                        #expect(!overlaps(boxes[i], boxes[j]),
                                "ex \(exIdx) step \(sIdx): '\(boxes[i].text)' overlaps '\(boxes[j].text)'")
                    }
                }
            }
        }
    }

    @Test(arguments: [
        ("sequence", 1, "at least 1 participant"),
        ("sequence extra\na: A\na -> a: hi", 1, "takes no extra words"),
        ("sequence\na: A", 2, "at least 1 message"),
        ("sequence\nunit ms\na: A\na -> a: hi", 2, "does not use `unit`"),
        ("sequence\na = 5\na -> a: hi", 2, "does not take a number"),
        ("sequence\na: A\na: B\na -> a: hi", 3, "already declared on line 2"),
        ("sequence\na: A\nb: B\na -> c: hi", 4, "unknown participant `c`"),
        ("sequence\napi: API\napo -> api: hi", 3, "did you mean `api`?"),
        ("sequence\na: A\nb: B\na --> b: hi", 4, "Messages are written"),
        ("sequence\na: A\nb: B\na -> b -> a: hi", 4, "one message per line"),
        ("sequence\na: A\nb: B\na -> b: hi {style: wavy}", 4, "dashed"),
        ("sequence\na: A\nb: B\na -> b: hi {type: side}", 4, "type must be one of"),
        ("sequence\na: A\nb: B\na -> b: hi {from: 1}", 4, "take `type` or `style`"),
        ("sequence\na: A {shape: star}\na -> a: hi", 2, "shape must be one of"),
        ("sequence\na: A {color: red}\na -> a: hi", 2, "participants take `shape`"),
        ("sequence\na: A\nb: B\nsend a -> b: hi", 4, "only works inside a step"),
        ("sequence\na: A\nb: B\nhide a\na -> b: hi", 4, "only works inside a step"),
        ("sequence\na: A\nnote b: hi", 3, "unknown participant `b`"),
        ("sequence\na: A\nnote a", 3, "note id: text"),
        ("sequence\na: A\nb: B\nnote a, b: hi", 4, "one participant"),
        ("sequence\na: A\ngroup g \"Empty\" {\n}\na -> a: hi", 3, "is empty"),
        ("sequence\na: A\ngroup g \"Open\" {\na -> a: hi", 3, "never closed"),
        ("sequence\na: A\n}\na -> a: hi", 3, "without an open group"),
        ("sequence\na: A\ngroup g \"Outer\" {\ngroup h \"Inner\" {\na -> a: hi\n}\n}", 4, "cannot be nested"),
        ("sequence\na: A\ngroup g \"Bad\" {\nb: B\na -> a: hi\n}", 4, "outside groups"),
        ("sequence\na: A\ngroup g \"G\" {\na -> a: hi\n}\nfocus g", 6, "encloses messages"),
    ] as [(String, Int, String)])
    func reportsErrorsByLine(source: String, line: Int, expected: String) {
        let issues = FlowForms.validate(source)
        #expect(issues.contains { $0.line == line && $0.message.contains(expected) }, "\(issues)")
    }

    @Test func enforcesLimits() {
        var participants = ["sequence"]
        for i in 1...13 { participants.append("p\(i): P\(i)") }
        participants.append("p1 -> p2: hi")
        #expect(FlowForms.validate(participants.joined(separator: "\n"))
            .contains { $0.line == 14 && $0.message.contains("at most 12 items") })

        var messages = ["sequence", "a: A", "b: B"]
        for i in 1...61 { messages.append("a -> b: m\(i)") }
        #expect(FlowForms.validate(messages.joined(separator: "\n"))
            .contains { $0.line == 64 && $0.message.contains("at most 60 messages") })

        var notes = ["sequence", "a: A"]
        for i in 1...31 { notes.append("note a: n\(i)") }
        #expect(FlowForms.validate(notes.joined(separator: "\n"))
            .contains { $0.line == 33 && $0.message.contains("at most 30 notes") })

        var groups = ["sequence", "a: A"]
        for i in 1...21 {
            groups.append("group g\(i) \"G\(i)\" {")
            groups.append("a -> a: m\(i)")
            groups.append("}")
        }
        #expect(FlowForms.validate(groups.joined(separator: "\n"))
            .contains { $0.message.contains("at most 20 groups") })
    }

    @Test func untrustedTextIsEscapedInSceneScriptTag() throws {
        let payload = "</script><img src=x onerror=alert(1)>"
        let scene = try FlowScene(source: """
            sequence
            a: "\(payload)"
            b: Normal
            a -> b: "\(payload)"
            note a: "\(payload)"
            tag a: "\(payload)"
            """)
        let doc = DiagramTemplate.flowDocument(scene)
        #expect(!doc.contains("</script><img"))
        #expect(doc.contains(#"\u003c\/script>"#))
    }

    @Test func truncatedAndShuffledInputsNeverCrashOrOverflow() {
        var rng: UInt64 = 0x5E0_9876_5432
        func next() -> Int {
            rng = rng &* 6364136223846793005 &+ 1442695040888963407
            return Int((rng >> 33) & 0x7FFF_FFFF)
        }
        for seed in Self.allExamples {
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
