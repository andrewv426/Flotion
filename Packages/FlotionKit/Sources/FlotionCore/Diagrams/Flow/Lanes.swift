import Foundation

/// A timeline chart of lanes, bars, dependencies, digital signals, and vertical reference markers.
public let lanesForm = FlowForm(
    name: "lanes",
    use: "schedules, pipelines, Gantt charts, and digital signals over time",
    example: "lanes; cpu: CPU; on cpu: P1 = 0..4, P2 = 4..7",
    guide: """
        lanes
        unit <text>                 optional unit shown after numeric ticks (e.g. unit ms)
        id: Label                   declare a lane row in source order
        on id: a = 0..4, b = 4..7   add bars to a lane (decimals or ISO dates YYYY-MM-DD)
        on id: a: Label = 0..4      add a bar with a custom label; same id twice = one thing
        a -> b                      dependency from end of a to start of b (nearest pair in time)
        signal id: Label = 0, 1, 0  digital waveform, 1 value per unit (non-0/1 = labeled bus)
        at 5: Label                 vertical marker line with a label (number or ISO date)
        mark id: accent|good|warn|bad|muted|none
        focus id, ...               dim everything else for this step
        tag id: status              note on a bar, lane, or signal
        step "Title": caption       steps can add bars/signals/markers; set id: Label, hide, show
        lane.id                     one bar on that lane, e.g. mark cpu.P1: good, cpu.P1 -> disk.Read
        A plain bar id means every bar with that id. `set` needs lane.id when the id is on several lanes.

        Example:
        lanes
        unit ms
        cpu: CPU
        disk: Disk
        on cpu: P1 = 0..4, P2 = 4..7, P1 = 7..9
        on disk: Read = 5..7
        P1 -> Read
        signal clk: Clock = 0, 1, 0, 1, 0, 1, 0, 1, 0
        at 5: Deadline
        mark P1: accent
        """,
    scene: { body in
        LanesParser.build(body)
    },
    summary: { scene in
        [
            "lanes": scene.marks.filter { $0.role == .title && $0.anchor == "end" }.count,
            "bars": scene.marks.filter { $0.role == .frame }.count,
            "dependencies": scene.edges.count,
        ]
    }
)

struct LanesModel: Sendable {
    enum ItemKind: Sendable {
        case lane
        case bar
        case signal
    }

    struct Lane: Sendable {
        var id: String
        var itemIndex: Int
        var line: Int
    }

    struct Bar: Sendable {
        var id: String
        var itemIndex: Int
        var laneIndex: Int
        var customLabel: String?
        var start: Double
        var end: Double
        var enter: Int
        var line: Int
    }

    struct Signal: Sendable {
        var id: String
        var itemIndex: Int
        var values: [String]
        var enter: Int
        var line: Int
    }

    struct Marker: Sendable {
        var value: Double
        var label: String
        var enter: Int
        var line: Int
    }

    struct Dependency: Sendable {
        var fromID: String
        var toID: String
        var fromBar: Int
        var toBar: Int
        var enter: Int
        var line: Int
    }

    var doc: FlowItemDoc
    var axisKind: LanesAxisKind
    var lanes: [Lane]
    var bars: [Bar]
    var signals: [Signal]
    var markers: [Marker]
    var dependencies: [Dependency]
}

enum LanesLimits {
    static let maxLanes = 16
    static let maxBars = 80
    static let maxSignals = 12
    static let maxSignalSamples = 64
    static let maxDependencies = 40
    static let maxMarkers = 12
    static let maxBusLabelChars = 24
    /// Each bar edge takes three arrow heads spaced so they stay apart.
    static let maxArrowsPerEnd = 3
}

enum LanesParser {
    private struct PendingDependency {
        var fromID: String
        var toID: String
        var enter: Int
        var line: Int
    }

    private struct PendingMarker {
        var rawValue: String
        var label: String
        var enter: Int
        var line: Int
    }

