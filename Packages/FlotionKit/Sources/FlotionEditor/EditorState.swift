import FlotionCore
import Foundation

/// Where the caret is. Offsets are UTF-16 units, matching NSTextView ranges.
public struct Focus: Equatable, Sendable {
    public var blockID: String
    public var offset: Int
    public init(blockID: String, offset: Int) { self.blockID = blockID; self.offset = offset }
}

public enum EditorChange: Equatable, Sendable {
    /// Rows were inserted, removed or reordered: reload the list.
    case structure
    /// These rows changed content or appearance but the list shape is the same.
    case rows([Int])
    /// The toggles at these rows opened or closed, so other rows show or stop showing. Not an edit.
    case folding([Int])
}

/// The editing model for one page: an ordered list of blocks plus the commands that change it.
/// It has no view dependencies, so every editing rule is unit-tested directly.
@MainActor
public final class EditorState {
    public let pageID: String
    public private(set) var blocks: [Block]
    public var focus: Focus?
    public var onChange: ((EditorChange) -> Void)?
    /// Called whenever there is something new to save.
    public var onDirty: (() -> Void)?

    private var dirty = Set<String>()
    private var deleted = Set<String>()
    /// Toggles opened or closed since the last save. Kept apart from edits: folding is not one.
    private var folded = Set<String>()
    private var undoStack: [Snapshot] = []
    private var redoStack: [Snapshot] = []
    private var lastTypingCheckpoint: (blockID: String, at: Date)?

    private struct Snapshot {
        var blocks: [Block]
        var focus: Focus?
    }

    public init(pageID: String, blocks: [Block]) {
        self.pageID = pageID
        self.blocks = blocks
        if self.blocks.isEmpty {
            let first = Block(pageID: pageID, type: .paragraph, position: 1024)
            self.blocks = [first]
            dirty.insert(first.id)
        }
    }

    // MARK: Queries

    public func index(of id: String) -> Int? { blocks.firstIndex { $0.id == id } }

    /// The 1-based number shown beside a numbered-list block.
    public func listNumber(at index: Int) -> Int {
        let depth = blocks[index].depth
        var n = 1
        var i = index - 1
        while i >= 0 {
            let b = blocks[i]
            if b.depth < depth { break }
            if b.depth == depth {
                if b.type == .numbered { n += 1 } else { break }
            }
            i -= 1
        }
        return n
    }

    public var hasPendingChanges: Bool { !dirty.isEmpty || !deleted.isEmpty || !folded.isEmpty }

    /// Hands over everything changed since the last call, for one save transaction.
    /// `isEdit` is false when toggles were only opened or closed.
    public func takePendingChanges() -> (upserts: [Block], deletes: [String], isEdit: Bool) {
        let upserts = blocks.filter { dirty.contains($0.id) || folded.contains($0.id) }
        let deletes = Array(deleted)
        let isEdit = !dirty.isEmpty || !deleted.isEmpty
        dirty.removeAll()
        deleted.removeAll()
        folded.removeAll()
        return (upserts, deletes, isEdit)
    }

    // MARK: Toggles

    /// Opens or closes a toggle. Closing it around the caret moves the caret to its title.
    public func toggleFolded(_ id: String) {
        guard let i = index(of: id), blocks[i].type == .toggle else { return }
        setFolded(i, blocks[i].props.collapsed != true)
        if blocks[i].props.collapsed == true, let f = focus, let at = index(of: f.blockID), blocks.contents(at: i).contains(at) {
            focus = Focus(blockID: id, offset: blocks[i].runs.utf16Count)
        }
        onChange?(.folding([i]))
    }

    /// The toggle a menu command acts on: the block itself, or the toggle around it.
    public func toggleForCommand(at id: String) -> String? {
        guard let i = index(of: id) else { return nil }
        return blocks[i].type == .toggle ? id : blocks.enclosingToggle(of: i).map { blocks[$0].id }
    }

