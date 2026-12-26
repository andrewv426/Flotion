import Foundation

/// A Git branch and commit history graph: left to right is source order, rows are branches.
public let lanesGitForm = FlowForm(
    name: "lanes git",
    use: "Git commit history with branches and merges",
    example: "lanes git; on main: a, b; branch feature from b: c, d; on main: merge feature, e",
    guide: """
        lanes git
        on branch: a, b             append commits to a branch (creates the branch on first use)
        branch name from id: c, d   start a new branch from an existing commit id
        on main: merge branch       add a merge commit (auto id: merge-<branch>, label: merge)
        on main: merge branch as m  add a merge commit with explicit id and label `m`
        mark target: accent|good|warn|bad|muted|none   (target = commit id or branch name)
        focus target, ...           dim everything else for this step
        tag target: status          short note beside a branch name or commit
        step "Title": caption       steps can add commits/branches; set id: Label, hide, show

        Merge commit naming: `merge feature` gets id `merge-feature` (then `-2`, `-3`, ...
        if merged again) so you can mark it or branch from it, or write `merge feature as m1`.

        Example:
        lanes git
        on main: a, b
        branch feature from b: c, d
        on main: merge feature, e
        mark feature: accent
        mark merge-feature: good
        """,
    scene: { body in
        LanesGitParser.build(body)
    },
    summary: { scene in
        [
            "branches": scene.marks.filter { $0.role == .title && $0.anchor == "end" }.count,
            "commits": scene.marks.filter { $0.role == .dot }.count,
        ]
    }
)

struct LanesGitModel: Sendable {
    struct Branch: Sendable {
        var id: String
        var itemIndex: Int
        var parentCommit: Int?
        var enter: Int
        var line: Int
    }

    struct Commit: Sendable {
        var id: String
        var itemIndex: Int
        var branchIndex: Int
        var column: Int
        /// Previous commit on the same branch (or the fork parent for a branch's first commit).
        var parent: Int?
        /// Merged branch tip commit for merge commits.
        var mergeFrom: Int?
        var mergeBranchIndex: Int?
        var isMerge: Bool
        var enter: Int
        var line: Int
    }

    var doc: FlowItemDoc
    var branches: [Branch]
    var commits: [Commit]
}

enum LanesGitLimits {
    static let maxBranches = 12
    static let maxCommits = 60
}