    static func build(_ body: FlowBody) -> (scene: FlowScene?, issues: [FlowIssue]) {
        var issues: [FlowIssue] = []
        if !body.args.isEmpty {
            let guess = FlowSyntax.closest("lanes \(body.args)", in: ["lanes", "lanes git"])
            let hint = guess == "lanes git" ? FlowSyntax.didYouMean("lanes git") : ""
            issues.append(FlowIssue(line: body.headerLine, message: "`lanes` takes no extra words after the header, got `\(body.args)`\(hint)"))
        }

        var kinds: [String: LanesModel.ItemKind] = [:]
        var laneIndexByID: [String: Int] = [:]
        var lanes: [LanesModel.Lane] = []
        var bars: [LanesModel.Bar] = []
        var signals: [LanesModel.Signal] = []
        var pendingDeps: [PendingDependency] = []
        var pendingMarkers: [PendingMarker] = []
        var resolvedMarkers: [LanesModel.Marker] = []
        var axisKind: LanesAxisKind?

        func registerLane(_ item: FlowItem, _ index: Int) {
            if kinds[item.id] == nil {
                kinds[item.id] = .lane
                laneIndexByID[item.id] = lanes.count
                lanes.append(.init(id: item.id, itemIndex: index, line: item.line))
            }
        }

        let doc = FlowItems.parse(
            body,
            maxItems: LanesLimits.maxLanes + LanesLimits.maxBars + LanesLimits.maxSignals,
            allowNumbers: false,
            allowGroups: false,
            handlesUnit: false,
            extraKeywords: ["unit", "on", "signal", "at"],
            itemHint: "Declare a lane as `cpu: CPU`, then add bars with `on cpu: P1 = 0..4`",
            readLine: { line, step, doc in
                let s = line.text
                let word = FlowSyntax.leadingWord(s)
                let rest = word.isEmpty ? s : s.dropFirst(word.count).trimmingCharacters(in: .whitespaces)

                if word == "unit", !rest.hasPrefix(":"), !rest.hasPrefix("="), !rest.hasPrefix("->") {
                    if step >= 0 { doc.fail(line.number, "write `unit` before the first step") }
                    else if rest.isEmpty { doc.fail(line.number, "write a unit after `unit`, such as `unit ms`") }
                    else { doc.unit = FlowSyntax.unquote(rest) }
                    return true
                }

                if word == "on", !rest.hasPrefix(":"), !rest.hasPrefix("=") {
                    parseOnLine(rest, line: line.number, step: step, doc: &doc, kinds: &kinds,
                                laneIndexByID: &laneIndexByID, lanes: &lanes, bars: &bars,
                                axisKind: &axisKind)
                    return true
                }
                if word == "signal", !rest.hasPrefix(":"), !rest.hasPrefix("=") {
                    parseSignalLine(rest, line: line.number, step: step, doc: &doc, kinds: &kinds,
                                    signals: &signals, axisKind: &axisKind)
                    return true
                }
                if word == "at", !rest.hasPrefix(":"), !rest.hasPrefix("=") {
                    parseAtLine(rest, line: line.number, step: step, doc: &doc, pending: &pendingMarkers)
                    return true
                }
                if s.contains("->"), !FlowSyntax.hasInvalidArrow(s) {
                    parseDependencyLine(s, line: line.number, step: step, doc: &doc, pending: &pendingDeps)
                    return true
                }
                if FlowSyntax.hasInvalidArrow(s) {
                    doc.fail(line.number, "write dependencies with `->`, as `a -> b`")
                    return true
                }
                return false
            },
            resolveTarget: { token, line, doc in resolveBarTarget(token, line: line, doc: doc) },
            finish: { doc in
                // Any plain top-level items declared by FlowItems are lanes.
                for (idx, item) in doc.items.enumerated() where kinds[item.id] == nil && !item.id.contains(".") {
                    if lanes.count >= LanesLimits.maxLanes {
                        doc.fail(item.line, "a `lanes` figure can have at most \(LanesLimits.maxLanes) lanes")
                        continue
                    }
                    registerLane(item, idx)
                }

                // Resolve `at` markers against the figure's axis kind.
                let effectiveKind = axisKind ?? .number
                for pm in pendingMarkers {
                    guard let value = parseAxisPoint(pm.rawValue, line: pm.line, doc: &doc, axisKind: &axisKind) else { continue }
                    resolvedMarkers.append(.init(value: value, label: pm.label, enter: pm.enter, line: pm.line))
                }

                if effectiveKind == .date, !signals.isEmpty {
                    for sig in signals {
                        doc.fail(sig.line, "`signal` requires a numeric axis and cannot be used with dates")
                    }
                }

                // Resolve any bare `lane` error if nothing drawable was declared.
                let headerLine = body.headerLine > 0 ? body.headerLine : 1
                if lanes.isEmpty && bars.isEmpty && signals.isEmpty {
                    doc.failWhenOtherwiseClean(headerLine, "`lanes` needs at least one bar or signal")
                } else if bars.isEmpty && signals.isEmpty {
                    doc.failWhenOtherwiseClean(lanes.last?.line ?? headerLine, "add at least one bar with `on \(lanes[0].id): Task = 0..4` or a `signal`")
                }

                // Every dependency end must select at least one bar; the nearest pair is picked below.
                for dep in pendingDeps {
                    var ok = true
                    for token in [dep.fromID, dep.toID] where barSelection(token, bars: bars, lanes: lanes).isEmpty {
                        ok = false
                        doc.fail(dep.line, missingBarMessage(token, kinds: kinds, bars: bars, lanes: lanes))
                    }
                    guard ok else { continue }
                    let fromList = barSelection(dep.fromID, bars: bars, lanes: lanes)
                    let toList = barSelection(dep.toID, bars: bars, lanes: lanes)
                    guard pickNearestPair(from: fromList, to: toList, bars: bars) != nil else {
                        doc.fail(dep.line, "cannot connect bar `\(dep.fromID)` to itself when it appears only once")
                        continue
                    }
                }
            }
        )

        let allIssues = issues + doc.issues
        guard allIssues.isEmpty else { return (nil, allIssues) }

        let resolvedDeps = uniqueDependencies(pendingDeps.compactMap { dep in
            let from = barSelection(dep.fromID, bars: bars, lanes: lanes)
            let to = barSelection(dep.toID, bars: bars, lanes: lanes)
            guard let pair = pickNearestPair(from: from, to: to, bars: bars) else {
                return nil
            }
            return .init(fromID: dep.fromID, toID: dep.toID, fromBar: pair.0, toBar: pair.1, enter: dep.enter, line: dep.line)
        })

        let crowded = arrowsOverLimit(resolvedDeps, bars: bars)
        guard crowded.isEmpty else { return (nil, crowded) }

        let model = LanesModel(
            doc: doc,
            axisKind: axisKind ?? .number,
            lanes: lanes,
            bars: bars,
            signals: signals,
            markers: resolvedMarkers,
            dependencies: resolvedDeps
        )
        return LanesLayout.build(model)
    }

