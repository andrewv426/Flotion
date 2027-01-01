import FlotionCore
import Foundation

/// Where the caret is. Offsets are UTF-16 units, matching NSTextView ranges.
public struct Focus: Equatable, Sendable {
    public var blockID: String
    public var offset: Int
    public var length: Int

    public init(blockID: String, offset: Int, length: Int = 0) {
        self.blockID = blockID
        self.offset = offset
        self.length = length
    }

    /// The title text view has no block ID.
    public var isTitle: Bool { blockID.isEmpty }
}

public enum TextEdit: Sendable {
    case typing, formatting, paste, lineBreak, composition, finishRangeReplacement
}

public enum EditorChange: Equatable, Sendable {
    case title(String)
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
    public private(set) var selection: PageSelection?
    /// The local selection, or nil while the selection spans multiple blocks.
    public var focus: Focus? {
        get { selection?.focus }
        set { selection = newValue.map(PageSelection.init) }
    }
    /// The candidate still belongs to the input method until focus leaves or its block changes.
    public var markedText: (blockID: String, commit: () -> Void)?
    public var onChange: ((EditorChange) -> Void)?
    /// Called whenever there is something new to save.
    public var onDirty: (() -> Void)?

    private static let maxDepth = 6
    private var dirty = Set<String>()
    private var deleted = Set<String>()
    /// Toggles opened or closed since the last save. Kept apart from edits: folding is not one.
    private var folded = Set<String>()
    private var undoStack: [Edit] = []
    private var redoStack: [Edit] = []
    private var lastTyping: Date?

    private enum Content {
        case blocks([Block])
        case title(String)
    }

    private struct Revision {
        var content: Content
        var selection: PageSelection?
    }

    private enum Typing { case insert, backspace, delete }

    private struct Edit {
        var before: Revision
        var after: Revision
        var typing: Typing?
    }

    //structural commands can move several rows, but history only needs the rows they touch
    private var command: (blocks: [Block], selection: PageSelection?, ids: Set<String>)?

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

    //a new neighbour can change the allowed depth, even for a row outside the edit
    private func repairDepths() -> Bool {
        var repaired = false
        var limit = 0
        for i in blocks.indices {
            let depth = min(max(0, blocks[i].depth), limit)
            if depth != blocks[i].depth {
                blocks[i].depth = depth
                touch(i)
                repaired = true
            }
            limit = min(Self.maxDepth, depth + 1)
        }
        return repaired
    }

