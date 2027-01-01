import Foundation
import Testing
@testable import FlotionCore

private let handshake = """
    flow right

    client: Client
    server: Server
    client -> server

    step "SYN": The client asks to open a connection.
      send client -> server: SYN
      tag client: SYN sent
      tag server: listening

    step "SYN-ACK": The server acknowledges and asks back.
      send server -> client: SYN-ACK
      tag server: SYN received

    step "ACK": The client confirms. The connection is open.
      send client -> server: ACK
      tag client, server: established
      mark client, server: good
    """

private let cache = """
    flow right
    user: Browser {shape: pill}
    api: API
    group data "Storage" {
      cache: Redis {shape: database}
      db: Postgres {shape: database}
    }
    user -> api
    api -> cache
    api -> db

    step "Request": The browser asks the API for the feed.
      send user -> api: GET /feed
    step "Cache miss": Redis has nothing under this key yet.
      focus api, cache
      send api -> cache: get feed:42
      tag cache: miss
      mark cache: warn
    step "Respond": The browser gets its feed.
      send api -> user: 200 OK
    """

private let pipeline = """
    flow down
    push: git push {shape: pill}
    build: Build
    test: Tests
    gate: Pass? {shape: diamond}
    deploy: Deploy
    fix: Fix
    push -> build -> test -> gate   # a chain declares three edges
    gate -> deploy: yes
    gate -> fix: no
    fix -> build {style: dashed}
    """

private let growth = """
    app: App
    db: Postgres {shape: database}
    app -> db
    step "One box": An app and a database.
    step "Cache": Reads got slow.
      cache: Redis {shape: database}
      app -> cache: read
    step "Queue": Slow work moved off the request path.
      queue: Jobs {shape: pill}
      worker: Worker
      app -> queue: enqueue
      queue -> worker
      worker -> db: write
      hide cache
    """