    private func setFolded(_ i: Int, _ closed: Bool) {
        blocks[i].props.collapsed = closed ? true : nil
        folded.insert(blocks[i].id)
        onDirty?()
    }

    /// Reports a change, first opening any closed toggle that would hide the caret.
    private func changed(_ change: EditorChange) {
        var opened: [Int] = []
        if let focus, var i = index(of: focus.blockID) {
            while let toggle = blocks.enclosingToggle(of: i) {
                if blocks[toggle].props.collapsed == true {
                    setFolded(toggle, false)
                    opened.append(toggle)
                }
                i = toggle
            }
        }
        if !opened.isEmpty, change != .structure { onChange?(.folding(opened)) }
        onChange?(change)
    }

    /// The nearest block above `i` that shows. Hidden ones belong to a closed toggle.
    private func visibleIndex(before i: Int) -> Int {
        var target = i - 1
        var j = target
        while let toggle = blocks.enclosingToggle(of: j) {
            if blocks[toggle].props.collapsed == true { target = toggle }
            j = toggle
        }
        return target
    }

    // MARK: Text edits

    /// The text view reports new content for a block. Returns true when a Markdown
    /// shortcut changed the block's type (the caller must refresh that row's text).
    @discardableResult
    public func setRuns(_ runs: [TextRun], for id: String, caret: Int) -> Bool {
        guard let i = index(of: id), blocks[i].type.hasText, blocks[i].runs != runs else { return false }
        typingCheckpoint(id)
        blocks[i].runs = runs
        touch(i)
        focus = Focus(blockID: id, offset: caret)
        if applyMarkdownShortcut(at: i) {
            changed(.rows([i]))
            return true
        }
        return false
    }

    private static let shortcuts: [(prefix: String, type: BlockType)] = [
        ("### ", .heading3), ("## ", .heading2), ("# ", .heading1),
        ("- ", .bullet), ("* ", .bullet), ("+ ", .bullet), ("1. ", .numbered),
        ("[] ", .todo), ("[ ] ", .todo), (">> ", .toggle), ("> ", .quote), ("```", .code),
    ]

    private func applyMarkdownShortcut(at i: Int) -> Bool {
        guard blocks[i].type == .paragraph else { return false }
        let text = blocks[i].plainText
        if text == "---" {
            blocks[i].runs = []
            blocks[i].type = .divider
            let next = Block(pageID: pageID, type: .paragraph, depth: blocks[i].depth, position: position(after: i))
            blocks.insert(next, at: i + 1)
            touch(i); touch(i + 1)
            focus = Focus(blockID: next.id, offset: 0)
            changed(.structure)
            return false
        }
        guard let match = Self.shortcuts.first(where: { text.hasPrefix($0.prefix) }) else { return false }
        blocks[i].type = match.type
        blocks[i].runs = blocks[i].runs.droppingUTF16Prefix(match.prefix.utf16.count)
        if match.type == .todo { blocks[i].props.checked = false }
        touch(i)
        focus = Focus(blockID: blocks[i].id, offset: 0)
        return true
    }

    // MARK: Structural commands

    /// Return key: split the block at the caret.
    public func split(_ id: String, at offset: Int) {
        guard let i = index(of: id) else { return }
        checkpoint()
        let block = blocks[i]
        let isList = block.type == .bullet || block.type == .numbered || block.type == .todo

        // Return on an empty list item or quote leaves the list instead of adding another item.
        if block.runs.isEmpty, isList || block.type == .quote {
            if block.depth > 0 { blocks[i].depth -= 1 } else { blocks[i].type = .paragraph; blocks[i].props = BlockProps() }
            touch(i)
            focus = Focus(blockID: id, offset: 0)
            changed(.rows([i]))
            return
        }
        if block.type == .code {
            // Return inside code inserts a newline; the text view handles it.
            return
        }
        if block.type == .toggle {
            splitToggle(at: i, offset: offset)
            return
        }
        let (head, tail) = block.runs.splitUTF16(at: offset)
        blocks[i].runs = head
        var next = Block(pageID: pageID, type: isList ? block.type : .paragraph, depth: block.depth,
                         position: position(after: i), runs: tail)
        if next.type == .todo { next.props.checked = false }
        // Splitting at the very start of a heading pushes the heading down, as in Notion.
        if offset == 0, !isList, block.type != .paragraph, !tail.isEmpty {
            next.type = block.type
            blocks[i].type = .paragraph
        }
        blocks.insert(next, at: i + 1)
        touch(i); touch(i + 1)
        focus = Focus(blockID: next.id, offset: 0)
        changed(.structure)
    }

