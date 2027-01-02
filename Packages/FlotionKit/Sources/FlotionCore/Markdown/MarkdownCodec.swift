import Foundation
import Markdown

/// Converts between Flotion blocks and Markdown, the format LLMs read and write.
///
/// Blocks that Markdown lacks use these conventions:
///   toggle          `<details>` with a `<summary>` (`<details open>` when open); its contents are ordinary
///                   Markdown up to `</details>`
///   sub-page link   a paragraph holding only `[Title](flotion://page/<id>)`
///   empty paragraph `<!-- flotion:empty -->`
///   diagram         an HTML comment `<!-- flotion:diagram id=<id> -->`
public enum MarkdownCodec {
    public static let pageLinkPrefix = "flotion://page/"

    // MARK: Markdown → blocks

    public static func parse(_ markdown: String) -> [Block] {
        MarkdownReader(source: markdown.normalizedLineEndings).blocks()
    }

    fileprivate static let emptyParagraph = "<!-- flotion:empty -->"
    fileprivate static let tags: [String: Marks] = ["strong": .bold, "em": .italic, "del": .strike, "code": .code]
}

extension String {
    var normalizedLineEndings: String {
        guard utf8.contains(UInt8(ascii: "\r")) else { return self }
        return replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    }
}

final class MarkdownReader {
    private let source: String
    private lazy var lines = source.utf8.split(separator: 10, omittingEmptySubsequences: false)

    /// Clipboard input keeps visual line breaks and the starting number of a list.
    private let pasteStart: Int?

    init(source: String, pasteStart: Int? = nil) {
        self.source = source
        self.pasteStart = pasteStart
    }

    /// cmark columns count UTF-8 bytes. Formatting the AST would rewrite table spacing and image labels.
    private func original(_ node: any Markup) -> String {
        guard let range = node.range else { return node.format() }
        func index(_ point: Markdown.SourceLocation) -> String.Index? {
            guard lines.indices.contains(point.line - 1), point.column > 0 else { return nil }
            let line = lines[point.line - 1]
            return line.index(line.startIndex, offsetBy: point.column - 1, limitedBy: line.endIndex)
        }
        guard let start = index(range.lowerBound), let end = index(range.upperBound) else { return node.format() }
        let text = String(decoding: source.utf8[start..<end], as: UTF8.self)
        // The first row starts at the table's source column. Later rows include the
        // surrounding list's indentation, which the renderer will supply again.
        if node is Table, range.lowerBound.column > 1 {
            let margin = String(repeating: " ", count: range.lowerBound.column - 1)
            return text.replacingOccurrences(of: "\n" + margin, with: "\n")
        }
        return text
    }

    func isTable() -> Bool {
        let document = Document(parsing: source, options: .disableSmartOpts)
        guard document.childCount == 1, let table = document.child(at: 0) as? Table else { return false }
        return original(table) == source
    }

    func inlineRuns() -> [TextRun] {
        let document = Document(parsing: source, options: .disableSmartOpts)
        guard document.childCount == 1, let paragraph = document.child(at: 0) as? Paragraph else { return [] }
        return runs(of: paragraph)
    }

    func blocks(document: Document? = nil, depth: Int = 0) -> [Block] {
        var out: [Block] = []
        let document = document ?? Document(parsing: source, options: .disableSmartOpts)
        appendBlocks(document.children, depth: depth, into: &out)
        return out
    }

    /// Appends sibling blocks. A `<details>` among them opens a toggle, which holds the siblings after it up
    /// to its `</details>`: to Markdown the two tags are separate blocks with ordinary ones in between.
    private func appendBlocks(_ siblings: some Sequence<any Markup>, depth: Int, into out: inout [Block]) {
        var open = 0
        for node in siblings {
            if let html = node as? HTMLBlock, let pieces = togglePieces(in: html.rawHTML, isInside: open > 0) {
                for piece in pieces {
                    switch piece {
                    case .open(let title, let collapsed):
                        out.append(Block(type: .toggle, depth: depth + open, runs: titleRuns(title),
                                         props: BlockProps(collapsed: collapsed ? true : nil)))
                        open += 1
                    case .close:
                        open = max(0, open - 1)
                    case .markdown(let text):
                        out += MarkdownReader(source: text, pasteStart: pasteStart).blocks(depth: depth + open)
                    }
                }
            } else {
                appendBlock(node, depth: depth + open, into: &out)
            }
        }
    }

