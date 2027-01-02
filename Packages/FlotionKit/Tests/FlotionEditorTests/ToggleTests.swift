import Foundation
import Testing
import FlotionCore
import FlotionEditor

private let closed = BlockProps(collapsed: true)

@MainActor
private func editor(_ blocks: [Block]) -> EditorState {
    let e = EditorState(pageID: "p", blocks: blocks.enumerated().map { i, b in
        var b = b
        b.position = Double(i + 1) * 1024
        b.pageID = "p"
        return b
    })
    _ = e.takePendingChanges()
    return e
}

/// One line per block: two spaces per level, `v` or `>` for an open or closed toggle, then the text.
@MainActor
private func outline(_ e: EditorState) -> [String] {
    e.blocks.map { b in
        String(repeating: "  ", count: b.depth)
            + (b.type == .toggle ? (b.props.collapsed == true ? "> " : "v ") : "") + b.plainText
    }
}

@MainActor
private func id(_ e: EditorState, _ text: String) -> String { e.blocks.first { $0.plainText == text }!.id }

/// Saving writes positions, so the list must also read in the same order from the database.
@MainActor
private func expectOrdered(_ e: EditorState, sourceLocation: SourceLocation = #_sourceLocation) {
    #expect(e.blocks.map(\.position) == e.blocks.map(\.position).sorted(), sourceLocation: sourceLocation)
    #expect(Set(e.blocks.map(\.position)).count == e.blocks.count, sourceLocation: sourceLocation)
}

@MainActor @Suite struct ToggleTests {
    private func notes(props: BlockProps = BlockProps()) -> EditorState {
        editor([
            Block(.paragraph, "intro"), Block(.toggle, "Paging", props: props), Block(.bullet, "TLB", depth: 1),
            Block(.bullet, "miss", depth: 2), Block(.paragraph, "faults", depth: 1), Block(.paragraph, "after"),
        ])
    }

    @Test func aToggleHoldsWhatIsIndentedUnderIt() {
        let e = notes(props: closed)
        #expect(e.blocks.contents(at: 1) == 2..<5)
        #expect(e.blocks.hiddenIndexes == IndexSet(2..<5))
        #expect(e.blocks.enclosingToggle(of: 3) == 1, "also through a nested list")
        #expect(e.blocks.enclosingToggle(of: 5) == nil)
        e.toggleFolded(id(e, "Paging"))
        #expect(e.blocks.hiddenIndexes.isEmpty)
    }

    @Test func aClosedToggleHidesTheTogglesInside() {
        let e = editor([Block(.toggle, "a", props: closed), Block(.toggle, "b", depth: 1), Block(.paragraph, "c", depth: 2), Block(.paragraph, "d")])
        #expect(e.blocks.hiddenIndexes == IndexSet(1..<3))
    }

    @Test func openingIsSavedButIsNotAnEdit() {
        let e = notes(props: closed)
        var changes: [EditorChange] = []
        e.onChange = { changes.append($0) }
        e.toggleFolded(id(e, "Paging"))
        #expect(changes == [.folding([1])])
        #expect(!e.canUndo)
        let pending = e.takePendingChanges()
        #expect(pending.upserts.map(\.plainText) == ["Paging"])
        #expect(!pending.isEdit)
        #expect(!e.hasPendingChanges)
    }

    @Test func closingAroundTheCaretMovesItToTheTitle() {
        let e = notes()
        e.focus = Focus(blockID: id(e, "miss"), offset: 2)
        e.toggleFolded(id(e, "Paging"))
        #expect(e.focus == Focus(blockID: id(e, "Paging"), offset: 6))
    }

    @Test func deletingTheTitleDeletesWhatIsInside() {
        for props in [closed, BlockProps()] {
            let e = notes(props: props)
            let toggle = id(e, "Paging")
            e.setRuns([], for: toggle, caret: 0)
            e.deleteBackwardAtStart(toggle)
            #expect(outline(e) == ["intro", "after"])
            #expect(e.focus == Focus(blockID: id(e, "intro"), offset: 5))
            #expect(e.takePendingChanges().deletes.count == 4)
            e.undo()
            #expect(e.blocks.count == 6, "one undo brings all of it back")
            #expect(e.takePendingChanges().upserts.count == 4)
        }
    }

    @Test func backspaceBeforeTitleTextKeepsEverything() {
        let e = notes(props: closed)
        e.deleteBackwardAtStart(id(e, "Paging"))
        #expect(outline(e) == ["intro", "Paging", "  TLB", "    miss", "  faults", "after"])
        #expect(e.blocks.hiddenIndexes.isEmpty)
    }

    @Test func backspaceInAnEmptyToggleMakesItText() {
        let e = editor([Block(.toggle, ""), Block(.paragraph, "after")])
        e.deleteBackwardAtStart(e.blocks[0].id)
        #expect(e.blocks.map(\.type) == [.paragraph, .paragraph])
    }

    @Test func backspaceBelowAClosedToggleJoinsItsTitleNotAHiddenLine() {
        let e = notes(props: closed)
        e.deleteBackwardAtStart(id(e, "after"))
        #expect(outline(e) == ["intro", "> Pagingafter", "  TLB", "    miss", "  faults"])
        #expect(e.focus?.offset == 6)
    }

    @Test func backspaceInTheMiddleOfAToggleKeepsTheRestInside() {
        let e = editor([Block(.toggle, "t"), Block(.paragraph, "one", depth: 1), Block(.paragraph, "two", depth: 1)])
        e.deleteBackwardAtStart(id(e, "one"))
        #expect(outline(e) == ["v tone", "  two"])
        e.deleteBackwardAtStart(id(e, "two"))
        #expect(outline(e) == ["v tone", "two"], "the last line leaves the toggle")
    }