@Suite struct FlowParserTests {
    @Test func readsNodesEdgesGroupsAndSteps() {
        let (d, issues) = FlowParser.parse(cache)
        #expect(issues.isEmpty, "\(issues)")
        #expect(d.direction == .right)
        #expect(d.nodes.map(\.id) == ["user", "api", "cache", "db"])
        #expect(d.nodes.map(\.shape) == [.pill, .box, .database, .database])
        #expect(d.nodes.map(\.label) == ["Browser", "API", "Redis", "Postgres"])
        #expect(d.groups.map(\.title) == ["Storage"] && d.groups[0].members == ["cache", "db"])
        #expect(d.edges.map { "\($0.from)>\($0.to)" } == ["user>api", "api>cache", "api>db"])
        #expect(d.steps.map(\.title) == ["Request", "Cache miss", "Respond"])
        #expect(d.steps[1].caption == "Redis has nothing under this key yet.")
        #expect(d.steps[1].ops == [.focus([.node("api"), .node("cache")]), .send(edge: 1, against: false, label: "get feed:42", to: "cache"),
                                   .tag([.node("cache")], "miss"), .mark([.node("cache")], .warn)])
        #expect(d.steps[2].ops == [.send(edge: 0, against: true, label: "200 OK", to: "user")], "a reply travels against the declared edge")
    }

    @Test func chainsCommentsAndDashedEdges() {
        let (d, issues) = FlowParser.parse(pipeline)
        #expect(issues.isEmpty, "\(issues)")
        #expect(d.direction == .down)
        #expect(d.edges.count == 6)
        #expect(d.edges.last?.dashed == true && d.edges.dropLast().allSatisfy { !$0.dashed })
        #expect(d.edges[3].label == "yes")
        #expect(d.steps.isEmpty)
    }

    @Test func whereSomethingIsDeclaredIsWhenItAppears() {
        let (d, issues) = FlowParser.parse(growth)
        #expect(issues.isEmpty, "\(issues)")
        #expect(d.nodes.map(\.enter) == [-1, -1, 1, 2, 2])
        #expect(d.edges.map(\.enter) == [-1, 1, 2, 2, 2])
    }

    @Test func aLabelMayHoldColonsQuotesAndBraces() {
        let (d, issues) = FlowParser.parse("""
            a: "GET /users/{id}"
            b: Ratio 3:1
            c
            a -> b: "x -> y"
            """)
        #expect(issues.isEmpty, "\(issues)")
        #expect(d.nodes.map(\.label) == ["GET /users/{id}", "Ratio 3:1", "c"])
        #expect(d.edges[0].label == "x -> y")
    }

    @Test(arguments: [
        ("a: A\na -> sever", 2, "unknown node `sever`"),
        ("server: S\na: A\na -> sever", 3, "did you mean `server`?"),
        ("a: A\nb: B\na --> b", 3, "Edges are written `a -> b: label`"),
        ("a[Label]", 1, "Nodes are written `id: Label {shape: box}`"),
        ("a: A {shape: cylinder}", 1, "did you mean `database`?"),
        ("a: A {color: red}", 1, "nodes take `shape`, got `color`"),
        ("a: A\na: Again", 2, "already declared on line 1"),
        ("a: A\na -> a\na -> a", 3, "already declared"),
        ("a: A\nb: B\na -> b\na -> b", 4, "already declared"),
        ("flow LR\na: A", 1, "did you mean `flow right`?"),
        ("a: A\nsend a -> a", 2, "only works inside a step"),
        ("a: A\nb: B\nstep \"One\"\n  send a -> b: hi", 4, "Declare `a -> b` first"),
        ("a: A\nb: B\na -> b\nstep \"One\"\n  send a -> b: first\n  send a -> b: second", 6, "one `send` per step"),
        ("a: A\nb: B\na -> b\nstep \"One\"\n  send a -> b: req\n  send b -> a: res", 6, "one `send` per step"),
        ("a: A\nstep \"One\"\n  mark a: green", 3, "did you mean `good`?"),
        ("a: A\nstep \"One\"\n  focus b", 3, "unknown node or group `b`"),
        ("a: A\nstep \"One\"\n  hide ,", 3, "name at least one node, group or edge"),
        ("a: A\nstep \"One\"\n  focus ,", 3, "name at least one node, group or edge"),
        ("group g \"G\" {\n  a: A", 1, "never closed"),
        ("step: Step", 1, "reserved word"),
        ("# only a comment", 1, "no nodes"),
    ] as [(String, Int, String)])
    func reportsTheLineAndTheFix(source: String, line: Int, message: String) {
        let issues = FlowParser.parse(source).issues
        #expect(issues.contains { $0.line == line && $0.message.contains(message) }, "\(issues)")
    }

    @Test func reportsEveryProblemNotJustTheFirst() {
        let issues = FlowParser.parse("a: A {shape: blob}\na -> b\nwhat is this").issues
        #expect(issues.map(\.line) == [1, 2, 3])
        #expect(FlowIssue.report(issues).hasPrefix("The diagram source has 3 problems."))
        #expect(FlowIssue.report(issues).contains("line 2: unknown node `b`"))
    }

    @Test func parsesAllFourEdgeTypesChainsAndStyles() {
        let (d, issues) = FlowParser.parse("""
            a: A
            b: B
            c: C
            client: Client
            api: API
            db: DB
            n1: N1
            n2: N2
            n3: N3
            web-app: Web
            api-gw: Gateway

            a -> b: fwd {type: forward}
            b -> c: synced {type: backward, style: dashed}
            client -> api -> db: rpc {type: bidirectional, style: solid}
            n1 -> n2 -> n3: link {type: undirected}
            web-app->api-gw {type: bidirectional}
            """)
        #expect(issues.isEmpty, "\(issues)")
        #expect(d.edges.map { "\($0.from) \($0.kind.rawValue) \($0.to)" } == [
            "a forward b",
            "b backward c",
            "client bidirectional api",
            "api bidirectional db",
            "n1 undirected n2",
            "n2 undirected n3",
            "web-app bidirectional api-gw",
        ])
        #expect(d.edges[0].label == "fwd" && !d.edges[0].dashed)
        #expect(d.edges[1].label == "synced" && d.edges[1].dashed)
        #expect(d.edges[2].label == "rpc" && !d.edges[2].dashed)
        #expect(d.edges[3].label == "rpc" && !d.edges[3].dashed)
        #expect(d.edges[4].label == "link" && d.edges[5].label == "link")
        #expect(d.edges[6].label.isEmpty && !d.edges[6].dashed)
    }

    @Test func doubleHyphenNodeIDsParseUnambiguously() {
        let (d, issues) = FlowParser.parse("""
            foo--bar: Service A
            other: Service B
            foo--bar -> other: call
            step "Use"
              send foo--bar -> other: ping
              hide foo--bar -> other
              show foo--bar -> other
              hide foo--bar
            """)
        #expect(issues.isEmpty, "\(issues)")
        #expect(d.nodes.map(\.id) == ["foo--bar", "other"])
        #expect(d.nodes[0].label == "Service A")
        #expect(d.edges.count == 1 && d.edges[0].from == "foo--bar" && d.edges[0].to == "other")
        #expect(d.steps[0].ops == [
            .send(edge: 0, against: false, label: "ping", to: "other"),
            .hide([.edge(0)]),
            .show([.edge(0)]),
            .hide([.node("foo--bar")]),
        ])
    }

    @Test func showAndHideMatchDirectionSymmetricAndExplicitType() {
        let (d, issues) = FlowParser.parse("""
            a: A
            b: B
            c: C
            d: D
            a -> b
            a -> b {type: backward}
            a -> b {type: bidirectional}
            c -> d {type: undirected}
            step "Plain"
              hide a -> b, b -> a, d -> c
            step "Explicit"
              show a -> b {type: forward}, a -> b {type: backward}, b -> a {type: bidirectional}, c -> d {type: undirected}
            """)
        #expect(issues.isEmpty, "\(issues)")
        #expect(d.steps[0].ops == [.hide([.edge(0), .edge(1), .edge(3)])])
        #expect(d.steps[1].ops == [.show([.edge(0), .edge(1), .edge(2), .edge(3)])])

        // plain `a -> b` falls back to a symmetric edge when no directed edge points a -> b
        let (sym, symIssues) = FlowParser.parse("""
            a: A
            b: B
            a -> b {type: bidirectional}
            step "Toggle"
              hide b -> a
              show a -> b
            """)
        #expect(symIssues.isEmpty, "\(symIssues)")
        #expect(sym.steps[0].ops == [.hide([.edge(0)]), .show([.edge(0)])])

        // `a -> b {type: backward}` also matches an edge originally declared as `b -> a`
        let (rev, revIssues) = FlowParser.parse("""
            a: A
            b: B
            b -> a
            step "Hide"
              hide a -> b {type: backward}
            """)
        #expect(revIssues.isEmpty, "\(revIssues)")
        #expect(rev.steps[0].ops == [.hide([.edge(0)])])

        // typed targets with the wrong direction/type, unknown edge target attributes, legacy operators, or edges passed to `tag` fail
        let bad = FlowParser.parse("""
            a: A
            b: B
            a -> b
            step "Bad"
              hide b -> a {type: forward}
              hide a -> b {type: backward}
              hide a -> b {type: undirected}
              hide a -> b {style: dashed}
              hide a <- b
              tag a -> b: busy
            """).issues
        #expect(bad.map(\.line) == [5, 6, 7, 8, 9, 10], "\(bad)")
        #expect(bad[3].message.contains("edge targets take `type`"))
        #expect(bad[4].message.contains("{type: backward}"))
        #expect(bad[5].message.contains("not edges"))
    }

    @Test func plainShowAndHideStillMatchAReversedEdgeFromSavedNotes() {
        // saved notes from before edge types wrote `hide b -> a` for a declared `a -> b`
        let (old, oldIssues) = FlowParser.parse("""
            flow right
            a: A
            b: B
            a -> b
            step "S"
              hide b -> a
            step "T"
              show b -> a
            """)
        #expect(oldIssues.isEmpty, "\(oldIssues)")
        #expect(old.steps[0].ops == [.hide([.edge(0)])])
        #expect(old.steps[1].ops == [.show([.edge(0)])])

        // with both directions declared, each plain target picks the edge pointing that way
        let (both, bothIssues) = FlowParser.parse("""
            a: A
            b: B
            a -> b
            a -> b {type: backward}
            step "Hide"
              hide a -> b
              hide b -> a
            """)
        #expect(bothIssues.isEmpty, "\(bothIssues)")
        #expect(both.steps[0].ops == [.hide([.edge(0)]), .hide([.edge(1)])])

        // a typed target stays strict
        let strict = FlowParser.parse("""
            a: A
            b: B
            a -> b
            step "Strict"
              hide b -> a {type: forward}
              hide a -> b {type: backward}
            """).issues
        #expect(strict.map(\.line) == [5, 6], "\(strict)")
        #expect(strict[0].message.contains("no edge `b -> a {type: forward}`"))
    }

    @Test func sendResolvesNaturalThenSymmetricThenOppositeEdge() {
        // both a -> b and a -> b {type: backward}: each send picks its natural direction
        let (parallel, pIssues) = FlowParser.parse("""
            a: A
            b: B
            a -> b
            a -> b {type: backward}
            step "Both ways"
              send a -> b: req
              send b -> a: res
            """)
        #expect(pIssues.isEmpty, "\(pIssues)")
        #expect(parallel.steps[0].ops == [
            .send(edge: 0, against: false, label: "req", to: "b"),
            .send(edge: 1, against: true, label: "res", to: "a"),
        ])

        // forward + bidirectional: forward matches natural a -> b; b -> a prefers bidirectional over opposite a -> b
        let (mixed, mIssues) = FlowParser.parse("""
            a: A
            b: B
            a -> b
            a -> b {type: bidirectional}
            step "Preference"
              send a -> b: forward
              send b -> a: via-bi
            """)
        #expect(mIssues.isEmpty, "\(mIssues)")
        #expect(mixed.steps[0].ops == [
            .send(edge: 0, against: false, label: "forward", to: "b"),
            .send(edge: 1, against: true, label: "via-bi", to: "a"),
        ])

        // single backward, bidirectional, and undirected edges all support sends in both directions (one send per edge per step)
        let (kinds, kIssues) = FlowParser.parse("""
            a: A
            b: B
            c: C
            d: D
            a -> b {type: backward}
            b -> c {type: bidirectional}
            c -> d {type: undirected}
            step "First direction"
              send b -> a: natural-bwd
              send b -> c: forward-bi
              send c -> d: forward-link
            step "Opposite direction"
              send a -> b: opposite-bwd
              send c -> b: reverse-bi
              send d -> c: reverse-link
            """)
        #expect(kIssues.isEmpty, "\(kIssues)")
        #expect(kinds.steps[0].ops == [
            .send(edge: 0, against: true, label: "natural-bwd", to: "a"),
            .send(edge: 1, against: false, label: "forward-bi", to: "c"),
            .send(edge: 2, against: false, label: "forward-link", to: "d"),
        ])
        #expect(kinds.steps[1].ops == [
            .send(edge: 0, against: false, label: "opposite-bwd", to: "b"),
            .send(edge: 1, against: true, label: "reverse-bi", to: "b"),
            .send(edge: 2, against: true, label: "reverse-link", to: "c"),
        ])
    }

    @Test(arguments: [
        ("a: A\nb: B\na --> b", 3, "Edges are written `a -> b: label`"),
        ("a: A\nb: B\na-->b", 3, "Edges are written `a -> b: label`"),
        ("a: A\nb: B\na ==> b", 3, "Edges are written `a -> b: label`"),
        ("a: A\nb: B\na -.-> b", 3, "Edges are written `a -> b: label`"),
        ("a: A\nb: B\na <-- b", 3, "Edges are written `a -> b: label`"),
        ("a: A\nb: B\na <--> b", 3, "Edges are written `a -> b: label`"),
        ("a: A\nb: B\na --- b", 3, "Edges are written `a -> b: label`"),
        ("a: A\nb: B\na <- b", 3, "Use `a -> b {type: backward}`"),
        ("a: A\nb: B\na <-> b", 3, "Use `a -> b {type: bidirectional}`"),
        ("a: A\nb: B\na -- b", 3, "Use `a -> b {type: undirected}`"),
        ("a: A\nb: B\na -> b {type: back}", 3, "did you mean `backward`?"),
        ("a: A\nb: B\na -> b {type: undirect}", 3, "did you mean `undirected`?"),
        ("a: A\nb: B\na -> b {color: red}", 3, "edges take `type`, `style`, `from` or `to`, got `color`"),
        ("a: A\na -> a: one\na -> a: two\na -> a: three\na -> a: four", 5, "at most 3 self arrows"),
        ("a: A\na -> a: retry\na -> a: retry {type: backward}", 3, "already declared"),
        ("a: A\na -> a\na -> a: retry", 3, "unlabeled self arrow"),
        ("a: A\nb: B\na -> b {type: bidirectional}\nb -> a {type: bidirectional}", 4, "a bidirectional edge between `b` and `a` is already declared on line 3"),
        ("a: A\nb: B\na -> b {type: undirected}\nb -> a {type: undirected}", 4, "an undirected edge between `b` and `a` is already declared on line 3"),
        ("a: A\nb: B\na -> b {type: bidirectional}\na -> b {type: undirected}", 4, "a symmetric (`bidirectional`) edge between `a` and `b` is already declared on line 3"),
        ("a: A\nb: B\nb -> a\na -> b {type: backward}", 4, "an edge pointing from `b` to `a` is already declared on line 3"),
        ("a: A\nb: B\na -> b {type: backward}\nb -> a", 4, "an edge pointing from `b` to `a` is already declared on line 3"),
        ("a: A\nb: B\na -> b {type: backward}\na -> b {type: backward}", 4, "`a -> b {type: backward}` is already declared on line 3"),
        ("a: A\nb: B\na -> b\nb -> a {type: backward}", 4, "an edge pointing from `a` to `b` is already declared on line 3"),
        ("a: A\nb: B\na -> b {type: bidirectional}\nstep \"S\"\n  send a <-> b: nope", 5, "write `send a -> b: label`"),
        ("a: A\nb: B\na -> b {type: backward}\nstep \"S\"\n  send a <- b: nope", 5, "write `send a -> b: label`"),
        ("a: A\nb: B\na -> b {type: undirected}\nstep \"S\"\n  send a -- b: nope", 5, "write `send a -> b: label`"),
    ] as [(String, Int, String)])
    func rejectsInvalidEdgeArrowsSelfLoopsAndDuplicates(source: String, line: Int, message: String) {
        let issues = FlowParser.parse(source).issues
        #expect(issues.contains { $0.line == line && $0.message.contains(message) }, "\(issues)")
    }

    @Test func anInvalidTypeOnAParallelEdgeReportsOnlyTheType() {
        let issues = FlowParser.parse("""
            a: A
            b: B
            c: C
            a -> b
            a -> b {type: back}
            b -> c {type: undirect}
            step "Send"
              send a -> b: one
              send c -> b: two
            """).issues
        #expect(issues.map(\.line) == [5, 6], "\(issues)")
        #expect(issues.first?.message.contains("did you mean `backward`?") == true, "\(issues)")
        #expect(issues.last?.message.contains("did you mean `undirected`?") == true, "\(issues)")
    }

    @Test func allowsOppositeDirectedEdgePairs() {
        let pair1 = FlowParser.parse("a: A\nb: B\na -> b\na -> b {type: backward}")
        #expect(pair1.issues.isEmpty, "\(pair1.issues)")
        #expect(pair1.diagram.edges.count == 2)

        let pair2 = FlowParser.parse("a: A\nb: B\na -> b\nb -> a")
        #expect(pair2.issues.isEmpty, "\(pair2.issues)")
        #expect(pair2.diagram.edges.count == 2)
    }

    @Test func rejectsSameEdgeDuplicateSendsInOneStepAndAllowsAcrossSteps() {
        let sameDirection = FlowParser.parse("""
            a: A
            b: B
            a -> b
            step "One"
              send a -> b: first
              send a -> b: second
            """).issues
        #expect(sameDirection.count == 1)
        #expect(sameDirection[0].line == 6)
        #expect(sameDirection[0].message.contains("one `send` per step"))
        #expect(sameDirection[0].message.contains("separate steps"))

        let oppositeDirection = FlowParser.parse("""
            a: A
            b: B
            a -> b
            step "One"
              send a -> b: req
              send b -> a: res
            """).issues
        #expect(oppositeDirection.count == 1)
        #expect(oppositeDirection[0].line == 6)
        #expect(oppositeDirection[0].message.contains("one `send` per step"))
        #expect(oppositeDirection[0].message.contains("separate steps"))

        let typed = FlowParser.parse("""
            a: A
            b: B
            a -> b {type: backward}
            step "One"
              send b -> a: first
              send a -> b: second
            """).issues
        #expect(typed.count == 1 && typed.first?.line == 6, "\(typed)")
        #expect(typed.first?.message.contains("edge `a -> b {type: backward}` already has a `send`") == true, "\(typed)")

        let acrossSteps = FlowParser.parse("""
            a: A
            b: B
            a -> b
            step "First"
              send a -> b: first
            step "Second"
              send a -> b: second
            step "Reply"
              send b -> a: reply
            """)
        #expect(acrossSteps.issues.isEmpty, "\(acrossSteps.issues)")
        #expect(acrossSteps.diagram.steps.count == 3)

        let separateOppositeEdges = FlowParser.parse("""
            a: A
            b: B
            a -> b
            b -> a {style: dashed}
            step "Duplex"
              send a -> b: out
              send b -> a: back
            """)
        #expect(separateOppositeEdges.issues.isEmpty, "\(separateOppositeEdges.issues)")
    }
}