    /// Bars named by a dependency end: `id` (every bar with that id) or `lane.id` (that lane's bars only).
    static func barSelection(_ token: String, bars: [LanesModel.Bar], lanes: [LanesModel.Lane]) -> [Int] {
        let parts = token.split(separator: ".", maxSplits: 1).map(String.init)
        if parts.count == 2 {
            return bars.indices.filter { bars[$0].id == parts[1] && lanes[bars[$0].laneIndex].id == parts[0] }
        }
        return bars.indices.filter { bars[$0].id == token }
    }

    /// `a -> b`, where each end is a bar id or `lane.id`.
    static func barEnds(_ s: String) -> (String, String)? {
        let ends = s.components(separatedBy: "->").map { $0.trimmingCharacters(in: .whitespaces) }
        guard ends.count == 2, ends.allSatisfy(isBarToken) else { return nil }
        return (ends[0], ends[1])
    }

    private static func isBarToken(_ token: String) -> Bool {
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        return (1...2).contains(parts.count) && parts.allSatisfy { FlowSyntax.isID(String($0)) }
    }

    private static func missingBarMessage(
        _ token: String, kinds: [String: LanesModel.ItemKind], bars: [LanesModel.Bar], lanes: [LanesModel.Lane]
    ) -> String {
        let parts = token.split(separator: ".", maxSplits: 1).map(String.init)
        if parts.count == 2 {
            let lane = parts[0], name = parts[1]
            guard lanes.contains(where: { $0.id == lane }) else {
                let guess = FlowSyntax.closest(lane, in: lanes.map(\.id))
                return "unknown lane `\(lane)` in `\(token)`" + FlowSyntax.didYouMean(guess)
            }
            let names = bars.filter { lanes[$0.laneIndex].id == lane }.map(\.id)
            let guess = FlowSyntax.closest(name, in: names)
            return "no bar `\(name)` on lane `\(lane)`" + FlowSyntax.didYouMean(guess)
        }
        if let kind = kinds[token], kind != .bar {
            return "`\(token)` is not a bar; dependencies connect bars"
        }
        let guess = FlowSyntax.closest(token, in: Array(Set(bars.map(\.id))).sorted())
        return "unknown bar `\(token)`" + FlowSyntax.didYouMean(guess)
    }

