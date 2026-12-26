import Foundation

/// Lays out a `LanesGitModel` into a `FlowScene`.
/// Every commit gets its own column in source order; every branch gets its own row.
/// Fork and merge curves use dedicated horizontal offsets so no two lines share a stretch.
enum LanesGitLayout {
    private static let margin = 16.0
    private static let labelGap = 16.0
    private static let dotRadius = 5.0
    private static let rowSpacing = 54.0
    private static let baseColStep = 48.0
    private static let minColStep = 34.0
    private static let maxColStep = 56.0
    private static let commitLabelOffset = 15.0
    private static let curveInset = 0.28

    struct Connection {
        var from: Int
        var to: Int
        var branchIndex: Int
        var isMerge: Bool
        var points: [FlowPoint]
        var path: String
    }

    /// The scene, or nil with an issue when some fork or merge cannot be drawn clear. Columns move apart before giving up.
    static func build(_ model: LanesGitModel) -> (scene: FlowScene?, issues: [FlowIssue]) {
        let states = model.doc.states()
        let leftWidth = computeLeftColumnWidth(model)
        var colStep = computeColumnStep(model)
        let startX = margin + leftWidth + 14
        let startY = margin + 24

        let branchY: [Double] = model.branches.indices.map { startY + Double($0) * rowSpacing }
        var commitPos: [FlowPoint] = []
        var routed: [Connection]?
        for _ in 0..<24 {
            commitPos = model.commits.map { c in
                FlowPoint(x: startX + Double(c.column) * colStep, y: branchY[c.branchIndex])
            }
            routed = routeConnections(model, commitPos: commitPos, colStep: colStep)
            if routed != nil { break }
            colStep += 12
        }
        guard let connections = routed else {
            let line = model.commits.last?.line ?? 1
            return (nil, [FlowIssue(line: line, message: "this history cannot be drawn with its forks and merges kept clear of other commits; use fewer branches or merges")])
        }
        let labelPlacements = placeCommitLabels(model, commitPos: commitPos, connections: connections, branchY: branchY)

        var maxX = startX + Double(max(0, model.commits.count - 1)) * colStep + 18
        var minY = startY - 22
        var maxY = (branchY.last ?? startY) + 24

        for lp in labelPlacements {
            let box = LanesGeo.textBox(x: lp.x, y: lp.y, width: lp.width, size: 12, anchor: "middle")
            maxX = max(maxX, box.x1)
            minY = min(minY, box.y0)
            maxY = max(maxY, box.y1)
        }
        for conn in connections {
            for pt in conn.points {
                maxX = max(maxX, pt.x)
                minY = min(minY, pt.y)
                maxY = max(maxY, pt.y)
            }
        }

        let bx = 0.0
        let by = min(0, (minY - margin).rounded(.down))
        let bw = (maxX + margin).rounded(.up)
        let bh = ((maxY + margin) - by).rounded(.up)

        var marks: [FlowScene.Mark] = []
        var stepMarks: [[FlowScene.MarkState]] = Array(repeating: [], count: states.count)

        appendBranchLabels(model, branchY: branchY, leftEdge: margin + leftWidth - labelGap, states: states, marks: &marks, stepMarks: &stepMarks)
        appendConnections(model, connections: connections, states: states, marks: &marks, stepMarks: &stepMarks)
        appendCommits(model, commitPos: commitPos, labels: labelPlacements, states: states, marks: &marks, stepMarks: &stepMarks)

        let steps = states.indices.map { i in
            FlowScene.Step(
                title: i < model.doc.steps.count ? model.doc.steps[i].title : "",
                caption: i < model.doc.steps.count ? model.doc.steps[i].caption : "",
                marks: stepMarks[i]
            )
        }
        let titleWidth = model.doc.steps.map { FlowText.width($0.title, size: 12, medium: true) }.max() ?? 0
        return (FlowScene(
            x: bx, y: by, w: bw, h: bh,
            stepped: !model.doc.steps.isEmpty,
            titleWidth: titleWidth,
            marks: marks,
            steps: steps
        ), [])
    }

    // MARK: Sizing

    private static func computeLeftColumnWidth(_ model: LanesGitModel) -> Double {
        var widest = 0.0
        for branch in model.branches {
            let item = model.doc.items[branch.itemIndex]
            for label in item.labels { widest = max(widest, FlowText.width(label, size: 14, medium: true)) }
            for tag in item.tags where !tag.isEmpty { widest = max(widest, FlowText.width(tag, size: 12, medium: false)) }
        }
        return widest + labelGap
    }