    private enum TogglePiece { case open(title: String, collapsed: Bool), close, markdown(String) }

    /// Splits raw HTML at its `<details>` tags. Nil when it has none, so other HTML is handled as before.
    private func togglePieces(in html: String, isInside: Bool) -> [TogglePiece]? {
        // A backslash before the tag is Markdown's way of writing it as text.
        let tag = /(\\?)<(\/?)details\b([^>]*)>(?:\s*<summary\b[^>]*>((?:\\[\s\S]|[^\\])*?)<\/summary>)?/.ignoresCase()
        let tags = html.matches(of: tag).filter { $0.1.isEmpty }
        guard let first = tags.first, first.2.isEmpty || isInside else { return nil }
        var out: [TogglePiece] = []
        var rest = html.startIndex
        func text(upTo end: String.Index) {
            let piece = html[rest..<end].trimmingCharacters(in: .whitespacesAndNewlines)
            if !piece.isEmpty { out.append(.markdown(piece)) }
        }
        for match in tags {
            text(upTo: match.range.lowerBound)
            if match.2.isEmpty {
                let isOpen = match.3.split(whereSeparator: { $0.isWhitespace || $0 == "=" || $0 == "/" }).contains { $0.lowercased() == "open" }
                out.append(.open(title: match.4.map(String.init) ?? "", collapsed: !isOpen))
            } else {
                out.append(.close)
            }
            rest = match.range.upperBound
        }
        text(upTo: html.endIndex)
        return out
    }

    /// A toggle's title is one line of inline Markdown, whatever it starts with: "1. Why?" is not a list.
    private func titleRuns(_ title: String) -> [TextRun] {
        let line = title.replacing(/\s*\n\s*/, with: " ").trimmingCharacters(in: .whitespaces)
            .replacing(/(\\*)<br\s*\/?>/.ignoresCase()) { match in
                match.1.count.isMultiple(of: 2) ? match.1 + "&#10;" : String(match.0)
            }
        // Text in front keeps Markdown from reading the line as a block; it is taken off again.
        var out = MarkdownReader(source: "x " + line).inlineRuns()
        guard !out.isEmpty else { return [] }
        out[0].text.removeFirst(min(2, out[0].text.count))
        return out.normalized()
    }

    private func appendBlock(_ node: any Markup, depth: Int, into out: inout [Block]) {
        switch node {
        case let heading as Heading:
            let type: BlockType = heading.level <= 1 ? .heading1 : heading.level == 2 ? .heading2 : .heading3
            out.append(Block(type: type, depth: depth, runs: runs(of: heading)))
        case let paragraph as Paragraph:
            if paragraph.childCount == 1, let link = paragraph.child(at: 0) as? Markdown.Link,
               let dest = link.destination, dest.hasPrefix(MarkdownCodec.pageLinkPrefix) {
                out.append(Block(type: .pageLink, depth: depth, runs: runs(of: link),
                                 props: BlockProps(targetPageID: String(dest.dropFirst(MarkdownCodec.pageLinkPrefix.count)))))
            } else {
                out.append(Block(type: .paragraph, depth: depth, runs: runs(of: paragraph)))
            }
        case let list as UnorderedList:
            for item in list.listItems { appendItem(item, type: .bullet, depth: depth, into: &out) }
        case let list as OrderedList:
            // The editor numbers consecutive items from one. Preserve the source
            // number in the label when a list restarts after e.g. a code sample.
            let start = Int(list.startIndex)
            let literal = pasteStart != nil && start != 1 && !(out.isEmpty && start == pasteStart)
            for (offset, item) in list.listItems.enumerated() {
                let i = out.count
                appendItem(item, type: .numbered, depth: depth, into: &out)
                if literal, out[i].type == .numbered {
                    out[i].type = .paragraph
                    out[i].runs = ([TextRun("\(start + offset). ")] + out[i].runs).normalized()
                }
            }
        case let quote as BlockQuote:
            if quote.childCount == 0 { out.append(Block(type: .quote, depth: depth)) }
            for child in quote.children {
                if let paragraph = child as? Paragraph {
                    out.append(Block(type: .quote, depth: depth, runs: runs(of: paragraph)))
                } else {
                    appendBlocks([child], depth: depth, into: &out)
                }
            }
        case let code as CodeBlock:
            var text = code.code
            if text.hasSuffix("\n") { text.removeLast() }
            out.append(Block(type: .code, depth: depth, runs: text.isEmpty ? [] : [TextRun(text)],
                             props: BlockProps(language: code.language.flatMap { $0.isEmpty ? nil : $0 })))
        case is ThematicBreak:
            out.append(Block(type: .divider, depth: depth))
        case let html as HTMLBlock:
            if html.rawHTML.trimmingCharacters(in: .whitespacesAndNewlines) == MarkdownCodec.emptyParagraph {
                out.append(Block(depth: depth))
            } else if let id = diagramID(in: html.rawHTML) {
                out.append(Block(type: .diagram, depth: depth, props: BlockProps(diagramID: id)))
            } else {
                let text = html.rawHTML.trimmingCharacters(in: .whitespacesAndNewlines)
                out.append(Block(.paragraph, text, depth: depth))
            }
        default:
            // Tables and anything else outside the v1 block set are kept as plain text.
            let text = original(node)
            if !text.isEmpty { out.append(Block(.paragraph, text, depth: depth)) }
        }
    }