@Suite struct FlowStateTests {
    @Test func stateCarriesForwardAndEffectsLastOneStep() throws {
        let d = FlowParser.parse(handshake).diagram
        let states = d.states()
        #expect(states.count == 3)
        #expect(states[0].nodes.map(\.tag) == ["SYN sent", "listening"])
        #expect(states[1].nodes.map(\.tag) == ["SYN sent", "SYN received"], "a tag stays until it is changed")
        #expect(states[2].nodes.map(\.tone) == [.good, .good])
        #expect(states.map { $0.edges[0].live } == [true, true, true])
        #expect(states.map { $0.edges[0].heads } == [.to, .from, .to], "the head follows the message")
        #expect(states.map { $0.edges[0].label } == ["SYN", "SYN-ACK", "ACK"])
    }

    @Test func focusDimsTheRestForOneStep() {
        let states = FlowParser.parse(cache).diagram.states()
        #expect(states[1].nodes.map(\.dim) == [true, false, false, true])
        #expect(states[1].edges.map(\.dim) == [true, false, true])
        #expect(states[1].groups[0].dim == false, "a group stays lit while one of its members is in focus")
        #expect(states[2].nodes.allSatisfy { !$0.dim })
        #expect(states[2].nodes[2].tone == .warn, "but a mark persists")
    }

    @Test func nodesEnterAndLeave() {
        let states = FlowParser.parse(growth).diagram.states()
        #expect(states.map { $0.nodes.map(\.visible) } == [[true, true, false, false, false], [true, true, true, false, false], [true, true, false, true, true]])
        #expect(states[2].edges[1].visible == false, "an edge goes when either end is hidden")
    }

    @Test func aDiagramWithoutStepsHasOneState() {
        let states = FlowParser.parse(pipeline).diagram.states()
        #expect(states.count == 1)
        #expect(states[0].nodes.allSatisfy(\.visible) && states[0].sends.isEmpty)
    }

    @Test func edgeHeadsRestByKindOverrideOnSendAndRevert() {
        let (diagram, issues) = FlowParser.parse("""
            a: A
            b: B
            c: C
            d: D
            e: E
            a -> b
            b -> c {type: backward}
            c -> d {type: bidirectional}
            d -> e {type: undirected}
            step "Rest"
            step "Send"
              send b -> a: back-on-fwd
              send b -> c: fwd-on-bwd
              send d -> c: back-on-bi
              send d -> e: fwd-on-link
            step "Revert"
            """)
        #expect(issues.isEmpty, "\(issues)")
        let states = diagram.states()
        #expect(states.count == 3)
        #expect(states[0].edges.map(\.heads) == [.to, .from, .both, .none])
        #expect(states[1].edges.map(\.heads) == [.from, .to, .from, .to])
        #expect(states[2].edges.map(\.heads) == [.to, .from, .both, .none])
    }