    /// Reports a change, first opening any closed toggle that would hide the caret.
    private func changed(_ change: EditorChange) {
        var change = change
        if change == .structure || command != nil, repairDepths() { change = .structure }
        if let command {
            if command.blocks.count != blocks.count { change = .structure }
            self.command = nil
            let before = command.blocks.filter { command.ids.contains($0.id) }
            let after = blocks.filter { command.ids.contains($0.id) }
            if before != after {
                record(.blocks(before), .blocks(after), from: command.selection)
            }
        }
        var opened: [Int] = []
        //a page range can include a closed toggle and its contents without opening it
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
    func visibleIndex(before i: Int) -> Int {
        var target = i - 1
        var j = target
        while let toggle = blocks.enclosingToggle(of: j) {
            if blocks[toggle].props.collapsed == true { target = toggle }
            j = toggle
        }
        return target
    }

    // MARK: Text edits

    /// Pass .paste or .formatting to keep the change separate from typing and skip shortcuts.
    /// Returns true when a shortcut has already refreshed the row.
    @discardableResult
    public func setRuns(_ runs: [TextRun], for id: String, caret: Int, selectionLength: Int = 0,
                        replacing selection: Focus? = nil, edit: TextEdit = .typing) -> Bool {
        guard let i = index(of: id), blocks[i].type.hasText, blocks[i].runs != runs else { return false }
        let old = blocks[i]
        let before = selection ?? (focus?.blockID == id ? focus : nil) ?? Focus(blockID: id, offset: old.runs.utf16Count)
        blocks[i].runs = runs
        touch(i)
        focus = Focus(blockID: id, offset: caret, length: selectionLength)
        //The block needed a real insertion point before the first key reached its input method.
        //Finish that same replacement, keeping any depth repairs in the other rows.
        if edit == .finishRangeReplacement, let last = undoStack.indices.last,
           undoStack[last].before.selection?.spansBlocks == true,
           case .blocks(var after) = undoStack[last].after.content, let j = after.firstIndex(of: old) {
            after[j] = blocks[i]
            undoStack[last].after = Revision(content: .blocks(after), selection: self.selection)
        } else {
            record(.blocks([old]), .blocks([blocks[i]]), from: PageSelection(before), edit: edit, delta: runs.utf16Count - old.runs.utf16Count)
        }
        return edit == .typing && applyMarkdownShortcut(at: i, previous: old)
    }

    public func editTitle(from old: String, to new: String, replacing selection: Focus, after: Focus, edit: TextEdit) {
        guard new != old else { return }
        focus = after
        record(.title(old), .title(new), from: PageSelection(selection), edit: edit, delta: new.utf16.count - old.utf16.count)
    }

    private static let shortcuts: [(prefix: String, type: BlockType)] = [
        ("### ", .heading3), ("## ", .heading2), ("# ", .heading1),
        ("- ", .bullet), ("* ", .bullet), ("+ ", .bullet), ("1. ", .numbered),
        ("[] ", .todo), ("[ ] ", .todo), (">> ", .toggle), ("> ", .quote), ("```", .code),
    ]

    private func applyMarkdownShortcut(at i: Int, previous: Block) -> Bool {
        guard blocks[i].type == .paragraph else { return false }
        let text = blocks[i].plainText
        if text == "---" {
            beginCommand()
            blocks[i].runs = []
            blocks[i].type = .divider
            let next = Block(pageID: pageID, type: .paragraph, depth: blocks[i].depth, position: position(after: i))
            blocks.insert(next, at: i + 1)
            touch(i); touch(i + 1)
            focus = Focus(blockID: next.id, offset: 0)
            changed(.structure)
            return true
        }
        guard let match = Self.shortcuts.first(where: { text.hasPrefix($0.prefix) }),
              !previous.plainText.hasPrefix(match.prefix) else { return false }
        beginCommand()
        blocks[i].type = match.type
        blocks[i].runs = blocks[i].runs.droppingUTF16Prefix(match.prefix.utf16.count)
        if match.type == .todo, blocks[i].props.checked == nil { blocks[i].props.checked = false }
        touch(i)
        focus = Focus(blockID: blocks[i].id, offset: 0)
        changed(.rows([i]))
        return true
    }

    /// Record the literal keystroke first so Undo can restore the delimiters and caret.
    @discardableResult
    public func convertTypedInline(in id: String, at caret: Int) -> Bool {
        guard let i = index(of: id), blocks[i].type.hasText, blocks[i].type != .code,
              let match = MarkdownCodec.typedInline(in: blocks[i].plainText, caret: caret) else { return false }
        let runs = blocks[i].runs
        let head = runs.splitUTF16(at: match.start).head
        var middle = runs.droppingUTF16Prefix(match.content.lowerBound).splitUTF16(at: match.content.count).head
        let tail = runs.droppingUTF16Prefix(caret)
        guard !middle.isEmpty, runs.droppingUTF16Prefix(caret - 1).first?.marks.contains(.code) == false else { return false }
        for j in middle.indices {
            middle[j].marks.formUnion(match.marks)
            if let link = match.link, middle[j].link == nil { middle[j].link = link }
        }
        beginCommand()
        blocks[i].runs = (head + middle + tail).normalized()
        touch(i)
        focus = Focus(blockID: id, offset: match.start + match.content.count)
        changed(.rows([i]))
        return true
    }

    // MARK: Structural commands

    /// Return key: split the block at the caret.
    public func split(_ id: String, at offset: Int, replacing length: Int = 0) {
        guard let i = index(of: id), blocks[i].type.hasText, blocks[i].type != .code else { return }
        focus = Focus(blockID: id, offset: offset, length: length)
        beginCommand()
        if length > 0 {
            let (head, rest) = blocks[i].runs.splitUTF16(at: offset)
            blocks[i].runs = (head + rest.droppingUTF16Prefix(length)).normalized()
            touch(i)
        }
        let block = blocks[i]
        let isList = block.type.isListItem

        // Return on an empty list item or quote leaves the list instead of adding another item.
        if block.runs.isEmpty, isList || block.type == .quote {
            if block.depth > 0 { blocks[i].depth -= 1 } else { blocks[i].type = .paragraph; blocks[i].props = BlockProps() }
            touch(i)
            focus = Focus(blockID: id, offset: 0)
            changed(.rows([i]))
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
        if next.type == .todo {
            next.props.checked = offset == 0 && block.props.checked == true
            if offset == 0 { blocks[i].props.checked = false }
        }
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

    /// Join the next visible text block without deleting a static block or a hidden line.
    public func deleteForwardAtEnd(_ id: String) {
        guard let i = index(of: id), blocks[i].type.hasText else { return }
        let next = blocks[i].props.collapsed == true ? blocks.contents(at: i).upperBound : i + 1
        guard blocks.indices.contains(next), blocks[next].type.hasText else { return }
        focus = Focus(blockID: id, offset: blocks[i].runs.utf16Count)
        beginCommand()
        blocks[i].runs = (blocks[i].runs + blocks[next].runs).normalized()
        touch(i)
        remove(at: next)
        changed(.structure)
    }

    /// Backspace at the start of a block.
    public func deleteBackwardAtStart(_ id: String) {
        guard let i = index(of: id), blocks[i].type.hasText else { return }
        focus = Focus(blockID: id, offset: 0)
        let block = blocks[i]
        if block.type == .toggle, block.runs.isEmpty, !blocks.contents(at: i).isEmpty {
            // With its title gone, a toggle goes, and what it holds goes with it.
            let above = i > 0 ? blocks[visibleIndex(before: i)] : nil
            delete(id, focusing: above.flatMap { $0.type.hasText ? Focus(blockID: $0.id, offset: $0.runs.utf16Count) : nil })
            return
        }
        guard i > 0 || block.depth > 0 || block.type != .paragraph else { return }
        beginCommand()
        if block.type != .paragraph {
            blocks[i].type = .paragraph
            blocks[i].props = BlockProps(checked: block.props.checked)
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
        let above = visibleIndex(before: i)
        let previous = blocks[above]
        if previous.type.hasText {
            let junction = previous.runs.utf16Count
            blocks[above].runs = (previous.runs + block.runs).normalized()
            touch(above)
            remove(at: i)
            focus = Focus(blockID: previous.id, offset: junction)
        } else if block.runs.isEmpty {
            //keep the only typing target below a figure or divider
            if let next = neighbour(of: id, direction: 1) ?? neighbour(of: id, direction: -1) {
                remove(at: i)
                focus = Focus(blockID: next, offset: 0)
            } else {
                command = nil
                return
            }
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
        let moving = movingRange(at: i)
        guard blocks[i].depth < limit, blocks[moving].allSatisfy({ $0.depth < Self.maxDepth }) else { return }
        beginCommand(at: i)
        for j in moving {
            blocks[j].depth += 1
            touch(j)
        }
        changed(.rows(Array(moving)))
    }

    public func outdent(_ id: String) {
        guard let i = index(of: id), blocks[i].depth > 0 else { return }
        beginCommand(at: i)
        let depth = blocks[i].depth - 1
        //move below siblings that would otherwise become children of the outdented item
        let leaves = blocks.enclosingToggle(of: i).map { blocks[$0].depth == depth } ?? false
        let moving = leaves ? i..<blocks.contents(at: i).upperBound : movingRange(at: i)
        for j in moving {
            blocks[j].depth -= 1
            touch(j)
        }
        var end = moving.upperBound
        while end < blocks.count, blocks[end].depth > depth { end += 1 }
        guard leaves || blocks[i].type.isParent, end > moving.upperBound else {
            return changed(.rows(Array(moving)))
        }
        relocate(moving, to: end)
        changed(.structure)
    }

    //moving a list item takes its children. deleting it leaves them in the document
    private func movingRange(at i: Int) -> Range<Int> {
        i..<(blocks[i].type.isParent ? blocks.contents(at: i).upperBound : i + 1)
    }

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

    private func convert(_ i: Int, to type: BlockType) {
        blocks[i].type = type
        let checked = blocks[i].props.checked
        blocks[i].props = BlockProps()
        if type == .paragraph { blocks[i].props.checked = checked }
        if type == .todo { blocks[i].props.checked = checked ?? false }
        if !type.hasText { blocks[i].runs = [] }
    }

    public func setType(_ type: BlockType, for id: String, removing query: Range<Int>? = nil) {
        guard let i = index(of: id), blocks[i].type != type || query != nil else { return }
        let wasText = blocks[i].type.hasText
        beginCommand(at: i)
        if let query {
            let (head, rest) = blocks[i].runs.splitUTF16(at: query.lowerBound)
            blocks[i].runs = (head + rest.droppingUTF16Prefix(query.count)).normalized()
            touch(i)
            focus = Focus(blockID: id, offset: query.lowerBound)
            if type == .divider, !blocks[i].runs.isEmpty {
                let at = carried(with: i).upperBound
                let line = Block(pageID: pageID, type: .divider, depth: blocks[i].depth, position: position(after: at - 1))
                blocks.insert(line, at: at)
                touch(at)
                return changed(.structure)
            }
            if type == blocks[i].type { return changed(.rows([i])) }
        }
        convert(i, to: type)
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
        beginCommand(at: i)
        blocks[i].props.checked = !(blocks[i].props.checked ?? false)
        touch(i)
        changed(.rows([i]))
    }

    /// Inserts a new block after `id` (or at the top when nil) and focuses it.
    @discardableResult
    public func insertBlock(_ draft: Block, after id: String?) -> String {
        beginCommand()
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
        if let last = blocks.last, last.depth == 0, last.type == .paragraph, last.runs.isEmpty {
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
        beginCommand()
        if blocks[i].type != .toggle {
            for child in blocks.contents(at: i) {
                blocks[child].depth -= 1
                touch(child)
            }
        }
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

    /// A paste or accepted edit is one command. Keep the two sides of the selection
    /// in their original runs, with the caret immediately before the suffix.
    public func replaceText(in id: String, range: Range<Int>, with drafts: [Block], pasting: Bool = false) {
        guard let i = index(of: id), blocks[i].type.hasText, let first = drafts.first else { return }
        focus = Focus(blockID: id, offset: range.lowerBound, length: range.count)
        beginCommand()
        let original = blocks[i]
        let (head, rest) = original.runs.splitUTF16(at: range.lowerBound)
        let tail = rest.droppingUTF16Prefix(range.count)
        let toggle = original.type == .toggle
        let closed = pasting && toggle && original.props.collapsed == true
        let at = closed ? blocks.contents(at: i).upperBound : i + 1
        let depth = min(6, original.depth + (toggle && !closed ? 1 : 0))
        let whole = head.isEmpty && tail.isEmpty && !toggle
        let reuse = first.type.hasText || whole
        blocks[i].runs = (head + (reuse ? first.runs : [])).normalized()
        if whole, first.type != .paragraph || (!pasting && drafts.count > 1) {
            blocks[i].type = first.type
            blocks[i].props = first.props
        }
        var following = Array(drafts.dropFirst(reuse ? 1 : 0))
        // Non-text rows have nowhere to put the suffix or the insertion point.
        if !(following.last ?? blocks[i]).type.hasText { following.append(Block()) }
        if following.isEmpty {
            focus = Focus(blockID: id, offset: blocks[i].runs.utf16Count)
            blocks[i].runs = (blocks[i].runs + tail).normalized()
            touch(i)
            changed(.rows([i]))
            return
        }
        // Allocate the entire interval once. Repeated bisection can renumber the
        // page many times when a long list is pasted between existing blocks.
        if at < blocks.count, blocks[at].position - blocks[at - 1].position < 1e-6 * Double(following.count + 1) {
            renumber()
        }
        let start = blocks[at - 1].position
        let step = at == blocks.count ? 1024 : (blocks[at].position - start) / Double(following.count + 1)
        var previous = blocks[at - 1].depth
        for j in following.indices {
            following[j].id = newID()
            following[j].pageID = pageID
            following[j].position = start + Double(j + 1) * step
            following[j].depth = min(6, previous + 1, depth + min(6, max(0, following[j].depth)))
            previous = following[j].depth
        }
        blocks.insert(contentsOf: following, at: at)
        let end = at + following.count - 1
        focus = Focus(blockID: blocks[end].id, offset: blocks[end].runs.utf16Count)
        blocks[end].runs = (blocks[end].runs + tail).normalized()
        touch(i)
        for j in at...end { touch(j) }
        changed(.structure)
    }

    /// Inserts several blocks after `id` as one undo step (AI "insert below").
    public func insertBlocks(_ drafts: [Block], after id: String) {
        guard var at = index(of: id), !drafts.isEmpty else { return }
        beginCommand()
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
    /// List items and toggles move with their children. Dropping between lines of a toggle goes inside it.
    public func move(from source: Int, to destination: Int) {
        guard blocks.indices.contains(source) else { return }
        let moving = movingRange(at: source)
        // Just below a closed toggle means below what it hides.
        var destination = min(destination, blocks.count)
        let hidden = blocks.hiddenIndexes
        while hidden.contains(destination) { destination += 1 }
        guard !(moving.lowerBound...moving.upperBound).contains(destination) else { return }
        let inside = destination < blocks.count ? blocks.enclosingToggle(of: destination).map { blocks[$0].depth + 1 } : nil
        let limit = destination > 0 ? blocks[destination - 1].depth + 1 : 0
        var depth = max(min(blocks[source].depth, limit), inside ?? 0)
        //a parent must not take in the lines it lands above
        if destination < blocks.count, blocks[source].type.isParent {
            depth = max(depth, blocks[destination].depth)
        }
        let shift = depth - blocks[source].depth
        guard blocks[moving].allSatisfy({ $0.depth + shift <= Self.maxDepth }) else { return }
        beginCommand(at: source)
        let now = relocate(moving, to: destination)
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

    // MARK: Selections across blocks

    public func select(from anchor: TextPoint, to end: TextPoint) {
        guard let a = resolved(anchor), let b = resolved(end) else { return }
        selection = PageSelection(anchor: a, end: b)
    }

    public func extendSelection(to end: TextPoint) {
        guard let selection else { return }
        select(from: selection.anchor, to: end)
    }

    public func selectAllBlocks() {
        guard let first = blocks.first, let last = blocks.last else { return }
        //use the physical end, even if a single closed toggle fills the page
        selection = PageSelection(anchor: TextPoint(blockID: first.id, offset: 0),
                                  end: TextPoint(blockID: last.id, offset: last.runs.utf16Count))
    }

    private func reconcileSelection() {
        guard let selection, selection.spansBlocks else { return }
        let a = resolved(selection.anchor), b = resolved(selection.end)
        if let a, let b {
            self.selection = PageSelection(anchor: a, end: b)
        } else if let point = b ?? a, let i = index(of: point.blockID), blocks[i].type.hasText {
            focus = Focus(blockID: point.blockID, offset: point.offset)
        } else {
            let hidden = blocks.hiddenIndexes
            let first = blocks.indices.first { !hidden.contains($0) && blocks[$0].type.hasText }
            focus = Focus(blockID: first.map { blocks[$0].id } ?? "", offset: 0)
        }
    }

    public func deleteSelection() {
        guard let (i, replaced) = prepareReplacement() else { return }
        if replaced.lowerBound == 0, replaced.upperBound == blocks[i].runs.utf16Count {
            convert(i, to: .paragraph)
            blocks[i].props = BlockProps()
        }
        replaceText(in: blocks[i].id, range: replaced, with: [Block()])
    }

    public func splitSelection() {
        guard let (i, replaced) = prepareReplacement() else { return }
        if blocks[i].type == .code {
            replaceText(in: blocks[i].id, range: replaced, with: [Block(.paragraph, "\n")])
        } else {
            split(blocks[i].id, at: replaced.lowerBound, replacing: replaced.count)
        }
    }

    //leave the suffix in the first block so the single-block command can finish this edit
    private func prepareReplacement() -> (Int, Range<Int>)? {
        guard let range = selectedBlocks else { return nil }
        let first = range.rows.startIndex
        let last = range.rows.endIndex - 1
        let replaced = range.start..<blocks[first].runs.utf16Count
        let tail = blocks[last].runs.droppingUTF16Prefix(range.end)
        beginCommand()
        if !blocks[first].type.hasText {
            blocks[first].type = .paragraph
            blocks[first].props = BlockProps()
        }
        blocks[first].runs.append(contentsOf: tail)
        touch(first)
        for i in range.following.reversed() { remove(at: i) }
        return (first, replaced)
    }

    /// Replace a page range in one command. For typing, pass a single paragraph with the inserted runs.
    public func replaceSelection(with drafts: [Block], pasting: Bool = false) {
        guard !drafts.isEmpty, let (first, replaced) = prepareReplacement() else { return }
        replaceText(in: blocks[first].id, range: replaced, with: drafts, pasting: pasting)
    }

    /// Text that can take inline formatting, in document order. A local range can
    /// override the caret to edit a link without changing the selection for Undo.
    public func formattingRanges(in local: Focus? = nil) -> [(index: Int, range: Range<Int>)] {
        if let focus = local ?? focus, let i = index(of: focus.blockID) {
            guard blocks[i].type.hasText, blocks[i].type != .code, focus.length > 0,
                  focus.offset >= 0, focus.offset + focus.length <= blocks[i].runs.utf16Count else { return [] }
            return [(i, focus.offset..<(focus.offset + focus.length))]
        }
        guard let slice = selectedBlocks else { return [] }
        return slice.indices.compactMap { i in
            guard blocks[i].type.hasText, blocks[i].type != .code else { return nil }
            let start = i == slice.rows.startIndex ? slice.start : 0
            let end = i == slice.rows.endIndex - 1 ? slice.end : blocks[i].runs.utf16Count
            return start < end ? (i, start..<end) : nil
        }
    }

    @discardableResult
    public func setLink(_ address: String?, in local: Focus? = nil) -> Bool {
        let ranges = formattingRanges(in: local)
        guard !ranges.isEmpty else { return false }
        beginCommand()
        for (i, range) in ranges {
            let (head, rest) = blocks[i].runs.splitUTF16(at: range.lowerBound)
            var (middle, tail) = rest.splitUTF16(at: range.count)
            for j in middle.indices { middle[j].link = address }
            blocks[i].runs = (head + middle + tail).normalized()
            touch(i)
        }
        changed(.rows(ranges.map(\.index)))
        return true
    }

    public func changeCase(_ transform: (String) -> String) {
        let ranges = formattingRanges()
        guard let last = ranges.last, let original = selection else { return }
        let length = blocks[last.index].runs.utf16Count
        beginCommand()
        for (i, range) in ranges {
            let (head, rest) = blocks[i].runs.splitUTF16(at: range.lowerBound)
            var (middle, tail) = rest.splitUTF16(at: range.count)
            for j in middle.indices { middle[j].text = transform(middle[j].text) }
            blocks[i].runs = (head + middle + tail).normalized()
            touch(i)
        }
        // Uppercasing can expand a character, for example ß to SS.
        func adjusted(_ point: TextPoint) -> TextPoint {
            guard blocks[last.index].id == point.blockID, point.offset == last.range.upperBound else { return point }
            let delta = blocks[last.index].runs.utf16Count - length
            return TextPoint(blockID: point.blockID, offset: point.offset + delta)
        }
        selection = PageSelection(anchor: adjusted(original.anchor), end: adjusted(original.end))
        changed(.rows(ranges.map(\.index)))
    }

    public func toggleSelectionMark(_ mark: Marks) {
        guard let selectedBlocks else { return }
        let updates = selectedBlocks.markedRuns(mark)
        guard !updates.isEmpty else { return }
        beginCommand()
        for (i, runs) in updates where blocks[i].runs != runs {
            blocks[i].runs = runs
            touch(i)
        }
        changed(.rows(updates.keys.sorted()))
    }

    public func indentSelection() { shiftSelection(by: 1) }
    public func outdentSelection() { shiftSelection(by: -1) }

    private func shiftSelection(by delta: Int) {
        guard let range = selectedBlocks else { return }
        let first = range.rows.startIndex
        let end = movingRange(at: range.rows.endIndex - 1).upperBound
        let moving = first..<end
        let limit = first == 0 ? 0 : blocks[first - 1].depth + 1
        guard blocks[first].depth + delta <= limit,
              blocks[moving].allSatisfy({ (0...Self.maxDepth).contains($0.depth + delta) }),
              end == blocks.count || blocks[end].depth <= blocks[end - 1].depth + delta + 1 else { return }
        beginCommand()
        for i in moving {
            blocks[i].depth += delta
            touch(i)
        }
        if delta > 0, let parent = blocks.enclosingToggle(of: first), blocks[parent].props.collapsed == true {
            setFolded(parent, false)
            changed(.structure)
        } else {
            changed(.rows(Array(moving)))
        }
    }

    public func setSelectionType(_ type: BlockType) {
        guard let range = selectedBlocks else { return }
        if type == .divider {
            insertBlock(Block(type: .divider), after: range.rows.last?.id)
            return
        }
        guard type.hasText else { return }
        let rows = range.indices.filter { blocks[$0].type.hasText && blocks[$0].type != type }
        guard !rows.isEmpty else { return }
        beginCommand()
        for i in rows {
            convert(i, to: type)
            touch(i)
        }
        changed(.rows(rows))
    }

    // MARK: Undo

    public var canUndo: Bool { !undoStack.isEmpty }
    public var canRedo: Bool { !redoStack.isEmpty }

    private func beginCommand(at index: Int? = nil) {
        //range replacement can already have started the insertion command
        guard command == nil else { return }
        if let index, blocks[index].type.hasText, focus?.blockID != blocks[index].id {
            focus = Focus(blockID: blocks[index].id, offset: 0)
        }
        command = (blocks, selection, [])
    }

    private func record(_ before: Content, _ after: Content, from selection: PageSelection?,
                        edit: TextEdit? = nil, delta: Int = 0) {
        var typing: Typing?
        if edit == .typing, let selection = selection?.focus, let focus, selection.length == 0, focus.length == 0 {
            if delta > 0, focus.offset == selection.offset + delta { typing = .insert }
            if delta < 0, focus.offset == selection.offset + delta { typing = .backspace }
            if delta < 0, focus.offset == selection.offset { typing = .delete }
        }
        let now = Date()
        let end = Revision(content: after, selection: self.selection)
        if let typing, let lastTyping, now.timeIntervalSince(lastTyping) < 1.5,
           let last = undoStack.last, last.typing == typing, last.after.selection == selection {
            undoStack[undoStack.count - 1].after = end
        } else {
            let start = Revision(content: before, selection: selection)
            undoStack.append(Edit(before: start, after: end, typing: typing))
            if undoStack.count > 200 { undoStack.removeFirst() }
        }
        lastTyping = typing == nil ? nil : now
        redoStack.removeAll()
    }

    public func undo() {
        guard let edit = undoStack.popLast() else { return }
        redoStack.append(edit)
        restore(edit.before, replacing: edit.after)
    }

    public func redo() {
        guard let edit = redoStack.popLast() else { return }
        undoStack.append(edit)
        restore(edit.after, replacing: edit.before)
    }

    private func restore(_ revision: Revision, replacing previous: Revision) {
        lastTyping = nil
        selection = revision.selection
        switch revision.content {
        case .title(let title):
            changed(.title(title))
        case .blocks(let restored):
            guard case .blocks(let old) = previous.content else { return }
            var replacements = Dictionary(uniqueKeysWithValues: restored.map { ($0.id, $0) })
            let removed = Set(old.map(\.id)).subtracting(replacements.keys)
            blocks.removeAll { removed.contains($0.id) }
            dirty.subtract(removed)
            folded.subtract(removed)
            deleted.formUnion(removed)
            for i in blocks.indices {
                guard var block = replacements.removeValue(forKey: blocks[i].id) else { continue }
                //folding is independent of edit history
                if block.type == .toggle, blocks[i].type == .toggle { block.props.collapsed = blocks[i].props.collapsed }
                blocks[i] = block
            }
            blocks.append(contentsOf: replacements.values)
            blocks.sort { $0.position < $1.position }
            separatePositions()
            for block in restored {
                dirty.insert(block.id)
                deleted.remove(block.id)
            }
            reconcileSelection()
            let target = focus.flatMap { index(of: $0.blockID) }
            if selection?.spansBlocks != true, focus?.isTitle != true, target.map({ blocks[$0].type.hasText }) != true {
                let text = restored.first { $0.type.hasText } ?? blocks.first { $0.type.hasText }
                focus = Focus(blockID: text?.id ?? "", offset: 0)
            }
            changed(.structure)
            onDirty?()
        }
    }

    //both stacks pop from the end. reaching past a missing step can restore a stale block
    private func discardHistory(changing ids: Set<String>) {
        lastTyping = nil
        guard !ids.isEmpty else { return }
        func overlaps(_ edit: Edit) -> Bool {
            guard case .blocks(let before) = edit.before.content, case .blocks(let after) = edit.after.content else { return false }
            return before.contains { ids.contains($0.id) } || after.contains { ids.contains($0.id) }
        }
        if let i = undoStack.lastIndex(where: { overlaps($0) }) { undoStack.removeSubrange(...i) }
        if let i = redoStack.lastIndex(where: { overlaps($0) }) { redoStack.removeSubrange(...i) }
    }

    // MARK: Changes from another process (MCP / AI)

    /// Merges the page as it now is in the database. A block with unsaved local edits
    /// keeps the local version; the returned ids are those conflicts.
    @discardableResult
    public func applyRemote(_ fresh: [Block]) -> [String] {
        // A competing text edit follows the same local-wins rule as unsaved typing.
        if let markedText, let i = index(of: markedText.blockID),
           let incoming = fresh.first(where: { $0.id == markedText.blockID }),
           incoming.runs != blocks[i].runs || incoming.type != blocks[i].type {
            markedText.commit()
        }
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
        if let f = focus, !f.isTitle, index(of: f.blockID) == nil { focus = nil }
        reconcileSelection()
        var affected = Set(local.keys).subtracting(blocks.map(\.id))
        for block in blocks {
            guard var old = local[block.id] else { continue }
            old.updatedAt = block.updatedAt
            old.props.collapsed = block.props.collapsed
            if old != block { affected.insert(block.id) }
        }
        discardHistory(changing: affected)
        separatePositions()
        changed(.structure)
        return conflicts
    }

    // MARK: Helpers

    private func touch(_ i: Int) {
        command?.ids.insert(blocks[i].id)
        blocks[i].updatedAt = Date()
        dirty.insert(blocks[i].id)
        onDirty?()
    }

    private func remove(at i: Int) {
        let id = blocks.remove(at: i).id
        command?.ids.insert(id)
        dirty.remove(id)
        folded.remove(id)
        deleted.insert(id)
        onDirty?()
    }

    //a split and an outside insert can choose the same gap, including when redoing the split
    private func separatePositions() {
        var i = 1
        while i < blocks.count {
            guard blocks[i].position == blocks[i - 1].position else { i += 1; continue }
            var end = i + 1
            while end < blocks.count, blocks[end].position == blocks[i].position { end += 1 }
            for j in i..<end {
                blocks[j].position = position(after: j - 1, before: end)
                dirty.insert(blocks[j].id)
            }
            onDirty?()
            i = end
        }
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
            command?.ids.insert(blocks[k].id)
            blocks[k].position = Double(k + 1) * 1024
            dirty.insert(blocks[k].id)
        }
    }
}

private extension BlockType {
    var isParent: Bool { self == .toggle || isListItem }
    var isListItem: Bool { self == .bullet || self == .numbered || self == .todo }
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
