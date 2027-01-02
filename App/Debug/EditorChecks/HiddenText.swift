#if DEBUG || SELFTEST
import AppKit
import FlotionCore
import FlotionEditor

extension SelfTest {
    static func checkHiddenText(in window: NSWindow, check: (Bool, String) -> Void, snapshot: (String, NSView?, URL?) -> Void) {
        let editor = EditorController()
        let table = editor.table
        editor.scrollView.frame = NSRect(x: 0, y: 0, width: 800, height: 360)
        window.contentView?.addSubview(editor.scrollView)
        defer { editor.scrollView.removeFromSuperview() }

        func show(_ blocks: [Block]) -> EditorState {
            window.makeFirstResponder(table)
            let state = EditorState(pageID: "p", blocks: blocks)
            editor.show(state, title: "Channel survey", editedAt: nil)
            editor.scrollView.layoutSubtreeIfNeeded()
            return state
        }
        func cell(_ row: Int) -> NSView? {
            table.scrollRowToVisible(row)
            table.layoutSubtreeIfNeeded()
            return table.view(atColumn: 0, row: row, makeIfNecessary: true)
        }
        func fits(_ action: String) {
            guard let view = (cell(1) as? TextBlockCell)?.blockTextView else { return check(false, action) }
            view.superview?.layoutSubtreeIfNeeded()
            let height = RichText.height(of: view.attributedString(), width: view.bounds.width, lineHeight: view.blockStyle.lineHeight)
            check(view.bounds.height == height, "\(action) fits the text, got \(view.bounds.height) pt for \(height) pt")
        }

        let prose = "Below the footbridge the river widens and the water slows. Sand collects on the inside of the bend while the outer bank erodes. "
        let first = Block(.paragraph, "River")
        let next = Block(.paragraph, String(repeating: prose, count: 3))
        let joined = show([first, next, Block(.paragraph, "Friday")])
        _ = cell(1)
        joined.deleteBackwardAtStart(next.id)
        fits("join")
        snapshot("editor-join", editor.scrollView, nil)
        joined.undo()
        fits("undo join")
        joined.redo()
        fits("redo join")
        let split = show(joined.blocks)
        _ = cell(1)
        split.split(first.id, at: 5)
        fits("split")
        snapshot("editor-split", editor.scrollView, nil)
        split.undo()
        fits("undo split")
        split.redo()
        fits("redo split")
        split.setType(.heading1, for: first.id)
        fits("heading")
        split.undo()
        fits("undo heading")

        let indented = show([Block(.paragraph, String(repeating: prose, count: 7))])
        _ = cell(1)
        var remote = indented.blocks
        remote[0].depth = 6
        indented.applyRemote(remote)
        fits("changed depth")

        let numbered = show([Block(.numbered, "A"), Block(.bullet, "Detail", depth: 1), Block(.numbered, "B")])
        _ = cell(3)
        numbered.deleteBackwardAtStart(numbered.blocks[0].id)
        let label = cell(3)?.subviews.compactMap { $0 as? NSTextField }.first
        check(label?.stringValue == "1.", "numbering restarts after nested items, got \(label?.stringValue ?? "no label")")
        snapshot("editor-number", editor.scrollView, nil)

        let divider = show([Block(.paragraph, ""), Block(.paragraph, "tail")])
        guard let view = (cell(1) as? TextBlockCell)?.blockTextView else { return check(false, "divider fixture") }
        window.makeFirstResponder(view)
        view.insertText("/", replacementRange: view.selectedRange())
        view.insertText("divider", replacementRange: view.selectedRange())
        view.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        check(cell(1) is StaticBlockCell, "slash divider replaces the text cell")
        let target = window.firstResponder as? BlockTextView
        target?.insertText("secret", replacementRange: NSRange(location: 0, length: 0))
        check(divider.blocks.map(\.plainText) == ["", "secrettail"], "typing after a divider stays visible, got \(divider.blocks.map(\.plainText))")
        snapshot("editor-divider", editor.scrollView, nil)
    }
}
#endif
