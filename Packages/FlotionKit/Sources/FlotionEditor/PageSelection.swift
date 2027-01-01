import FlotionCore
import Foundation

/// A position between characters. The offset uses the same UTF-16 units as NSTextView.
public struct TextPoint: Equatable, Sendable {
    public let blockID: String
    public let offset: Int

    public init(blockID: String, offset: Int) {
        self.blockID = blockID
        self.offset = offset
    }
}

/// Direction matters when extending a selection or restoring it with Undo.
public struct PageSelection: Equatable, Sendable {
    public let anchor: TextPoint
    public let end: TextPoint
    public var spansBlocks: Bool { anchor.blockID != end.blockID }

    init(anchor: TextPoint, end: TextPoint) {
        self.anchor = anchor
        self.end = end
    }

    init(_ focus: Focus) {
        anchor = TextPoint(blockID: focus.blockID, offset: focus.offset)
        end = TextPoint(blockID: focus.blockID, offset: focus.offset + focus.length)
    }

    var focus: Focus? {
        guard !spansBlocks else { return nil }
        return Focus(blockID: anchor.blockID, offset: min(anchor.offset, end.offset), length: abs(end.offset - anchor.offset))
    }
}

/// The selected slice in document order. Only the first and last rows can be partial.
public struct SelectedBlocks: Sendable {
    let rows: ArraySlice<Block>
    let following: Range<Int>
    public let start: Int
    public let end: Int

    /// Ready for copying. A partial toggle title leaves its hidden children out of the slice.
    public var blocks: ArraySlice<Block> {
        if following.lowerBound == rows.startIndex + 1 { return rows }
        var copy = rows.prefix(1)
        copy.append(contentsOf: rows[following])
        return copy
    }

    var indices: [Int] { [rows.startIndex] + following }

    func markedRuns(_ mark: Marks) -> [Int: [TextRun]] {
        var spans: [(index: Int, head: [TextRun], middle: [TextRun], tail: [TextRun])] = []
        for i in indices where rows[i].type.hasText && rows[i].type != .code {
            let lower = i == rows.startIndex ? start : 0
            let upper = i == rows.endIndex - 1 ? end : rows[i].runs.utf16Count
            guard lower < upper else { continue }
            let (head, rest) = rows[i].runs.splitUTF16(at: lower)
            let (middle, tail) = rest.splitUTF16(at: upper - lower)
            spans.append((i, head, middle, tail))
        }
        let remove = spans.allSatisfy { $0.middle.allSatisfy { $0.marks.contains(mark) } }
        var result: [Int: [TextRun]] = [:]
        for span in spans {
            var runs = span.middle
            for i in runs.indices {
                if remove { runs[i].marks.remove(mark) } else { runs[i].marks.insert(mark) }
            }
            result[span.index] = (span.head + runs + span.tail).normalized()
        }
        return result
    }
}

extension EditorState {
    public var selectedBlocks: SelectedBlocks? {
        guard let selection, selection.spansBlocks,
              let a = index(of: selection.anchor.blockID), let b = index(of: selection.end.blockID) else { return nil }
        let (start, end) = a < b ? (selection.anchor.offset, selection.end.offset) : (selection.end.offset, selection.anchor.offset)
        let first = min(a, b), last = max(a, b)
        //a hidden child can only be included along with its closed toggle
        let visibleFirst = visibleIndex(before: first + 1)
        let visibleLast = visibleIndex(before: last + 1)
        let includesChildren = visibleLast != last ||
            (blocks[last].props.collapsed == true && end == blocks[last].runs.utf16Count)
        let through = includesChildren ? blocks.contents(at: visibleLast).upperBound - 1 : last
        let lower = visibleFirst == first ? start : 0
        let partialToggle = lower > 0 && blocks[visibleFirst].props.collapsed == true
        let next = partialToggle ? blocks.contents(at: visibleFirst).upperBound : visibleFirst + 1
        return SelectedBlocks(rows: blocks[visibleFirst...through], following: next..<(through + 1),
                              start: lower, end: includesChildren ? blocks[through].runs.utf16Count : end)
    }

    func resolved(_ point: TextPoint) -> TextPoint? {
        guard let i = index(of: point.blockID) else { return nil }
        let block = blocks[i]
        let length = block.runs.utf16Count
        var offset = min(length, max(0, point.offset))
        if offset > 0, offset < length {
            offset = (block.plainText as NSString).rangeOfComposedCharacterSequence(at: offset).location
        }
        return TextPoint(blockID: block.id, offset: offset)
    }
}
