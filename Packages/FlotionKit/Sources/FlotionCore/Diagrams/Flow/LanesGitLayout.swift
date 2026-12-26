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

    private struct Connection {
        var from: Int
        var to: Int
        var branchIndex: Int
        var isMerge: Bool
        var points: [FlowPoint]
        var path: String
    }

    static func build(_ model: LanesGitModel) -> FlowScene {
        let states = model.doc.states()
        let leftWidth = computeLeftColumnWidth(model)
        let colStep = computeColumnStep(model)
        let startX = margin + leftWidth + 14
        let startY = margin + 24

        let branchY: [Double] = model.branches.indices.map { startY + Double($0) * rowSpacing }
        let commitPos: [FlowPoint] = model.commits.map { c in
            FlowPoint(x: startX + Double(c.column) * colStep, y: branchY[c.branchIndex])
        }

        let connections = buildConnections(model, commitPos: commitPos, branchY: branchY, colStep: colStep)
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
        return FlowScene(
            x: bx, y: by, w: bw, h: bh,
            stepped: !model.doc.steps.isEmpty,
            titleWidth: titleWidth,
            marks: marks,
            steps: steps
        )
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

    // MARK: Connections (no shared stretches)

    private static func buildConnections(
        _ model: LanesGitModel,
        commitPos: [FlowPoint],
        branchY: [Double],
        colStep: Double
    ) -> [Connection] {
        var out: [Connection] = []
        // Group forks out of each parent commit and merges into each merge commit so each gets a distinct x-track.
        var forkCountFrom: [Int: Int] = [:]
        var forkOrder: [Int: Int] = [:]
        for (i, c) in model.commits.enumerated() {
            guard let p = c.parent else { continue }
            if model.commits[p].branchIndex != c.branchIndex {
                let order = forkCountFrom[p, default: 0]
                forkOrder[i] = order
                forkCountFrom[p] = order + 1
            }
        }

        // Track vertical drops used in each column gap so two curves never share a vertical stretch.
        var usedDrops: [(x: Double, y0: Double, y1: Double)] = []
        func uniqueDropX(between x1: Double, and x2: Double, y0: Double, y1: Double, preferredFraction: Double) -> Double {
            let loY = min(y0, y1), hiY = max(y0, y1)
            let span = max(8.0, x2 - x1)
            let preferred = x1 + span * preferredFraction
            for k in 0..<24 {
                let sign: Double = k % 2 == 0 ? 1 : -1
                let shift = Double((k + 1) / 2) * 7.0
                let cand = min(x2 - 4, max(x1 + 4, preferred + sign * shift))
                let collides = usedDrops.contains { abs($0.x - cand) < 4.5 && max(loY, $0.y0) < min(hiY, $0.y1) - 0.5 }
                if !collides {
                    usedDrops.append((cand, loY, hiY))
                    return cand
                }
            }
            usedDrops.append((preferred, loY, hiY))
            return preferred
        }

        for (i, c) in model.commits.enumerated() {
            let dst = commitPos[i]

            if let p = c.parent {
                let src = commitPos[p]
                if model.commits[p].branchIndex == c.branchIndex {
                    // Same-branch straight horizontal line.
                    let path = "M\(FlowScene.n(src.x)),\(FlowScene.n(src.y))H\(FlowScene.n(dst.x))"
                    out.append(Connection(from: p, to: i, branchIndex: c.branchIndex, isMerge: false,
                                          points: [src, dst], path: path))
                } else {
                    // Fork curve: leaves parent directly downward/upward at a unique drop x, never sharing `parent`'s horizontal line.
                    let totalForks = max(1, forkCountFrom[p] ?? 1)
                    let idx = forkOrder[i] ?? 0
                    let frac = totalForks == 1 ? curveInset : (0.2 + 0.5 * Double(idx) / Double(totalForks - 1))
                    let dropX = uniqueDropX(between: src.x, and: dst.x, y0: src.y, y1: dst.y, preferredFraction: frac)
                    let pts = [src, FlowPoint(x: dropX, y: src.y), FlowPoint(x: dropX, y: dst.y), dst]
                    let path = smoothBranchPath(src: src, dst: dst, dropX: dropX, colStep: colStep, isFork: true)
                    out.append(Connection(from: p, to: i, branchIndex: c.branchIndex, isMerge: false,
                                          points: pts, path: path))
                }
            }

            if let m = c.mergeFrom, let mergeBranch = c.mergeBranchIndex {
                let src = commitPos[m]
                let riseX = uniqueDropX(between: src.x, and: dst.x, y0: src.y, y1: dst.y, preferredFraction: 1.0 - curveInset)
                let pts = [src, FlowPoint(x: riseX, y: src.y), FlowPoint(x: riseX, y: dst.y), dst]
                let path = smoothBranchPath(src: src, dst: dst, dropX: riseX, colStep: colStep, isFork: false)
                out.append(Connection(from: m, to: i, branchIndex: mergeBranch, isMerge: true,
                                      points: pts, path: path))
            }
        }
        return out
    }

    /// Draws a calm rounded S-curve for forks and merges:
    /// runs flat on the child branch row, turns cleanly on its own `dropX` track,
    /// and enters/leaves the parent/merge commit diagonally so no stretch overlaps the main horizontal line.
    private static func smoothBranchPath(src: FlowPoint, dst: FlowPoint, dropX: Double, colStep: Double, isFork: Bool) -> String {
        let dirY: Double = dst.y >= src.y ? 1 : -1
        let turnR = min(10.0, abs(dst.y - src.y) / 2, max(4.0, (dst.x - src.x) * 0.25))
        if isFork {
            // Diagonal/cubic from parent directly into the vertical turn at dropX, then flat along child row to dst.
            let bendEndY = dst.y - dirY * turnR
            let pts = "M\(FlowScene.n(src.x)),\(FlowScene.n(src.y))"
                + "Q\(FlowScene.n(dropX)),\(FlowScene.n(src.y + dirY * min(6, abs(dst.y - src.y) * 0.2))) \(FlowScene.n(dropX)),\(FlowScene.n(src.y + dirY * min(turnR + 8, abs(dst.y - src.y) * 0.55)))"
            if abs(bendEndY - src.y) > turnR + 8 {
                return pts + "V\(FlowScene.n(bendEndY))"
                    + "Q\(FlowScene.n(dropX)),\(FlowScene.n(dst.y)) \(FlowScene.n(min(dst.x, dropX + turnR))),\(FlowScene.n(dst.y))"
                    + "H\(FlowScene.n(dst.x))"
            }
            return "M\(FlowScene.n(src.x)),\(FlowScene.n(src.y))"
                + "L\(FlowScene.n(dropX)),\(FlowScene.n(bendEndY))"
                + "Q\(FlowScene.n(dropX)),\(FlowScene.n(dst.y)) \(FlowScene.n(min(dst.x, dropX + turnR))),\(FlowScene.n(dst.y))"
                + "H\(FlowScene.n(dst.x))"
        } else {
            // Flat along child branch row, rounds up at riseX, then smoothly curves into the merge commit.
            let flatEndX = max(src.x, dropX - turnR)
            let bendStartY = src.y + dirY * turnR
            let topCtrlY = dst.y - dirY * min(6.0, abs(dst.y - src.y) * 0.2)
            let topStartY = dst.y - dirY * min(turnR + 10.0, abs(dst.y - src.y) * 0.55)
            if abs(dst.y - src.y) > turnR * 2 + 8 {
                return "M\(FlowScene.n(src.x)),\(FlowScene.n(src.y))"
                    + "H\(FlowScene.n(flatEndX))"
                    + "Q\(FlowScene.n(dropX)),\(FlowScene.n(src.y)) \(FlowScene.n(dropX)),\(FlowScene.n(bendStartY))"
                    + "V\(FlowScene.n(topStartY))"
                    + "Q\(FlowScene.n(dropX)),\(FlowScene.n(topCtrlY)) \(FlowScene.n(dst.x)),\(FlowScene.n(dst.y))"
            }
            return "M\(FlowScene.n(src.x)),\(FlowScene.n(src.y))"
                + "H\(FlowScene.n(flatEndX))"
                + "Q\(FlowScene.n(dropX)),\(FlowScene.n(src.y)) \(FlowScene.n(dropX)),\(FlowScene.n(bendStartY))"
                + "Q\(FlowScene.n(dropX)),\(FlowScene.n(topCtrlY)) \(FlowScene.n(dst.x)),\(FlowScene.n(dst.y))"
        }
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
