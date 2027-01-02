#if DEBUG || SELFTEST
import AppKit
import FlotionCore
import FlotionEditor

extension SelectionWindow {
    func checkTypedMarks(check: (Bool, String) -> Void, snapshot: (String, NSView?, URL?) -> Void) async {
        defer { orderOut(nil) }
        let url = "https://example.org"
        func type(_ source: String, in view: NSTextView) {
            for c in source { view.insertText(String(c), replacementRange: view.selectedRange()) }
        }
        let examples = [("**North**", TextRun("North", marks: .bold)), ("*South*", TextRun("South", marks: .italic)),
                        ("_East_", TextRun("East", marks: .italic)), ("`West`", TextRun("West", marks: .code)),
                        ("~~Bridge~~", TextRun("Bridge", marks: .strike)), ("[Map](" + url + ")", TextRun("Map", link: url))]
        for (source, expected) in examples {
            let state = show([Block()])
            type(source, in: place(1, 0))
            check(state.blocks[0].runs == [expected] && text(1).selectedRange() == NSRange(location: expected.text.utf16.count, length: 0),
                  "type " + source)
            type("!", in: text(1))
            check(state.blocks[0].runs == [expected, TextRun("!")], "type plain after " + source)
            state.undo()
            state.undo()
            check(state.blocks[0].runs == [TextRun(source)] && text(1).selectedRange().location == source.utf16.count,
                  "Undo restores " + source)
            type("!", in: text(1))
            check(state.blocks[0].runs == [TextRun(source + "!")], "keep literal after Undo " + source)
        }
        let page = show([Block()])
        type("Follow the **north** bank to the *old bridge*.", in: place(1, 0))
        type(" Turn ~~left~~ right. [Map](" + url + ")", in: text(1))
        makeFirstResponder(nil)
        displayIfNeeded()
        snapshot("typed", contentView, nil)
        check(page.blocks[0].runs.contains(TextRun("north", marks: .bold)), "marks within a sentence")
        for literal in ["snake_case_name", "2*3*4", "** word**", "**word **", "~~ ~~", "` word`", "`word `", "****", "[x](file:///tmp)"] {
            let state = show([Block()])
            type(literal, in: place(1, 0))
            check(state.blocks[0].runs == [TextRun(literal)], "literal " + literal)
        }
        let code = show([Block(type: .code)])
        let view = place(1, 0)
        type("**word**", in: view)
        view.toggleBold(nil)
        type("!", in: view)
        check(code.blocks[0].runs == [TextRun("**word**!")], "code block ignores marks")
        let punctuation = show([Block()])
        let sentence = place(1, 0)
        type("**It's -- here**", in: sentence)
        check(!sentence.isAutomaticQuoteSubstitutionEnabled && !sentence.isAutomaticDashSubstitutionEnabled &&
              punctuation.blocks[0].runs == [TextRun("It's -- here", marks: .bold)], "typed punctuation stays exact")
        let inline = show([Block()])
        let input = place(1, 0)
        input.toggleCode(nil)
        type("**word**", in: input)
        check(inline.blocks[0].runs == [TextRun("**word**", marks: .code)], "inline code stays literal")
        let ime = show([Block(.paragraph, "**字*")])
        let composing = place(1, 4)
        composing.setMarkedText("*", selectedRange: NSRange(location: 1, length: 0), replacementRange: composing.selectedRange())
        composing.insertText("*", replacementRange: composing.markedRange())
        check(ime.blocks[0].plainText == "**字**", "composition commit stays literal")
        let nested = show([Block(runs: [TextRun("**"), TextRun("Trail", marks: .italic, link: url), TextRun("*")])])
        type("*", in: place(1, 8))
        check(nested.blocks[0].runs == [TextRun("Trail", marks: [.italic, .bold], link: url)], "keep an existing link and mark")
        let runs = [TextRun("Weg ", marks: .bold), TextRun("straße", marks: .italic, link: url)]
        let sample = Block(runs: runs)
        for (action, first, second) in [(#selector(NSResponder.uppercaseWord(_:)), "WEG ", "STRASSE"),
                                       (#selector(NSResponder.lowercaseWord(_:)), "weg ", "straße"),
                                       (#selector(NSResponder.capitalizeWord(_:)), "Weg ", "Straße")] {
            let state = show([sample])
            let target = place(1, 0)
            target.setSelectedRange(NSRange(location: 0, length: sample.runs.utf16Count))
            target.doCommand(by: action)
            check(state.blocks[0].runs == [TextRun(first, marks: .bold), TextRun(second, marks: .italic, link: url)],
                  "keep marks and links on " + NSStringFromSelector(action))
            state.undo()
            check(state.blocks[0].runs == runs, "Undo " + NSStringFromSelector(action))
        }
        let state = show([sample, Block(.code, "literal"), Block(runs: [TextRun("here", marks: .bold)])])
        let target = place(1, 0)
        target.setSelectedRange(NSRange(location: 0, length: 3))
        func menu(_ name: String, _ expected: NSControl.StateValue, enabled: Bool = true) async {
            FormatMenu.shared.update(in: self)
            await Task.yield()
            let menu = NSApp.mainMenu?.item(withTitle: "Format")?.submenu
            if let menu { menu.delegate?.menuNeedsUpdate?(menu) }
            menu?.update()
            let item = menu?.item(withTitle: name)
            check(item?.state == expected && item?.isEnabled == enabled, "Format " + name + " state " + String(expected.rawValue) + " enabled " + String(enabled))
        }
        func shortcut(link: Bool) {
            let format = NSApp.mainMenu?.item(withTitle: "Format")?.submenu
            let view = NSApp.mainMenu?.item(withTitle: "View")?.submenu
            if let view { view.delegate?.menuNeedsUpdate?(view) }
            let search = view?.item(withTitle: "Search Pages")
            check(format?.item(withTitle: "Link…")?.keyEquivalent == (link ? "k" : "") &&
                  search?.keyEquivalent == (link ? "" : "k"), "Command-K belongs to " + (link ? "Link" : "Search Pages"))
        }
        await menu("Bold", .on)
        shortcut(link: true)
        target.setSelectedRange(NSRange(location: 0, length: 8))
        await menu("Italic", .mixed)
        target.controller?.selectPageRange(from: TextPoint(blockID: state.blocks[2].id, offset: 4),
                                           to: TextPoint(blockID: sample.id, offset: 0))
        await menu("Bold", .mixed)
        firstResponder?.doCommand(by: #selector(NSResponder.uppercaseWord(_:)))
        check(state.blocks.map(\.plainText) == ["WEG STRASSE", "literal", "HERE"], "change case across blocks")
        let codeView = place(2, 0)
        await menu("Bold", .off, enabled: false)
        state.focus = Focus(blockID: "", offset: 10)
        codeView.controller?.applyFocus()
        if let title = firstResponder as? BlockTextView, title.isTitle {
            type(" **title**", in: title)
            check(title.string.hasSuffix(" **title**"), "title stays literal")
            await menu("Inline Code", .off, enabled: false)
        } else { check(false, "title has focus") }
        let both = TextRun("Path", marks: [.code, .strike])
        show([Block(runs: [both, TextRun(" east")])])
        let marked = place(1, 0)
        marked.setSelectedRange(NSRange(location: 0, length: 4))
        await menu("Strikethrough", .on)
        await menu("Inline Code", .on)
        marked.setSelectedRange(NSRange(location: 0, length: 7))
        await menu("Strikethrough", .mixed)
        await menu("Inline Code", .mixed)
        marked.setSelectedRange(NSRange(location: 7, length: 0))
        await menu("Link…", .off, enabled: false)
        shortcut(link: false)
        makeFirstResponder(nil)
        await menu("Italic", .off, enabled: false)
        await menu("Link…", .off, enabled: false)
        FormatMenu.shared.update(in: NSApp.keyWindow)
    }
}
#endif
