import FlotionCore
import FlotionEditor
import Testing

@MainActor @Suite struct LinkTests {
    @Test func addresses() {
        for address in ["https://example.org/a?b=c#here", "http://localhost:7070", "mailto:team@example.org"] {
            #expect(LinkAddress.url(address)?.absoluteString == address)
        }
        #expect(LinkAddress.url("example.org:8080/map")?.absoluteString == "https://example.org:8080/map")
        for bad in ["", "bad", "bad address", "https://", "javascript:alert(1)", "file:///tmp", "ftp://example.com",
                    "mailto:@", "example.org\nexample.com", "https://example.org:99999", "https://a..b"] {
            #expect(LinkAddress.url(bad) == nil)
        }
    }

    @Test func partialLinkBelowAFold() {
        var rows = [Block(.toggle, "More", props: BlockProps(collapsed: true)), Block(.paragraph, "Hidden", depth: 1),
                    Block(.code, "Keep"), Block(.divider, ""), Block(.paragraph, "🌱s")]
        for i in rows.indices { rows[i].position = Double(i + 1) * 1024 }
        let state = EditorState(pageID: "p", blocks: rows)
        state.select(from: TextPoint(blockID: rows[4].id, offset: 2), to: TextPoint(blockID: rows[0].id, offset: 1))
        let before = state.blocks, range = state.selection
        let url = "https://example.org"
        #expect(state.setLink(url))
        #expect(state.blocks.flatMap(\.runs).filter { $0.link == url }.plainText == "ore🌱")
        #expect(state.selection == range)
        state.undo()
        #expect(state.blocks == before && state.selection == range && !state.canUndo)
        state.redo()
        #expect(state.blocks[4].runs == [TextRun("🌱", link: url), TextRun("s")])
    }
}
