import FlotionCore
import FlotionEditor
import Foundation
import Testing

@Suite struct PageFindTests {
    @Test func pageOrderAndOriginalRanges() {
        let blocks = [
            Block(type: .paragraph, runs: [TextRun("🌱 Ca"), TextRun("fe\u{301}", marks: .bold)]),
            Block(.toggle, "Closed", props: BlockProps(collapsed: true)),
            Block(.code, "CAFÉ\ncafe", depth: 1),
            Block(type: .diagram, props: BlockProps(diagramID: "map")),
            Block(.divider, "cafe"),
        ]
        let matches = findInPage("café", title: "Cafe", blocks: blocks) { $0 == "map" ? "A café" : nil }
        #expect(matches.map(\.blockIndex) == [-1, 0, 2, 2, 3])
        #expect(matches.map(\.range) == [NSRange(location: 0, length: 4), NSRange(location: 3, length: 5),
                                         NSRange(location: 0, length: 4), NSRange(location: 5, length: 4),
                                         NSRange(location: 2, length: 4)])
        #expect(matches.first?.blockID == "")
        #expect(matches.last?.blockID == blocks[3].id)
    }

    @Test func literalAndNonOverlapping() {
        let blocks = [Block(.quote, "aaaaa"), Block(.heading1, "A.B a.b")]
        #expect(findInPage("", title: "a", blocks: blocks).isEmpty)
        #expect(findInPage("aa", title: "", blocks: blocks).map(\.range.location) == [0, 2])
        #expect(findInPage("a.b", title: "", blocks: blocks).map(\.range.location) == [0, 4])
        #expect(findInPage("aA.", title: "", blocks: blocks).isEmpty)
    }
}