    /// Return in a toggle's title. Open, the text after the caret starts a line inside it; closed, it
    /// starts another toggle below everything inside. At the start of a title, an empty line goes above.
    private func splitToggle(at i: Int, offset: Int) {
        let toggle = blocks[i]
        let inside = blocks.contents(at: i)
        if toggle.runs.isEmpty, inside.isEmpty {
            if toggle.depth > 0 { blocks[i].depth -= 1 } else { blocks[i].type = .paragraph; blocks[i].props = BlockProps() }
            touch(i)
            focus = Focus(blockID: toggle.id, offset: 0)
            changed(.rows([i]))
            return
        }
        let (head, tail) = toggle.runs.splitUTF16(at: offset)
        var next = Block(pageID: pageID, type: .paragraph, depth: toggle.depth, runs: tail)
        var at = i + 1
        if head.isEmpty, !tail.isEmpty {
            next.runs = []
            at = i
        } else {
            blocks[i].runs = head
            touch(i)
            if toggle.props.collapsed == true {
                next.type = .toggle
                at = inside.upperBound
            } else {
                next.depth += 1
            }
        }
        next.position = position(after: at - 1)
        blocks.insert(next, at: at)
        touch(at)
        focus = Focus(blockID: at == i ? toggle.id : next.id, offset: 0)
        changed(.structure)
    }

    /// Backspace at the start of a block.
    public func deleteBackwardAtStart(_ id: String) {
        guard let i = index(of: id) else { return }
        let block = blocks[i]
        if block.type == .toggle, block.runs.isEmpty, !blocks.contents(at: i).isEmpty {
            // With its title gone, a toggle goes, and what it holds goes with it.
            let above = i > 0 ? blocks[visibleIndex(before: i)] : nil
            delete(id, focusing: above.flatMap { $0.type.hasText ? Focus(blockID: $0.id, offset: $0.runs.utf16Count) : nil })
            return
        }
        checkpoint()
        if block.type != .paragraph {
            blocks[i].type = .paragraph
            blocks[i].props = BlockProps()
            touch(i)
            focus = Focus(blockID: id, offset: 0)
            changed(.rows([i]))
            return
        }
        // A line in the middle of a toggle joins the one above, since moving it out would leave the lines after it behind.
        let staysInside = blocks.enclosingToggle(of: i).map {
            blocks[$0].depth == block.depth - 1 && i + 1 < blocks.contents(at: $0).upperBound
        } ?? false
        if block.depth > 0, !staysInside {
            blocks[i].depth -= 1
            touch(i)
            changed(.rows([i]))
            return
        }
        guard i > 0 else { return }
        let above = visibleIndex(before: i)
        let previous = blocks[above]
        if previous.type.hasText {
            let junction = previous.runs.utf16Count
            blocks[above].runs = (previous.runs + block.runs).normalized()
            touch(above)
            remove(at: i)
            focus = Focus(blockID: previous.id, offset: junction)
        } else if block.runs.isEmpty {
            remove(at: i)
            focus = Focus(blockID: previous.id, offset: 0)
        } else {
            // Backspace into a divider or diagram removes that block, keeping the text.
            remove(at: above)
            focus = Focus(blockID: id, offset: 0)
        }
        changed(.structure)
    }

