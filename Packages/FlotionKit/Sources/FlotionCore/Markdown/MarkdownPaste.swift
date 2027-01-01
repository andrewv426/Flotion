import Foundation
import Markdown

extension MarkdownCodec {
    /// Nil means the pasteboard string should stay literal. Let the same parser that
    /// produces the blocks decide whether the delimiters actually match.
    public static func pastedMarkdown(_ text: String, startingAt number: Int = 1) -> [Block]? {
        guard text.utf8.contains(where: { "#*>_~`[|+-.)".utf8.contains($0) }) else { return nil }
        let source = text.normalizedLineEndings
        let document = Document(parsing: source, options: .disableSmartOpts)
        let lines = source.utf8.split(separator: 10, omittingEmptySubsequences: false)
        func line(_ n: Int) -> String {
            guard lines.indices.contains(n - 1) else { return "" }
            return String(decoding: lines[n - 1], as: UTF8.self)
        }
        func clear(_ node: any Markup) -> Bool {
            guard let range = node.range, range.lowerBound.column > 0, range.upperBound.column > 0 else { return false }
            let start = range.lowerBound
            let end = range.upperBound
            switch node {
            case is Table: return true
            case let heading as Heading:
                // A single hash beside ordinary lines is often a source comment.
                if line(start.line).trimmingCharacters(in: .whitespaces).hasPrefix("#"),
                   heading.level > 1 || (line(start.line - 1).allSatisfy(\.isWhitespace)
                       && line(start.line + 1).allSatisfy(\.isWhitespace)) { return true }
            case is BlockQuote:
                return line(start.line).prefixMatch(of: /[ ]*>[ \t]+\S/) != nil
            case is CodeBlock:
                // CommonMark also accepts an unterminated fence and indented source.
                guard end.line > start.line else { return false }
                let first = line(start.line).drop { $0 == " " }
                guard let tick = first.first, tick == "`" || tick == "~" else { return false }
                let fence = first.prefix { $0 == tick }
                let last = line(end.line).trimmingCharacters(in: .whitespaces)
                return fence.count >= 3 && last.count >= fence.count && last.allSatisfy { $0 == tick }
            case let list as OrderedList:
                if number > 1, list.startIndex == number, start.line == 1 { return true }
                fallthrough
            case is UnorderedList:
                if node.childCount > 1, node.children.contains(where: { $0.childCount > 0 }) { return true }
            case let item as ListItem:
                if item.checkbox != nil || item.childCount > 1 { return true }
            case let link as Markdown.Link:
                // Reject indexing and call syntax such as handlers[name](event).
                guard !link.plainText.isEmpty, let target = link.destination,
                      target.contains(where: { "/#.".contains($0) }) || target.prefixMatch(of: /[a-zA-Z][a-zA-Z0-9+.\-]*:/) != nil else { return false }
                let bytes = line(start.line).utf8
                let previous = String(decoding: bytes.prefix(start.column - 1), as: UTF8.self).last
                if let previous, previous.isLetter || previous.isNumber || "_)]".contains(previous) { return false }
                return bytes.dropFirst(start.column - 1).first == UInt8(ascii: "[")
            case is Strong, is Emphasis, is Strikethrough:
                guard let value = node as? any PlainTextConvertibleMarkup,
                      value.plainText.contains(where: { $0.isLetter || $0.isNumber }) else { return false }
                if line(start.line).utf8.dropFirst(start.column - 1).first == UInt8(ascii: "_"),
                   !value.plainText.contains(where: \.isWhitespace) { return false }
                // Intraword asterisks and path components are more often code or globs.
                let before = String(decoding: line(start.line).utf8.prefix(start.column - 1), as: UTF8.self)
                let after = String(decoding: line(end.line).utf8.dropFirst(end.column - 1), as: UTF8.self)
                func boundary(_ c: Character?) -> Bool {
                    guard let c else { return true }
                    return c.isWhitespace || (c.isPunctuation && !"/\\_".contains(c))
                }
                return boundary(before.last) && boundary(after.first)
            case is Paragraph: break
            default: return false
            }
            return node.children.contains(where: clear)
        }
        guard document.children.contains(where: clear) else { return nil }
        return MarkdownReader(source: source, pasteStart: number).blocks(document: document)
    }
}