    @Test func returnInATitle() {
        let open = notes()
        open.split(id(open, "Paging"), at: 6)
        #expect(outline(open) == ["intro", "v Paging", "  ", "  TLB", "    miss", "  faults", "after"])
        expectOrdered(open)

        let shut = notes(props: closed)
        shut.split(id(shut, "Paging"), at: 6)
        #expect(outline(shut) == ["intro", "> Paging", "  TLB", "    miss", "  faults", "v ", "after"])
        #expect(shut.focus?.blockID == shut.blocks[5].id)
        expectOrdered(shut)

        let start = notes(props: closed)
        start.split(id(start, "Paging"), at: 0)
        #expect(outline(start) == ["intro", "", "> Paging", "  TLB", "    miss", "  faults", "after"])
        #expect(start.focus == Focus(blockID: id(start, "Paging"), offset: 0))
        expectOrdered(start)
    }

    @Test func shiftTabOutOfAToggleGoesBelowWhatStays() {
        let e = notes()
        e.outdent(id(e, "TLB"))
        #expect(outline(e) == ["intro", "v Paging", "  faults", "TLB", "  miss", "after"])
        expectOrdered(e)
        e.outdent(id(e, "faults"))
        #expect(outline(e) == ["intro", "v Paging", "faults", "TLB", "  miss", "after"])
    }

    @Test func indentingAToggleTakesItsContentsAndDoesNotTakeInOthers() {
        let e = editor([Block(.bullet, "a"), Block(.toggle, "t"), Block(.paragraph, "x", depth: 1), Block(.bullet, "b")])
        e.indent(id(e, "t"))
        #expect(outline(e) == ["a", "  v t", "    x", "b"])
        e.indent(id(e, "b"))
        e.outdent(id(e, "t"))
        #expect(outline(e) == ["a", "  b", "v t", "  x"], "b was beside the toggle, not in it")
        expectOrdered(e)
    }

    @Test func tabIntoAClosedToggleOpensIt() {
        let e = notes(props: closed)
        let after = id(e, "after")
        e.focus = Focus(blockID: after, offset: 0)
        e.indent(after)
        #expect(e.blocks.enclosingToggle(of: 5) == 1)
        #expect(e.blocks.hiddenIndexes.isEmpty, "the caret never ends up in a hidden line")
    }

    @Test func draggingMovesTheWholeToggle() {
        let e = notes(props: closed)
        e.move(from: 1, to: 0)
        #expect(outline(e) == ["> Paging", "  TLB", "    miss", "  faults", "intro", "after"])
        expectOrdered(e)
        e.move(from: 0, to: 2)
        #expect(outline(e).first == "> Paging", "a toggle cannot be dropped inside itself")
        e.move(from: 5, to: 1)
        #expect(outline(e) == ["> Paging", "  TLB", "    miss", "  faults", "after", "intro"], "just below a closed toggle is below what it hides")
        expectOrdered(e)
    }

    @Test func aBlockDroppedBetweenLinesOfAToggleGoesInside() {
        let e = notes()
        e.move(from: 0, to: 2)
        #expect(outline(e) == ["v Paging", "  intro", "  TLB", "    miss", "  faults", "after"])
        expectOrdered(e)
    }

    @Test func aToggleDroppedAboveIndentedLinesDoesNotTakeThemIn() {
        let e = editor([Block(.bullet, "a"), Block(.bullet, "b", depth: 1), Block(.toggle, "t"), Block(.paragraph, "x", depth: 1)])
        e.move(from: 2, to: 1)
        #expect(outline(e) == ["a", "  v t", "    x", "  b"])
    }

    @Test func arrowKeysSkipHiddenLines() {
        let e = notes(props: closed)
        #expect(e.neighbour(of: id(e, "Paging"), direction: 1) == id(e, "after"))
        #expect(e.neighbour(of: id(e, "after"), direction: -1) == id(e, "Paging"))
    }

    @Test func insertingAfterAToggleLeavesItWhole() {
        let e = notes(props: closed)
        e.insertBlock(Block(type: .divider), after: id(e, "Paging"))
        #expect(e.blocks.firstIndex { $0.type == .divider } == 5)
        e.insertBlocks([Block(.paragraph, "new")], after: id(e, "Paging"))
        #expect(e.blocks[5].plainText == "new")
        e.replaceText(in: id(e, "Paging"), range: 0..<6, with: [Block(.paragraph, "Paged"), Block(.paragraph, "inside")])
        #expect(outline(e).prefix(4) == ["intro", "v Paged", "  inside", "  TLB"], "opened, because the caret is inside")
        expectOrdered(e)
    }

    @Test func undoDoesNotOpenOrCloseToggles() {
        let e = notes()
        e.setRuns([TextRun("intro!")], for: id(e, "intro"), caret: 6)
        e.toggleFolded(id(e, "Paging"))
        e.undo()
        #expect(outline(e)[0...1] == ["intro", "> Paging"])
    }

    @Test func aChangeFromOutsideKeepsAnUnsavedFold() {
        let e = notes()
        var fresh = e.blocks
        fresh[1].runs = [TextRun("Paging, renamed")]
        e.toggleFolded(id(e, "Paging"))
        e.applyRemote(fresh)
        #expect(outline(e)[1] == "> Paging, renamed")
        #expect(e.takePendingChanges().upserts.count == 1)
    }

    @Test func theShortcutTurnsALineIntoAToggle() {
        let e = editor([Block(.paragraph, "")])
        e.setRuns([TextRun(">> ")], for: e.blocks[0].id, caret: 3)
        #expect(e.blocks[0].type == .toggle && e.blocks[0].runs.isEmpty)
    }
}
