#if DEBUG || SELFTEST
import AppKit
import FlotionCore
import FlotionEditor

extension SelfTest {
    static func checkClipboard(in window: NSWindow, check: (Bool, String) -> Void, snapshot: (String, NSView?, URL?) -> Void) {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let editor = EditorController()
        let table = editor.table
        editor.scrollView.frame = NSRect(x: 0, y: 0, width: 740, height: 410)
        window.contentView?.addSubview(editor.scrollView)
        defer { editor.scrollView.removeFromSuperview() }
        func show(_ block: Block = Block()) -> EditorState {
            window.makeFirstResponder(table)
            let state = EditorState(pageID: "p", blocks: [block])
            editor.show(state, title: "Field notes", editedAt: nil)
            editor.scrollView.layoutSubtreeIfNeeded()
            return state
        }
        func place(_ row: Int = 1, _ offset: Int = 0, _ length: Int = 0) -> BlockTextView {
            table.scrollRowToVisible(row)
            table.layoutSubtreeIfNeeded()
            let cell = table.view(atColumn: 0, row: row, makeIfNecessary: true)
            let view = row == 0 ? (cell as! TitleCell).textView : (cell as! TextBlockCell).blockTextView
            window.makeFirstResponder(view)
            view.setSelectedRange(NSRange(location: offset, length: length))
            return view
        }
        func load(_ source: String) {
            board.clearContents()
            board.setString(source, forType: .string)
        }
        func paste(_ view: BlockTextView) {
            check(view.readSelection(from: board, type: .string), "paste from private board")
        }
        func selected(_ id: String, _ offset: Int, _ length: Int = 0) -> Bool {
            guard let view = window.firstResponder as? BlockTextView else { return false }
            return view.blockID == id && view.selectedRange() == NSRange(location: offset, length: length)
                && !view.visibleRect.isEmpty
        }

        let state = show()
        load("## Trail plan\n\nPack **water**\nand a map.\n\n- [x] Boots\n- [ ] Lunch\n\n> Start early")
        board.setString("<p>HTML alternative</p>", forType: .html)
        paste(place())
        check(state.blocks.map(\.type) == [.heading2, .paragraph, .todo, .todo, .quote]
              && state.blocks[1].plainText == "Pack water\nand a map." && state.blocks[2].props.checked == true,
              "paste headings, soft breaks, tasks and quote")
        check(selected(state.blocks.last!.id, 11), "caret at the end of the pasted quote")
        editor.scrollView.layoutSubtreeIfNeeded()
        snapshot("paste-note", editor.scrollView, nil)
        state.undo()
        check(state.blocks.count == 1 && state.blocks[0].runs.isEmpty && selected(state.blocks[0].id, 0), "undo entire note")

        for text in [">> file", "/", "1. hello", "- option", "a\r\nb\r\n", "Z\n\n"] {
            let literal = show()
            load(text)
            paste(place())
            check(literal.blocks.count == 1 && literal.blocks[0].type == .paragraph && literal.blocks[0].plainText == text
                  && selected(literal.blocks[0].id, text.utf16.count), "literal paste \(text.debugDescription)")
        }

        let code = show(Block(.code, ""))
        load("# Heading\n\n**text**")
        paste(place())
        check(code.blocks.count == 1 && code.blocks[0].plainText == "# Heading\n\n**text**", "paste into code is literal")
        let title = place(0, 0, 5)
        paste(title)
        check(title.string == "# Heading\n\n**text** notes", "paste into title is literal")

        let source = show()
        load("- one\n- two")
        board.setString("{}", forType: .init("com.microsoft.VSCode.editorData"))
        paste(place())
        check(source.blocks.count == 1 && source.blocks[0].plainText == "- one\n- two", "VS Code metadata wins over Markdown")

        let link = TextRun("map", marks: .bold, link: "https://example.org/trail")
        for type in [BlockType.heading2, .code] {
            _ = show(Block(type, "copy"))
            let view = place(1, 0, 4)
            check(view.writeSelection(to: board, types: view.writablePasteboardTypes)
                  && board.string(forType: .string) == "copy", "copy \(type) without Markdown syntax")
        }
        check(Clipboard.write([Block(.heading2, "Title"), Block(.bullet, "item")], to: board)
              && board.string(forType: .string) == "## Title\n\n- item", "multi-block copy uses Markdown")
        for offset in [0, 1, 3] {
            for text in ["X", "X\n\nY"] {
                for match in [false, true] {
                    let linked = show(Block(runs: [link]))
                    load(text)
                    let view = place(1, offset)
                    let ok = view.paste(from: board, matchingStyle: match)
                    let pasted = linked.blocks.flatMap(\.runs).filter { $0.text.contains("X") || $0.text.contains("Y") }
                    check(ok && !pasted.isEmpty && pasted.allSatisfy { $0.link == (offset == 1 ? link.link : nil) },
                          "link boundary \(offset), match \(match), \(text.debugDescription)")
                }
            }
        }
        let copied = show(Block(type: .bullet, runs: [TextRun("See "), link]))
        let original = place(1, 4, 3)
        board.clearContents()
        check(original.writeSelection(to: board, types: original.writablePasteboardTypes), "copy linked text")
        check(board.string(forType: .string) == "map", "partial copy exports the exact label")
        let rich = board.data(forType: .rtf).flatMap { NSAttributedString(rtf: $0, documentAttributes: nil) }
        check(rich?.string == "map" && rich?.attribute(.link, at: 0, effectiveRange: nil) != nil, "RTF carries a live link")
        original.cut(to: board)
        check(copied.blocks[0].plainText == "See ", "cut removes only the selection")
        copied.undo()
        check(copied.blocks[0].runs.last == link && selected(copied.blocks[0].id, 4, 3), "undo cut restores selected link")
        let target = show()
        board.setString("decoy", forType: .string)
        paste(place())
        check(target.blocks[0].runs == [link], "native paste wins and restores marks")

        let whole = show(Block(type: .bullet, runs: [TextRun("See "), link]))
        let item = place(1, 0, 7)
        item.cut(to: board)
        check(board.string(forType: .string) == "See map"
              && whole.blocks[0].runs.isEmpty, "whole bullet cut exports just the text")
        let copiedItem = show()
        paste(place())
        check(copiedItem.blocks[0].type == .bullet && copiedItem.blocks[0].runs == [TextRun("See "), link],
              "native paste keeps the whole bullet")
        _ = show(Block(.heading1, "save # *file*"))
        let part = place(1, 5, 8)
        check(part.writeSelection(to: board, types: part.writablePasteboardTypes)
              && board.string(forType: .string) == "# *file*", "part of a plain line copies verbatim")
        let plain = show()
        board.setString("{}", forType: .init("com.microsoft.VSCode.editorData"))
        paste(place())
        check(plain.blocks[0].type == .paragraph && plain.blocks[0].runs == [TextRun("# *file*")],
              "native plain text beats both VS Code and Markdown")
        let edit = NSApp.mainMenu?.items.first(where: { $0.title == "Edit" })?.submenu
        let items = edit?.items.filter { $0.title == "Paste and Match Style" } ?? []
        check(items.count == 1 && items[0].keyEquivalent.lowercased() == "v"
              && items[0].keyEquivalentModifierMask == [.command, .option, .shift], "one Paste and Match Style shortcut")

        let match = show(Block(type: .paragraph, runs: [TextRun("a", marks: .italic)]))
        load("- one\n- two")
        let body = place(1, 1)
        Clipboard.matchStyle(in: window, from: board)
        check(match.blocks.count == 1 && match.blocks[0].runs == [TextRun("a- one\n- two", marks: .italic)],
              "match style reaches the body and inherits italic")
        check(selected(body.blockID, 12), "match style leaves the caret after the paste")
        let heading = place(0, 0, 5)
        Clipboard.matchStyle(in: window, from: board)
        check(heading.string == "- one\n- two notes" && selected("", 11), "match style reaches the title")
        match.undo()
        check(heading.string == "Field notes" && selected("", 0, 5), "undo paste in title restores selection")

        let middle = show(Block(type: .heading2, runs: [TextRun("Left🌱"), link]))
        load("sun\nrain\n\ncloud")
        paste(place(1, 4, 2))
        check(middle.blocks.map(\.plainText) == ["Leftsun\nrain", "cloudmap"] && middle.blocks[0].type == .heading2
              && middle.blocks.last?.runs.last == link && selected(middle.blocks.last!.id, 5),
              "plain paragraphs keep the heading, suffix and link")
        middle.undo()
        check(middle.blocks.count == 1 && selected(middle.blocks[0].id, 4, 2), "undo paste selects the emoji")
        let bulk = show()
        load((1...80).map { "- Item \($0)" }.joined(separator: "\n"))
        paste(place())
        check(bulk.blocks.count == 80 && selected(bulk.blocks.last!.id, 7), "paste scrolls to last bullet")

        let web = show()
        load("Field guide\nWatch the weather\nBoots")
        board.setString("<h2>Field guide</h2><p>Watch the <strong>weather</strong></p><ul><li>Boots</li></ul>", forType: .html)
        paste(place())
        check(web.blocks.map(\.type) == [.heading2, .paragraph, .bullet] && selected(web.blocks.last!.id, 5),
              "web paste in the editor ends after the list")
        editor.scrollView.layoutSubtreeIfNeeded()
        snapshot("paste-html", editor.scrollView, nil)
        web.undo()
        check(web.blocks.count == 1 && web.blocks[0].runs.isEmpty && selected(web.blocks[0].id, 0), "undo web paste")

        let chat = show()
        load("Use bold\npython\nCopy code\n# hi\nx = 1\nOne\nmore\nTwo")
        board.setString("""
            <meta charset="utf-8"><p>Use <strong>bold</strong></p><pre class="overflow"><div>
            <div>python</div><div><button>Copy code</button></div><div><code class="language-python"><span># hi</span>
            x = 1
            </code></div></div></pre>
            <ol><li><p>One</p><p>more</p></li><li><p>Two</p></li></ol>
            """, forType: .html)
        paste(place())
        check(chat.blocks.map(\.plainText) == ["Use bold", "# hi\nx = 1", "One", "more", "Two"]
              && chat.blocks[1].props.language == "python" && chat.listNumber(at: 4) == 2
              && selected(chat.blocks[4].id, 3), "web paste keeps chat code and numbers the second item 2")
        editor.scrollView.layoutSubtreeIfNeeded()
        snapshot("paste-chat", editor.scrollView, nil)

        let steps = show()
        load("Start here\n\nNext steps\nPrepare\nrun()\nCheck")
        board.setString("""
            <div>Start here<br></div><div><br></div><div>Next steps</div>
            <ol><li><p>Prepare</p><pre><code>run()</code></pre></li><li>Check</li></ol>
            """, forType: .html)
        paste(place())
        check(steps.blocks.map(\.plainText) == ["Start here", "", "Next steps", "Prepare", "run()", "Check"]
              && steps.blocks[4].depth == 1 && steps.listNumber(at: 5) == 2 && selected(steps.blocks[5].id, 5),
              "web paste preserves a blank line and continues numbering below nested code")
        editor.scrollView.layoutSubtreeIfNeeded()
        snapshot("paste-steps", editor.scrollView, nil)

        let docs = show()
        load("Plan the route\nCheck the weather\nPack water\nMeet at the trailhead")
        board.setString("""
            <b id="docs-internal-guid-1234" style="font-weight:normal">
            <ol><li><p>Plan the route</p></li>
                <ul><li><p>Check the weather</p></li><li><p>Pack water</p></li></ul>
                <li><p>Meet at the trailhead</p></li></ol></b>
            """, forType: .html)
        paste(place())
        check(docs.blocks.map(\.depth) == [0, 1, 1, 0] && docs.listNumber(at: 3) == 2,
              "Docs paste indents bullets and resumes numbering at 2")
        editor.scrollView.layoutSubtreeIfNeeded()
        snapshot("paste-docs", editor.scrollView, nil)

        let big = show()
        let lines = (1...5000).map { "line\($0)" }.joined(separator: "\n")
        load(lines)
        let destination = place()
        let start = CACurrentMediaTime()
        paste(destination)
        let ms = (CACurrentMediaTime() - start) * 1000
        check(big.blocks.count == 1 && big.blocks[0].plainText == lines && selected(big.blocks[0].id, lines.utf16.count),
              "5,000 lines complete and focused in \(ms) ms")
        #if !DEBUG
        check(ms < 100, "5,000 pasted lines under 100 ms")
        #endif
    }
}
#endif