enum LanesGitParser {
    static func build(_ body: FlowBody) -> (scene: FlowScene?, issues: [FlowIssue]) {
        var headerIssues: [FlowIssue] = []
        if !body.args.isEmpty {
            headerIssues.append(FlowIssue(line: body.headerLine, message: "`lanes git` takes no extra words after the header, got `\(body.args)`"))
        }

        var branches: [LanesGitModel.Branch] = []
        var commits: [LanesGitModel.Commit] = []
        var branchIndexByID: [String: Int] = [:]
        var commitIndexByID: [String: Int] = [:]
        var lastCommitOnBranch: [Int: Int] = [:]
        var usedIDs = Set<String>()

        func ensureBranch(_ id: String, parentCommit: Int?, line: Int, step: Int, doc: inout FlowItemDoc) -> Int? {
            if let existing = branchIndexByID[id] { return existing }
            if branches.count >= LanesGitLimits.maxBranches {
                doc.fail(line, "a `lanes git` figure can have at most \(LanesGitLimits.maxBranches) branches")
                return nil
            }
            if commitIndexByID[id] != nil {
                doc.fail(line, "`\(id)` is already used as a commit id")
                return nil
            }
            let item = FlowItem(id: id, label: id, enter: step, line: line)
            guard let itemIdx = doc.addItem(item) else { return nil }
            let idx = branches.count
            branchIndexByID[id] = idx
            usedIDs.insert(id)
            branches.append(.init(id: id, itemIndex: itemIdx, parentCommit: parentCommit, enter: step, line: line))
            if let parentCommit {
                lastCommitOnBranch[idx] = nil
                _ = parentCommit
            }
            return idx
        }

        func appendCommit(id: String, label: String, branchIdx: Int, mergeFrom: Int?, mergeBranchIdx: Int?,
                          isMerge: Bool, line: Int, step: Int, doc: inout FlowItemDoc) -> Bool {
            if commits.count >= LanesGitLimits.maxCommits {
                doc.fail(line, "a `lanes git` figure can have at most \(LanesGitLimits.maxCommits) commits")
                return false
            }
            if branchIndexByID[id] != nil {
                doc.fail(line, "`\(id)` is already used as a branch name")
                return false
            }
            let branchID = branches[branchIdx].id
            let item = FlowItem(id: id, label: label, group: branchID, enter: step, line: line)
            guard let itemIdx = doc.addItem(item) else { return false }
            let parent = lastCommitOnBranch[branchIdx] ?? branches[branchIdx].parentCommit
            let idx = commits.count
            commits.append(.init(
                id: id, itemIndex: itemIdx, branchIndex: branchIdx, column: idx,
                parent: parent, mergeFrom: mergeFrom, mergeBranchIndex: mergeBranchIdx,
                isMerge: isMerge, enter: step, line: line
            ))
            commitIndexByID[id] = idx
            usedIDs.insert(id)
            lastCommitOnBranch[branchIdx] = idx
            return true
        }

        func makeMergeID(for branchID: String) -> String {
            let base = "merge-\(branchID)"
            if !usedIDs.contains(base) { return base }
            var suffix = 2
            while usedIDs.contains("\(base)-\(suffix)") { suffix += 1 }
            return "\(base)-\(suffix)"
        }

        func parseEntries(_ raw: String, branchIdx: Int, line: Int, step: Int, doc: inout FlowItemDoc) {
            let entries = FlowSyntax.parseList(raw)
            if entries.isEmpty {
                doc.fail(line, "list at least one commit or `merge <branch>`")
                return
            }
            for entry in entries {
                let words = entry.split(whereSeparator: \.isWhitespace).map(String.init)
                guard let first = words.first else { continue }
                if first == "merge" {
                    if words.count != 2 && !(words.count == 4 && words[2] == "as") {
                        doc.fail(line, "write a merge as `merge branch` or `merge branch as id`, got `\(entry)`")
                        continue
                    }
                    let sourceBranchID = words[1]
                    if sourceBranchID == branches[branchIdx].id {
                        doc.fail(line, "branch `\(sourceBranchID)` cannot merge into itself")
                        continue
                    }
                    guard let srcBranchIdx = branchIndexByID[sourceBranchID] else {
                        let guess = FlowSyntax.closest(sourceBranchID, in: branches.map(\.id))
                        doc.fail(line, "unknown branch `\(sourceBranchID)`" + FlowSyntax.didYouMean(guess))
                        continue
                    }
                    guard let tip = lastCommitOnBranch[srcBranchIdx] else {
                        doc.fail(line, "branch `\(sourceBranchID)` has no commits to merge yet")
                        continue
                    }
                    let mergeID: String
                    let mergeLabel: String
                    if words.count == 4 {
                        let explicit = words[3]
                        guard FlowSyntax.isID(explicit) else {
                            doc.fail(line, "expected a commit id after `as`, got `\(explicit)`")
                            continue
                        }
                        mergeID = explicit
                        mergeLabel = explicit
                    } else {
                        mergeID = makeMergeID(for: sourceBranchID)
                        mergeLabel = "merge"
                    }
                    _ = appendCommit(id: mergeID, label: mergeLabel, branchIdx: branchIdx,
                                     mergeFrom: tip, mergeBranchIdx: srcBranchIdx, isMerge: true, line: line, step: step, doc: &doc)
                } else {
                    guard FlowSyntax.isID(entry) else {
                        doc.fail(line, "expected a commit id or `merge <branch>`, got `\(entry)`")
                        continue
                    }
                    _ = appendCommit(id: entry, label: entry, branchIdx: branchIdx,
                                     mergeFrom: nil, mergeBranchIdx: nil, isMerge: false, line: line, step: step, doc: &doc)
                }
            }
        }

        let doc = FlowItems.parse(
            body,
            maxItems: LanesGitLimits.maxBranches + LanesGitLimits.maxCommits,
            allowNumbers: false,
            allowGroups: false,
            handlesUnit: false,
            extraKeywords: ["on", "branch"],
            itemHint: "Add commits with `on main: a, b`, or fork with `branch feature from b: c`",
            readLine: { line, step, doc in
                let s = line.text
                let word = FlowSyntax.leadingWord(s)
                let rest = word.isEmpty ? s : s.dropFirst(word.count).trimmingCharacters(in: .whitespaces)

                if word == "on", !rest.hasPrefix(":"), !rest.hasPrefix("=") {
                    guard let split = FlowSyntax.splitFirst(rest, on: ":") else {
                        doc.fail(line.number, "write commits as `on main: a, b`")
                        return true
                    }
                    let branchID = split.head
                    guard FlowSyntax.isID(branchID) else {
                        doc.fail(line.number, "expected a branch name after `on`, got `\(branchID)`")
                        return true
                    }
                    guard let branchIdx = ensureBranch(branchID, parentCommit: nil, line: line.number, step: step, doc: &doc) else {
                        return true
                    }
                    parseEntries(split.tail, branchIdx: branchIdx, line: line.number, step: step, doc: &doc)
                    return true
                }

                if word == "branch", !rest.hasPrefix(":"), !rest.hasPrefix("=") {
                    guard let split = FlowSyntax.splitFirst(rest, on: ":") else {
                        doc.fail(line.number, "write a branch as `branch feature from b: c, d`")
                        return true
                    }
                    let headerWords = split.head.split(whereSeparator: \.isWhitespace).map(String.init)
                    guard headerWords.count == 3, headerWords[1] == "from" else {
                        doc.fail(line.number, "write a branch as `branch feature from b: c, d`")
                        return true
                    }
                    let newName = headerWords[0]
                    let parentID = headerWords[2]
                    guard FlowSyntax.isID(newName) else {
                        doc.fail(line.number, "expected a branch name after `branch`, got `\(newName)`")
                        return true
                    }
                    if branchIndexByID[newName] != nil {
                        doc.fail(line.number, "branch `\(newName)` is already declared")
                        return true
                    }
                    guard let parentIdx = commitIndexByID[parentID] else {
                        let guess = FlowSyntax.closest(parentID, in: commits.map(\.id))
                        doc.fail(line.number, "unknown commit `\(parentID)`" + FlowSyntax.didYouMean(guess))
                        return true
                    }
                    guard let branchIdx = ensureBranch(newName, parentCommit: parentIdx, line: line.number, step: step, doc: &doc) else {
                        return true
                    }
                    if !split.tail.isEmpty {
                        parseEntries(split.tail, branchIdx: branchIdx, line: line.number, step: step, doc: &doc)
                    }
                    return true
                }

                return false
            },
            finish: { doc in
                let headerLine = body.headerLine > 0 ? body.headerLine : 1
                if commits.isEmpty {
                    doc.failWhenOtherwiseClean(headerLine, "`lanes git` needs at least one commit, write `on main: a, b`")
                }
            }
        )

        let allIssues = headerIssues + doc.issues
        guard allIssues.isEmpty else { return (nil, allIssues) }

        let model = LanesGitModel(doc: doc, branches: branches, commits: commits)
        return LanesGitLayout.build(model)
    }
}
