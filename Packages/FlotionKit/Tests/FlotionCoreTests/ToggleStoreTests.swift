import Foundation
import Testing
@testable import FlotionCore

/// `type@depth text`, with `closed` toggles marked.
private func shape(_ blocks: [Block]) -> [String] {
    blocks.map { "\($0.type.rawValue)@\($0.depth) \($0.plainText)" + ($0.props.collapsed == true ? " (closed)" : "") }
}

@Suite struct ToggleMarkdownTests {
    @Test func togglesRoundTrip() {
        let blocks = [
            Block(.bullet, "item"),
            Block(type: .toggle, depth: 1, runs: [TextRun("1. Why "), TextRun("bold", marks: .bold), TextRun("?\nSecond <line>")], props: BlockProps(collapsed: true)),
            Block(.paragraph, "answer with </details> in it", depth: 2),
            Block(.bullet, "point", depth: 2),
            Block(.bullet, "nested", depth: 3),
            Block(.toggle, "inner", depth: 2),
            Block(.code, "<details>\n\n</details>", depth: 3),
            Block(.toggle, "", depth: 1),
            Block(.paragraph, "end"),
        ]
        let markdown = MarkdownCodec.render(blocks)
        let parsed = MarkdownCodec.parse(markdown)
        #expect(shape(parsed) == shape(blocks), "markdown was:\n\(markdown)")
        #expect(parsed[1].runs == blocks[1].runs)
    }

    @Test func detailsAsOtherToolsWriteThem() {
        #expect(shape(MarkdownCodec.parse("<details>\n<summary>Q</summary>\nAnswer\n</details>\nNext")) == ["toggle@0 Q (closed)", "paragraph@1 Answer", "paragraph@0 Next"]
            || shape(MarkdownCodec.parse("<details>\n<summary>Q</summary>\nAnswer\n</details>\n\nNext")) == ["toggle@0 Q (closed)", "paragraph@1 Answer", "paragraph@0 Next"])
        #expect(shape(MarkdownCodec.parse("<DETAILS open=\"\"><summary class=\"a\">Q</summary>\n\n- a\n- b\n\n</DETAILS>\n\nNext"))
            == ["toggle@0 Q", "bullet@1 a", "bullet@1 b", "paragraph@0 Next"])
        #expect(shape(MarkdownCodec.parse("<details>\n<summary>A</summary>\n\none\n\n</details>\n<details>\n<summary>B</summary>\n\ntwo\n\n</details>"))
            == ["toggle@0 A (closed)", "paragraph@1 one", "toggle@0 B (closed)", "paragraph@1 two"])
    }

    @Test func aStrayTagAndOtherHTMLStayText() {
        #expect(shape(MarkdownCodec.parse("</details>\n\nafter")) == ["paragraph@0 </details>", "paragraph@0 after"])
        #expect(MarkdownCodec.parse("<div>hi</div>").map(\.type) == [.paragraph])
    }
}

@Suite struct ToggleStoreTests {
    private func page() throws -> (Workspace, Page, [Block]) {
        let ws = try Workspace.temporary()
        let page = try ws.createPage(title: "Notes")
        let blocks = try ws.insertBlocks(pageID: page.id, [
            Block(.toggle, "t", props: BlockProps(collapsed: true)), Block(.paragraph, "a", depth: 1),
            Block(.paragraph, "b", depth: 1), Block(.paragraph, "end"),
        ])
        return (ws, page, blocks)
    }

    @Test func deletingAToggleDeletesItsContentsAndUndoRestoresThem() throws {
        let (ws, page, blocks) = try page()
        #expect(try ws.deleteBlock(id: blocks[0].id, context: ChangeContext(actor: "ai", turnID: "t")) == 3)
        #expect(shape(try ws.blocks(pageID: page.id)) == ["paragraph@0 end"])
        try ws.undo(turnID: "t")
        #expect(shape(try ws.blocks(pageID: page.id)) == shape(blocks))
    }

    @Test func contentAddedNearAToggleLeavesItWhole() throws {
        let (ws, page, blocks) = try page()
        try ws.insertBlocks(pageID: page.id, [Block(.paragraph, "below")], at: .after(blocks[0].id))
        try ws.insertBlocks(pageID: page.id, [Block(.paragraph, "inside")], at: .after(blocks[1].id))
        try ws.createDiagram(pageID: page.id, title: "d", format: .flow, source: "flow right\na: A", at: .after(blocks[1].id))
        #expect(shape(try ws.blocks(pageID: page.id)) == [
            "toggle@0 t (closed)", "paragraph@1 a", "diagram@1 ", "paragraph@1 inside", "paragraph@1 b", "paragraph@0 below", "paragraph@0 end",
        ])
    }

    @Test func rewritingATitleKeepsTheContentsAndWhetherItIsOpen() throws {
        let (ws, page, blocks) = try page()
        try ws.replaceBlock(id: blocks[0].id, with: MarkdownCodec.parse("<details open><summary>new</summary>\n\n</details>"))
        #expect(shape(try ws.blocks(pageID: page.id)).prefix(2) == ["toggle@0 new (closed)", "paragraph@1 a"])
    }

    @Test func foldingDoesNotChangeWhenAPageWasEdited() throws {
        let (ws, page, blocks) = try page()
        let before = try ws.requirePage(id: page.id).updatedAt
        var toggle = blocks[0]
        toggle.props.collapsed = nil
        try ws.saveEditorChanges(pageID: page.id, upserts: [toggle], deletes: [], isEdit: false)
        #expect(try ws.requirePage(id: page.id).updatedAt == before)
        #expect(try ws.block(id: toggle.id)?.props.collapsed == nil)
    }
}
