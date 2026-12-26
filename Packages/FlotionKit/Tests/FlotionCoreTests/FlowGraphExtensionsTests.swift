import Foundation
import Testing
@testable import FlotionCore

@Suite struct FlowGraphExtensionsTests {
    static let examples: [(name: String, source: String)] = [
        ("tcp-state-machine", """
            flow right
            closed: CLOSED {shape: pill}
            listen: LISTEN
            syn_rcvd: SYN_RCVD
            syn_sent: SYN_SENT
            est: ESTABLISHED
            fin_wait: FIN_WAIT
            closed -> listen: passive open
            closed -> syn_sent: active open
            listen -> syn_rcvd: recv SYN
            syn_sent -> est: recv SYN+ACK
            syn_rcvd -> est: recv ACK
            est -> fin_wait: close
            fin_wait -> closed: timeout {style: dashed}
            est -> est: recv data
            est -> est: send data
            step "Listen": Server opens a listening socket.
              focus closed, listen
              send closed -> listen: passive open
            step "Data": Traffic flows while established.
              send est -> est: recv data
              send est -> est: send data
              mark est: good
            step "Close": Connection closes and returns to CLOSED.
              send est -> fin_wait: close
            """),
        ("process-states", """
            flow right
            init {shape: start}
            new: New
            ready: Ready
            running: Running
            waiting: Waiting
            term: Terminated
            done {shape: end}
            init -> new
            new -> ready: admit
            ready -> running: dispatch
            running -> ready: preempt
            running -> waiting: I/O wait
            waiting -> ready: I/O done
            running -> running: tick
            running -> term: exit
            term -> done
            step "Admit": A new process enters the ready queue.
              send init -> new
              send new -> ready: admit
            step "Run": The scheduler dispatches the process and it executes instructions.
              send ready -> running: dispatch
              mark running: accent
            step "Tick": A timer tick keeps it running.
              send running -> running: tick
            step "Block": Waiting for disk moves the process aside.
              send running -> waiting: I/O wait
              mark running: none
              mark waiting: warn
            step "Exit": The process finishes and reaches the end mark.
              send running -> term: exit
              send term -> done
              mark term: good
            """),
        ("retry-right", """
            flow right
            client: Client
            api: API
            db: Store {shape: database}
            client -> api: request
            api -> api: retry
            api -> api: backoff
            api -> db: query
            step "Try": API tries the request and retries on transient errors.
              send client -> api: request
              send api -> api: retry
            step "Backoff": Second retry waits longer before trying again.
              send api -> api: backoff
              tag api: attempt 3
            """),
        ("retry-down", """
            flow down
            client: Client
            api: API
            db: Store {shape: database}
            client -> api: request
            api -> api: retry
            api -> api: backoff
            api -> db: query
            step "Try": API tries the request and retries on transient errors.
              send client -> api: request
              send api -> api: retry
            step "Backoff": Second retry waits longer before trying again.
              send api -> api: backoff
              tag api: attempt 3
            """),
        ("er-diagram", """
            flow right
            table users "users" {
              id: int PK
              name: text
              email: text UNIQUE
            }
            table orders "orders" {
              id: int PK
              user_id: int FK
              total: numeric
            }
            table items "line_items" {
              id: int PK
              order_id: int FK
              product_id: int FK
              qty: int
            }
            table products "products" {
              id: int PK
              title: text
              price: numeric
            }
            users -> orders {from: 1, to: many}
            orders -> items {from: 1, to: many}
            products -> items {from: 1, to: many}
            step "Keys": Highlight primary and foreign keys.
              mark users.id: accent
              mark orders.user_id: accent
              mark items.order_id: good
            step "Focus": Focus on orders and line items.
              focus orders, items
              tag orders: active
            """),
        ("class-diagram", """
            flow down
            table page "Page" {
              - id: String
              - title: String
              + rename(title: String): void
              + blocks(): List<Block>
            }
            table block "Block" {
              - id: String
              - kind: BlockType
              + text(): String
            }
            table store "PageStore" {
              + load(id: String): Page
              + save(): void
            }
            page -> block: owns {from: 1, to: 0..*}
            store -> page: persists {style: dashed}
            step "Save": Saving updates the page row.
              mark page.- title: good
              send store -> page: persists
            """),
        ("combined-features", """
            flow right
            s: Start {shape: start}
            group core "Core" {
              table req "Request" {
                id: uuid
                path: text
                retries: int
              }
              worker: Worker
            }
            sink_a: Log
            sink_b: Metrics
            sink_c: Alerts
            e {shape: end}
            s -> req
            req -> worker: dispatch {from: 1, to: 1}
            req -> worker: replay {style: dashed}
            worker -> worker: retry
            worker -> worker: heartbeat
            worker -> sink_a, sink_b, sink_c: emit
            sink_a -> e
            step "Dispatch": Send the request and record a retry.
              send req -> worker: dispatch
              send worker -> worker: retry
              mark req.retries: warn
            step "Replay": Hide the dispatch edge and replay.
              hide req -> worker: dispatch
              send req -> worker: replay
            step "Restore": Show dispatch again and emit concurrently.
              show req -> worker: dispatch
              send worker -> sink_a: emit
              send worker -> sink_b: emit
              send worker -> sink_c: emit
              mark e: good
            """),
    ]

