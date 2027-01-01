import FlotionCore
import Foundation

public extension ArraySlice where Element == Block {
    /// Endpoints use the UTF-16 offsets of the first and last block. A partial
    /// selection carries its inline styles, but not its heading or list marker.
    func copiedBlocks(from start: Int, to end: Int) -> [Block] {
        guard let first else { return [] }
        return indices.map { i in
            let block = self[i]
            let lower = i == startIndex ? start : 0
            let upper = i == endIndex - 1 ? end : block.runs.utf16Count
            let whole = lower == 0 && upper == block.runs.utf16Count
            let runs = block.runs.splitUTF16(at: upper).head.droppingUTF16Prefix(lower)
            return Block(type: whole ? block.type : .paragraph, depth: Swift.max(0, block.depth - first.depth),
                         runs: runs, props: whole ? block.props : BlockProps())
        }
    }
}

public extension Block {
    /// A blank line separates paragraphs. Keep single breaks, even CRLF, as
    /// supplied. A final newline (or blank line) is part of the pasted text.
    static func pastedParagraphs(_ text: String, marks: Marks, link: String?) -> [Block]? {
        guard text.contains("\n\n") || text.contains("\r\n\r\n") || text.contains("\r\r")
                || text.contains("\n ") || text.contains("\n\t") else { return nil }
        var blocks: [Block] = []
        var start = text.startIndex
        func paragraph(_ part: Substring) -> Block {
            Block(runs: [TextRun(String(part), marks: marks, link: link)])
        }
        for separator in text.ranges(of: /\R[ \t]*\R/) where separator.lowerBound > start && separator.upperBound < text.endIndex {
            blocks.append(paragraph(text[start..<separator.lowerBound]))
            start = separator.upperBound
        }
        guard !blocks.isEmpty else { return nil }
        blocks.append(paragraph(text[start...]))
        return blocks
    }
}