    @Test func showAndHideToggleMatchingEdges() {
        let (diagram, issues) = FlowParser.parse("""
            a: A
            b: B
            c: C
            a -> b
            a -> b {type: backward}
            b -> c {type: bidirectional}
            step "Initial"
            step "Hide"
              hide a -> b {type: backward}, c -> b
            step "Show"
              show b -> a, b -> c {type: bidirectional}
            """)
        #expect(issues.isEmpty, "\(issues)")
        let states = diagram.states()
        #expect(states[0].edges.map(\.visible) == [true, true, true])
        #expect(states[1].edges.map(\.visible) == [true, false, false])
        #expect(states[2].edges.map(\.visible) == [true, true, true])
    }

    @Test func fanOutAndFanInResolveMultipleSendsInOneStep() {
        let source = """
            flow right
            a: Source
            b: Relay
            c: Worker
            d: Join
            a -> b -> c -> d
            a -> d {style: dashed}
            step "Fan-out"
              send a -> b: left
              send a -> d: direct
            step "Fan-in"
              send a -> d: long
              send c -> d: short
              tag d: done
            """
        let (diagram, issues) = FlowParser.parse(source)
        #expect(issues.isEmpty, "\(issues)")
        let states = diagram.states()
        #expect(states.count == 2)
        #expect(states[0].sends == [
            FlowState.Send(edge: 0, against: false, to: "b"),
            FlowState.Send(edge: 3, against: false, to: "d"),
        ])
        #expect(states[0].edges.map(\.live) == [true, false, false, true])
        #expect(states[1].sends == [
            FlowState.Send(edge: 3, against: false, to: "d"),
            FlowState.Send(edge: 2, against: false, to: "d"),
        ])
        #expect(states[1].edges.map(\.live) == [false, false, true, true])
        #expect(states[1].nodes[3].tag == "done")
    }

    @Test func nodeCanSendAndReceiveInSameStep() throws {
        let source = """
            flow right
            a: Source
            b: Relay
            c: Sink
            a -> b -> c
            step "Pass through"
              send a -> b: in
              send b -> c: out
              tag b: relayed
              tag c: received
            """
        let (diagram, issues) = FlowParser.parse(source)
        #expect(issues.isEmpty, "\(issues)")
        let states = diagram.states()
        #expect(states.count == 1)
        #expect(states[0].sends == [
            FlowState.Send(edge: 0, against: false, to: "b"),
            FlowState.Send(edge: 1, against: false, to: "c"),
        ])
        #expect(states[0].edges.map(\.live) == [true, true])
        #expect(states[0].nodes.map(\.tag) == ["", "relayed", "received"])

        let scene = try FlowScene(source: source)
        #expect(scene.steps.count == 1)
        #expect(scene.steps[0].sends == [
            FlowScene.Send(edge: 0, forward: true, to: 1),
            FlowScene.Send(edge: 1, forward: true, to: 2),
        ])
        #expect(scene.steps[0].edges.map(\.live) == [true, true])
        #expect(scene.steps[0].nodes.map(\.tag) == ["", "relayed", "received"])
    }
}

@Suite struct FlowArrowMarkTests {
    @Test func aStillGraphTakesMarksTagsAndFocus() throws {
        let scene = try FlowScene(source: """
            flow right
            a: A
            b: B
            c: C
            a -> b
            b -> c
            mark a: accent
            mark b -> c: bad
            tag b: idle
            focus a -> b
            """)
        #expect(!scene.stepped)
        let step = scene.steps[0]
        #expect(step.nodes.map(\.tone) == ["accent", nil, nil])
        #expect(step.nodes.map(\.tag) == ["", "idle", ""])
        #expect(step.nodes.map(\.dim) == [false, false, true])
        #expect(step.edges.map(\.tone) == [nil, "bad"])
        #expect(step.edges.map(\.dim) == [false, true])
    }

    @Test func marksBeforeTheFirstStepCarryOnAndFocusDoesNot() throws {
        let scene = try FlowScene(source: "a: A\nb: B\na -> b\nmark a -> b: warn\nfocus a\nstep \"One\"\nstep \"Two\"\n  mark a -> b: none")
        #expect(scene.steps.map { $0.edges[0].tone } == ["warn", nil])
        #expect(scene.steps.map { $0.nodes[1].dim } == [true, false])
    }

    @Test func aLabelPicksOneParallelArrow() throws {
        let scene = try FlowScene(source: "a: A\nb: B\na -> b: syn\na -> b: ack\nmark a -> b: ack: good\nstep \"One\"\n  focus a -> b: syn")
        #expect(scene.steps[0].edges.map(\.tone) == [nil, "good"])
        #expect(scene.steps[0].edges.map(\.dim) == [false, true])
    }

    @Test func aStepThatMarksAnArrowIsAboutTheNodesItJoins() throws {
        let scene = try FlowScene(source: "a: A\nb: B\nc: C\na -> b\nb -> c\nstep \"One\"\n  mark b -> c: good\nstep \"Two\"\n  mark a -> b: good")
        #expect(scene.steps.map { $0.nodes.map(\.active) } == [[false, true, true], [true, true, false]])
    }

    @Test func sequenceMessagesTakeMarkAndFocus() throws {
        let scene = try FlowScene(source: """
            sequence
            a: A
            b: B
            a -> b: hi
            b -> a: ok
            a -> b: bye
            mark a -> b: accent
            step "One"
              mark a -> b: bye: good
              focus b -> a
            step "Two"
            """)
        #expect(scene.steps[0].edges.map(\.tone) == ["accent", nil, "good"])
        #expect(scene.steps[0].edges.map(\.dim) == [true, false, true])
        #expect(scene.steps[0].nodes.allSatisfy { !$0.dim })
        #expect(scene.steps[1].edges.map(\.dim) == [false, false, false])
    }

    @Test func anUnmarkedArrowAddsNothingToTheSavedScene() throws {
        let json = String(decoding: try JSONEncoder().encode(FlowScene(source: "a: A\nb: B\na -> b").steps[0].edges), as: UTF8.self)
        #expect(!json.contains("tone"))
    }
}

/// Lines people write from habit. Each gives one problem, on the right line, that says what to write instead.
@Suite struct FlowHabitTests {
    @Test(arguments: [
        ("graph TD\nA[Client] --> B", 1, "did you mean `flow down`?"),
        ("flowchart LR\na: A", 1, "did you mean `flow right`?"),
        ("venn\na: A\nb: B", 1, "did you mean `sets`?"),
        ("mindmap\na -> b", 1, "did you mean `flow mind`?"),
        ("pie\na = 1\nb = 2", 1, "did you mean `plot pie`?"),
        ("a: A\nb: B\na --> b: reply", 3, "`{style: dashed}`"),
        ("sequence\na: A\nb: B\nb --> a: ok\na -> b: hi", 4, "`{style: dashed}`"),
        ("plot bars\na = 20%", 2, "Write `20`, and `unit %` on its own line"),
        ("plot pie\na = $20\nb = 4", 2, "Write `20`, and `unit $` on its own line"),
        ("plot bars\n\"Main memory\" = 80", 2, "`main_memory: Main memory = 80`"),
        ("plot bars\na = 1\nstep \"One\"\n  highlight a", 4, "did you mean `mark`?"),
        ("a: A\nstep \"One\"\n  remove a", 3, "did you mean `hide`?"),
        ("cells\nrow a: 1, 2\nstep \"One\"\n  set a[0] = 9", 4, "`set a[0]: 9`"),
        ("flow sankey\nA -> B: 5", 2, "`A -> B = 5`"),
        ("flow mind\nVirtual memory -> Paging", 2, "Declare `virtual_memory: Virtual memory`"),
        ("flow mind\nMemory\nPaging", 3, "`Memory -> Paging`"),
        ("lanes git\ncommit a", 2, "`on main: a, b`"),
        ("sequence\na: A\nb: B\na -> b: hi\nstep \"One\"\n  hide a -> b", 6, "messages work with `mark` and `focus`"),
    ] as [(String, Int, String)])
    func saysWhatToWriteInstead(source: String, line: Int, fix: String) {
        let issues = FlowForms.validate(source)
        #expect(issues.map(\.line) == [line], "\(issues)")
        #expect(issues.first?.message.contains(fix) == true, "\(issues)")
    }

