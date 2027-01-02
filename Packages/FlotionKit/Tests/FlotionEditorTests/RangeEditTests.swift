import FlotionCore
import FlotionEditor
import Testing

@MainActor @Suite struct RangeEditTests {
    private func page(_ input: [Block]) -> EditorState {
        var rows = input
        for i in rows.indices { rows[i].position = Double(i + 1) * 1024 }
        return EditorState(pageID: "p", blocks: rows)
    }

    @Test func oneSelectionKeepsItsAnchorWhenItCrossesBack() throws {
        let a = Block(.paragraph, "abc"), b = Block(.paragraph, "🛶def")
        let editor = page([a, b])
        let anchor = TextPoint(blockID: b.id, offset: 3)
        editor.select(from: anchor, to: TextPoint(blockID: a.id, offset: 1))
        #expect(editor.focus == nil)
        let selected = try #require(editor.selectedBlocks)
        #expect(selected.blocks.map(\.id) == [a.id, b.id] && selected.start == 1 && selected.end == 3)
        editor.extendSelection(to: TextPoint(blockID: b.id, offset: 0))
        #expect(editor.focus == Focus(blockID: b.id, offset: 0, length: 3))
        #expect(editor.selection?.anchor == anchor && editor.selectedBlocks == nil)
        editor.extendSelection(to: TextPoint(blockID: a.id, offset: 0))
        #expect(editor.selection?.anchor == anchor && editor.focus == nil)
        editor.extendSelection(to: TextPoint(blockID: "", offset: 0))
        #expect(editor.selection?.end.blockID == a.id)
        editor.focus = Focus(blockID: "", offset: 2)
        #expect(editor.selection?.anchor.blockID == "" && editor.selectedBlocks == nil)
    }

    @Test func deleteIncludesStaticRowsAndFoldedContents() {
        let a = Block(.paragraph, "abc"), b = Block(.paragraph, "def")
        let toggle = Block(.toggle, "More", props: BlockProps(collapsed: true))
        let editor = page([a, Block(.divider, ""), Block(.diagram, ""), Block(.pageLink, ""), toggle,
                           Block(.paragraph, "child", depth: 1), b])
        let before = editor.blocks
        editor.select(from: TextPoint(blockID: b.id, offset: 1), to: TextPoint(blockID: a.id, offset: 2))
        let selection = editor.selection
        editor.deleteSelection()
        #expect(editor.blocks.map(\.plainText) == ["abef"])
        #expect(editor.focus == Focus(blockID: a.id, offset: 2))
        editor.undo()
        #expect(editor.blocks == before && editor.selection == selection && !editor.canUndo)
        editor.redo()
        #expect(editor.blocks.map(\.plainText) == ["abef"])
    }

    @Test func pageIncludesStaticEdgesAndATrailingClosedToggle() throws {
        let toggle = Block(.toggle, "Details", props: BlockProps(collapsed: true))
        let editor = page([Block(.divider, ""), toggle, Block(.paragraph, "child", depth: 1)])
        editor.selectAllBlocks()
        let selected = try #require(editor.selectedBlocks)
        #expect(selected.blocks.count == 3 && selected.end == 5 && selected.blocks.first?.type == .divider)
        let before = editor.blocks
        editor.deleteSelection()
        #expect(editor.blocks.count == 1 && editor.blocks[0].type == .paragraph && editor.focus?.offset == 0)
        editor.undo()
        #expect(editor.blocks == before && editor.selectedBlocks?.blocks.count == 3)
    }

    @Test func marksUseOnlySelectedTextAndSkipCodeBlocks() {
        let a = Block(type: .paragraph, runs: [TextRun("ab", marks: .bold, link: "https://example.org")])
        let b = Block(.paragraph, "cd")
        let editor = page([a, Block(.code, "let x"), b])
        editor.select(from: TextPoint(blockID: a.id, offset: 1), to: TextPoint(blockID: b.id, offset: 1))
        let selection = editor.selection
        let before = editor.blocks
        editor.toggleSelectionMark(.bold)
        #expect(editor.blocks[0].runs == a.runs && editor.blocks[1] == before[1])
        #expect(editor.blocks[2].runs == [TextRun("c", marks: .bold), TextRun("d")])
        editor.toggleSelectionMark(.bold)
        #expect(editor.blocks[0].runs.last == TextRun("b", link: "https://example.org"))
        #expect(editor.blocks[2].runs == b.runs && editor.selection == selection)
        editor.undo()
        editor.undo()
        #expect(editor.blocks == before && editor.selection == selection)
    }

