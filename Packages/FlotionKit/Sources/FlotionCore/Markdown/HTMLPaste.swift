import Foundation
import Markdown

/// Read a clipboard fragment as data. No web view, resource requests or CSS engine.
public enum HTMLPaste {
    public static func blocks(_ html: String, hasPlainText: Bool) -> [Block]? {
        guard let root = fragment(html) else { return nil }
        let reader = HTMLReader()
        reader.visit(root)
        reader.flush()
        if reader.blocks.isEmpty { return nil }
        // Some editors offer highlighted source as one preformatted run of
        // coloured spans. Keep the original indentation and line endings.
        if hasPlainText, reader.highlightedSource, reader.blocks.count == 1, let block = reader.blocks.first,
           block.type == .code || (block.type == .paragraph && block.runs.isPlain) { return nil }
        return reader.blocks
    }

    /// Keep the browser's nesting, including block elements inside pre. HTML
    /// repair can move those outside the pre and collapse the code's newlines.
    private static func fragment(_ source: String) -> HTMLNode? {
        let void: Set<String> = ["area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta",
                                 "param", "source", "track", "wbr"]
        let ignored: Set<String> = ["head", "style", "script", "noscript", "template", "iframe", "object", "svg", "button"]
        let root = HTMLNode("div")
        var parents: [HTMLNode] = []
        var current = root
        var rest = source[...]
        var hasElement = false
        var entities: [String: String] = [:]
        // Reuse CommonMark's HTML entity table. Only the isolated reference
        // goes through Markdown, so labels and code stay literal.
        func decoded(_ value: Substring) -> String {
            guard value.contains("&") else { return String(value) }
            return String(value).replacing(/&(?:[A-Za-z][A-Za-z0-9]{1,31}|#[0-9]{1,7}|#[xX][a-fA-F0-9]{1,6});/) { match in
                let key = String(match.0)
                if let cached = entities[key] { return cached }
                let document = Document(parsing: key, options: .disableSmartOpts)
                let text = (document.child(at: 0)?.child(at: 0) as? Markdown.Text)?.string ?? key
                entities[key] = text
                return text
            }
        }
        while !rest.isEmpty {
            let open = rest.firstIndex(of: "<") ?? rest.endIndex
            if open > rest.startIndex {
                current.children.append(HTMLNode("#text", text: decoded(rest[..<open])))
                rest = rest[open...]
                continue
            }
            if rest.hasPrefix("<!--") {
                guard let end = rest.range(of: "-->") else { return nil }
                rest = rest[end.upperBound...]
                continue
            }
            if let declaration = rest.prefixMatch(of: /<!doctype\s+html\s*>/.ignoresCase()) {
                rest = rest[declaration.range.upperBound...]
                continue
            }
            guard let tag = rest.prefixMatch(of: /<(\/?)([A-Za-z][A-Za-z0-9:-]*)/) else { return nil }
            let name = tag.2.lowercased()
            rest = rest[tag.range.upperBound...]
            if !tag.1.isEmpty {
                guard current.name == name, let parent = parents.popLast(), let end = rest.prefixMatch(of: /\s*>/) else { return nil }
                current = parent
                rest = rest[end.range.upperBound...]
                continue
            }
            let node = HTMLNode(name)
            while let attribute = rest.prefixMatch(of: /\s+([^\s"'=<>\/]+)(?:\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'=<>]+)))?/) {
                node.attributes[attribute.1.lowercased()] = decoded(attribute.2 ?? attribute.3 ?? attribute.4 ?? "")
                rest = rest[attribute.range.upperBound...]
            }
            guard let end = rest.prefixMatch(of: /\s*(\/?)>/) else { return nil }
            rest = rest[end.range.upperBound...]
            if name == "meta" { continue }
            hasElement = true
            // Match closing tags even for ignored subtrees, but never expose
            // their labels or controls to the code and task readers.
            if !ignored.contains(name) { current.children.append(node) }
            if !void.contains(name), end.1.isEmpty {
                guard parents.count < 128 else { return nil }
                parents.append(current)
                current = node
            }
        }
        return hasElement && parents.isEmpty ? root : nil
    }
}

private final class HTMLNode {
    let name: String
    let text: String?
    var attributes: [String: String] = [:]
    var children: [HTMLNode] = []

    init(_ name: String, text: String? = nil) {
        self.name = name
        self.text = text
    }
}

private final class HTMLReader {
    struct Context {
        var type = BlockType.paragraph
        var depth = 0
        var marks: Marks = []
        var link: String?
        var checked: Bool?
        var itemStart: Int?
    }

    var blocks: [Block] = []
    var highlightedSource = false
    private var runs: [TextRun] = []
    private var current = Context()

    func flush() {
        guard !runs.isEmpty else { return }
        if runs.last?.text.last == " " { runs[runs.count - 1].text.removeLast() }
        let content = runs.normalized()
        if !content.isEmpty {
            blocks.append(Block(type: current.type, depth: current.depth, runs: content, props: BlockProps(checked: current.checked)))
        }
        runs.removeAll(keepingCapacity: true)
    }

    private func append(_ value: String, _ context: Context) {
        var text = value.replacing(/[ \t\r\n]+/, with: " ")
        if text.first == " ", runs.isEmpty || runs.last?.text.last == " " || runs.last?.text.last == "\n" { text.removeFirst() }
        guard !text.isEmpty else { return }
        if runs.isEmpty { current = context }
        runs.append(TextRun(text, marks: context.marks, link: context.link))
    }

    func visit(_ element: HTMLNode, _ parent: Context = Context()) {
        if let text = element.text { append(text, parent); return }
        let tag = element.name
        let children = element.children
        var context = parent
        let block = ["h1", "h2", "h3", "h4", "h5", "h6", "p", "div", "section", "article", "blockquote",
                     "ul", "ol", "li", "pre", "hr", "tr"].contains(tag)
        if block { flush() }
        switch tag {
        case "p", "div":
            // As in Markdown, only the first paragraph labels the list item.
            if let first = parent.itemStart, blocks.count > first {
                context.type = .paragraph
                context.checked = nil
                context.depth = min(6, parent.depth + 1)
                context.itemStart = nil
            }
        case "h1": context.type = .heading1
        case "h2": context.type = .heading2
        case "h3", "h4", "h5", "h6": context.type = .heading3
        case "blockquote": context.type = .quote
        case "ul", "ol":
            if [.bullet, .numbered, .todo].contains(parent.type) { context.depth = min(6, parent.depth + 1) }
            context.type = tag == "ul" ? .bullet : .numbered
            context.checked = nil
            context.itemStart = nil
        case "li":
            context.itemStart = blocks.count
            if let checked = checkbox(element) {
                context.type = .todo
                context.checked = checked
            }
        case "pre":
            let code = codeElement(in: element)
            let language = code?.attributes["class"]?.split(separator: " ")
                .first { $0.hasPrefix("language-") }.map { String($0.dropFirst(9)) }
            highlightedSource = code == nil && children.contains { $0.name == "span" || $0.name == "font" }
            var text = preformatted(code ?? element)
            if text.last?.isNewline == true { text.removeLast() }
            blocks.append(Block(.code, text, depth: context.depth, props: BlockProps(language: language)))
            return
        case "hr":
            blocks.append(Block(type: .divider, depth: context.depth))
            return
        case "br":
            if runs.isEmpty { current = context }
            runs.append(TextRun("\n", marks: context.marks, link: context.link))
            return
        case "code": context.marks.insert(.code)
        case "b", "strong": context.marks.insert(.bold)
        case "i", "em": context.marks.insert(.italic)
        case "s", "del", "strike": context.marks.insert(.strike)
        case "a":
            if let href = element.attributes["href"], let url = URLComponents(string: href),
               let scheme = url.scheme?.lowercased(), scheme == "mailto" || (["http", "https"].contains(scheme) && url.host?.isEmpty == false) {
                context.link = href
            }
        case "img": append(element.attributes["alt"] ?? "", context)
        case "td", "th": if !runs.isEmpty { append(" ", context) }
        default: break
        }
        if let style = element.attributes["style"] {
            // Docs wraps the fragment in a normal-weight <b> and styles inner spans.
            for declaration in style.lowercased().split(separator: ";") {
                let pair = declaration.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                guard pair.count == 2 else { continue }
                let value = pair[1]
                switch pair[0] {
                case "font-weight":
                    if value == "bold" || (Int(value) ?? 0) >= 600 { context.marks.insert(.bold) }
                    else if value == "normal" || Int(value) != nil { context.marks.remove(.bold) }
                case "font-style":
                    if value == "italic" { context.marks.insert(.italic) }
                    if value == "normal" { context.marks.remove(.italic) }
                case "text-decoration", "text-decoration-line":
                    if value.contains("line-through") { context.marks.insert(.strike) }
                case "white-space":
                    if value.hasPrefix("pre") && tag != "code" { highlightedSource = true }
                default: break
                }
            }
        }
        for child in children { visit(child, context) }
        if block { flush() }
    }

    private func codeElement(in node: HTMLNode) -> HTMLNode? {
        if node.name == "code" { return node }
        for child in node.children {
            if let code = codeElement(in: child) { return code }
        }
        return nil
    }

    private func preformatted(_ node: HTMLNode) -> String {
        if let text = node.text { return text }
        if node.name == "br" { return "\n" }
        return node.children.map(preformatted).joined()
    }

    private func checkbox(_ element: HTMLNode) -> Bool? {
        if element.name == "input", element.attributes["type"] == "checkbox" {
            return element.attributes["checked"] != nil
        }
        if let value = element.attributes["data-checked"] ?? element.attributes["aria-checked"] {
            return value == "true"
        }
        for child in element.children {
            if child.name != "ul", child.name != "ol", let checked = checkbox(child) { return checked }
        }
        return nil
    }
}