    @Test func aNodeMayStillBeNamedAfterAFigure() throws {
        #expect(try FlowScene(source: "tree\nleaf: Leaf\ntree -> leaf").nodes.count == 2)
    }

    @Test func setSymbolsWorkLikeAmpersandAndBar() throws {
        let words = try FlowScene(source: "sets\na: A\nb: B\na & b: 2\nmark a | b: accent")
        let symbols = try FlowScene(source: "sets\na: A\nb: B\na \u{2229} b: 2\nmark a \u{222A} b: accent")
        #expect(words == symbols)
    }
}

@Suite struct FlowLayoutTests {
    private func layout(_ source: String) -> (FlowDiagram, FlowLayout) {
        let d = FlowParser.parse(source).diagram
        return (d, FlowLayout.compute(d))
    }

    @Test(arguments: [handshake, cache, pipeline, growth])
    func nothingOverlapsAndNoEdgesCross(source: String) {
        let (d, l) = layout(source)
        #expect(l.crossings == 0)
        for i in d.nodes.indices {
            for j in d.nodes.indices where j > i {
                let a = l.nodes[i], b = l.nodes[j]
                let apart = abs(a.x - b.x) >= (a.w + b.w) / 2 + 20 || abs(a.y - b.y) >= (a.h + b.h) / 2 + 20
                #expect(apart, "\(d.nodes[i].id) and \(d.nodes[j].id) are too close")
            }
        }
        for node in l.nodes {
            #expect(node.x - node.w / 2 >= l.bounds.x && node.x + node.w / 2 <= l.bounds.x + l.bounds.w)
            #expect(node.y - node.h / 2 >= l.bounds.y && node.y + node.h / 2 <= l.bounds.y + l.bounds.h)
        }
    }

    @Test func aChainIsDeadStraightEvenWithALoopBesideIt() {
        let (d, l) = layout(pipeline)
        let x = Dictionary(uniqueKeysWithValues: zip(d.nodes.map(\.id), l.nodes.map(\.x)))
        #expect(x["push"] == x["build"] && x["build"] == x["test"] && x["test"] == x["gate"])
        let y = l.nodes.map(\.y)
        #expect(y[0] < y[1] && y[1] < y[2] && y[2] < y[3] && y[3] < y[4] && y[4] == y[5])
        #expect(l.edges[5].flipped, "the edge that closes the loop is laid out against its direction")
        #expect(l.edges[5].points.count == 4, "and bends around the two ranks it passes")
    }

    @Test func arrowsEndOnTheOutline() {
        let (d, l) = layout(cache)
        for (edge, path) in zip(d.edges, l.edges) {
            let from = l.nodes[d.nodeIndex(edge.from)!], to = l.nodes[d.nodeIndex(edge.to)!]
            let first = path.points.first!, last = path.points.last!
            #expect(abs(first.x - (from.x + from.w / 2)) < 0.11, "\(edge.from) -> \(edge.to) leaves the right side")
            #expect(abs(last.x - (to.x - to.w / 2)) < 0.11, "\(edge.from) -> \(edge.to) arrives on the left side")
            #expect(abs(first.y - from.y) <= from.h / 2 && abs(last.y - to.y) <= to.h / 2)
        }
        // A circle's outline curves away from a port that is off-centre.
        let (d2, l2) = layout("flow right\nhub: Hub {shape: circle}\na: A\nb: B\nhub -> a\nhub -> b")
        let hub = l2.nodes[0]
        for path in l2.edges {
            let p = path.points[0], distance = ((p.x - hub.x) * (p.x - hub.x) + (p.y - hub.y) * (p.y - hub.y)).squareRoot()
            #expect(abs(distance - hub.w / 2) < 0.2, "\(d2.nodes[0].id) port sits on the circle")
        }
    }

    @Test func aBranchSplitsEvenlyAroundItsSource() {
        let (d, l) = layout(cache)
        let y = Dictionary(uniqueKeysWithValues: zip(d.nodes.map(\.id), l.nodes.map(\.y)))
        #expect(y["user"] == y["api"])
        #expect(abs((y["cache"]! + y["db"]!) / 2 - y["api"]!) <= 1)
        let group = try! #require(l.groups[0])
        #expect(group.x < l.nodes[2].x - l.nodes[2].w / 2 && group.y < l.nodes[2].y - l.nodes[2].h / 2)
    }

    @Test func isTheSameEveryTimeAndUnaffectedBySteps() {
        let (d, l) = layout(growth)
        #expect(FlowLayout.compute(d) == l)
        // The same graph declared up front, with no steps, lays out identically: later arrivals already have their place.
        let flat = growth.split(separator: "\n").filter { !$0.contains("step ") && !$0.contains("hide ") }.joined(separator: "\n")
        let (_, l2) = layout(flat)
        #expect(l2.nodes == l.nodes && l2.bounds == l.bounds)
    }

    @Test func aTaggedNodeIsTallerAndFitsItsLongestText() {
        let (_, l) = layout(handshake)
        #expect(l.nodes.allSatisfy { $0.tagged && $0.h == 52 })
        let wide = FlowText.width("SYN received", size: 12, medium: false)
        #expect(l.nodes[1].w >= wide + 36)
        #expect(l.edges[0].labelWidth >= FlowText.width("SYN-ACK", size: 12, medium: true))
    }

    @Test func backwardEdgeKeepsLeftNodeEarlierInLayout() {
        let (_, right) = layout("flow right\na: Left\nb: Right\na -> b {type: backward}")
        #expect(right.nodes[0].x < right.nodes[1].x)
        #expect(!right.edges[0].flipped)

        let (_, down) = layout("flow down\na: Top\nb: Bottom\na -> b {type: backward}")
        #expect(down.nodes[0].y < down.nodes[1].y)
        #expect(!down.edges[0].flipped)
    }

    @Test func nestedSelfArrowsLeaveRoomBetweenTheirHeads() throws {
        let source = "flow down\na: A\nb: B\na -> a: one\na -> a: two\na -> a: three\na -> b"
        let layout = FlowLayout.compute(FlowParser.parse(source).diagram)
        let ends = [0, 2].map { layout.edges[$0].points.last!.y }
        #expect(abs(ends[0] - ends[1]) >= 2 * FlowMetrics.headHalf + 4)
    }