    /// cmark-gfm looks for [x] anywhere on the line and misses boxes after a quote
    /// marker. The item's source column points at its own list marker, even when nested.
    private func taskState(_ item: ListItem) -> Bool? {
        guard let start = item.range?.lowerBound, lines.indices.contains(start.line - 1), start.column > 0 else {
            return item.checkbox.map { $0 == .checked }
        }
        let line = String(decoding: lines[start.line - 1].dropFirst(start.column - 1), as: UTF8.self)
        let marker = /(?:[-+*]|[0-9]{1,9}[.)])[ \t]+\[([ xX])\](?:[ \t]|$)/
        return line.prefixMatch(of: marker).map { $0.1 != " " }
    }

    private func appendItem(_ item: ListItem, type: BlockType, depth: Int, into out: inout [Block]) {
        let children = Array(item.children)
        let text = children.first as? Paragraph
        // cmark reads the empty label as inline HTML after a checkbox, and a block otherwise.
        let inline = text?.child(at: 0) as? InlineHTML
        let empty = text?.childCount == 1 && inline?.rawHTML == MarkdownCodec.emptyParagraph
        var label = empty ? [] : text.map { runs(of: $0) } ?? []
        let checked = item.checkbox != nil || label.first?.text.first == "[" ? taskState(item) : nil
        if checked != nil, item.checkbox == nil, !label.isEmpty {
            // Unrecognized boxes are still part of the first text node.
            label[0].text = String(label[0].text.dropFirst(3).drop { $0 == " " || $0 == "\t" })
            if label[0].text.isEmpty { label.removeFirst() }
        }
        out.append(Block(type: checked == nil ? type : .todo, depth: depth, runs: label, props: BlockProps(checked: checked)))
        let html = (children.first as? HTMLBlock)?.rawHTML.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasLabel = text != nil || html == MarkdownCodec.emptyParagraph
        appendBlocks(children.dropFirst(hasLabel ? 1 : 0), depth: depth + 1, into: &out)
    }

    private func runs(of node: any Markup) -> [TextRun] {
        var out: [TextRun] = []
        collect(node, marks: [], link: nil, into: &out)
        return out.normalized()
    }

    private func collect(_ node: any Markup, marks: Marks, link: String?, into out: inout [TextRun]) {
        // Only matched inline tags carry marks. Leave stray tags and other HTML as typed.
        var tags: [(name: String, index: Int)] = []
        for child in node.children {
            switch child {
            case let text as Markdown.Text:
                out.append(TextRun(text.string, marks: marks, link: link))
            case let strong as Strong:
                collect(strong, marks: marks.union(.bold), link: link, into: &out)
            case let emphasis as Emphasis:
                collect(emphasis, marks: marks.union(.italic), link: link, into: &out)
            case let strike as Strikethrough:
                collect(strike, marks: marks.union(.strike), link: link, into: &out)
            case let code as InlineCode:
                out.append(TextRun(code.code, marks: marks.union(.code), link: link))
            case let l as Markdown.Link:
                collect(l, marks: marks, link: l.destination ?? link, into: &out)
            case is SoftBreak:
                out.append(TextRun(pasteStart == nil ? " " : "\n", marks: marks, link: link))
            case is LineBreak:
                out.append(TextRun("\n", marks: marks, link: link))
            case is Markdown.Image:
                out.append(TextRun(original(child), marks: marks, link: link))
            case let html as InlineHTML:
                let tag = html.rawHTML
                if let open = tags.last, tag == "</\(open.name)>", let mark = MarkdownCodec.tags[open.name] {
                    tags.removeLast()
                    out[open.index].text = ""
                    for i in (open.index + 1)..<out.count { out[i].marks.insert(mark) }
                } else {
                    if let name = MarkdownCodec.tags.keys.first(where: { tag == "<\($0)>" }) {
                        tags.append((name, out.count))
                    }
                    out.append(TextRun(tag, marks: marks, link: link))
                }
            default:
                if let plain = child as? any PlainTextConvertibleMarkup {
                    out.append(TextRun(plain.plainText, marks: marks, link: link))
                }
            }
        }
    }

    private func diagramID(in html: String) -> String? {
        let marker = "flotion:diagram id="
        guard let r = html.range(of: marker) else { return nil }
        let id = html[r.upperBound...].prefix { $0.isLetter || $0.isNumber || $0 == "-" }
        return id.isEmpty ? nil : String(id)
    }
}