    // MARK: Self-arrows

    @Test func selfLoopsParseLimitAndRouteOrthogonally() throws {
        let source = """
            flow right
            a: Service
            a -> a: retry
            a -> a: backoff
            a -> a: jitter
            step "Loop"
              send a -> a: retry
              send a -> a: backoff
            """
        let (diagram, issues) = FlowParser.parse(source)
        #expect(issues.isEmpty, "\(issues)")
        #expect(diagram.edges.count == 3)
        #expect(diagram.steps[0].ops == [
            .send(edge: 0, against: false, label: "retry", to: "a"),
            .send(edge: 1, against: false, label: "backoff", to: "a"),
        ])

        let layout = FlowLayout.compute(diagram)
        for edge in layout.edges {
            #expect(edge.points.count >= 4)
            for (p, q) in zip(edge.points, edge.points.dropFirst()) {
                #expect(p.x == q.x || p.y == q.y, "self-loop segment is not orthogonal: \(p) -> \(q)")
            }
        }
        let scene = try FlowScene(source: source)
        #expect(scene.steps[0].sends.count == 2)
        #expect(scene.steps[0].sends.allSatisfy { $0.to == 0 })
    }

    @Test func rejectsFourthSelfLoopAndDuplicateOrMixedUnlabeledSelfLoops() {
        let four = FlowParser.parse("a: A\na -> a: r1\na -> a: r2\na -> a: r3\na -> a: r4").issues
        #expect(four.contains { $0.line == 5 && $0.message.contains("at most 3 self arrows") }, "\(four)")

        let dup = FlowParser.parse("a: A\na -> a: retry\na -> a: retry").issues
        #expect(dup.contains { $0.line == 3 && $0.message.contains("already declared") }, "\(dup)")

        let mixed = FlowParser.parse("a: A\na -> a: retry\na -> a").issues
        #expect(mixed.contains { $0.line == 3 && $0.message.contains("distinct label") }, "\(mixed)")

        let unlabeled = FlowParser.parse("a: A\na -> a\na -> a").issues
        #expect(unlabeled.contains { $0.line == 3 && $0.message.contains("already declared") }, "\(unlabeled)")
    }

    // MARK: Parallel same-direction edges

    @Test func parallelSameDirectionEdgesRequireDistinctNonEmptyLabels() {
        let ok = FlowParser.parse("""
            a: A
            b: B
            a -> b: syn
            a -> b: ack
            a -> b: fin
            step "Send"
              send a -> b: ack
              send a -> b: fin
            step "Toggle"
              hide a -> b: syn
              show a -> b: syn
            """)
        #expect(ok.issues.isEmpty, "\(ok.issues)")
        #expect(ok.diagram.edges.count == 3)
        #expect(ok.diagram.steps[0].ops == [
            .send(edge: 1, against: false, label: "ack", to: "b"),
            .send(edge: 2, against: false, label: "fin", to: "b"),
        ])
        #expect(ok.diagram.steps[1].ops == [.hide([.edge(0)]), .show([.edge(0)])])

        let states = ok.diagram.states()
        #expect(states[0].edges.map(\.live) == [false, true, true])
        #expect(states[1].edges.map(\.visible) == [true, true, true])

        let sameLabel = FlowParser.parse("a: A\nb: B\na -> b: dup\na -> b: dup").issues
        #expect(sameLabel.contains { $0.line == 4 && $0.message.contains("already declared") }, "\(sameLabel)")

        let missingNew = FlowParser.parse("a: A\nb: B\na -> b: first\na -> b").issues
        #expect(missingNew.contains { $0.line == 4 && $0.message.contains("already declared") }, "\(missingNew)")

        let missingOld = FlowParser.parse("a: A\nb: B\na -> b\na -> b: second").issues
        #expect(missingOld.contains { $0.line == 4 && $0.message.contains("already declared") }, "\(missingOld)")

        let doubleSend = FlowParser.parse("""
            a: A
            b: B
            a -> b: syn
            a -> b: ack
            step "Dup"
              send a -> b: ack
              send a -> b: ack
            """).issues
        #expect(doubleSend.contains { $0.line == 7 && $0.message.contains("one `send` per step") }, "\(doubleSend)")
    }

    @Test func sendFallsBackToFirstEdgeWhenLabelDoesNotMatchDeclaredLabel() {
        let (diagram, issues) = FlowParser.parse("""
            a: A
            b: B
            a -> b: req
            a -> b: retry
            step "Custom"
              send a -> b: GET /items:42
            """)
        #expect(issues.isEmpty, "\(issues)")
        #expect(diagram.steps[0].ops == [.send(edge: 0, against: false, label: "GET /items:42", to: "b")])
    }

    @Test func sendPrefersDirectionOverLabelMatch() {
        // Exact handshake regression: reverse arrow has matching label, forward arrow does not.
        let handshake = FlowParser.parse("""
            flow right
            client: Client
            server: Server
            client -> server: SYN
            server -> client: ACK
            step "Confirm": The client confirms.
              send client -> server: ACK
            """)
        #expect(handshake.issues.isEmpty, "\(handshake.issues)")
        #expect(handshake.diagram.steps[0].ops == [
            .send(edge: 0, against: false, label: "ACK", to: "server"),
        ])

        // Forward (declared as backward b -> a) beats symmetric and reverse even when they carry the label.
        let forwardOverSymAndRev = FlowParser.parse("""
            a: A
            b: B
            b -> a: hit {type: forward}
            a -> b: hit {type: undirected}
            b -> a: first {type: backward}
            b -> a: hit {type: backward}
            step "Pick"
              send a -> b: hit
            """)
        #expect(forwardOverSymAndRev.issues.isEmpty, "\(forwardOverSymAndRev.issues)")
        #expect(forwardOverSymAndRev.diagram.steps[0].ops == [
            .send(edge: 3, against: true, label: "hit", to: "b"),
        ])

        // Forward without matching label still beats symmetric with matching label.
        let forwardWithoutLabelBeatsSym = FlowParser.parse("""
            a: A
            b: B
            a -> b: other
            a -> b: hit {type: bidirectional}
            step "Pick"
              send a -> b: hit
            """)
        #expect(forwardWithoutLabelBeatsSym.issues.isEmpty, "\(forwardWithoutLabelBeatsSym.issues)")
        #expect(forwardWithoutLabelBeatsSym.diagram.steps[0].ops == [
            .send(edge: 0, against: false, label: "hit", to: "b"),
        ])

        // Symmetric without matching label still beats reverse with matching label.
        let symWithoutLabelBeatsRev = FlowParser.parse("""
            a: A
            b: B
            b -> a: hit
            a -> b: link {type: undirected}
            step "Pick"
              send a -> b: hit
            """)
        #expect(symWithoutLabelBeatsRev.issues.isEmpty, "\(symWithoutLabelBeatsRev.issues)")
        #expect(symWithoutLabelBeatsRev.diagram.steps[0].ops == [
            .send(edge: 1, against: false, label: "hit", to: "b"),
        ])

        // Same label in both directions picks each direction's own arrow.
        let sameBothWays = FlowParser.parse("""
            a: A
            b: B
            a -> b: ACK
            b -> a: ACK
            step "Forward"
              send a -> b: ACK
            step "Back"
              send b -> a: ACK
            """)
        #expect(sameBothWays.issues.isEmpty, "\(sameBothWays.issues)")
        #expect(sameBothWays.diagram.steps[0].ops == [.send(edge: 0, against: false, label: "ACK", to: "b")])
        #expect(sameBothWays.diagram.steps[1].ops == [.send(edge: 1, against: false, label: "ACK", to: "a")])

        // Within symmetric or reverse tiers, a matching declared label beats the first edge in that tier.
        let symLabelMatch = FlowParser.parse("""
            a: A
            b: B
            a -> b: first {type: bidirectional}
            a -> b: second {type: bidirectional}
            step "Pick"
              send b -> a: second
            """)
        #expect(symLabelMatch.issues.isEmpty, "\(symLabelMatch.issues)")
        #expect(symLabelMatch.diagram.steps[0].ops == [.send(edge: 1, against: true, label: "second", to: "a")])

        let revLabelMatch = FlowParser.parse("""
            a: A
            b: B
            b -> a: first
            b -> a: second
            step "Pick"
              send a -> b: second
            """)
        #expect(revLabelMatch.issues.isEmpty, "\(revLabelMatch.issues)")
        #expect(revLabelMatch.diagram.steps[0].ops == [.send(edge: 1, against: true, label: "second", to: "b")])
    }

    @Test func showAndHideWithLabelPreferDirectionFirst() {
        let sameBothWays = FlowParser.parse("""
            a: A
            b: B
            b -> a: ping
            a -> b: ping {type: bidirectional}
            a -> b: ping
            step "Hide"
              hide a -> b: ping
            step "Show"
              show a -> b: ping
            step "HideRev"
              hide b -> a: ping
            """)
        #expect(sameBothWays.issues.isEmpty, "\(sameBothWays.issues)")
        #expect(sameBothWays.diagram.steps[0].ops == [.hide([.edge(2)])])
        #expect(sameBothWays.diagram.steps[1].ops == [.show([.edge(2)])])
        #expect(sameBothWays.diagram.steps[2].ops == [.hide([.edge(0)])])

        let symOverRev = FlowParser.parse("""
            a: A
            b: B
            b -> a: link
            a -> b: link {type: undirected}
            step "Hide"
              hide a -> b: link
            step "Show"
              show a -> b: link
            """)
        #expect(symOverRev.issues.isEmpty, "\(symOverRev.issues)")
        #expect(symOverRev.diagram.steps[0].ops == [.hide([.edge(1)])])
        #expect(symOverRev.diagram.steps[1].ops == [.show([.edge(1)])])
    }

    // MARK: start and end shapes

    @Test func startAndEndShapesHaveOptionalLabelsAndStayUnreservedAsNodeIDs() throws {
        let (d, issues) = FlowParser.parse("""
            s {shape: start}
            start: Start {shape: pill}
            end: End {shape: pill}
            e: Finish {shape: end}
            s -> start -> end -> e
            step "Style"
              mark s: accent
              mark e: good
              tag s: go
              focus s, e
            """)
        #expect(issues.isEmpty, "\(issues)")
        #expect(d.nodes[0].label == "" && d.nodes[0].shape == .start)
        #expect(d.nodes[1].label == "Start" && d.nodes[1].shape == .pill)
        #expect(d.nodes[2].label == "End" && d.nodes[2].shape == .pill)
        #expect(d.nodes[3].label == "Finish" && d.nodes[3].shape == .end)

        let scene = try FlowScene(source: """
            s {shape: start}
            a: Task
            e {shape: end}
            s -> a -> e
            """)
        #expect(scene.nodes[0].kind == "start" && scene.nodes[0].lx == nil)
        #expect(scene.steps[0].nodes[0].label == "")
        #expect(scene.nodes[2].kind == "end" && scene.nodes[2].lx == nil)
        #expect(scene.steps[0].nodes[2].label == "")

        let doc = DiagramTemplate.flowDocument(scene)
        #expect(doc.contains("shape-start") && doc.contains("shape-end") && doc.contains("end-core"))
    }

    // MARK: Tables

    @Test func tablesParseRowsSplitRuleGroupMembershipAndRowMarks() throws {
        let source = """
            flow right
            group db "Schema" {
              table users "users" {
                id: int PK
                name: text
                + save(): void
                fn(x: int): bool
                url: https://example.com
                plain row
              }
              table orders "orders" {
                id: int PK
                user_id: int FK
              }
            }
            users -> orders {from: 1, to: many}
            step "Mark"
              mark users.name: accent
              mark orders: good
              tag orders: v2
            step "Clear"
              mark users.name: none
            """
        let (d, issues) = FlowParser.parse(source)
        #expect(issues.isEmpty, "\(issues)")
        #expect(d.groups[0].members == ["users", "orders"])
        #expect(d.nodes[0].rows == [
            FlowTableRow(name: "id", type: "int PK"),
            FlowTableRow(name: "name", type: "text"),
            FlowTableRow(name: "+ save()", type: "void"),
            FlowTableRow(name: "fn(x: int)", type: "bool"),
            FlowTableRow(name: "url", type: "https://example.com"),
            FlowTableRow(name: "plain row", type: ""),
        ])
        let states = d.states()
        #expect(states[0].nodes[0].rowTones == [1: .accent])
        #expect(states[0].nodes[0].active == true, "marking a row marks the table active")
        #expect(states[1].nodes[0].rowTones.isEmpty)

        let scene = try FlowScene(source: source)
        #expect(scene.nodes[0].kind == "table" && scene.nodes[0].rows?.count == 6)
        #expect(scene.steps[0].nodes[0].rowTones == [nil, "accent", nil, nil, nil, nil])
        #expect(scene.steps[1].nodes[0].rowTones == nil)
    }

    @Test func tableWordStaysUsableAsOrdinaryNodeID() {
        let (d, issues) = FlowParser.parse("""
            table: Data table
            api: API
            table -> api: read
            """)
        #expect(issues.isEmpty, "\(issues)")
        #expect(d.nodes.map(\.id) == ["table", "api"])
        #expect(d.nodes[0].shape == .box)
    }

    @Test func tableAllowsReservedWordsAsColumnNamesAndMarksThem() {
        let source = """
            flow right
            table jobs "jobs" {
              id: int PK
              group: text
              step: int
              table: text
              flow: text
              show: bool
              send: text
              group
              step
              table
              flow
              show
              send
            }
            step "Mark"
              mark jobs.group: accent
              mark jobs.step: good
              mark jobs.table: warn
              mark jobs.flow: bad
              mark jobs.show: muted
              mark jobs.send: accent
            """
        let (d, issues) = FlowParser.parse(source)
        #expect(issues.isEmpty, "\(issues)")
        #expect(d.nodes[0].rows == [
            FlowTableRow(name: "id", type: "int PK"),
            FlowTableRow(name: "group", type: "text"),
            FlowTableRow(name: "step", type: "int"),
            FlowTableRow(name: "table", type: "text"),
            FlowTableRow(name: "flow", type: "text"),
            FlowTableRow(name: "show", type: "bool"),
            FlowTableRow(name: "send", type: "text"),
            FlowTableRow(name: "group", type: ""),
            FlowTableRow(name: "step", type: ""),
            FlowTableRow(name: "table", type: ""),
            FlowTableRow(name: "flow", type: ""),
            FlowTableRow(name: "show", type: ""),
            FlowTableRow(name: "send", type: ""),
        ])
        #expect(d.states()[0].nodes[0].rowTones == [
            1: .accent, 2: .good, 3: .warn, 4: .bad, 5: .muted, 6: .accent,
        ])

        // Rows starting with group/step/table and containing a colon before `{` stay rows.
        let colonRows = FlowParser.parse("""
            table weird "Weird" {
              group: map {a: b}
              group key: map {
              table data: json {
              step "a" + "b": text
            }
            """)
        #expect(colonRows.issues.isEmpty, "\(colonRows.issues)")
        #expect(colonRows.diagram.nodes[0].rows.count == 4)

        // Truly unclosed table containing reserved column names gives a single clear error.
        let unclosed = FlowParser.parse("""
            flow right
            table jobs "jobs" {
              id: int PK
              group: text
              step: int
            """).issues
        #expect(unclosed.count == 1, "\(unclosed)")
        #expect(unclosed.first?.line == 2 && unclosed.first?.message.contains("never closed") == true, "\(unclosed)")

        // Real headers after an unclosed table still report the missing brace before that header.
        let beforeStep = FlowParser.parse("table jobs \"jobs\" {\n  id: int\nstep \"Next\": caption").issues
        #expect(beforeStep.count == 1 && beforeStep[0].line == 3 && beforeStep[0].message.contains("before `step`"), "\(beforeStep)")

        let beforeStepNoCaption = FlowParser.parse("table jobs \"jobs\" {\n  id: int\nstep \"Next\"").issues
        #expect(beforeStepNoCaption.count == 1 && beforeStepNoCaption[0].line == 3 && beforeStepNoCaption[0].message.contains("before `step`"), "\(beforeStepNoCaption)")

        let beforeGroup = FlowParser.parse("table jobs \"jobs\" {\n  id: int\ngroup g \"G\" {\n  a: A\n}").issues
        #expect(beforeGroup.count == 1 && beforeGroup[0].line == 3 && beforeGroup[0].message.contains("before `group`"), "\(beforeGroup)")

        let beforeTable = FlowParser.parse("table jobs \"jobs\" {\n  id: int\ntable other \"Other\" {\n  x: int\n}").issues
        #expect(beforeTable.count == 1 && beforeTable[0].line == 3 && beforeTable[0].message.contains("before `table`"), "\(beforeTable)")
    }

    @Test func rejectsEmptyTableUnclosedTableAndMoreThanTwentyFourRows() {
        let empty = FlowParser.parse("table empty \"Empty\" {\n}").issues
        #expect(empty.contains { $0.line == 1 && $0.message.contains("has no rows") }, "\(empty)")

        let unclosed = FlowParser.parse("table open \"Open\" {\n  id: int").issues
        #expect(unclosed.contains { $0.line == 1 && $0.message.contains("never closed") }, "\(unclosed)")

        var lines = ["table big \"Big\" {"]
        for i in 1...25 { lines.append("c\(i): int") }
        lines.append("}")
        let tooBig = FlowParser.parse(lines.joined(separator: "\n")).issues
        #expect(tooBig.contains { $0.line == 26 && $0.message.contains("at most 24 rows") }, "\(tooBig)")

        let badRowTarget = FlowParser.parse("table u \"u\" {\n  id: int\n}\nstep \"S\"\n  mark u.nope: accent").issues
        #expect(badRowTarget.contains { $0.line == 5 && $0.message.contains("unknown row `nope`") }, "\(badRowTarget)")

        let shapeTable = FlowParser.parse("u: Users {shape: table}").issues
        #expect(shapeTable.contains { $0.line == 1 && $0.message.contains("table u") }, "\(shapeTable)")
    }

    // MARK: Edge end texts and fan-out

    @Test func edgeEndTextsAndFanOutWorkTogether() throws {
        let source = """
            flow right
            entry: Entry
            router: Router
            a: Service A
            b: Service B
            c: Service C
            entry -> router -> a, b, c: route {from: 1, to: many}
            """
        let (d, issues) = FlowParser.parse(source)
        #expect(issues.isEmpty, "\(issues)")
        #expect(d.edges.map { "\($0.from)->\($0.to)" } == [
            "entry->router", "router->a", "router->b", "router->c",
        ])
        #expect(d.edges.allSatisfy { $0.label == "route" && $0.fromText == "1" && $0.toText == "many" })

        let scene = try FlowScene(source: source)
        #expect(scene.edges.allSatisfy { $0.fromText == "1" && $0.toText == "many" })
        #expect(scene.edges.allSatisfy { $0.fx != nil && $0.fy != nil && $0.tx != nil && $0.ty != nil })
    }

    // MARK: Geometry & bounds checks across all examples

    @Test(arguments: Self.examples)
    func allTextsFitBoundsAndAvoidNodes(name: String, source: String) throws {
        let (d, issues) = FlowParser.parse(source)
        #expect(issues.isEmpty, "\(name): \(issues)")
        let l = FlowLayout.compute(d)
        let b = l.bounds

        // All edge runs stay orthogonal.
        for edge in l.edges {
            for (p, q) in zip(edge.points, edge.points.dropFirst()) {
                #expect(p.x == q.x || p.y == q.y, "\(name): slanted run \(p) -> \(q)")
            }
        }

        struct Rect { var x0, y0, x1, y1: Double }
        func textRect(_ p: FlowPoint, _ a: FlowLayout.LabelAnchor, _ w: Double, half: Double = 7) -> Rect {
            let x0 = switch a { case .start: p.x; case .middle: p.x - w / 2; case .end: p.x - w }
            return Rect(x0: x0, y0: p.y - half, x1: x0 + w, y1: p.y + half)
        }
        func overlaps(_ r: Rect, _ s: Rect) -> Bool {
            r.x0 < s.x1 && s.x0 < r.x1 && r.y0 < s.y1 && s.y0 < r.y1
        }

        // Collect all visible text boxes (edge labels, end texts, start/end external labels).
        var textBoxes: [(name: String, rect: Rect)] = []
        for (i, e) in l.edges.enumerated() {
            if e.labelWidth > 0 {
                textBoxes.append(("edge-label-\(i)", textRect(e.label, e.labelAnchor, e.labelWidth)))
            }
            if let fp = e.fromLabel, let fa = e.fromAnchor, e.fromWidth > 0 {
                textBoxes.append(("edge-from-\(i)", textRect(fp, fa, e.fromWidth, half: 6.5)))
            }
            if let tp = e.toLabel, let ta = e.toAnchor, e.toWidth > 0 {
                textBoxes.append(("edge-to-\(i)", textRect(tp, ta, e.toWidth, half: 6.5)))
            }
        }
        for (i, n) in l.nodes.enumerated() {
            if let off = n.labelOffset, let anchor = n.labelAnchor {
                let w = max(d.nodes[i].labels.map { FlowText.width($0, size: 14, medium: true) }.max() ?? 0,
                            d.nodes[i].tags.map { FlowText.width($0, size: 12, medium: false) }.max() ?? 0)
                textBoxes.append(("dot-label-\(d.nodes[i].id)", textRect(FlowPoint(x: n.x + off.x, y: n.y + off.y), anchor, w)))
            }
        }

        for (tname, r) in textBoxes {
            #expect(r.x0 >= b.x && r.x1 <= b.x + b.w && r.y0 >= b.y && r.y1 <= b.y + b.h,
                    "\(name): \(tname) leaves bounds \(b): \(r)")
        }

        // Check no two text boxes overlap.
        for i in textBoxes.indices {
            for j in textBoxes.indices where j > i {
                #expect(!overlaps(textBoxes[i].rect, textBoxes[j].rect),
                        "\(name): \(textBoxes[i].name) overlaps \(textBoxes[j].name): \(textBoxes[i].rect) vs \(textBoxes[j].rect)")
            }
        }

        // Check no table or box node overlaps any other node.
        for i in l.nodes.indices {
            for j in l.nodes.indices where j > i {
                let a = l.nodes[i], c = l.nodes[j]
                let ra = Rect(x0: a.x - a.w / 2, y0: a.y - a.h / 2, x1: a.x + a.w / 2, y1: a.y + a.h / 2)
                let rc = Rect(x0: c.x - c.w / 2, y0: c.y - c.h / 2, x1: c.x + c.w / 2, y1: c.y + c.h / 2)
                #expect(!overlaps(ra, rc), "\(name): node \(d.nodes[i].id) overlaps \(d.nodes[j].id)")
            }
        }

        // Ensure JSON round-trip succeeds.
        let scene = try FlowScene(source: source)
        let decoded = try JSONDecoder().decode(FlowScene.self, from: JSONEncoder().encode(scene))
        #expect(decoded == scene)
    }

    @Test func fuzzTruncatedAndShuffledExtendedGraphsNeverCrash() {
        var rng: UInt64 = 0xCAFE_BABE_1234
        func next() -> Int {
            rng = rng &* 6364136223846793005 &+ 1442695040888963407
            return Int((rng >> 33) & 0x7FFF_FFFF)
        }
        for (_, seed) in Self.examples {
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
                for i in shuffled.indices.reversed() where i > 0 { shuffled.swapAt(i, next() % (i + 1)) }
                let (scene, _, _) = FlowForms.parse(shuffled.joined(separator: "\n"))
                if let scene {
                    #expect(scene.x.isFinite && scene.y.isFinite && scene.w.isFinite && scene.h.isFinite)
                }
            }
        }
    }

    @Test func untrustedTableAndEdgeEndTextIsEscaped() throws {
        let payload = "</script><img src=x onerror=alert(1)>"
        let scene = try FlowScene(source: """
            table t "\(payload)" {
              "\(payload)": "\(payload)"
            }
            a: A
            t -> a {from: "\(payload)", to: "\(payload)"}
            """)
        let doc = DiagramTemplate.flowDocument(scene)
        #expect(!doc.contains("</script><img"))
        #expect(doc.contains(#"\u003c\/script>"#))
    }
}