    @Test func parallelEdgesPushLabelsOutwardWithoutOverlap() {
        func labelBox(_ edge: FlowLayout.Edge) -> FlowRect {
            let left = switch edge.labelAnchor {
            case .start: edge.label.x
            case .middle: edge.label.x - edge.labelWidth / 2
            case .end: edge.label.x - edge.labelWidth
            }
            return FlowRect(x: left, y: edge.label.y - 10, w: edge.labelWidth, h: 20)
        }

        // horizontal: top label lifts above the top line, bottom label drops below the bottom line
        let (_, right) = layout("flow right\na: Client\nb: Server\na -> b: request\na -> b: response {type: backward}")
        #expect(right.nodes[0].x < right.nodes[1].x)
        #expect(right.edges.count == 2 && !right.edges[0].flipped && !right.edges[1].flipped)
        #expect(right.edges[0].points.first!.y < right.edges[1].points.first!.y)
        let r0 = labelBox(right.edges[0]), r1 = labelBox(right.edges[1])
        #expect(right.edges[0].labelAnchor == .middle && right.edges[1].labelAnchor == .middle)
        #expect(right.edges[0].label.y < right.edges[0].points[0].y, "top label sits above top line")
        #expect(right.edges[1].label.y > right.edges[1].points[0].y, "bottom label sits below bottom line")
        #expect(r0.y + r0.h < r1.y, "horizontal parallel label boxes do not overlap")
        #expect(r0.y >= right.bounds.y && r1.y + r1.h <= right.bounds.y + right.bounds.h)

        // vertical: left label aligns end to the left of left line, right label aligns start to the right of right line
        let (_, down) = layout("flow down\na: Client\nb: Server\na -> b: request\na -> b: response {type: backward}")
        #expect(down.nodes[0].y < down.nodes[1].y)
        #expect(down.edges[0].points.first!.x < down.edges[1].points.first!.x)
        let d0 = labelBox(down.edges[0]), d1 = labelBox(down.edges[1])
        #expect(down.edges[0].labelAnchor == .end && down.edges[1].labelAnchor == .start)
        #expect(d0.x + d0.w < down.edges[0].points[0].x, "left label clears left line")
        #expect(d1.x > down.edges[1].points[0].x, "right label clears right line")
        #expect(d0.x + d0.w < d1.x, "vertical parallel label boxes do not overlap")
        #expect(d0.x >= down.bounds.x && d1.x + d1.w <= down.bounds.x + down.bounds.w)

        // three parallel edges: outer two push outward, middle stays centered on its line
        let (_, threeH) = layout("flow right\na: A\nb: B\na -> b: top\na -> b: mid {type: bidirectional}\na -> b: bot {type: backward}")
        #expect(threeH.edges[0].label.y < threeH.edges[0].points[0].y)
        #expect(threeH.edges[1].label.y == threeH.edges[1].points[0].y && threeH.edges[1].labelAnchor == .middle)
        #expect(threeH.edges[2].label.y > threeH.edges[2].points[0].y)

        let (_, threeV) = layout("flow down\na: A\nb: B\na -> b: left\na -> b: mid {type: bidirectional}\na -> b: right {type: backward}")
        #expect(threeV.edges.map(\.labelAnchor) == [.end, .middle, .start])
        #expect(threeV.edges[1].label.x == threeV.edges[1].points[0].x)
    }

    @Test(arguments: ["box", "circle"])
    func threeParallelDownLabelsClearEachOtherAndEveryLine(shape: String) {
        let (_, l) = layout("""
            flow down
            a: Client {shape: \(shape)}
            b: Server {shape: \(shape)}
            a -> b: request
            a -> b: a much longer heartbeat label {type: bidirectional}
            a -> b: response {type: backward}
            """)
        let boxes = l.edges.map { edge -> FlowRect in
            let left = switch edge.labelAnchor {
            case .start: edge.label.x
            case .middle: edge.label.x - edge.labelWidth / 2
            case .end: edge.label.x - edge.labelWidth
            }
            return FlowRect(x: left, y: edge.label.y - 10, w: edge.labelWidth, h: 20)
        }
        func overlaps(_ a: FlowRect, _ b: FlowRect) -> Bool { a.x < b.x + b.w && b.x < a.x + a.w && a.y < b.y + b.h && b.y < a.y + a.h }
        // Each piece of a line is a curve that stays between its two waypoints, so checking the waypoints of
        // every piece that reaches into a label's rows shows whether the line crosses the label.
        func crosses(_ edge: FlowLayout.Edge, _ box: FlowRect) -> Bool {
            zip(edge.points, edge.points.dropFirst()).contains { a, b in
                max(a.y, b.y) > box.y && min(a.y, b.y) < box.y + box.h
                    && !(max(a.x, b.x) <= box.x || min(a.x, b.x) >= box.x + box.w)
            }
        }
        for i in 0..<3 {
            for j in 0..<3 where j != i {
                #expect(!overlaps(boxes[i], boxes[j]), "label \(i) overlaps label \(j): \(boxes)")
                #expect(!crosses(l.edges[j], boxes[i]), "label \(i) covers line \(j): \(l.edges[j].points) \(boxes[i])")
            }
        }
        let b = l.bounds
        for box in boxes { #expect(box.x >= b.x && box.y >= b.y && box.x + box.w <= b.x + b.w && box.y + box.h <= b.y + b.h) }
        for p in l.edges.flatMap(\.points) { #expect(p.x >= b.x && p.y >= b.y && p.x <= b.x + b.w && p.y <= b.y + b.h) }
    }
}

@Suite struct FlowSceneTests {
    @Test func resolvesEveryStepForThePlayer() throws {
        let scene = try FlowScene(source: handshake)
        #expect(scene.stepped && scene.steps.count == 3)
        #expect(scene.steps.map(\.title) == ["SYN", "SYN-ACK", "ACK"])
        #expect(scene.steps.map { $0.edges[0].heads } == ["hi", "lo", "hi"])
        #expect(scene.steps.map { $0.sends.map(\.forward) } == [[true], [false], [true]])
        #expect(scene.steps[1].sends[0].to == 0, "the reply lands on the client")
        #expect(scene.steps[2].nodes.map(\.tone) == ["good", "good"])
        #expect(scene.edges[0].lineHi != scene.edges[0].lineLo, "the line is cut short at whichever end carries the head")
        #expect(scene.edges[0].lineHi.hasPrefix("M") && scene.nodes[0].d.hasSuffix("Z"))
        let decoded = try JSONDecoder().decode(FlowScene.self, from: JSONEncoder().encode(scene))
        #expect(decoded == scene)
    }

    @Test func aLoopEdgePutsItsHeadAtTheNearEnd() throws {
        let scene = try FlowScene(source: pipeline)
        #expect(!scene.stepped && scene.steps.count == 1)
        #expect(scene.steps[0].edges.map(\.heads) == ["hi", "hi", "hi", "hi", "hi", "lo"])
        #expect(scene.edges.map(\.solid) == [true, true, true, true, true, false])
    }

    @Test func sizesItselfAndOnlyEverShrinks() throws {
        let scene = try FlowScene(source: handshake)
        let strip = scene.displayHeight(forWidth: 2000) - scene.h
        #expect(strip == FlowScene.stripHeight + FlowScene.captionLine + 4, "the step line and one caption line, as the captions are short")
        let half = scene.displayHeight(forWidth: scene.w / 2) - (scene.h / 2).rounded(.up)
        #expect(half >= strip, "the drawing halves, and a narrower caption only gains lines")
        let still = try FlowScene(source: pipeline)
        #expect(still.displayHeight(forWidth: .infinity) > still.h, "still flow figure reserves its answer line")
        var noLens = still
        noLens.lens = nil
        #expect(noLens.displayHeight(forWidth: .infinity) == noLens.h, "no caption, answer or controls without steps or lens")
    }

    @Test func badSourceThrowsEveryProblemByLine() {
        #expect(throws: FlotionError.invalid("The diagram source has 1 problem. Fix and send it again.\nline 2: unknown node `b`. Declare it first: `b: Label`")) {
            try FlowScene(source: "a: A\na -> b")
        }
    }

    @Test func resolvesConcurrentFanOutAndFanInSteps() throws {
        let source = """
            flow right
            a: Source
            b: Relay
            c: Worker
            d: Join
            a -> b -> c -> d
            a -> d {style: dashed}
            step "Concurrent"
              send a -> d: long
              send a -> b: fanout
              send c -> d: short
              tag b, d: arrived
              mark d: good
            """
        let scene = try FlowScene(source: source)
        #expect(scene.steps.count == 1)
        #expect(scene.steps[0].sends == [
            FlowScene.Send(edge: 3, forward: true, to: 3),
            FlowScene.Send(edge: 0, forward: true, to: 1),
            FlowScene.Send(edge: 2, forward: true, to: 3),
        ])
        #expect(scene.steps[0].edges.map(\.live) == [true, false, true, true])
        #expect(scene.steps[0].nodes[1].tag == "arrived")
        #expect(scene.steps[0].nodes[3].tag == "arrived" && scene.steps[0].nodes[3].tone == "good")