    /// Lets verbs name one bar with `lane.id`, or every bar with a plain id. Reports unknown names with guesses.
    static func resolveBarTarget(_ token: String, line: Int, doc: FlowItemDoc) -> (ids: [String], issues: [FlowIssue])? {
        if doc.itemIndex(token) != nil { return nil }
        let parts = token.split(separator: ".", maxSplits: 1).map(String.init)
        if parts.count == 2 {
            let lane = parts[0], name = parts[1]
            let laneKnown = doc.itemIndex(lane) != nil
            let names = doc.items.compactMap { item -> String? in
                item.id.hasPrefix(lane + ".") ? String(item.id.dropFirst(lane.count + 1)) : nil
            }
            let message = laneKnown
                ? "no bar `\(name)` on lane `\(lane)`" + FlowSyntax.didYouMean(FlowSyntax.closest(name, in: names))
                : "unknown lane `\(lane)` in `\(token)`" + FlowSyntax.didYouMean(FlowSyntax.closest(lane, in: doc.items.map(\.id)))
            return ([], [FlowIssue(line: line, message: message)])
        }
        let ids = doc.items.map(\.id).filter { $0.hasSuffix("." + token) }
        if !ids.isEmpty { return (ids, []) }
        let names = doc.items.map { $0.id.split(separator: ".").last.map(String.init) ?? $0.id }
        let guess = FlowSyntax.closest(token, in: names)
        return ([], [FlowIssue(line: line, message: "unknown item `\(token)`" + FlowSyntax.didYouMean(guess))])
    }

    /// One arrow per pair of bars. A repeated line is the same dependency, so it keeps the earliest step it appears in.
    static func uniqueDependencies(_ deps: [LanesModel.Dependency]) -> [LanesModel.Dependency] {
        var unique: [LanesModel.Dependency] = []
        var indexByPair: [[Int]: Int] = [:]
        for dep in deps {
            let key = [dep.fromBar, dep.toBar]
            if let i = indexByPair[key] {
                unique[i].enter = min(unique[i].enter, dep.enter)
            } else {
                indexByPair[key] = unique.count
                unique.append(dep)
            }
        }
        return unique
    }

    /// Reports the first arrow that would be the fourth into or out of one bar.
    static func arrowsOverLimit(_ deps: [LanesModel.Dependency], bars: [LanesModel.Bar]) -> [FlowIssue] {
        var outCount: [Int: Int] = [:]
        var inCount: [Int: Int] = [:]
        var issues: [FlowIssue] = []
        for dep in deps {
            outCount[dep.fromBar, default: 0] += 1
            inCount[dep.toBar, default: 0] += 1
            if outCount[dep.fromBar, default: 0] > LanesLimits.maxArrowsPerEnd {
                issues.append(FlowIssue(line: dep.line, message: "bar `\(bars[dep.fromBar].id)` can have at most \(LanesLimits.maxArrowsPerEnd) arrows out"))
            }
            if inCount[dep.toBar, default: 0] > LanesLimits.maxArrowsPerEnd {
                issues.append(FlowIssue(line: dep.line, message: "bar `\(bars[dep.toBar].id)` can have at most \(LanesLimits.maxArrowsPerEnd) arrows in"))
            }
        }
        return issues
    }