extension MarkdownCodec {
    // MARK: Blocks → Markdown

    public static func render(_ blocks: [Block]) -> String {
        render(blocks[...], base: 0, margin: "")
    }

    /// Renders blocks `base` levels deep as if they were at the left edge, each line starting with `margin`.
    private static func render(_ blocks: ArraySlice<Block>, base: Int, margin: String) -> String {
        var out = ""
        var previous: Block?
        var lastListDepth = -1
        var counters: [Int: Int] = [:]

        var next = blocks.startIndex
        while next < blocks.endIndex {
            let i = next
            var block = blocks[i]
            for index in block.runs.indices {
                block.runs[index].text = block.runs[index].text.normalizedLineEndings
            }
            next += 1
            let isList = block.type == .bullet || block.type == .numbered || block.type == .todo
            // A block can only be nested one level below the nearest list item above it.
            let depth = min(block.depth - base, lastListDepth + 1)
            let indent = margin + String(repeating: "    ", count: depth)

            if let previous {
                let prevIsList = previous.type == .bullet || previous.type == .numbered || previous.type == .todo
                // An empty marker cannot interrupt a paragraph. A dash even turns it into a heading.
                let emptyChild = block.runs.isEmpty && block.depth > previous.depth
                out += (isList && prevIsList && !emptyChild) ? "\n" : "\n\n"
            }

            if block.type == .numbered {
                counters[depth, default: 0] += 1
                counters = counters.filter { $0.key <= depth }
            } else {
                counters = counters.filter { $0.key < depth }
            }

            let text = block.type == .code ? "" : inline(block, indent: indent)
            switch block.type {
            case .paragraph: out += indent + (text.isEmpty ? emptyParagraph : text)
            case .heading1: out += indent + "# " + text
            case .heading2: out += indent + "## " + text
            case .heading3: out += indent + "### " + text
            case .bullet: out += indent + "- " + text
            case .numbered: out += indent + "\(counters[depth] ?? 1). " + text
            case .todo: out += indent + (block.props.checked == true ? "- [x] " : "- [ ] ") + text
            case .toggle:
                while next < blocks.endIndex, blocks[next].depth > block.depth { next += 1 }
                out += indent + (block.props.collapsed == true ? "<details>\n" : "<details open>\n")
                // A line break inside the title must not end the tag's own block.
                out += indent + "<summary>" + text + "</summary>\n\n"
                if next > i + 1 { out += render(blocks[i + 1..<next], base: block.depth + 1, margin: indent) + "\n\n" }
                out += indent + "</details>"
            case .quote: out += indent + "> " + text
            case .code:
                let body = block.plainText
                let fence = ticks(body, minimum: 3)
                let lines = body.split(separator: "\n", omittingEmptySubsequences: false).map { indent + $0 }
                out += indent + fence + (block.props.language ?? "") + "\n" + lines.joined(separator: "\n") + "\n" + indent + fence
            case .divider: out += indent + "---"
            case .pageLink:
                out += indent + "[\(escape(block.plainText.isEmpty ? "Untitled" : block.plainText))](\(pageLinkPrefix)\(block.props.targetPageID ?? ""))"
            case .diagram:
                out += indent + "<!-- flotion:diagram id=\(block.props.diagramID ?? "") -->"
            }

            // A blank line ends a list item with no content. Give an empty parent a label
            // so that its following blocks are still children instead of indented code.
            if isList, text.isEmpty, next < blocks.endIndex, blocks[next].depth > block.depth {
                out += emptyParagraph
            }
            lastListDepth = isList ? depth : depth - 1
            previous = block
        }
        return out
    }

