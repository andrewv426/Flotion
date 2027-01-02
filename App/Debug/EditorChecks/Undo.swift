#if DEBUG || SELFTEST
import AppKit
import FlotionCore
import FlotionEditor

extension SelfTest {
    static func checkEditorUndo(in window: NSWindow, check: (Bool, String) -> Void, snapshot: (String, NSView?, URL?) -> Void) {
        let editor = EditorController()
        let table = editor.table
        editor.scrollView.frame = NSRect(x: 0, y: 0, width: 800, height: 360)
        window.contentView?.addSubview(editor.scrollView)
        defer { editor.scrollView.removeFromSuperview() }
        var title = "Notes"
        editor.onTitleChange = { title = $0 }
        func show(_ blocks: [Block]) -> EditorState {
            window.makeFirstResponder(table)
            var rows = blocks
            for i in rows.indices { rows[i].position = Double(i + 1) * 1024 }
            let state = EditorState(pageID: "p", blocks: rows)
            editor.show(state, title: "Notes", editedAt: nil)
            editor.scrollView.layoutSubtreeIfNeeded()
            return state
        }
        @discardableResult func place(_ row: Int, _ offset: Int, _ length: Int = 0) -> BlockTextView {
            table.scrollRowToVisible(row)
            table.layoutSubtreeIfNeeded()
            let cell = table.view(atColumn: 0, row: row, makeIfNecessary: true)
            let view = row == 0 ? (cell as! TitleCell).textView : (cell as! TextBlockCell).blockTextView
            window.makeFirstResponder(view)
            view.setSelectedRange(NSRange(location: offset, length: length))
            return view
        }
        func selected(_ row: Int, _ offset: Int, _ length: Int = 0) -> Bool {
            guard let view = window.firstResponder as? BlockTextView, view.controller === editor,
                  view.window === window, !view.visibleRect.isEmpty,
                  view.selectedRange() == NSRange(location: offset, length: length) else { return false }
            return row == 0 ? view.isTitle : view.blockID == editor.state?.blocks[row - 1].id
        }
        func type(_ text: String) {
            guard let view = window.firstResponder as? BlockTextView else { return check(false, "typing target") }
            view.insertText(text, replacementRange: view.selectedRange())
        }

        let empty = Block(.paragraph, "")
        let line = Block(.paragraph, "abcdef")
        let format = show([empty, line])
        place(1, 0)
        type("abc")
        place(1, 0, 3).toggleBold(nil)
        format.undo()
        check(format.blocks[0].runs == [TextRun("abc")] && selected(1, 0, 3), "undo bold keeps typed text selected")
        snapshot("undo-bold", editor.scrollView, nil)
        format.redo()
        check(format.blocks[0].runs == [TextRun("abc", marks: .bold)] && selected(1, 0, 3), "redo bold keeps the selection")
        format.undo()
        format.undo()
        check(format.blocks[0].runs.isEmpty && selected(1, 0), "undo first edit leaves a live caret")

        let newline = #selector(NSResponder.insertNewline(_:))
        let split = show([empty, line])
        place(1, 0)
        type("X")
        place(2, 2, 2).doCommand(by: newline)
        check(split.blocks.map(\.plainText) == ["X", "ab", "ef"], "Return replaces selection")
        split.undo()
        check(split.blocks.map(\.plainText) == ["X", "abcdef"] && selected(2, 2, 2), "undo Return restores cd in row two")
        snapshot("undo-return", editor.scrollView, nil)
        split.redo()
        check(selected(3, 0), "redo Return focuses the new line")
        split.undo()
        split.undo()
        check(selected(1, 0) && split.blocks[0].runs.isEmpty, "one more undo removes X")

        let rename = show([empty])
        place(1, 0)
        type("X")
        place(0, 1, 3)
        type("Y")
        rename.undo()
        check(title == "Notes" && selected(0, 1, 3) && rename.blocks[0].plainText == "X", "undo title before body")
        snapshot("undo-title", editor.scrollView, nil)
        rename.undo()
        check(rename.blocks[0].runs.isEmpty && selected(1, 0), "undo body after title")
        rename.redo()
        rename.redo()
        check(title == "NYs" && selected(0, 2) && rename.blocks[0].plainText == "X", "redo body then title")

        let paste = show([empty])
        place(1, 0)
        type("A")
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        for text in ["BC", "D"] {
            board.clearContents()
            board.setString(text, forType: .string)
            let view = window.firstResponder as? BlockTextView
            check(view?.readSelection(from: board, type: .string) == true, "paste from private board")
        }
        paste.undo()
        check(paste.blocks[0].plainText == "ABC" && selected(1, 3), "undo second paste alone")
        paste.undo()
        check(paste.blocks[0].plainText == "A" && selected(1, 1), "undo first paste alone")

        let single = show([line])
        place(1, 2, 2)
        type("Y")
        single.undo()
        check(single.blocks[0].plainText == "abcdef" && selected(1, 2, 2), "undo typing restores the replaced selection")
        single.redo()
        check(single.blocks[0].plainText == "abYef" && selected(1, 3), "redo replacement restores its caret")

        let shortcut = show([empty])
        place(1, 0)
        type("#")
        type(" ")
        shortcut.undo()
        check(shortcut.blocks[0].plainText == "# " && selected(1, 2), "undo heading shows its literal prefix")
        type("x")
        check(shortcut.blocks[0].plainText == "# x", "typing after undo leaves the prefix literal")

        let remote = show([line, empty])
        var fresh = remote.blocks
        place(1, 6)
        type("X")
        place(1, 2, 2)
        fresh[1].runs = [TextRun("remote")]
        remote.applyRemote(fresh)
        check(selected(1, 2, 2) && remote.canUndo, "outside change keeps the selection and history")
        type("Y")
        remote.undo()
        check(remote.blocks.map(\.plainText) == ["abcdefX", "remote"] && selected(1, 2, 2), "undo first replacement after refresh")
        remote.undo()
        check(remote.blocks.map(\.plainText) == ["abcdef", "remote"] && selected(1, 6), "undo earlier typing leaves outside changes alone")

        let command = show([empty, line])
        place(1, 0)
        type("/")
        type("divider")
        (window.firstResponder as? BlockTextView)?.doCommand(by: newline)
        command.undo()
        check(command.blocks[0].plainText == "/divider" && selected(1, 8), "undo slash command restores the query")
        command.redo()
        check(command.blocks[0].type == .divider && selected(2, 0), "redo slash command returns to text")

        let longPage = show((1...80).map { Block(.paragraph, "Line \($0)") })
        place(80, 5, 2)
        type("last")
        place(1, 0)
        longPage.undo()
        check(selected(80, 5, 2), "undo scrolls back to a replaced selection off screen")
        place(1, 0)
        longPage.redo()
        check(selected(80, 9), "redo scrolls back to the end of the replacement")

        let folded = show([Block(.toggle, "T", props: BlockProps(collapsed: true)), line])
        place(2, 2).doCommand(by: #selector(NSResponder.insertTab(_:)))
        check(folded.blocks.hiddenIndexes.isEmpty && selected(2, 2), "Tab opens the toggle around the caret")
    }
}
#endif
