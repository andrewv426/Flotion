import FlotionCore
import Foundation

public struct PageMatch: Equatable, Sendable {
    /// The title precedes block zero. The ID keeps a match anchored when rows move.
    public let blockIndex: Int
    public let blockID: String
    public let range: NSRange
}

/// Search the source text, including folded rows. Keep offsets in the original UTF-16
/// string so they can be used directly by the editor, even for decomposed accents.
public func findInPage(_ query: String, title: String, blocks: [Block],
                       caption: (String) -> String? = { _ in nil }) -> [PageMatch] {
    guard !query.isEmpty else { return [] }
    var matches: [PageMatch] = []
    func search(_ text: String, index: Int, id: String) {
        let source = text as NSString
        var rest = NSRange(location: 0, length: source.length)
        while rest.length > 0 {
            let found = source.range(of: query, options: [.caseInsensitive, .diacriticInsensitive], range: rest)
            guard found.length > 0 else { break }
            matches.append(PageMatch(blockIndex: index, blockID: id, range: found))
            rest = NSRange(location: NSMaxRange(found), length: source.length - NSMaxRange(found))
        }
    }
    search(title, index: -1, id: "")
    for (index, block) in blocks.enumerated() {
        if block.type.hasText {
            search(block.plainText, index: index, id: block.id)
        } else if block.type == .diagram, let id = block.props.diagramID, let text = caption(id) {
            search(text, index: index, id: block.id)
        }
    }
    return matches
}