        let (diagram, _) = FlowParser.parse(source)
        let layout = FlowLayout.compute(diagram)
        func polylineLength(_ points: [FlowPoint]) -> Double {
            zip(points, points.dropFirst()).reduce(0) { $0 + hypot($1.1.x - $1.0.x, $1.1.y - $1.0.y) }
        }
        let longLength = polylineLength(layout.edges[3].points)
        let shortLength = polylineLength(layout.edges[2].points)
        #expect(longLength > 350 && shortLength < 200, "long fan-in edge (\(longLength)) must outlast short fan-in edge (\(shortLength))")
        #expect(layout.edges[3].points.contains { abs($0.y - layout.nodes[0].y) > 10 }, "long edge curves around intermediate nodes")
    }

    @Test func numbersAreShortAndExact() {
        #expect(FlowScene.n(12) == "12" && FlowScene.n(-0.04) == "0" && FlowScene.n(3.25) == "3.3" && FlowScene.n(-7.5) == "-7.5")
    }

    @Test func resolvesAllFourEdgeTypesLineVariantsAndFlippedHeads() throws {
        let source = """
            flow right
            a: A
            b: B
            c: C
            d: D
            e: E
            a -> b
            b -> c {type: backward}
            c -> d {type: bidirectional}
            d -> e {type: undirected}
            e -> a {type: backward}
            step "Rest"
            step "Send"
              send a -> b: fwd
              send b -> c: bwd
              send c -> d: bi
              send e -> d: link
              send a -> e: loop
            step "Revert"
            """
        let scene = try FlowScene(source: source)
        // edge 4 (`e -> a {type: backward}`) closes the cycle from e back to a, so FlowLayout flips it: `.from` (at e) becomes `"hi"`
        #expect(scene.steps[0].edges.map(\.heads) == ["hi", "lo", "both", "none", "hi"])
        #expect(scene.steps[1].edges.map(\.heads) == ["hi", "hi", "hi", "lo", "hi"])
        #expect(scene.steps[1].sends.map(\.forward) == [true, true, true, false, true])
        #expect(scene.steps[2].edges.map(\.heads) == ["hi", "lo", "both", "none", "hi"])

        // Each edge carries four distinct line path variants (hi, lo, both, none).
        let edge = scene.edges[0]
        #expect(Set([edge.lineHi, edge.lineLo, edge.lineBoth, edge.lineNone]).count == 4)
        let startOf: (String) -> Substring = { $0.split(separator: "L")[0] }
        let endOf: (String) -> Substring = { $0.split(separator: "L").last! }
        #expect(startOf(edge.lineHi) == startOf(edge.lineNone), "lineHi is untrimmed at start")
        #expect(endOf(edge.lineLo) == endOf(edge.lineNone), "lineLo is untrimmed at end")
        #expect(startOf(edge.lineBoth) == startOf(edge.lineLo), "lineBoth trims start like lineLo")
        #expect(endOf(edge.lineBoth) == endOf(edge.lineHi), "lineBoth trims end like lineHi")

        // Codable round-trip preserves lineBoth, lineNone, and heads.
        let encoded = try JSONEncoder().encode(scene)
        let decoded = try JSONDecoder().decode(FlowScene.self, from: encoded)
        #expect(decoded == scene)
    }
}

/// Diagrams that between them route every kind of edge: fan-out, fan-in, crossings, a cycle, long edges,
/// groups, parallel edges, every shape, in both directions.
private let figures = [handshake, cache, pipeline, growth, """
    flow right
    lb: Load balancer
    a: Worker A
    b: Worker B
    c: Worker C
    store: Results {shape: database}
    lb -> a: job 1
    lb -> b: job 2
    lb -> c: job 3
    a -> store: write
    b -> store: write
    c -> store: write
    """, """
    flow right
    u1: Phone
    u2: Laptop
    u3: Tablet
    s1: Auth
    s2: Search
    s3: Billing
    u1 -> s2
    u1 -> s3
    u2 -> s1: token
    u2 -> s3
    u3 -> s1
    u3 -> s2: query
    """, """
    flow right
    idle: Idle {shape: pill}
    run: Running
    wait: Waiting
    done: Done {shape: pill}
    idle -> run: start
    run -> wait: block
    wait -> run: wake
    run -> done: exit
    done -> idle: reset {style: dashed}
    """, """
    flow right
    a: Source
    b: Relay
    c: Worker
    d: Join
    a -> b -> c -> d
    a -> d: long {style: dashed}
    """, """
    flow down
    user: Reader {shape: pill}
    group edge "Edge" {
      cdn: CDN
      waf: Firewall
    }
    group origin "Origin" {
      app: App server
      cache: Cache {shape: database}
      db: Database {shape: database}
    }
    user -> cdn: request
    cdn -> waf
    waf -> app: forward
    app -> cache: get
    app -> db: query
    cache -> app: hit {style: dashed}
    """, """
    flow right
    start: Start {shape: pill}
    check: Valid? {shape: diamond}
    hub: Hub {shape: circle}
    save: Store {shape: database}
    done: Done
    start -> check: input
    check -> hub: yes
    check -> done: no {style: dashed}
    hub -> save: persist
    save -> done: ack
    """, """
    flow down
    start: Start {shape: pill}
    check: Valid? {shape: diamond}
    hub: Hub {shape: circle}
    save: Store {shape: database}
    done: Done
    start -> check: input
    check -> hub: yes
    check -> done: no {style: dashed}
    hub -> save: persist
    save -> done: ack
    """, """
    flow down
    api: API gateway
    users: Users
    orders: Orders
    pay: Payments
    mail: Email
    api -> users: auth
    api -> orders: place
    orders -> pay: charge
    orders -> mail: notify
    pay -> mail: receipt
    """, """
    flow right
    a: Client
    b: Server
    c: Cache
    a -> b: request
    a -> b: response {type: backward}
    b -> c: fill {type: undirected}
    """]

@Suite struct FlowRoutingTests {
    private struct Run { var a: FlowPoint, b: FlowPoint }
    private func runs(_ edge: FlowLayout.Edge) -> [Run] { zip(edge.points, edge.points.dropFirst()).map { Run(a: $0, b: $1) } }
    private func box(_ edge: FlowLayout.Edge) -> FlowRect {
        let left = switch edge.labelAnchor {
        case .start: edge.label.x
        case .middle: edge.label.x - edge.labelWidth / 2
        case .end: edge.label.x - edge.labelWidth
        }
        return FlowRect(x: left, y: edge.label.y - 7, w: edge.labelWidth, h: 14)
    }
    private func hits(_ r: FlowRect, _ run: Run, pad: Double) -> Bool {
        min(run.a.x, run.b.x) - pad < r.x + r.w && max(run.a.x, run.b.x) + pad > r.x
            && min(run.a.y, run.b.y) - pad < r.y + r.h && max(run.a.y, run.b.y) + pad > r.y
    }

