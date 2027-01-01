import Foundation
import Testing
@testable import FlotionCore

private struct BaselineEntry: Codable {
    let name: String
    let source: String
    let json: String
}

/// Every Flow figure shipped across tests, README and SelfTest before PR A.
/// The encoded `FlowScene` JSON must stay byte-for-byte identical.
@Suite struct FlowBaselineTests {
    static let repoRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    static let fixtureURL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .appendingPathComponent("Fixtures")
        .appendingPathComponent("flow-baseline.json")

    static func collectSources() throws -> [(name: String, source: String)] {
        var list: [(String, String)] = [
            // FlowTests.swift named + figures
            ("tests-handshake", """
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
                """),
            ("tests-cache", """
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
                """),
            ("tests-pipeline", """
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
                """),
            ("tests-growth", """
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
                """),
            ("tests-workers", """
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
                """),
            ("tests-bipartite", """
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
                """),
            ("tests-statemachine", """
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
                """),
            ("tests-long-edge", """
                flow right
                a: Source
                b: Relay
                c: Worker
                d: Join
                a -> b -> c -> d
                a -> d: long {style: dashed}
                """),
            ("tests-groups-down", """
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
                """),
            ("tests-shapes-right", """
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
                """),
            ("tests-shapes-down", """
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
                """),
            ("tests-services-down", """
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
                """),
            ("tests-parallel-mixed", """
                flow right
                a: Client
                b: Server
                c: Cache
                a -> b: request
                a -> b: response {type: backward}
                b -> c: fill {type: undirected}
                """),
            ("tests-all-edge-types", """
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
                """),
            ("tests-concurrent", """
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
                """),
            // SelfTest.swift
            ("selftest-sequence", """
                flow right
                a: Source
                b: Relay
                c: Worker
                d: Join
                a -> b -> c -> d
                a -> d {style: dashed}
                step "Ready"
                step "Concurrent"
                  send a -> d: long
                  send a -> b: fanout
                  send c -> d: short
                  tag b, d: arrived
                  mark d: good
                step "Finished"
                """),
            ("selftest-edge-types", """
                flow right
                a: Alpha
                b: Beta
                c: Gamma
                d: Delta
                e: Epsilon
                a -> b
                b -> c {type: backward}
                c -> d {type: bidirectional}
                d -> e {type: undirected}
                step "Resting"
                step "Send"
                  send a -> b: fwd
                  send b -> c: bwd
                  send c -> d: bi
                  send e -> d: link
                step "Reverted"
                """),
            ("selftest-typed-journeys", """
                flow right
                a: Alpha
                b: Beta
                c: Gamma
                a -> b {type: backward}
                b -> c
                c -> a
                step "Rest"
                step "Journeys"
                  send b -> a: reply
                  send b -> c: call
                  send c -> a: loop
                """),
            ("selftest-stations", "a: A\nb: B\na -> b\nstep \"Ask\": a\nstep \"Wait\": b\nstep \"Done\": c"),
            ("selftest-still-label", "a: Client\nb: API\nc: Redis\na -> b -> c"),
            ("selftest-static", """
                flow right
                first: Draft
                next: Review
                first -> next
                """),
            ("selftest-cache-read", """
                flow right
                client: Client
                api: API
                redis: Redis
                client -> api -> redis
                """),
            // StoreTests.swift
            ("store-hello-step", "a: Client\nb: Server\na -> b\nstep \"Hello\": The client says hello.\n  send a -> b: hi"),
            ("store-hello-still", "a: Client\nb: Server\na -> b"),
        ]

        // README.md
        let readme = try String(contentsOf: repoRoot.appendingPathComponent("README.md"), encoding: .utf8)
        let readmeBlocks = readme.components(separatedBy: "```text\n").dropFirst()
            .map { $0.components(separatedBy: "```")[0] }
            .filter { $0.hasPrefix("flow ") }
        for (i, block) in readmeBlocks.enumerated() {
            list.append(("readme-\(i + 1)", block))
        }
        return list
    }

    @Test func existingFlowScenesMatchBaselineJSON() throws {
        let sources = try Self.collectSources()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]

        if ProcessInfo.processInfo.environment["GENERATE_FLOW_BASELINE"] == "1" {
            let entries = try sources.map { name, source in
                let scene = try FlowScene(source: source)
                let data = try encoder.encode(scene)
                return BaselineEntry(name: name, source: source, json: String(decoding: data, as: UTF8.self))
            }
            try FileManager.default.createDirectory(at: Self.fixtureURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let out = try JSONEncoder().encode(entries)
            try out.write(to: Self.fixtureURL)
            return
        }

        let fixtureData = try Data(contentsOf: Self.fixtureURL)
        let expected = try JSONDecoder().decode([BaselineEntry].self, from: fixtureData)
        #expect(expected.count == sources.count)
        for entry in expected {
            var scene = try FlowScene(source: entry.source)
            // Baseline predates interactive lenses; strip lens metadata to verify drawing stays byte-for-byte identical.
            scene.lens = nil
            for i in scene.steps.indices { scene.steps[i].says = [] }
            let actual = String(decoding: try encoder.encode(scene), as: UTF8.self)
            #expect(actual == entry.json, "baseline mismatch for \(entry.name)")
        }
    }
}
