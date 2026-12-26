import Foundation
import Markdown

/// Converts between Flotion blocks and Markdown, the format LLMs read and write.
///
/// Blocks that Markdown lacks use these conventions:
///   toggle          `<details>` with a `<summary>` (`<details open>` when open); its contents are ordinary
///                   Markdown up to `</details>`
///   sub-page link   a paragraph holding only `[Title](flotion://page/<id>)`
///   diagram         an HTML comment `<!-- flotion:diagram id=<id> -->`
public enum MarkdownCodec {
    public static let pageLinkPrefix = "flotion://page/"

    // MARK: Markdown → blocks

    public static func parse(_ markdown: String) -> [Block] {
        var out: [Block] = []
        appendBlocks(Document(parsing: markdown, options: .disableSmartOpts).children, depth: 0, into: &out)
        return out
    }

    /// Appends sibling blocks. A `<details>` among them opens a toggle, which holds the siblings after it up
    /// to its `</details>`: to Markdown the two tags are separate blocks with ordinary ones in between.
    private static func appendBlocks(_ siblings: some Sequence<any Markup>, depth: Int, into out: inout [Block]) {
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
                        appendBlocks(Document(parsing: text, options: .disableSmartOpts).children, depth: depth + open, into: &out)
                    }
                }
            } else {
                appendBlock(node, depth: depth + open, into: &out)
            }
        }
    }

    private enum TogglePiece { case open(title: String, collapsed: Bool), close, markdown(String) }

    /// Splits raw HTML at its `<details>` tags. Nil when it has none, so other HTML is handled as before.
    private static func togglePieces(in html: String, isInside: Bool) -> [TogglePiece]? {
        // A backslash before the tag is Markdown's way of writing it as text.
        let tag = /(\\?)<(\/?)details\b([^>]*)>(?:\s*<summary\b[^>]*>([\s\S]*?[^\\]|)<\/summary>)?/.ignoresCase()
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
    private static func titleRuns(_ title: String) -> [TextRun] {
        let line = title.replacing(/\s*\n\s*/, with: " ").trimmingCharacters(in: .whitespaces)
            .replacing(/<br\s*\/?>/.ignoresCase(), with: "\\\n")
        // Text in front keeps Markdown from reading the line as a block; it is taken off again.
        guard !line.isEmpty, let paragraph = Document(parsing: "x " + line, options: .disableSmartOpts).child(at: 0) as? Paragraph else { return [] }
        var out = runs(of: paragraph)
        out[0].text.removeFirst(min(2, out[0].text.count))
        return out.normalized()
    }

    private static func appendBlock(_ node: any Markup, depth: Int, into out: inout [Block]) {
        switch node {
        case let heading as Heading:
            let type: BlockType = heading.level <= 1 ? .heading1 : heading.level == 2 ? .heading2 : .heading3
            out.append(Block(type: type, depth: depth, runs: runs(of: heading)))
        case let paragraph as Paragraph:
            if paragraph.childCount == 1, let link = paragraph.child(at: 0) as? Markdown.Link,
               let dest = link.destination, dest.hasPrefix(pageLinkPrefix) {
                out.append(Block(type: .pageLink, depth: depth, runs: runs(of: link),
                                 props: BlockProps(targetPageID: String(dest.dropFirst(pageLinkPrefix.count)))))
            } else {
                out.append(Block(type: .paragraph, depth: depth, runs: runs(of: paragraph)))
            }
        case let list as UnorderedList:
            for item in list.listItems { appendItem(item, type: .bullet, depth: depth, into: &out) }
        case let list as OrderedList:
            for item in list.listItems { appendItem(item, type: .numbered, depth: depth, into: &out) }
        case let quote as BlockQuote:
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
            if let id = diagramID(in: html.rawHTML) {
                out.append(Block(type: .diagram, depth: depth, props: BlockProps(diagramID: id)))
            } else {
                let text = html.rawHTML.trimmingCharacters(in: .whitespacesAndNewlines)
                out.append(Block(.paragraph, text, depth: depth))
            }
        default:
            // Tables and anything else outside the v1 block set are kept as plain text.
            let text = node.format().trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { out.append(Block(.paragraph, text, depth: depth)) }
        }
    }

    private static func appendItem(_ item: ListItem, type: BlockType, depth: Int, into out: inout [Block]) {
        let children = Array(item.children)
        let text = children.first as? Paragraph
        if let box = item.checkbox {
            out.append(Block(type: .todo, depth: depth, runs: text.map { runs(of: $0) } ?? [],
                             props: BlockProps(checked: text == nil ? nil : box == .checked)))
        } else {
            out.append(Block(type: type, depth: depth, runs: text.map { runs(of: $0) } ?? []))
        }
        appendBlocks(children.dropFirst(text == nil ? 0 : 1), depth: depth + 1, into: &out)
    }

    private static func runs(of node: any Markup) -> [TextRun] {
        var out: [TextRun] = []
        collect(node, marks: [], link: nil, into: &out)
        return out.normalized()
    }

    private static func collect(_ node: any Markup, marks: Marks, link: String?, into out: inout [TextRun]) {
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
                out.append(TextRun(" ", marks: marks, link: link))
            case is LineBreak:
                out.append(TextRun("\n", marks: marks, link: link))
            case let html as InlineHTML:
                out.append(TextRun(html.rawHTML, marks: marks, link: link))
            default:
                if let plain = child as? any PlainTextConvertibleMarkup {
                    out.append(TextRun(plain.plainText, marks: marks, link: link))
                }
            }
        }
    }

    private static func diagramID(in html: String) -> String? {
        let marker = "flotion:diagram id="
        guard let r = html.range(of: marker) else { return nil }
        let id = html[r.upperBound...].prefix { $0.isLetter || $0.isNumber || $0 == "-" }
        return id.isEmpty ? nil : String(id)
    }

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
            let block = blocks[i]
            next += 1
            let isList = block.type == .bullet || block.type == .numbered || block.type == .todo
            // A block can only be nested one level below the nearest list item above it.
            let depth = min(block.depth - base, lastListDepth + 1)
            let indent = margin + String(repeating: "    ", count: depth)

            if let previous {
                let prevIsList = previous.type == .bullet || previous.type == .numbered || previous.type == .todo
                out += (isList && prevIsList) ? "\n" : "\n\n"
            }

            if block.type == .numbered {
                counters[depth, default: 0] += 1
                counters = counters.filter { $0.key <= depth }
            } else {
                counters = counters.filter { $0.key < depth }
            }

            let text = inline(block.runs, indent: indent)
            switch block.type {
            case .paragraph: out += indent + escapeLineStart(text)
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
                out += indent + "<summary>" + text.replacingOccurrences(of: "\\\n" + indent, with: "<br>") + "</summary>\n\n"
                if next > i + 1 { out += render(blocks[i + 1..<next], base: block.depth + 1, margin: indent) + "\n\n" }
                out += indent + "</details>"
            case .quote: out += indent + "> " + text
            case .code:
                let body = block.plainText
                let fence = body.contains("```") ? "````" : "```"
                let lines = body.split(separator: "\n", omittingEmptySubsequences: false).map { indent + $0 }
                out += indent + fence + (block.props.language ?? "") + "\n" + lines.joined(separator: "\n") + "\n" + indent + fence
            case .divider: out += indent + "---"
            case .pageLink:
                out += indent + "[\(escape(block.plainText.isEmpty ? "Untitled" : block.plainText))](\(pageLinkPrefix)\(block.props.targetPageID ?? ""))"
            case .diagram:
                out += indent + "<!-- flotion:diagram id=\(block.props.diagramID ?? "") -->"
            }

            if isList { lastListDepth = depth } else if depth == 0 { lastListDepth = -1 }
            previous = block
        }
        return out
    }

    private static func inline(_ runs: [TextRun], indent: String) -> String {
        var out = ""
        for run in runs {
            if run.marks.contains(.code) {
                let tick = run.text.contains("`") ? "``" : "`"
                let pad = run.text.hasPrefix("`") || run.text.hasSuffix("`") ? " " : ""
                var piece = tick + pad + run.text + pad + tick
                if let link = run.link { piece = "[\(piece)](\(link))" }
                out += piece
                continue
            }
            // Emphasis markers must hug non-space text, so whitespace moves outside them.
            let lead = String(run.text.prefix { $0 == " " || $0 == "\n" })
            let trail = lead.count == run.text.count ? "" : String(run.text.reversed().prefix { $0 == " " || $0 == "\n" }.reversed())
            let core = String(run.text.dropFirst(lead.count).dropLast(trail.count))
            var piece = escape(core).replacingOccurrences(of: "\n", with: "\\\n" + indent)
            if !core.isEmpty {
                if run.marks.contains(.strike) { piece = "~~\(piece)~~" }
                if run.marks.contains(.italic) { piece = "*\(piece)*" }
                if run.marks.contains(.bold) { piece = "**\(piece)**" }
                if let link = run.link { piece = "[\(piece)](\(link))" }
            }
            out += hardBreaks(lead, indent) + piece + hardBreaks(trail, indent)
        }
        return out
    }

    private static func hardBreaks(_ s: String, _ indent: String) -> String {
        s.replacingOccurrences(of: "\n", with: "\\\n" + indent)
    }

    private static let specials: Set<Character> = ["\\", "*", "_", "`", "[", "]", "<", "~"]

    static func escape(_ text: String) -> String {
        var out = ""
        out.reserveCapacity(text.count)
        for ch in text {
            if specials.contains(ch) { out.append("\\") }
            out.append(ch)
        }
        return out
    }

    /// Stops ordinary paragraph text from being read as a heading, list, quote or rule.
    private static func escapeLineStart(_ text: String) -> String {
        guard let first = text.first else { return text }
        if first == "#" || first == ">" || first == "+" { return "\\" + text }
        if first == "-" || first == "=" { return "\\" + text }
        if first.isNumber {
            let digits = text.prefix { $0.isNumber }
            let rest = text.dropFirst(digits.count)
            if let mark = rest.first, mark == "." || mark == ")" {
                return digits + "\\" + rest
            }
        }
        return text
    }
}
