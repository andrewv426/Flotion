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
            case is Markdown.Link, is Strong, is Emphasis, is Strikethrough, is InlineCode:
                return clearInline(node, first: line(start.line), last: line(end.line))
            case is Paragraph: break
            default: return false
            }
            return node.children.contains(where: clear)
        }
        guard document.children.contains(where: clear) else { return nil }
        return MarkdownReader(source: source, pasteStart: number).blocks(document: document)
    }

    /// TextKit reports UTF-16 offsets. The Markdown parser reports UTF-8 columns.
    public struct TypedInline {
        public let start: Int
        public let content: Range<Int>
        public let marks: Marks
        public let link: String?
    }

    public static func typedInline(in text: String, caret: Int) -> TypedInline? {
        guard caret > 0, caret <= text.utf16.count else { return nil }
        let end = String.Index(utf16Offset: caret, in: text)
        let prefix = text[..<end]
        let start = prefix.lastIndex(where: \.isNewline).map { text.index(after: $0) } ?? text.startIndex
        let line = String(text[start..<end])
        let document = Document(parsing: line, options: .disableSmartOpts)
        guard let paragraph = document.child(at: 0) as? Paragraph, paragraph.childCount > 0,
              let node = paragraph.child(at: paragraph.childCount - 1), let range = node.range,
              range.lowerBound.column > 0 else { return nil }
        let offset = range.lowerBound.column - 1
        let marks: Marks
        let opening: String
        var link: String?
        switch node {
        case is Strong: marks = .bold; opening = "**"
        case is Emphasis: marks = .italic; opening = line.last == "_" ? "_" : "*"
        case is Strikethrough: marks = .strike; opening = "~~"
        case is InlineCode: marks = .code; opening = "`"
        case let anchor as Markdown.Link:
            guard let destination = anchor.destination,
                  URLComponents(string: destination)?.scheme == nil || LinkAddress.url(destination) != nil else { return nil }
            link = destination
            marks = []
            opening = "["
        default: return nil
        }
        guard offset >= 0, offset < line.utf8.count else { return nil }
        let raw = String(decoding: line.utf8.dropFirst(offset), as: UTF8.self)
        let closing = link.map { "](" + $0 + ")" } ?? opening
        guard raw.hasPrefix(opening), raw.hasSuffix(closing), raw.count > opening.count + closing.count,
              line.utf8.prefix(offset).last != opening.utf8.first,
              clearInline(node, first: line, last: line, typed: true),
              boundary(text[end...].first) else { return nil }
        let inner = raw.dropFirst(opening.count).dropLast(closing.count)
        // CommonMark can read **word* as emphasis before the second closing star arrives.
        guard inner.first?.isWhitespace == false, inner.last?.isWhitespace == false,
              !(node is Emphasis && inner.first == opening.first) else { return nil }
        let lower = caret - raw.utf16.count
        return TypedInline(start: lower, content: (lower + opening.utf16.count)..<(caret - closing.utf16.count),
                           marks: marks, link: link)
    }

    /// These scripts commonly touch the delimiter without an intervening space.
    private static func eastAsian(_ c: Character?) -> Bool {
        guard let c, !c.isASCII else { return false }
        return String(c).wholeMatch(of: /[\p{Han}\p{Hiragana}\p{Katakana}\p{Hangul}ーＡ-Ｚａ-ｚ０-９]/) != nil
    }

    private static func boundary(_ c: Character?) -> Bool {
        guard let c else { return true }
        return c.isWhitespace || eastAsian(c) || (c.isPunctuation && !"/\\_".contains(c))
    }

    private static func clearInline(_ node: any Markup, first: String, last: String, typed: Bool = false) -> Bool {
        guard let range = node.range else { return false }
        let start = range.lowerBound.column - 1
        let previous = String(decoding: first.utf8.prefix(start), as: UTF8.self).last
        let delimiter = first.utf8.dropFirst(start).first
        if let link = node as? Markdown.Link {
            // Reject indexing and call syntax such as handlers[name](event).
            guard !link.plainText.isEmpty, let target = link.destination,
                  target.contains(where: { "/#.".contains($0) }) || target.prefixMatch(of: /[a-zA-Z][a-zA-Z0-9+.\-]*:/) != nil else { return false }
            if let previous, !eastAsian(previous), previous.isLetter || previous.isNumber || "_)]".contains(previous) { return false }
            return delimiter == UInt8(ascii: "[")
        }
        guard boundary(previous) else { return false }
        if node is InlineCode {
            if typed { return true }
            // Standalone backticks remain weak evidence on paste, except next to unspaced text.
            let next = String(decoding: last.utf8.dropFirst(range.upperBound.column - 1), as: UTF8.self).first
            return boundary(next) && (eastAsian(previous) || eastAsian(next))
        }
        guard let value = node as? any PlainTextConvertibleMarkup,
              value.plainText.contains(where: { $0.isLetter || $0.isNumber }) else { return false }
        // Typing a closing underscore is explicit. A pasted identifier needs stronger evidence.
        if !typed, delimiter == UInt8(ascii: "_"), !value.plainText.contains(where: \.isWhitespace) { return false }
        let after = String(decoding: last.utf8.dropFirst(range.upperBound.column - 1), as: UTF8.self)
        return boundary(after.first)
    }
}