    private static func computeColumnStep(_ model: LanesGitModel) -> Double {
        var widestCommit = 0.0
        for commit in model.commits {
            let item = model.doc.items[commit.itemIndex]
            for label in item.labels { widestCommit = max(widestCommit, FlowText.width(label, size: 12, medium: false)) }
        }
        // Keep short commit labels comfortably spaced while shrinking modestly for very long histories.
        if model.commits.count >= 16 {
            return max(minColStep, min(40.0, widestCommit + 12))
        }
        return max(baseColStep, min(maxColStep, widestCommit + 14))
    }

    // MARK: Commit Labels

    private struct LabelPlacement {
        var x: Double
        var y: Double
        var width: Double
    }

    private static func placeCommitLabels(
        _ model: LanesGitModel,
        commitPos: [FlowPoint],
        connections: [Connection],
        branchY: [Double]
    ) -> [LabelPlacement] {
        var placed: [LabelPlacement] = []
        var occupied: [LanesGeo.Box] = []
        var allSegments: [(FlowPoint, FlowPoint)] = []
        for conn in connections {
            for (a, b) in zip(conn.points, conn.points.dropFirst()) {
                allSegments.append((a, b))
            }
        }

        // Check if a commit has outgoing forks or incoming merges from below vs above.
        var hasBelow = Array(repeating: false, count: model.commits.count)
        var hasAbove = Array(repeating: false, count: model.commits.count)
        for conn in connections where conn.points.count >= 3 {
            let srcY = commitPos[conn.from].y
            let dstY = commitPos[conn.to].y
            if dstY > srcY { hasBelow[conn.from] = true; hasAbove[conn.to] = true }
            else if dstY < srcY { hasAbove[conn.from] = true; hasBelow[conn.to] = true }
        }

        let lastRow = model.branches.count - 1
        for (i, c) in model.commits.enumerated() {
            let pos = commitPos[i]
            let item = model.doc.items[c.itemIndex]
            var w = item.labels.map { FlowText.width($0, size: 12, medium: false) }.max() ?? 10
            for tag in item.tags where !tag.isEmpty {
                for lbl in item.labels {
                    w = max(w, FlowText.width("\(lbl) · \(tag)", size: 12, medium: false))
                }
            }

            let preferAbove: Bool
            if hasBelow[i] && !hasAbove[i] { preferAbove = true }
            else if hasAbove[i] && !hasBelow[i] { preferAbove = false }
            else if c.branchIndex == 0 { preferAbove = true }
            else if c.branchIndex == lastRow { preferAbove = false }
            else { preferAbove = c.column % 2 == 0 }

            let candidates: [(Double, Double)] = preferAbove
                ? [(pos.x, pos.y - commitLabelOffset), (pos.x, pos.y + commitLabelOffset),
                   (pos.x, pos.y - commitLabelOffset - 13), (pos.x, pos.y + commitLabelOffset + 13)]
                : [(pos.x, pos.y + commitLabelOffset), (pos.x, pos.y - commitLabelOffset),
                   (pos.x, pos.y + commitLabelOffset + 13), (pos.x, pos.y - commitLabelOffset - 13)]

            var chosen = candidates[0]
            var bestHits = Int.max
            for cand in candidates {
                let box = LanesGeo.textBox(x: cand.0, y: cand.1, width: w, size: 12, anchor: "middle")
                var hits = 0
                for other in occupied where box.intersects(other, pad: 2) { hits += 10 }
                for (a, b) in allSegments where box.intersectsSegment(a, b) { hits += 5 }
                if hits < bestHits {
                    bestHits = hits
                    chosen = cand
                    if hits == 0 { break }
                }
            }
            // Small horizontal nudge if vertical curves still clip the box.
            if bestHits >= 5 {
                for dx in [12.0, -12.0, 20.0, -20.0] {
                    let cand = (chosen.0 + dx, chosen.1)
                    let box = LanesGeo.textBox(x: cand.0, y: cand.1, width: w, size: 12, anchor: "middle")
                    let textHit = occupied.contains { box.intersects($0, pad: 2) }
                    let segHit = allSegments.contains { box.intersectsSegment($0.0, $0.1) }
                    if !textHit && !segHit { chosen = cand; break }
                }
            }

            let box = LanesGeo.textBox(x: chosen.0, y: chosen.1, width: w, size: 12, anchor: "middle")
            occupied.append(box)
            placed.append(LabelPlacement(x: chosen.0, y: chosen.1, width: w))
        }
        return placed
    }

    // MARK: Mark Emission

    private static func resolvedCommitState(
        commit: LanesGitModel.Commit,
        branch: LanesGitModel.Branch,
        state: FlowItemState
    ) -> (on: Bool, dim: Bool, tone: String?, label: String, active: Bool) {
        let cs = state.items[commit.itemIndex]
        let bs = state.items[branch.itemIndex]
        let on = cs.visible && bs.visible
        let dim = cs.dim && bs.dim
        let tone = (cs.tone ?? bs.tone)?.rawValue
        let active = cs.active || bs.active
        return (on, dim, tone, cs.label, active)
    }