    public func indent(_ id: String) {
        guard let i = index(of: id), i > 0 else { return }
        let limit = blocks[i - 1].depth + 1
        let moving = carried(with: i)
        guard blocks[i].depth < limit, blocks[moving].allSatisfy({ $0.depth < 6 }) else { return }
        checkpoint()
        for j in moving {
            blocks[j].depth += 1
            touch(j)
        }
        changed(.rows(Array(moving)))
    }

    public func outdent(_ id: String) {
        guard let i = index(of: id), blocks[i].depth > 0 else { return }
        checkpoint()
        let depth = blocks[i].depth - 1
        // Out of a toggle, the block goes below everything that stays inside. A toggle likewise goes below
        // the lines that would otherwise end up in it.
        let leaves = blocks.enclosingToggle(of: i).map { blocks[$0].depth == depth } ?? false
        let moving = leaves ? i..<blocks.contents(at: i).upperBound : carried(with: i)
        for j in moving {
            blocks[j].depth -= 1
            touch(j)
        }
        var end = moving.upperBound
        while end < blocks.count, blocks[end].depth > depth { end += 1 }
        guard leaves || blocks[i].type == .toggle, end > moving.upperBound else { return changed(.rows(Array(moving))) }
        relocate(moving, to: end)
        changed(.structure)
    }

    /// The block at `i` with what moves along with it: everything inside, for a toggle.
    private func carried(with i: Int) -> Range<Int> {
        i..<(blocks[i].type == .toggle ? blocks.contents(at: i).upperBound : i + 1)
    }

    /// Moves a run of blocks to `destination`, an index in the list before they are taken out of it.
    /// Returns where they are now.
    @discardableResult
    private func relocate(_ range: Range<Int>, to destination: Int) -> Range<Int> {
        let moving = Array(blocks[range])
        blocks.removeSubrange(range)
        let start = destination > range.lowerBound ? destination - range.count : destination
        for (k, block) in moving.enumerated() {
            let at = start + k
            let place = position(after: at - 1, before: at)
            blocks.insert(block, at: at)
            blocks[at].position = place
            touch(at)
        }
        return start..<start + range.count
    }

    public func setType(_ type: BlockType, for id: String) {
        guard let i = index(of: id), blocks[i].type != type else { return }
        let wasText = blocks[i].type.hasText
        checkpoint()
        blocks[i].type = type
        blocks[i].props = type == .todo ? BlockProps(checked: false) : BlockProps()
        if !type.hasText { blocks[i].runs = [] }
        touch(i)
        if !type.hasText {
            if i == blocks.count - 1 || !blocks[i + 1].type.hasText {
                let next = Block(pageID: pageID, type: .paragraph, depth: blocks[i].depth, position: position(after: i))
                blocks.insert(next, at: i + 1)
                touch(i + 1)
            }
            focus = Focus(blockID: blocks[i + 1].id, offset: 0)
            changed(.structure)
        } else {
            focus = Focus(blockID: id, offset: min(focus?.offset ?? 0, blocks[i].runs.utf16Count))
            changed(wasText ? .rows([i]) : .structure)
        }
    }

    public func toggleChecked(_ id: String) {
        guard let i = index(of: id), blocks[i].type == .todo else { return }
        checkpoint()
        blocks[i].props.checked = !(blocks[i].props.checked ?? false)
        touch(i)
        changed(.rows([i]))
    }

    /// Inserts a new block after `id` (or at the top when nil) and focuses it.
    @discardableResult
    public func insertBlock(_ draft: Block, after id: String?) -> String {
        checkpoint()
        // After a toggle means after everything inside it.
        let i = id.flatMap(index(of:)).map { carried(with: $0).upperBound - 1 } ?? -1
        var block = draft
        block.pageID = pageID
        block.position = position(after: i)
        blocks.insert(block, at: i + 1)
        touch(i + 1)
        if block.type.hasText { focus = Focus(blockID: block.id, offset: 0) }
        changed(.structure)
        return block.id
    }