    /// Picks the pair `(a, b)` nearest in time from `a.end` to `b.start`.
    /// Prefers the smallest non-negative gap (`b.start >= a.end`); otherwise chooses the smallest absolute gap.
    static func pickNearestPair(from: [Int], to: [Int], bars: [LanesModel.Bar]) -> (Int, Int)? {
        var bestNonNeg: (pair: (Int, Int), gap: Double, end: Double, start: Double)?
        var bestAny: (pair: (Int, Int), dist: Double, end: Double, start: Double)?

        for aIdx in from {
            for bIdx in to where aIdx != bIdx {
                let a = bars[aIdx], b = bars[bIdx]
                let gap = b.start - a.end
                if gap >= 0 {
                    if let cur = bestNonNeg {
                        if gap < cur.gap || (gap == cur.gap && a.end < cur.end) || (gap == cur.gap && a.end == cur.end && b.start < cur.start) {
                            bestNonNeg = ((aIdx, bIdx), gap, a.end, b.start)
                        }
                    } else {
                        bestNonNeg = ((aIdx, bIdx), gap, a.end, b.start)
                    }
                }
                let dist = abs(gap)
                if let cur = bestAny {
                    if dist < cur.dist || (dist == cur.dist && a.end < cur.end) || (dist == cur.dist && a.end == cur.end && b.start < cur.start) {
                        bestAny = ((aIdx, bIdx), dist, a.end, b.start)
                    }
                } else {
                    bestAny = ((aIdx, bIdx), dist, a.end, b.start)
                }
            }
        }
        return bestNonNeg?.pair ?? bestAny?.pair
    }

    private static func checkAndSetAxis(_ kind: LanesAxisKind, line: Int, doc: inout FlowItemDoc, axisKind: inout LanesAxisKind?) -> Bool {
        if let existing = axisKind, existing != kind {
            let have = existing == .date ? "dates" : "numbers"
            let got = kind == .date ? "a date" : "a number"
            doc.fail(line, "this figure uses \(have); cannot mix with \(got) on the same axis")
            return false
        }
        axisKind = kind
        return true
    }

    private static func parseOnLine(
        _ rest: String,
        line: Int,
        step: Int,
        doc: inout FlowItemDoc,
        kinds: inout [String: LanesModel.ItemKind],
        laneIndexByID: inout [String: Int],
        lanes: inout [LanesModel.Lane],
        bars: inout [LanesModel.Bar],
        axisKind: inout LanesAxisKind?
    ) {
        guard let split = FlowSyntax.splitFirst(rest, on: ":") else {
            doc.fail(line, "write bars as `on lane: Task = 0..4, Other = 4..7`")
            return
        }
        let laneID = split.head
        guard FlowSyntax.isID(laneID) else {
            doc.fail(line, "expected a lane id after `on`, got `\(laneID)`")
            return
        }

        // Register any top-level lanes that were parsed before this `on` line.
        for (idx, item) in doc.items.enumerated() where kinds[item.id] == nil && !item.id.contains(".") {
            if lanes.count >= LanesLimits.maxLanes {
                doc.fail(item.line, "a `lanes` figure can have at most \(LanesLimits.maxLanes) lanes")
                continue
            }
            kinds[item.id] = .lane
            laneIndexByID[item.id] = lanes.count
            lanes.append(.init(id: item.id, itemIndex: idx, line: item.line))
        }

        guard let kind = kinds[laneID] else {
            let laneNames = doc.items.enumerated().compactMap { kinds[$1.id] == .lane ? $1.id : nil }
            let guess = FlowSyntax.closest(laneID, in: laneNames)
            doc.fail(line, "unknown lane `\(laneID)`" + FlowSyntax.didYouMean(guess) + ". Declare it first as `\(laneID): Label`")
            return
        }
        guard kind == .lane, let laneIndex = laneIndexByID[laneID] else {
            doc.fail(line, "`\(laneID)` is not a lane; declare a lane row first")
            return
        }

        let entries = FlowSyntax.parseList(split.tail)
        if entries.isEmpty {
            doc.fail(line, "write at least one bar after `on \(laneID):`, such as `Task = 0..4`")
            return
        }

        for entry in entries {
            parseBarEntry(entry, laneID: laneID, laneIndex: laneIndex, line: line, step: step, doc: &doc,
                          kinds: &kinds, bars: &bars, axisKind: &axisKind)
        }
    }