    @Test(arguments: figures)
    func everyRunIsLevelOrPlumb(source: String) {
        let l = FlowLayout.compute(FlowParser.parse(source).diagram)
        for edge in l.edges {
            #expect(edge.points.count >= 2)
            for run in runs(edge) { #expect(run.a.x == run.b.x || run.a.y == run.b.y, "a slanted run in \(edge.points)") }
        }
    }

    @Test(arguments: figures)
    func noTwoEdgesShareARun(source: String) {
        let d = FlowParser.parse(source).diagram, l = FlowLayout.compute(d)
        for i in l.edges.indices {
            for j in l.edges.indices where j > i && !d.edges[i].connects(d.edges[j].from, d.edges[j].to) {
                for r in runs(l.edges[i]) {
                    for s in runs(l.edges[j]) {
                        let level = r.a.y == r.b.y && s.a.y == s.b.y && abs(r.a.y - s.a.y) < 3
                            && min(max(r.a.x, r.b.x), max(s.a.x, s.b.x)) - max(min(r.a.x, r.b.x), min(s.a.x, s.b.x)) > 1
                        let plumb = r.a.x == r.b.x && s.a.x == s.b.x && abs(r.a.x - s.a.x) < 3
                            && min(max(r.a.y, r.b.y), max(s.a.y, s.b.y)) - max(min(r.a.y, r.b.y), min(s.a.y, s.b.y)) > 1
                        #expect(!level && !plumb, "\(d.edges[i].from)->\(d.edges[i].to) runs on top of \(d.edges[j].from)->\(d.edges[j].to)")
                    }
                }
            }
        }
    }

    @Test(arguments: figures)
    func labelsKeepClearOfLinesNodesAndEachOther(source: String) {
        let d = FlowParser.parse(source).diagram, l = FlowLayout.compute(d)
        let labelled = l.edges.indices.filter { l.edges[$0].labelWidth > 0 }
        for i in labelled {
            let label = box(l.edges[i]), name = "\(d.edges[i].from)->\(d.edges[i].to)"
            // A label either sits beside its own line, or (when nothing beside it is free) inset in it.
            let inset = runs(l.edges[i]).contains { hits(FlowRect(x: l.edges[i].label.x, y: l.edges[i].label.y, w: 0, h: 0), $0, pad: 0.01) }
            if !inset { for run in runs(l.edges[i]) { #expect(!hits(label, run, pad: 2), "\(name)'s label touches its own line") } }
            for j in l.edges.indices where j != i {
                for run in runs(l.edges[j]) { #expect(!hits(label, run, pad: 2), "\(name)'s label touches \(d.edges[j].from)->\(d.edges[j].to)") }
            }
            for (node, n) in zip(d.nodes, l.nodes) {
                let r = FlowRect(x: n.x - n.w / 2, y: n.y - n.h / 2, w: n.w, h: n.h)
                #expect(!(label.x < r.x + r.w + 2 && label.x + label.w > r.x - 2 && label.y < r.y + r.h + 2 && label.y + label.h > r.y - 2),
                        "\(name)'s label touches \(node.id)")
            }
            for j in labelled where j > i {
                let other = box(l.edges[j])
                #expect(!(label.x < other.x + other.w && other.x < label.x + label.w && label.y < other.y + other.h && other.y < label.y + label.h),
                        "\(name)'s label overlaps \(d.edges[j].from)->\(d.edges[j].to)'s")
            }
            let b = l.bounds
            #expect(label.x >= b.x && label.y >= b.y && label.x + label.w <= b.x + b.w && label.y + label.h <= b.y + b.h)
        }
    }

    @Test func aStraightLabelSitsAboveItsLineInARightFlowAndBesideItInADownFlow() {
        let right = FlowLayout.compute(FlowParser.parse("a: A\nb: B\na -> b: call").diagram).edges[0]
        #expect(right.labelAnchor == .middle && right.points[0].y - right.label.y >= 14, "7pt of air under 14pt of text")
        let down = FlowLayout.compute(FlowParser.parse("flow down\na: A\nb: B\na -> b: call").diagram).edges[0]
        #expect(down.labelAnchor == .start && down.label.x - down.points[0].x >= 7)
    }

    @Test func aTwoWayFanOutTurnsOnOneTrack() {
        let l = FlowLayout.compute(FlowParser.parse("flow right\na: A\nb: B\nc: C\na -> b\na -> c").diagram)
        let tracks = l.edges.map { $0.points[1].x }
        #expect(l.edges.allSatisfy { $0.points.count == 4 } && tracks[0] == tracks[1])
        #expect(tracks[0] - (l.nodes[0].x + l.nodes[0].w / 2) == 22, "near the source, so the run into each target is the long one")
    }

    @Test func nearlyAlignedEndsRunDeadStraight() {
        // Build has two ways out; the one to Tests leaves from the centre so that arrow does not jog.
        let (d, issues) = FlowParser.parse("flow right\npush: Push\nbuild: Build\ntest: Tests? {shape: diamond}\nfix: Fix\npush -> build -> test\ntest -> fix\nfix -> build {style: dashed}")
        #expect(issues.isEmpty)
        let l = FlowLayout.compute(d)
        #expect(l.edges[0].points.count == 2 && l.edges[1].points.count == 2, "\(l.edges[1].points)")
        #expect(l.edges[1].points[0].y == l.nodes[1].y)
    }
}

@Suite struct FlowLookTests {
    @Test func boxesPillsAndDatabasesShareOneHeightWhenAnyIsTagged() {
        let plain = FlowLayout.compute(FlowParser.parse("a: A\nb: B {shape: pill}\nc: C {shape: database}\na -> b -> c").diagram)
        #expect(plain.nodes.map(\.h) == [44, 44, 54])
        let tagged = FlowLayout.compute(FlowParser.parse("a: A\nb: B {shape: pill}\nc: C {shape: database}\na -> b -> c\nstep \"S\"\n  tag c: hit").diagram)
        #expect(tagged.nodes.map(\.h) == [52, 52, 62], "a tag on one node lines up the whole row")
        #expect(tagged.nodes.map(\.y) == [tagged.nodes[0].y, tagged.nodes[0].y, tagged.nodes[0].y])
    }

    @Test func activeNodesAreTheOnesTheStepIsAbout() throws {
        let scene = try FlowScene(source: cache)
        #expect(scene.steps[0].nodes.map(\.active) == [true, true, false, false], "a send lights both ends")
        #expect(scene.steps[1].nodes.map(\.active) == [false, true, true, false], "focus, a send and a new tag")
        #expect(scene.steps[2].nodes.map(\.active) == [true, true, false, false])
        let quiet = try FlowScene(source: "a: A\nb: B\na -> b\nstep \"Look\": Nothing changes.\nstep \"Tag\"\n  tag b: done")
        #expect(quiet.steps[0].nodes.map(\.active) == [true, true], "a step about nothing in particular shows everything at full ink")
        #expect(quiet.steps[1].nodes.map(\.active) == [false, true])
        #expect(try FlowScene(source: pipeline).steps[0].nodes.allSatisfy(\.active), "a still picture is all ink")
        let arrival = FlowParser.parse(growth).diagram.states()
        #expect(arrival[1].nodes.map(\.active) == [false, false, true, false, false], "a node appearing is what the step is about")
    }

    @Test func theCaptionAlwaysHasRoomForItsLongestStep() throws {
        let short = try FlowScene(source: "a: A\nb: B\na -> b\nstep \"One\": Short.")
        let long = try FlowScene(source: "a: A\nb: B\na -> b\nstep \"One\": Short.\nstep \"Two\": " + String(repeating: "A much longer caption that wraps. ", count: 8))
        func caption(_ s: FlowScene, _ width: Double) -> Double { s.displayHeight(forWidth: width) - (s.h * min(1, width / s.w)).rounded(.up) - FlowScene.stripHeight }
        #expect(caption(short, 708) == FlowScene.captionLine + 4, "a short caption takes one line")
        let empty = try FlowScene(source: "a: A\nb: B\na -> b\nstep \"One\"\nstep \"Two\"")
        #expect(caption(empty, 708) == FlowScene.captionLine + 4, "steps without captions still keep one line for the controls")
        #expect(caption(long, 708) > caption(short, 708))
        #expect(caption(long, 420) > caption(long, 708), "a narrower column takes more lines")
    }

    @Test func longStepTitlesSwitchTheStationsToNumbers() throws {
        let scene = try FlowScene(source: "a: A\nb: B\na -> b\nstep \"The writer appends an entry\": x\nstep \"Two\": y\nstep \"Three\": z")
        #expect(!scene.numbered(forWidth: 708) && scene.numbered(forWidth: 300))
        let doc = DiagramTemplate.flowDocument(scene)
        for id in ["fig", "stage", "caption", "cap-title", "cap-text", "dots", "prev", "next", "play", "play-icon", "scene"] {
            #expect(doc.contains("id=\"\(id)\""), "the player keeps #\(id)")
        }
        #expect(doc.contains("aria-current") && doc.contains("aria-live=\"polite\"") && doc.contains("S.titleWidth"))
    }

    @Test func theReadmeExamplesStillParse() throws {
        let readme = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("README.md")
        let blocks = try String(contentsOf: readme, encoding: .utf8).components(separatedBy: "```text\n").dropFirst()
            .map { String($0.prefix { _ in true }.components(separatedBy: "```")[0]) }.filter { $0.hasPrefix("flow ") }
        #expect(blocks.count >= 2)
        for source in blocks + figures { #expect(FlowParser.parse(source).issues.isEmpty, "\(source.prefix(40))") }
    }
}
