import Foundation
import Testing
@testable import FlotionCore

@Suite struct FlowLensTests {
    @Test func pipelineGraphBuildsLensWithoutLoopCycles() throws {
        let source = """
            flow right
            push: Push commit {shape: pill}
            build: Build
            test: Tests pass? {shape: diamond}
            deploy: Deploy
            fix: Fix failure

            push -> build -> test
            test -> deploy: yes
            test -> fix: no
            fix -> build {style: dashed}
            """
        let scene = try FlowScene(source: source)
        let lens = try #require(scene.lens)
        #expect(lens.hint == "Point at a step to see how you get there.")
        #expect(lens.tool == nil && lens.walk == nil)

        let byKey = Dictionary(uniqueKeysWithValues: lens.parts.enumerated().map { ($1.key, $0) })
        let pushIdx = try #require(byKey["n:push"])
        let buildIdx = try #require(byKey["n:build"])
        let testIdx = try #require(byKey["n:test"])
        let deployIdx = try #require(byKey["n:deploy"])
        let fixIdx = try #require(byKey["n:fix"])

        // Retry edge fix -> build is flipped, so build's predecessors must only contain push.
        #expect(lens.parts[pushIdx].before.isEmpty)
        #expect(lens.parts[buildIdx].before.map(\.part) == [pushIdx])
        #expect(lens.parts[testIdx].before.map(\.part) == [buildIdx])
        #expect(lens.parts[deployIdx].before.map(\.part) == [testIdx])
        #expect(lens.parts[fixIdx].before.map(\.part) == [testIdx])

        // Labeled edges yes/no are parts too.
        let edgeParts = lens.parts.filter { $0.key.hasPrefix("e:") }
        #expect(edgeParts.count == 2)

        // Sentences match the graph wording.
        let says = scene.steps[0].says
        #expect(says.count == lens.parts.count)
        let fixSay = try #require(says[fixIdx])
        #expect(fixSay.lead == "Fix failure")
        #expect(fixSay.body == "Comes from Tests pass? when the answer is no. Leads back to Build.")
        let deploySay = try #require(says[deployIdx])
        #expect(deploySay.lead == "Deploy")
        #expect(deploySay.body == "Comes from Tests pass? when the answer is yes. The flow ends here.")
        let testSay = try #require(says[testIdx])
        #expect(testSay.body.contains("Yes leads to Deploy") && testSay.body.contains("no leads to Fix failure"))
    }

    @Test func longListsStopAtThreePlusCount() throws {
        let source = """
            flow right
            a: Alpha
            b: Beta
            c: Gamma
            d: Delta
            e: Epsilon
            sink: Join
            a -> sink
            b -> sink
            c -> sink
            d -> sink
            e -> sink
            """
        let scene = try FlowScene(source: source)
        let lens = try #require(scene.lens)
        let sinkIdx = try #require(lens.parts.firstIndex { $0.key == "n:sink" })
        let say = try #require(scene.steps[0].says[sinkIdx])
        #expect(say.body == "Comes from Alpha, Beta, Gamma and 2 more. The flow ends here.")
    }

    @Test func groupsAndTableRowsAreParts() throws {
        let source = """
            flow right
            group db "Database" {
              table users "Users" {
                id: uuid
                email: text
              }
            }
            api: API
            api -> users: query
            """
        let scene = try FlowScene(source: source)
        let lens = try #require(scene.lens)
        let keys = Set(lens.parts.map(\.key))
        #expect(keys.contains("n:users"))
        #expect(keys.contains("r:users:0"))
        #expect(keys.contains("r:users:1"))
        #expect(keys.contains("g:db"))
        #expect(keys.contains("e:0"))

        let groupPart = try #require(lens.parts.first { $0.key == "g:db" })
        #expect(groupPart.own.contains(.group(0)))
        #expect(groupPart.own.contains(.node(0)))

        let row0 = try #require(lens.parts.first { $0.key == "r:users:0" })
        let usersIdx = try #require(lens.parts.firstIndex { $0.key == "n:users" })
        #expect(row0.before.map(\.part) == [usersIdx])
        #expect((row0.hit?.h ?? 0) >= 24)
    }

    @Test func lensAndSaysAreOmittedWhenEmpty() throws {
        let scene = FlowScene(x: 0, y: 0, w: 100, h: 60, stepped: false, titleWidth: 0,
                              steps: [FlowScene.Step(title: "", caption: "")])
        let json = try encodeJSON(scene)
        #expect(!json.contains("\"lens\""))
        #expect(!json.contains("\"says\""))

        let decoded = try decodeJSON(FlowScene.self, json)
        #expect(decoded.lens == nil)
        #expect(decoded.steps[0].says.isEmpty)
    }

    @Test func stepSaysOnlyEncodeChangedEntries() throws {
        let source = """
            flow right
            a: Client
            b: Server
            a -> b
            step "One": Start.
            step "Two": Same graph.
              mark a: accent
            step "Three": Renamed.
              set a: Browser
            """
        let scene = try FlowScene(source: source)
        #expect(scene.steps[0].says.allSatisfy { $0 != nil })
        #expect(scene.steps[1].says.allSatisfy { $0 == nil })
        #expect(scene.steps[2].says.contains { $0 != nil })
    }

    @Test func nonFlowFormsHaveNoLensYet() throws {
        for source in [
            "sequence\na: A\nb: B\na -> b: hi",
            "plot pie\nSleep = 8\nWork = 8",
            "plot bars\nRead = 4\nWrite = 8",
        ] {
            let scene = try FlowScene(source: source)
            #expect(scene.lens == nil)
        }
    }

    @Test func refAndLensRoundTripJSON() throws {
        let lens = FlowScene.Lens(
            hint: "Hint",
            parts: [
                FlowScene.Part(
                    key: "k1", name: "Name",
                    own: [.node(0), .edge(1), .group(2), .mark(3), .row(node: 0, row: 4)],
                    before: [FlowScene.Link(part: 0, via: .edge(1))],
                    hit: FlowScene.Rect(x: 1, y: 2, w: 30, h: 24)
                ),
            ],
            tool: .rows,
            walk: .graph(start: 0)
        )
        let encoded = try encodeJSON(lens)
        let decoded = try decodeJSON(FlowScene.Lens.self, encoded)
        #expect(decoded == lens)
    }

    @Test func displayHeightReservesAnswerLine() throws {
        let still = try FlowScene(source: "flow right\na: Alpha\nb: Beta\na -> b")
        var noLens = still
        noLens.lens = nil
        #expect(still.displayHeight(forWidth: 708) > noLens.displayHeight(forWidth: 708))
        #expect(still.displayHeight(forWidth: 708) == still.h + FlowScene.answerGap + FlowScene.captionLine + 4)

        let stepped = try FlowScene(source: "flow right\na: Alpha\nb: Beta\na -> b\nstep \"S1\": Hi.\nstep \"S2\": Bye.")
        var steppedNoLens = stepped
        steppedNoLens.lens = nil
        #expect(stepped.displayHeight(forWidth: 708) >= steppedNoLens.displayHeight(forWidth: 708))
    }

    @Test func documentUsesGroupRoleAndNoMessageHandlers() throws {
        let scene = try FlowScene(source: "flow right\na: Alpha\nb: Beta\na -> b")
        let html = DiagramTemplate.flowDocument(scene)
        #expect(html.contains("role=\"group\""))
        #expect(!html.contains("role=\"img\""))
        #expect(!html.contains("webkit.messageHandlers"))
        #expect(html.contains("user-select: none"))
        #expect(html.contains("data-lens"))
    }
}