    /// Clicking the space below the last block: puts the caret in an empty paragraph at the end,
    /// reusing the last block when it already is one so repeated clicks do not pile up blocks.
    @discardableResult
    public func focusEnd() -> String {
        if let last = blocks.last, last.type == .paragraph, last.runs.isEmpty {
            focus = Focus(blockID: last.id, offset: 0)
            changed(.rows([blocks.count - 1]))
            return last.id
        }
        return insertBlock(Block(type: .paragraph), after: blocks.last?.id)
    }

    /// Deletes a block and, for a toggle, everything inside it.
    public func delete(_ id: String) { delete(id, focusing: nil) }

    private func delete(_ id: String, focusing next: Focus?) {
        guard let i = index(of: id) else { return }
        checkpoint()
        for j in carried(with: i).reversed() { remove(at: j) }
        if blocks.isEmpty {
            let first = Block(pageID: pageID, type: .paragraph, position: 1024)
            blocks = [first]
            touch(0)
        }
        let target = blocks[i < blocks.count ? i : visibleIndex(before: i)]
        focus = next ?? Focus(blockID: target.id, offset: 0)
        changed(.structure)
    }

    /// Replaces a UTF-16 range of one block's text with new content (an accepted AI edit).
    /// One replacement block is spliced into the text; several become following blocks,
    /// with whatever came after the range attached to the last of them.
    public func replaceText(in id: String, range: Range<Int>, with drafts: [Block]) {
        guard let i = index(of: id), blocks[i].type.hasText, let first = drafts.first else { return }
        checkpoint()
        let (head, rest) = blocks[i].runs.splitUTF16(at: range.lowerBound)
        let tail = rest.droppingUTF16Prefix(range.upperBound - range.lowerBound)
        let wholeBlock = head.isEmpty && tail.isEmpty
        if drafts.count == 1 {
            blocks[i].runs = (head + first.runs + tail).normalized()
            if wholeBlock, first.type != .paragraph, first.type.hasText { blocks[i].type = first.type; blocks[i].props = first.props }
            touch(i)
            focus = Focus(blockID: id, offset: (head + first.runs).utf16Count)
            changed(.rows([i]))
            return
        }
        blocks[i].runs = (head + first.runs).normalized()
        // Plain text for a toggle's title leaves it a toggle, or what it holds would be left over.
        if wholeBlock, first.type.hasText, blocks[i].type != .toggle || first.type != .paragraph { blocks[i].type = first.type; blocks[i].props = first.props }
        touch(i)
        // In a toggle's title, the following blocks go inside it.
        let depth = blocks[i].depth + (blocks[i].type == .toggle ? 1 : 0)
        var at = i
        for draft in drafts.dropFirst() {
            var block = draft
            block.id = newID()
            block.pageID = pageID
            block.depth += depth
            block.position = position(after: at)
            blocks.insert(block, at: at + 1)
            at += 1
            touch(at)
        }
        if !tail.isEmpty {
            if blocks[at].type.hasText {
                blocks[at].runs = (blocks[at].runs + tail).normalized()
            } else {
                blocks.insert(Block(pageID: pageID, type: .paragraph, depth: depth, position: position(after: at), runs: tail), at: at + 1)
                at += 1
            }
            touch(at)
        }
        focus = blocks[at].type.hasText ? Focus(blockID: blocks[at].id, offset: blocks[at].runs.utf16Count - tail.utf16Count) : nil
        changed(.structure)
    }