    @Test func indentIsAtomicAndCarriesChildren() {
        let a = Block(.numbered, "A"), b = Block(.bullet, "B")
        let editor = page([Block(.paragraph, "Plan"), a, b, Block(.paragraph, "child", depth: 1)])
        editor.select(from: TextPoint(blockID: a.id, offset: 0), to: TextPoint(blockID: b.id, offset: 1))
        let selection = editor.selection
        editor.indentSelection()
        #expect(editor.blocks.map(\.depth) == [0, 1, 1, 2] && editor.selection == selection)
        editor.outdentSelection()
        #expect(editor.blocks.map(\.depth) == [0, 0, 0, 1])
        editor.outdentSelection()
        editor.undo()
        #expect(editor.blocks.map(\.depth) == [0, 1, 1, 2] && editor.selection == selection)
        let deep = page([Block(.paragraph, "Plan")] + (0...6).map { Block(.bullet, "x", depth: $0) })
        deep.select(from: TextPoint(blockID: deep.blocks[1].id, offset: 0), to: TextPoint(blockID: deep.blocks[2].id, offset: 1))
        deep.indentSelection()
        #expect(!deep.canUndo)
    }

    @Test func outsideChangesClampEndsAndKeepOnlyLiveSelections() {
        let editor = page(["ab", "cd", "ef"].map { Block(.paragraph, $0) })
        editor.selectAllBlocks()
        var outside = editor.blocks
        outside[2].runs = [TextRun("Z")]
        editor.applyRemote(outside)
        #expect(editor.selection?.end.offset == 1 && editor.selectedBlocks != nil)
        outside.removeFirst()
        editor.applyRemote(outside)
        #expect(editor.focus == Focus(blockID: outside[1].id, offset: 1))
        editor.selectAllBlocks()
        editor.applyRemote([Block(.paragraph, "new")])
        #expect(editor.focus == Focus(blockID: editor.blocks[0].id, offset: 0))
    }

    @Test func wholePageIncludesAnOnlyClosedToggle() {
        let editor = page([Block(.toggle, "Title", props: BlockProps(collapsed: true)), Block(.paragraph, "child", depth: 1)])
        let before = editor.blocks
        editor.selectAllBlocks()
        let selection = editor.selection
        editor.deleteSelection()
        #expect(editor.blocks.map(\.plainText) == [""])
        editor.undo()
        #expect(editor.blocks == before && editor.selection == selection)
    }

    @Test func pastePreservesBothMarkedEndsAndStaticDrafts() {
        let a = Block(type: .paragraph, runs: [TextRun("🛶x", marks: .bold)])
        let b = Block(type: .paragraph, runs: [TextRun("yZ", marks: .italic)])
        let editor = page([a, b])
        editor.select(from: TextPoint(blockID: a.id, offset: 2), to: TextPoint(blockID: b.id, offset: 1))
        let selection = editor.selection
        let before = editor.blocks
        editor.replaceSelection(with: [Block(.divider, "")])
        #expect(editor.blocks.map(\.type) == [.paragraph, .divider, .paragraph])
        #expect(editor.blocks.first?.runs == [TextRun("🛶", marks: .bold)])
        #expect(editor.blocks.last?.runs == [TextRun("Z", marks: .italic)])
        #expect(editor.focus?.blockID == editor.blocks.last?.id && editor.focus?.offset == 0)
        editor.undo()
        #expect(editor.blocks == before && editor.selection == selection)
    }

    @Test func convertKeepsStaticBlocksAndUndoRestoresTheRange() {
        let editor = page([Block(.paragraph, "One"), Block(.diagram, ""), Block(.quote, "Two")])
        let before = editor.blocks
        editor.selectAllBlocks()
        let selected = editor.selection
        editor.setSelectionType(.todo)
        #expect(editor.blocks.map(\.type) == [.todo, .diagram, .todo])
        #expect(editor.blocks[1] == before[1] && editor.selection == selected)
        editor.undo()
        #expect(editor.blocks == before && editor.selection == selected)
        editor.setSelectionType(.divider)
        #expect(editor.blocks.dropLast().elementsEqual(before) && editor.blocks.last?.type == .divider)
        editor.undo()
        #expect(editor.blocks == before && editor.selection == selected)
    }

