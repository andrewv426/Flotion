import Foundation
import Testing
import FlotionCore
import FlotionEditor

@Suite struct SlashMenuTests {
    private func session(_ text: String = "/", anchor: Int = 0, ai: Bool = true) -> SlashMenuSession {
        var s = SlashMenuSession(blockID: "b", anchor: anchor, commands: SlashMenu.commands(includingAI: ai))
        _ = s.update(text: text, caret: (text as NSString).length)
        return s
    }

    @Test func slashOpensOnlyAtTheStartOfAWord() {
        #expect(SlashMenu.opens(in: "/", slashAt: 0))
        #expect(SlashMenu.opens(in: "some text /", slashAt: 10))
        #expect(!SlashMenu.opens(in: "and/or", slashAt: 3))
        #expect(!SlashMenu.opens(in: "1/2", slashAt: 1))
        #expect(!SlashMenu.opens(in: "abc", slashAt: 1), "the character there is not a slash")
        #expect(!SlashMenu.opens(in: "/", slashAt: 4), "out of range")
    }

    @Test func emptyQueryListsEveryCommandWithAIFirst() {
        let s = session()
        #expect(s.matches.first?.action == .askAI)
        #expect(s.matches.count == SlashMenu.blockCommands.count + 1)
        #expect(session(ai: false).matches.first?.title == "Text")
    }

    @Test func aiAndClaudeStillFindTheAssistant() {
        for query in ["/ai", "/claude", "/assistant"] {
            #expect(session(query).selectedCommand?.action == .askAI, "\(query) finds the assistant")
        }
    }

    @Test func figureIsOfferedOnlyWhenTheAssistantCanEditPages() {
        var s = SlashMenuSession(blockID: "b", anchor: 0, commands: SlashMenu.commands(includingAI: true, figure: true))
        #expect(s.matches.map(\.action).prefix(2) == [.askAI, .figure])
        for query in ["/fig", "/diagram"] {
            _ = s.update(text: query, caret: (query as NSString).length)
            #expect(s.selectedCommand?.action == .figure, "\(query) finds the figure")
        }
        #expect(!SlashMenu.commands(includingAI: true).contains { $0.action == .figure })
    }

    @Test func filterRanksTitlePrefixThenWordThenKeyword() {
        #expect(session("/head").matches.map(\.title) == ["Heading 1", "Heading 2", "Heading 3"])
        #expect(session("/heading 2").matches.map(\.title) == ["Heading 2"])
        #expect(session("/h2").matches.map(\.title) == ["Heading 2"], "keywords match")
        #expect(session("/list").matches.map(\.title) == ["Bulleted list", "Numbered list", "To-do list"], "a later word matches")
        #expect(session("/todo").matches.first?.title == "To-do list")
        #expect(session("/LIST").matches.count == 3, "case does not matter")
        #expect(session("/zzz").matches.isEmpty)
    }

    @Test func typedRangeCoversTheSlashAndQuery() {
        let s = session("Intro /quo", anchor: 6)
        #expect(s.query == "quo")
        #expect(s.typedRange == 6..<10)
        #expect(s.selectedCommand?.title == "Quote")
    }

    @Test func menuClosesWhenTheSlashOrCaretGoes() {
        var s = session("/he")
        var stays = s.update(text: "he", caret: 2)
        #expect(!stays, "slash deleted")
        s = session("/he")
        stays = s.update(text: "/he", caret: 0)
        #expect(!stays, "caret moved before the slash")
        s = session("/he")
        stays = s.update(text: "/he", caret: 4)
        #expect(!stays, "caret past the end of the text")
        s = session("/")
        stays = s.update(text: "/ ", caret: 2)
        #expect(!stays, "a slash followed by a space is just a slash")
        s = session("/zzz")
        stays = s.update(text: "/zzz", caret: 4)
        #expect(stays, "no matches yet keeps the menu open to show so")
        stays = s.update(text: "/zzz ", caret: 5)
        #expect(!stays, "a space after a query with no matches closes it")
        s = session("/")
        stays = s.update(text: "/to-do list", caret: 11)
        #expect(stays, "spaces inside a matching query are fine")
    }

    @MainActor @Test func everyShortcutHintReallyConvertsTheLine() {
        for command in SlashMenu.blockCommands {
            guard let shortcut = command.shortcut, case .turnInto(let type) = command.action else { continue }
            let e = EditorState(pageID: "p", blocks: [Block(pageID: "p", type: .paragraph, position: 1024)])
            _ = e.setRuns([TextRun(shortcut)], for: e.blocks[0].id, caret: shortcut.utf16.count)
            #expect(e.blocks[0].type == type, "typing \(shortcut.debugDescription) should make a \(type.rawValue)")
            #expect(e.blocks[0].plainText.isEmpty, "the shortcut itself is removed")
        }
        #expect(SlashMenu.blockCommands.filter { $0.shortcut != nil }.count == 10, "every block type except plain text has a hint")
    }

    @Test func highlightWrapsAndResetsWhenTheQueryChanges() {
        var s = session("/head")
        s.move(1)
        #expect(s.selectedCommand?.title == "Heading 2")
        s.move(-2)
        #expect(s.selectedCommand?.title == "Heading 3", "wraps from the top to the bottom")
        s.move(1)
        #expect(s.selectedCommand?.title == "Heading 1", "wraps from the bottom to the top")
        s.move(1)
        _ = s.update(text: "/headi", caret: 6)
        #expect(s.selected == 0, "a new query starts at the best match")
        s.select(2)
        #expect(s.selectedCommand?.title == "Heading 3")
        s.select(10)
        #expect(s.selected == 2, "an index out of range is ignored")
    }
}