    /// Inserts several blocks after `id` as one undo step (AI "insert below").
    public func insertBlocks(_ drafts: [Block], after id: String) {
        guard var at = index(of: id), !drafts.isEmpty else { return }
        checkpoint()
        let depth = blocks[at].depth
        at = carried(with: at).upperBound - 1
        for draft in drafts {
            var block = draft
            block.id = newID()
            block.pageID = pageID
            block.depth += depth
            block.position = position(after: at)
            blocks.insert(block, at: at + 1)
            at += 1
            touch(at)
        }
        focus = blocks[at].type.hasText ? Focus(blockID: blocks[at].id, offset: blocks[at].runs.utf16Count) : nil
        changed(.structure)
    }

    /// Drag reorder: move the block at `source` so it lands at `destination` (an index in the list before removal).
    /// A toggle takes everything inside it along, and a block dropped between two lines of a toggle goes into it.
    public func move(from source: Int, to destination: Int) {
        guard blocks.indices.contains(source) else { return }
        let moving = carried(with: source)
        // Just below a closed toggle means below what it hides.
        var destination = min(destination, blocks.count)
        let hidden = blocks.hiddenIndexes
        while hidden.contains(destination) { destination += 1 }
        guard !(moving.lowerBound...moving.upperBound).contains(destination) else { return }
        checkpoint()
        let inside = destination < blocks.count ? blocks.enclosingToggle(of: destination).map { blocks[$0].depth + 1 } : nil
        let now = relocate(moving, to: destination)
        let i = now.lowerBound
        var depth = max(min(blocks[i].depth, i > 0 ? blocks[i - 1].depth + 1 : 0), inside ?? 0)
        // A toggle must not take in the lines it lands above.
        if blocks[i].type == .toggle, now.upperBound < blocks.count { depth = max(depth, blocks[now.upperBound].depth) }
        let shift = depth - blocks[i].depth
        for j in now where shift != 0 { blocks[j].depth += shift }
        changed(.structure)
    }

    /// The next block in a direction that can take the requested kind of focus.
    public func neighbour(of id: String, direction: Int, where canFocus: (BlockType) -> Bool = { $0.hasText }) -> String? {
        guard var i = index(of: id) else { return nil }
        let hidden = blocks.hiddenIndexes
        i += direction
        while blocks.indices.contains(i) {
            if canFocus(blocks[i].type), !hidden.contains(i) { return blocks[i].id }
            i += direction
        }
        return nil
    }

    // MARK: Undo

    public var canUndo: Bool { !undoStack.isEmpty }
    public var canRedo: Bool { !redoStack.isEmpty }

    public func undo() { restore(from: &undoStack, saving: &redoStack) }
    public func redo() { restore(from: &redoStack, saving: &undoStack) }

    private func restore(from: inout [Snapshot], saving: inout [Snapshot]) {
        guard var snapshot = from.popLast() else { return }
        saving.append(Snapshot(blocks: blocks, focus: focus))
        let before = Dictionary(uniqueKeysWithValues: blocks.map { ($0.id, $0) })
        let after = Set(snapshot.blocks.map(\.id))
        // Opening and closing a toggle is not an edit, so undoing one leaves toggles as they are now.
        for i in snapshot.blocks.indices where snapshot.blocks[i].type == .toggle {
            if let now = before[snapshot.blocks[i].id], now.type == .toggle { snapshot.blocks[i].props.collapsed = now.props.collapsed }
        }
        for block in snapshot.blocks where before[block.id] != block {
            dirty.insert(block.id)
            deleted.remove(block.id)
        }
        for id in before.keys where !after.contains(id) {
            dirty.remove(id)
            deleted.insert(id)
        }
        blocks = snapshot.blocks
        focus = snapshot.focus
        lastTypingCheckpoint = nil
        changed(.structure)
        onDirty?()
    }

    private func checkpoint() {
        undoStack.append(Snapshot(blocks: blocks, focus: focus))
        if undoStack.count > 200 { undoStack.removeFirst() }
        redoStack.removeAll()
        lastTypingCheckpoint = nil
    }