    private static func appendBranchLabels(
        _ model: LanesGitModel, branchY: [Double], leftEdge: Double, states: [FlowItemState],
        marks: inout [FlowScene.Mark], stepMarks: inout [[FlowScene.MarkState]]
    ) {
        for (i, branch) in model.branches.enumerated() {
            let y = branchY[i]
            let hasTag = states.contains { !$0.items[branch.itemIndex].tag.isEmpty }
            marks.append(FlowScene.Mark(role: .title, layer: .front, x: leftEdge, y: y, anchor: "end"))
            for stepIdx in states.indices {
                let bs = states[stepIdx].items[branch.itemIndex]
                let on = branch.enter <= stepIdx && bs.visible
                let ly = bs.tag.isEmpty ? y : y - 6
                stepMarks[stepIdx].append(FlowScene.MarkState(
                    on: on, dim: bs.dim, d: "", text: bs.label, x: leftEdge, y: ly, tone: bs.tone?.rawValue, active: bs.active
                ))
            }
            if hasTag {
                marks.append(FlowScene.Mark(role: .note, layer: .front, x: leftEdge, y: y + 9, anchor: "end"))
                for stepIdx in states.indices {
                    let bs = states[stepIdx].items[branch.itemIndex]
                    let on = branch.enter <= stepIdx && bs.visible && !bs.tag.isEmpty
                    stepMarks[stepIdx].append(FlowScene.MarkState(
                        on: on, dim: bs.dim, d: "", text: bs.tag, x: leftEdge, y: y + 9, tone: bs.tone?.rawValue, active: bs.active
                    ))
                }
            }
        }
    }

    private static func appendConnections(
        _ model: LanesGitModel, connections: [Connection], states: [FlowItemState],
        marks: inout [FlowScene.Mark], stepMarks: inout [[FlowScene.MarkState]]
    ) {
        for conn in connections {
            let fromCommit = model.commits[conn.from]
            let toCommit = model.commits[conn.to]
            let ownerBranch = model.branches[conn.branchIndex]
            marks.append(FlowScene.Mark(role: .line, layer: .back))
            for stepIdx in states.indices {
                let sSt = resolvedCommitState(commit: fromCommit, branch: model.branches[fromCommit.branchIndex], state: states[stepIdx])
                let dSt = resolvedCommitState(commit: toCommit, branch: model.branches[toCommit.branchIndex], state: states[stepIdx])
                let bSt = states[stepIdx].items[ownerBranch.itemIndex]
                let on = fromCommit.enter <= stepIdx && toCommit.enter <= stepIdx && sSt.on && dSt.on
                let dim = bSt.dim && sSt.dim && dSt.dim
                let tone = bSt.tone?.rawValue ?? (conn.isMerge ? sSt.tone : nil)
                let active = bSt.active || dSt.active
                stepMarks[stepIdx].append(FlowScene.MarkState(on: on, dim: dim, d: conn.path, tone: tone, active: active))
            }
        }
    }

    private static func appendCommits(
        _ model: LanesGitModel, commitPos: [FlowPoint], labels: [LabelPlacement], states: [FlowItemState],
        marks: inout [FlowScene.Mark], stepMarks: inout [[FlowScene.MarkState]]
    ) {
        for (i, commit) in model.commits.enumerated() {
            let pos = commitPos[i]
            let r = commit.isMerge ? dotRadius + 0.5 : dotRadius
            let circleD = LanesGeo.roundedRectPath(x: pos.x - r, y: pos.y - r, w: r * 2, h: r * 2, r: r)
            let branch = model.branches[commit.branchIndex]

            marks.append(FlowScene.Mark(role: .dot, layer: .front))
            for stepIdx in states.indices {
                let st = resolvedCommitState(commit: commit, branch: branch, state: states[stepIdx])
                let on = commit.enter <= stepIdx && st.on
                stepMarks[stepIdx].append(FlowScene.MarkState(on: on, dim: st.dim, d: circleD, tone: st.tone, active: st.active))
            }

            let lp = labels[i]
            marks.append(FlowScene.Mark(role: .value, layer: .front, x: lp.x, y: lp.y, anchor: "middle"))
            for stepIdx in states.indices {
                let st = resolvedCommitState(commit: commit, branch: branch, state: states[stepIdx])
                let on = commit.enter <= stepIdx && st.on
                let text = states[stepIdx].items[commit.itemIndex].tag.isEmpty
                    ? st.label
                    : "\(st.label) · \(states[stepIdx].items[commit.itemIndex].tag)"
                stepMarks[stepIdx].append(FlowScene.MarkState(
                    on: on, dim: st.dim, d: "", text: text, x: lp.x, y: lp.y, tone: st.tone, active: st.active
                ))
            }
        }
    }
}