    private static func parseBarEntry(
        _ entry: String,
        laneID: String,
        laneIndex: Int,
        line: Int,
        step: Int,
        doc: inout FlowItemDoc,
        kinds: inout [String: LanesModel.ItemKind],
        bars: inout [LanesModel.Bar],
        axisKind: inout LanesAxisKind?
    ) {
        if bars.count >= LanesLimits.maxBars {
            doc.fail(line, "a `lanes` figure can have at most \(LanesLimits.maxBars) bars")
            return
        }
        guard let eq = FlowSyntax.splitFirst(entry, on: "=") else {
            doc.fail(line, "write each bar as `Task = 0..4` or `Task: Label = 0..4`, got `\(entry)`")
            return
        }

        let barID: String
        let explicitLabel: String?
        if let colon = FlowSyntax.splitFirst(eq.head, on: ":") {
            barID = colon.head
            let label = FlowSyntax.unquote(colon.tail)
            explicitLabel = label.isEmpty ? nil : label
        } else {
            barID = eq.head
            explicitLabel = nil
        }

        guard FlowSyntax.isID(barID) else {
            doc.fail(line, "expected a bar id before `=`, got `\(barID)`")
            return
        }

        guard let (start, end, rangeKind) = parseRange(eq.tail, line: line, doc: &doc) else { return }
        guard checkAndSetAxis(rangeKind, line: line, doc: &doc, axisKind: &axisKind) else { return }

        if start >= end {
            doc.fail(line, "bar `\(barID)` must end after it starts (a < b), got `\(eq.tail)`")
            return
        }

        if let existingKind = kinds[barID], existingKind != .bar {
            doc.fail(line, "`\(barID)` is already declared as a \(existingKind == .lane ? "lane" : "signal")")
            return
        }

        // Each bar's item is `lane.id`, so `cpu.P1` and `disk.P1` can change separately.
        let key = "\(laneID).\(barID)"
        let itemIndex: Int
        if let existing = doc.itemIndex(key) {
            itemIndex = existing
            if let explicitLabel {
                doc.recordUpdate(id: key, label: explicitLabel)
            }
        } else {
            let item = FlowItem(id: key, label: explicitLabel ?? barID, enter: step, line: line)
            guard let added = doc.addItem(item) else { return }
            itemIndex = added
            kinds[barID] = .bar
        }

        bars.append(.init(
            id: barID,
            itemIndex: itemIndex,
            laneIndex: laneIndex,
            customLabel: explicitLabel,
            start: start,
            end: end,
            enter: step,
            line: line
        ))
    }

    private static func parseSignalLine(
        _ rest: String,
        line: Int,
        step: Int,
        doc: inout FlowItemDoc,
        kinds: inout [String: LanesModel.ItemKind],
        signals: inout [LanesModel.Signal],
        axisKind: inout LanesAxisKind?
    ) {
        if signals.count >= LanesLimits.maxSignals {
            doc.fail(line, "a `lanes` figure can have at most \(LanesLimits.maxSignals) signals")
            return
        }
        guard let eq = FlowSyntax.splitFirst(rest, on: "=") else {
            doc.fail(line, "write a signal as `signal clk: Clock = 0, 1, 0, 1`")
            return
        }

        let sigID: String
        let label: String
        if let colon = FlowSyntax.splitFirst(eq.head, on: ":") {
            sigID = colon.head
            let text = FlowSyntax.unquote(colon.tail)
            label = text.isEmpty ? sigID : text
        } else {
            sigID = eq.head
            label = sigID
        }

        guard FlowSyntax.isID(sigID) else {
            doc.fail(line, "expected a signal id after `signal`, got `\(sigID)`")
            return
        }

        if axisKind == .date {
            doc.fail(line, "`signal` requires a numeric axis and cannot be used with dates")
            return
        }
        guard checkAndSetAxis(.number, line: line, doc: &doc, axisKind: &axisKind) else { return }

        let values = FlowSyntax.parseList(eq.tail, dropEmpty: false).map(FlowSyntax.unquote)
        if values.isEmpty || values.allSatisfy(\.isEmpty) {
            doc.fail(line, "signal `\(sigID)` needs at least one value after `=`, such as `0, 1, 0, 1`")
            return
        }
        if values.count > LanesLimits.maxSignalSamples {
            doc.fail(line, "signal `\(sigID)` can have at most \(LanesLimits.maxSignalSamples) values")
            return
        }
        for val in values {
            if val.isEmpty {
                doc.fail(line, "signal `\(sigID)` has an empty value in the list")
                return
            }
            if val.count > LanesLimits.maxBusLabelChars {
                doc.fail(line, "signal value `\(val)` is too long (at most \(LanesLimits.maxBusLabelChars) characters)")
                return
            }
        }

        let item = FlowItem(id: sigID, label: label, enter: step, line: line)
        guard let index = doc.addItem(item) else { return }
        kinds[sigID] = .signal
        signals.append(.init(id: sigID, itemIndex: index, values: values, enter: step, line: line))
    }