    /// Typing in one block collapses into a single undo step per pause.
    private func typingCheckpoint(_ id: String) {
        let now = Date()
        if let last = lastTypingCheckpoint, last.blockID == id, now.timeIntervalSince(last.at) < 1.5 {
            lastTypingCheckpoint = (id, now)
            return
        }
        checkpoint()
        lastTypingCheckpoint = (id, now)
    }

    // MARK: Changes from another process (MCP / AI)

    /// Merges the page as it now is in the database. A block with unsaved local edits
    /// keeps the local version; the returned ids are those conflicts.
    @discardableResult
    public func applyRemote(_ fresh: [Block]) -> [String] {
        var conflicts: [String] = []
        let local = Dictionary(uniqueKeysWithValues: blocks.map { ($0.id, $0) })
        var merged: [Block] = []
        var seen = Set<String>()
        for block in fresh where !deleted.contains(block.id) {
            seen.insert(block.id)
            if dirty.contains(block.id), let mine = local[block.id] {
                if mine.runs != block.runs || mine.type != block.type { conflicts.append(block.id) }
                merged.append(mine)
            } else if folded.contains(block.id), let mine = local[block.id] {
                var block = block
                block.props.collapsed = mine.props.collapsed
                merged.append(block)
            } else {
                merged.append(block)
            }
        }
        // Blocks created locally and not yet saved are not in `fresh`; keep them.
        for block in blocks where !seen.contains(block.id) && dirty.contains(block.id) {
            merged.append(block)
        }
        merged.sort { $0.position < $1.position }
        guard merged != blocks else { return conflicts }
        blocks = merged.isEmpty ? [Block(pageID: pageID, type: .paragraph, position: 1024)] : merged
        if let f = focus, index(of: f.blockID) == nil { focus = nil }
        undoStack.removeAll()
        redoStack.removeAll()
        changed(.structure)
        return conflicts
    }

    // MARK: Helpers

    private func touch(_ i: Int) {
        blocks[i].updatedAt = Date()
        dirty.insert(blocks[i].id)
        onDirty?()
    }

    private func remove(at i: Int) {
        let id = blocks.remove(at: i).id
        dirty.remove(id)
        folded.remove(id)
        deleted.insert(id)
        onDirty?()
    }

    /// A position between the block at `i` and its successor (`i == -1` means before the first).
    private func position(after i: Int) -> Double { position(after: i, before: i + 1) }

    private func position(after i: Int, before j: Int) -> Double {
        let prev = blocks.indices.contains(i) ? blocks[i].position : 0
        if blocks.indices.contains(j) {
            let next = blocks[j].position
            if next - prev > 1e-6 { return (prev + next) / 2 }
            renumber()
            return ((blocks.indices.contains(i) ? blocks[i].position : 0) + blocks[j].position) / 2
        }
        return prev + 1024
    }

    private func renumber() {
        for k in blocks.indices {
            blocks[k].position = Double(k + 1) * 1024
            dirty.insert(blocks[k].id)
        }
    }
}

// MARK: - Run arithmetic in UTF-16 units

public extension Array where Element == TextRun {
    var utf16Count: Int { reduce(0) { $0 + $1.text.utf16.count } }

    func splitUTF16(at offset: Int) -> (head: [TextRun], tail: [TextRun]) {
        var head: [TextRun] = []
        var tail: [TextRun] = []
        var consumed = 0
        for run in self {
            let length = run.text.utf16.count
            if consumed + length <= offset {
                head.append(run)
            } else if consumed >= offset {
                tail.append(run)
            } else {
                let cut = String.Index(utf16Offset: offset - consumed, in: run.text)
                head.append(TextRun(String(run.text[..<cut]), marks: run.marks, link: run.link))
                tail.append(TextRun(String(run.text[cut...]), marks: run.marks, link: run.link))
            }
            consumed += length
        }
        return (head.normalized(), tail.normalized())
    }

    func droppingUTF16Prefix(_ count: Int) -> [TextRun] { splitUTF16(at: count).tail }
}
