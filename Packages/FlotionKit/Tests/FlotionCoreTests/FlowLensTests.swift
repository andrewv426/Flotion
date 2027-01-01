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

    @Test func stepSaysCarryForwardWhenUnchangedAndUpdateOnRename() throws {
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
        let encoded = try encodeJSON(scene)
        let decoded = try decodeJSON(FlowScene.self, encoded)
        let aIdx = try #require(decoded.lens?.parts.firstIndex { $0.key == "n:a" })
        let bIdx = try #require(decoded.lens?.parts.firstIndex { $0.key == "n:b" })
        #expect(decoded.steps[0].says[aIdx] == .init(lead: "Client", body: "The flow starts here. Leads to Server."))
        #expect(decoded.steps[1].says[aIdx] == nil)
        #expect(decoded.steps[1].says[bIdx] == nil)
        #expect(decoded.steps[2].says[aIdx] == .init(lead: "Browser", body: "The flow starts here. Leads to Server."))
        #expect(decoded.steps[2].says[bIdx] == .init(lead: "Server", body: "Comes from Browser. The flow ends here."))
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
            tool: .rows(FlowScene.Rows()),
            walk: .graph(start: 0)
        )
        let encoded = try encodeJSON(lens)
        let decoded = try decodeJSON(FlowScene.Lens.self, encoded)
        #expect(decoded == lens)
    }

    @Test func displayHeightMatchesExpectedLineCounts() throws {
        let still = try FlowScene(source: "flow right\na: Alpha\nb: Beta\na -> b")
        var noLens = still
        noLens.lens = nil
        #expect(noLens.displayHeight(forWidth: 708) == still.h)
        #expect(still.displayHeight(forWidth: 708) == still.h + 12 + 25)

        let stepped = try FlowScene(source: "flow right\na: Alpha\nb: Beta\na -> b\nstep \"S1\": Hi.\nstep \"S2\": Bye.")
        #expect(stepped.displayHeight(forWidth: 708) == stepped.h + 58 + 25)

        // Very narrow column must reserve enough lines for the wrapped answer without an 80 pt floor.
        let long = try FlowScene(source: "flow right\na: Architecture overview\nb: Persistence layer\na -> b")
        let h140 = long.displayHeight(forWidth: 140)
        let h708 = long.displayHeight(forWidth: 708)
        let drawing140 = (long.h * min(1, 140 / long.w)).rounded(.up)
        #expect(h140 - drawing140 > h708 - long.h)
    }

    @Test func edgePartOwnsItsDestinationAndEnds() throws {
        let source = """
            flow right
            a: Client
            b: Server
            c: Cache
            a -> b: request
            b -> c: sync {type: bidirectional}
            """
        let scene = try FlowScene(source: source)
        let lens = try #require(scene.lens)
        let req = try #require(lens.parts.first { $0.key == "e:0" })
        #expect(req.own.contains(.edge(0)) && req.own.contains(.node(1)))
        let sync = try #require(lens.parts.first { $0.key == "e:1" })
        #expect(sync.own.contains(.edge(1)) && sync.own.contains(.node(1)) && sync.own.contains(.node(2)))
        #expect(sync.before.isEmpty)
    }

    @Test func reversedSendGivesMessageDirectionAndBoxDescribesArrowAsDrawn() throws {
        let source = """
            flow right
            client: Client
            server: Server
            client -> server: GET
            step "Reply": The server answers.
              send server -> client: 200 OK
            """
        let scene = try FlowScene(source: source)
        let lens = try #require(scene.lens)
        let byKey = Dictionary(uniqueKeysWithValues: lens.parts.enumerated().map { ($1.key, $0) })
        let edgeIdx = try #require(byKey["e:0"])
        let clientIdx = try #require(byKey["n:client"])
        let serverIdx = try #require(byKey["n:server"])
        #expect(scene.steps[0].says[edgeIdx] == .init(lead: "200 OK", body: "From Server to Client."))
        #expect(scene.steps[0].says[clientIdx] == .init(lead: "Client", body: "The flow starts here. GET leads to Server."))
        #expect(scene.steps[0].says[serverIdx] == .init(lead: "Server", body: "Comes from Client via GET. The flow ends here."))
    }

    @Test func loopBackArrowsAreNotComesFrom() throws {
        let pipeline = """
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
        let pScene = try FlowScene(source: pipeline)
        let pLens = try #require(pScene.lens)
        let buildIdx = try #require(pLens.parts.firstIndex { $0.key == "n:build" })
        #expect(pScene.steps[0].says[buildIdx]?.body == "Comes from Push commit. Fix failure leads back here. Leads to Tests pass?")

        let cycle = """
            flow right
            first: First
            second: Second
            third: Third
            first -> second -> third -> first
            """
        let cScene = try FlowScene(source: cycle)
        let cLens = try #require(cScene.lens)
        let firstIdx = try #require(cLens.parts.firstIndex { $0.key == "n:first" })
        #expect(cScene.steps[0].says[firstIdx]?.body == "The flow starts here. Third leads back here. Leads to Second.")
    }

    @Test func twoWayAndSelfLoopsAreMentionedAlongsideOneWayArrows() throws {
        let source = """
            flow right
            a: Alpha
            b: Beta
            c: Gamma
            a -> b {type: bidirectional}
            b -> c
            b -> b: retry
            """
        let scene = try FlowScene(source: source)
        let lens = try #require(scene.lens)
        let aIdx = try #require(lens.parts.firstIndex { $0.key == "n:a" })
        let bIdx = try #require(lens.parts.firstIndex { $0.key == "n:b" })
        let aBody = try #require(scene.steps[0].says[aIdx]?.body)
        let bBody = try #require(scene.steps[0].says[bIdx]?.body)
        #expect(!aBody.contains("The flow starts here."))
        #expect(aBody == "Connects to Beta.")
        #expect(bBody == "Connects to Alpha. Leads to Gamma. Loops to itself.")
    }

    @Test func duplicateNodeNamesAreCountedInSentencesAndGroups() throws {
        let source = """
            flow right
            group pool "Pool" {
              w1: Worker
              w2: Worker
              c: Cache
            }
            sink: Join
            w1 -> sink
            w2 -> sink
            c -> sink
            """
        let scene = try FlowScene(source: source)
        let lens = try #require(scene.lens)
        let sinkIdx = try #require(lens.parts.firstIndex { $0.key == "n:sink" })
        let groupIdx = try #require(lens.parts.firstIndex { $0.key == "g:pool" })
        #expect(scene.steps[0].says[sinkIdx]?.body == "Comes from Worker ×2 and Cache. The flow ends here.")
        #expect(scene.steps[0].says[groupIdx]?.body == "Group: Worker ×2 and Cache.")
    }

    @Test func unicodeEndingsAndTrimmedNames() throws {
        let source = """
            flow right
            q: テスト合格？
            a: 完了
            b: "   "
            q -> a: はい
            a -> b
            """
        let scene = try FlowScene(source: source)
        let lens = try #require(scene.lens)
        let aIdx = try #require(lens.parts.firstIndex { $0.key == "n:a" })
        let bIdx = try #require(lens.parts.firstIndex { $0.key == "n:b" })
        #expect(scene.steps[0].says[aIdx]?.body == "Comes from テスト合格？ when the answer is はい. Leads to b.")
        #expect(scene.steps[0].says[bIdx]?.lead == "b")
    }

    @Test func veryLongAnswersShortenToTwoLinesAt390WithControls() throws {
        let source = """
            flow right
            a: Distributed authentication gateway service cluster
            b: Primary relational transaction coordinator database
            c: Secondary asynchronous analytics ingestion pipeline
            a -> b: authenticated request payload
            b -> c: replicated change event stream
            step "Flow": Very long labels stay within two lines.
            """
        let scene = try FlowScene(source: source)
        let measure = (390.0 - FlowScene.controlsWidth) * 0.97 - 4
        for say in scene.steps[0].says {
            let s = try #require(say)
            let full = s.body.isEmpty ? s.lead : s.lead + "  " + s.body
            let lines = FlowText.lines(full, size: 14, width: measure, boldPrefix: s.lead.utf16.count)
            #expect(lines <= 2, "exceeded 2 lines at 390 pt stepped (\(lines)): \(full)")
        }
    }

    @Test func documentUsesGroupRoleAndNoMessageHandlers() throws {
        let scene = try FlowScene(source: "flow right\na: Alpha\nb: Beta\na -> b")
        let html = DiagramTemplate.flowDocument(scene)
        #expect(html.contains("role=\"group\""))
        #expect(!html.contains("role=\"img\""))
        #expect(!html.contains("webkit.messageHandlers"))
        #expect(html.contains("user-select: none"))
        #expect(html.contains("data-lens"))
        #expect(!html.contains("has-lens"))
    }
}