    private static func parseAtLine(
        _ rest: String,
        line: Int,
        step: Int,
        doc: inout FlowItemDoc,
        pending: inout [PendingMarker]
    ) {
        if pending.count >= LanesLimits.maxMarkers {
            doc.fail(line, "a `lanes` figure can have at most \(LanesLimits.maxMarkers) `at` markers")
            return
        }
        let rawValue: String
        let label: String
        if let colon = FlowSyntax.splitFirst(rest, on: ":") {
            rawValue = colon.head
            label = FlowSyntax.unquote(colon.tail)
        } else {
            rawValue = rest.trimmingCharacters(in: .whitespaces)
            label = ""
        }
        guard !rawValue.isEmpty else {
            doc.fail(line, "write a marker as `at 5: Deadline` or `at 2026-01-15: Release`")
            return
        }
        pending.append(.init(rawValue: rawValue, label: label, enter: step, line: line))
    }

    private static func parseDependencyLine(
        _ s: String,
        line: Int,
        step: Int,
        doc: inout FlowItemDoc,
        pending: inout [PendingDependency]
    ) {
        if pending.count >= LanesLimits.maxDependencies {
            doc.fail(line, "a `lanes` figure can have at most \(LanesLimits.maxDependencies) dependencies")
            return
        }
        guard let (from, to) = barEnds(s) else {
            doc.fail(line, "write dependencies as `from -> to`, with bar ids or `lane.id`")
            return
        }
        pending.append(.init(fromID: from, toID: to, enter: step, line: line))
    }

    private static func parseRange(_ raw: String, line: Int, doc: inout FlowItemDoc) -> (Double, Double, LanesAxisKind)? {
        let t = raw.trimmingCharacters(in: .whitespaces)
        guard let split = t.range(of: "..") else {
            doc.fail(line, "expected a range written `a..b`, got `\(t)`")
            return nil
        }
        let left = String(t[..<split.lowerBound]).trimmingCharacters(in: .whitespaces)
        let right = String(t[split.upperBound...]).trimmingCharacters(in: .whitespaces)
        guard !right.contains("..") else {
            doc.fail(line, "expected a range written `a..b`, got `\(t)`")
            return nil
        }

        if let d1 = LanesDate.parse(left) {
            guard let d2 = LanesDate.parse(right) else {
                if LanesDate.looksLikeDate(right) {
                    doc.fail(line, "invalid date `\(right)`; use a real ISO date `YYYY-MM-DD`")
                } else {
                    doc.fail(line, "cannot mix a date and a number in range `\(t)`")
                }
                return nil
            }
            return (Double(d1.days), Double(d2.days), .date)
        }
        if LanesDate.looksLikeDate(left) {
            doc.fail(line, "invalid date `\(left)`; use a real ISO date `YYYY-MM-DD`")
            return nil
        }
        if LanesDate.parse(right) != nil || LanesDate.looksLikeDate(right) {
            doc.fail(line, "cannot mix a number and a date in range `\(t)`")
            return nil
        }

        let parsed = FlowSyntax.parseRange(t)
        if let err = parsed.error {
            doc.fail(line, err)
            return nil
        }
        guard let range = parsed.range else { return nil }
        return (range.low, range.high, .number)
    }

    private static func parseAxisPoint(
        _ raw: String,
        line: Int,
        doc: inout FlowItemDoc,
        axisKind: inout LanesAxisKind?
    ) -> Double? {
        if let d = LanesDate.parse(raw) {
            guard checkAndSetAxis(.date, line: line, doc: &doc, axisKind: &axisKind) else { return nil }
            return Double(d.days)
        }
        if LanesDate.looksLikeDate(raw) {
            doc.fail(line, "invalid date `\(raw)`; use a real ISO date `YYYY-MM-DD`")
            return nil
        }
        switch FlowSyntax.parseNumber(raw) {
        case .value(let v):
            if let expected = axisKind, expected == .date {
                doc.fail(line, "this figure uses dates; cannot use number `\(raw)` for `at`")
                return nil
            }
            guard checkAndSetAxis(.number, line: line, doc: &doc, axisKind: &axisKind) else { return nil }
            return v
        case .invalid(let msg):
            doc.fail(line, msg)
            return nil
        }
    }
}