    private static func ticks(_ text: String, minimum: Int) -> String {
        var width = minimum, count = 0
        for byte in text.utf8 {
            count = byte == UInt8(ascii: "`") ? count + 1 : 0
            width = max(width, count + 1)
        }
        return String(repeating: "`", count: width)
    }

    private static func codeSpan(_ text: String) -> String {
        // Code spans fold newlines into spaces. Literal summary tags and breaks
        // also need escaping before the toggle parser reads the surrounding HTML.
        if text.contains("\n") || (text.contains("<") && text.contains(/<(?:br\s*\/?|\/summary)>/.ignoresCase())) {
            return "<code>" + escape(text).replacingOccurrences(of: "\n", with: "&#10;") + "</code>"
        }
        let tick = ticks(text, minimum: 1)
        let trims = text.first == " " && text.last == " " && text.contains { $0 != " " }
        let pad = trims || text.first == "`" || text.last == "`" ? " " : ""
        return tick + pad + text + pad + tick
    }

    private static func destination(_ url: String) -> String {
        let escaped = url.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "<", with: "\\<").replacingOccurrences(of: ">", with: "\\>")
            .replacing(/&(?=#?[a-zA-Z0-9]+;)/, with: "&amp;")
        return url.contains(where: { $0.isWhitespace || $0 == "(" || $0 == ")" }) ? "<" + escaped + ">" : escaped
    }

    /// A span owns all consecutive runs sharing its mark. Open the longest first. When spans
    /// cross, the inner one ends at its parent's boundary and reopens on the other side.
    private static func spans(_ runs: ArraySlice<TextRun>, inside: Marks = [], linked: Bool = false, html: Bool = false) -> String {
        var rest = runs
        var out = ""
        while let run = rest.first {
            if !linked, let url = run.link {
                let label = rest.prefix { $0.link == url }
                if out.last == "!" { out.removeLast(); out += "\\!" }
                out += "[" + spans(label, linked: true, html: html) + "](" + destination(url) + ")"
                rest = rest[label.endIndex...]
                continue
            }

            var longest = rest.prefix(0)
            var mark: Marks = []
            for candidate in [Marks.bold, .italic, .strike] where !inside.contains(candidate) && run.marks.contains(candidate) {
                let span = rest.prefix { $0.marks.contains(candidate) && $0.link == run.link }
                if span.count > longest.count { longest = span; mark = candidate }
            }
            if !longest.isEmpty {
                let body = spans(longest, inside: inside.union(mark), linked: linked, html: html)
                if html {
                    let tag = mark == .bold ? "strong" : mark == .italic ? "em" : "del"
                    out += "<\(tag)>\(body)</\(tag)>"
                } else {
                    // A close immediately followed by another open must not become one run of stars.
                    let star = out.last == "*" ? "_" : "*"
                    let delimiter = mark == .strike ? "~~" : mark == .bold ? star + star : star
                    out += delimiter + body + delimiter
                }
                rest = rest[longest.endIndex...]
            } else {
                out += run.marks.contains(.code) ? codeSpan(run.text) : escape(run.text)
                rest = rest.dropFirst()
            }
        }
        return protectEdges(out)
    }

    /// CommonMark strips spaces at line boundaries and forbids whitespace touching the
    /// inside of an emphasis delimiter. One character reference protects the entire edge.
    private static func protectEdges(_ text: String) -> String {
        func entity(_ character: Character) -> String {
            character.unicodeScalars.map { "&#\($0.value);" }.joined()
        }
        var result = text
        if let first = result.first, first.isWhitespace {
            result = entity(first) + result.dropFirst()
        }
        if let last = result.last, last.isWhitespace {
            result = result.dropLast() + entity(last)
        }
        return result
    }

    private static func inline(_ block: Block, indent: String) -> String {
        let runs = block.runs.normalized()
        guard !runs.isEmpty else { return "" }
        // A table is stored as one plain paragraph. Emit its source, without hard breaks.
        if block.type == .paragraph, runs.isPlain, let source = runs.first?.text,
           source.contains("|"), source.contains("\n"), MarkdownReader(source: source).isTable() {
            return source.replacingOccurrences(of: "\n", with: "\n" + indent)
        }
        var text = spans(runs[...])
        // Let the same CommonMark parser check left/right flanking and the rule of three.
        // At ambiguous boundaries (a**!**b), paired inline HTML preserves the exact range.
        if runs.count > 1, runs.contains(where: { !$0.marks.isEmpty }),
           MarkdownReader(source: text.replacingOccurrences(of: "\n", with: "&#10;")).inlineRuns() != runs {
            text = spans(runs[...], html: true)
        }
        switch block.type {
        case .heading1, .heading2, .heading3:
            if text.last == "#", text.contains(/(?:^|\s)#+$/) { text.removeLast(); text += "\\#" }
            return text.replacingOccurrences(of: "\n", with: "&#10;")
        case .toggle: return text.replacingOccurrences(of: "\n", with: "<br>")
        default:
            if !text.contains("\n") { return escapeLineStart(text) }
            let prefix = block.type == .quote ? "> " : ""
            return text.split(separator: "\n", omittingEmptySubsequences: false)
                .map { escapeLineStart(protectEdges(String($0))) }
                .joined(separator: "\\\n" + indent + prefix)
        }
    }

    private static let inlineSyntax = Set("\\`[]~*_<&".utf8)

    // At line or span edges whitespace can become an entity. Only interior whitespace
    // reliably keeps a literal star from opening or closing emphasis.
    private static func interiorSpace(_ space: Character?, beyond: Character?) -> Bool {
        guard let space, let beyond else { return false }
        return space.isWhitespace && !space.isNewline && !beyond.isNewline
    }

    private static func escape(_ text: String) -> String {
        guard text.utf8.contains(where: inlineSyntax.contains) else { return text }
        var out = ""
        out.reserveCapacity(text.utf8.count)
        for i in text.indices {
            let ch = text[i]
            switch ch {
            case "\\", "`", "[", "]", "~": out.append("\\")
            case "*", "_", "<", "&":
                let next = text[text.index(after: i)...]
                let before = i == text.startIndex ? nil : text[text.index(before: i)]
                switch ch {
                case "*" where interiorSpace(before, beyond: text[..<i].dropLast().last)
                            && interiorSpace(next.first, beyond: next.dropFirst().first): break
                case "_" where before?.isLetter == true && next.first?.isLetter == true: break
                case "<" where next.first?.isWhitespace != false: break
                case "&" where !next.starts(with: /#?[a-zA-Z0-9]+;/): break
                default: out.append("\\")
                }
            default: break
            }
            out.append(ch)
        }
        return out
    }

    /// A hard break does not prevent the next line from starting a new Markdown block.
    private static func escapeLineStart(_ text: String) -> String {
        guard let first = text.first else { return text }
        // A delimiter row can consume the preceding hard break as part of a GFM table.
        if first == "|" || first == "-" || first == ":",
           text.contains("|"), text.contains("-"), text.wholeMatch(of: /[|:\- \t]+/) != nil {
            return "\\" + text
        }
        if first == ">" || first == "#" || first == "+" || first == "-" || first == "=" || first == "*" {
            if text.starts(with: /(?:>|#{1,6}(?:\s|$)|[-+*](?:\s|$)|[-=][-= \t]*$)/) { return "\\" + text }
        } else if first.isNumber, let match = text.prefixMatch(of: /([0-9]{1,9})[.)](?:\s|$)/) {
            return String(match.1) + "\\" + text[match.1.endIndex...]
        }
        return text
    }
}