    @Test func typingDoesNotCoalesceWithReplacement() {
        let editor = page([Block(.paragraph, "a🛶b"), Block(.paragraph, "cafe\u{301}")])
        let before = editor.blocks
        let id = before[0].id
        editor.select(from: TextPoint(blockID: id, offset: 3), to: TextPoint(blockID: before[1].id, offset: 3))
        let selection = editor.selection
        editor.replaceSelection(with: [Block(.paragraph, "X")])
        #expect(editor.blocks[0].plainText == "a🛶Xe\u{301}" && editor.focus == Focus(blockID: id, offset: 4))
        editor.setRuns([TextRun("a🛶XYe\u{301}")], for: id, caret: 5)
        editor.undo()
        #expect(editor.blocks[0].plainText == "a🛶Xe\u{301}")
        editor.undo()
        #expect(editor.blocks == before && editor.selection == selection)
    }

    @Test func tabOpensTheToggleAboveTheSelection() {
        let a = Block(.paragraph, "A")
        let b = Block(.paragraph, "B")
        let editor = page([Block(.toggle, "Closed", props: BlockProps(collapsed: true)), a, b])
        editor.select(from: TextPoint(blockID: a.id, offset: 0), to: TextPoint(blockID: b.id, offset: 1))
        let selected = editor.selection
        editor.indentSelection()
        #expect(editor.blocks.map(\.depth) == [0, 1, 1] && editor.blocks.hiddenIndexes.isEmpty)
        editor.undo()
        #expect(editor.selection == selected && editor.blocks.map(\.depth) == [0, 0, 0])
    }

    @Test func selectingJustTheBreakAfterAClosedTogglePreservesItsChildren() throws {
        let title = Block(.toggle, "More", props: BlockProps(collapsed: true))
        let next = Block(.paragraph, "Next")
        let editor = page([title, Block(.paragraph, "hidden", depth: 1), next])
        let before = editor.blocks
        editor.select(from: TextPoint(blockID: title.id, offset: 4), to: TextPoint(blockID: next.id, offset: 0))
        let selected = try #require(editor.selectedBlocks)
        #expect(selected.blocks.map(\.id) == [title.id, next.id])
        editor.toggleSelectionMark(.italic)
        #expect(!editor.canUndo)
        editor.deleteSelection()
        #expect(editor.blocks.map(\.plainText) == ["MoreNext", "hidden"])
        #expect(editor.blocks[0].props.collapsed == true)
        editor.undo()
        #expect(editor.blocks == before)
    }

    @Test func selectFiveThousandRowsForCopy() throws {
        let editor = page((0..<5000).map { Block(.paragraph, "Row \($0)") })
        let start = ContinuousClock.now
        editor.selectAllBlocks()
        let slice = try #require(editor.selectedBlocks)
        let elapsed = start.duration(to: .now)
        #expect(slice.blocks.count == 5000 && slice.start == 0 && slice.end == 8)
        #expect(elapsed < .milliseconds(100))
    }

    @Test(arguments: [BlockType.heading1, .quote, .toggle, .numbered, .code])
    func deletingAllLeavesAnEmptyParagraph(_ type: BlockType) {
        let editor = page([Block(type, "First"), Block(.paragraph, "Second")])
        editor.selectAllBlocks()
        let before = editor.blocks, selection = editor.selection
        editor.deleteSelection()
        #expect(editor.blocks.map(\.type) == [.paragraph] && editor.blocks[0].runs.isEmpty)
        #expect(editor.focus == Focus(blockID: before[0].id, offset: 0))
        editor.undo()
        #expect(editor.blocks == before && editor.selection == selection)
    }

    @Test(arguments: [BlockType.heading1, .bullet, .numbered, .todo, .code])
    func returnOverRange(_ type: BlockType) {
        let first = Block(type, "ab")
        let last = Block(type: .quote, runs: [TextRun("cd", marks: .italic)])
        let editor = page([first, Block(.divider, ""), last])
        editor.select(from: TextPoint(blockID: last.id, offset: 1), to: TextPoint(blockID: first.id, offset: 1))
        let before = editor.blocks, selection = editor.selection
        editor.splitSelection()
        let after = editor.blocks, caret = editor.focus
        if type == .code {
            #expect(after.map(\.plainText) == ["a\nd"] && caret == Focus(blockID: first.id, offset: 2))
        } else {
            #expect(after.map(\.plainText) == ["a", "d"])
            #expect(after.last?.type == (type == .heading1 ? .paragraph : type))
            #expect(caret?.blockID == after.last?.id && caret?.offset == 0)
        }
        #expect(after.last?.runs.last == TextRun("d", marks: .italic))
        editor.undo()
        #expect(editor.blocks == before && editor.selection == selection && !editor.canUndo)
        editor.redo()
        #expect(editor.blocks == after && editor.focus == caret)
    }
}
