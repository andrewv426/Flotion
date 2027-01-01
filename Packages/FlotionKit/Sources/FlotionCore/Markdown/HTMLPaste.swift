import Foundation

/// Read a clipboard fragment as data. No web view, resource requests or CSS engine.
public enum HTMLPaste {
    public static func blocks(_ html: String, hasPlainText: Bool) -> [Block]? {
        guard balanced(html) else { return nil }
        // Tidy removes empty spans carrying checkbox state. Keep well-formed
        // fragments intact and use HTML recovery for void tags and named entities.
        let xml = try? XMLDocument(xmlString: "<div>\(html)</div>", options: [.nodeLoadExternalEntitiesNever, .nodePromoteSignificantWhitespace])
        let document = xml ?? (try? XMLDocument(xmlString: html, options: [.documentTidyHTML, .nodeLoadExternalEntitiesNever]))
        guard let root = document?.rootElement() else { return nil }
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

    /// Tidy repairs truncated fragments. Prefer the clipboard's plain alternative
    /// to guessing how far an unfinished tag extends.
    private static func balanced(_ source: String) -> Bool {
        let void: Set<String> = ["area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta",
                                 "param", "source", "track", "wbr"]
        var stack: [String] = []
        var rest = source[...]
        var hasElement = false
        while let open = rest.firstIndex(of: "<") {
            rest = rest[open...]
            if rest.hasPrefix("<!--") {
                guard let end = rest.range(of: "-->") else { return false }
                rest = rest[end.upperBound...]
                continue
            }
            if let declaration = rest.prefixMatch(of: /<!doctype\s+html\s*>/.ignoresCase()) {
                rest = rest[declaration.range.upperBound...]
                continue
            }
            guard let tag = rest.prefixMatch(of: /<(\/?)([A-Za-z][A-Za-z0-9:-]*)(?:[^"'<>]|"[^"]*"|'[^']*')*>/) else { return false }
            let name = tag.2.lowercased()
            if !tag.1.isEmpty {
                guard stack.popLast() == name else { return false }
            } else if !void.contains(name), !tag.0.hasSuffix("/>") {
                guard stack.count < 128 else { return false }
                stack.append(name)
            }
            hasElement = true
            rest = rest[tag.range.upperBound...]
        }
        return hasElement && stack.isEmpty
    }
}

private final class HTMLReader {
    struct Context {
        var type = BlockType.paragraph
        var depth = 0
        var marks: Marks = []
        var link: String?
        var checked: Bool?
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

    func visit(_ node: XMLNode, _ parent: Context = Context()) {
        if node.kind == .text { append(node.stringValue ?? "", parent); return }
        guard let element = node as? XMLElement, let tag = element.name?.lowercased() else { return }
        let children = element.children ?? []
        var context = parent
        let block = ["h1", "h2", "h3", "h4", "h5", "h6", "p", "div", "section", "article", "blockquote",
                     "ul", "ol", "li", "pre", "hr", "tr"].contains(tag)
        if block { flush() }
        switch tag {
        case "head", "style", "script", "noscript", "template", "iframe", "object", "svg": return
        case "h1": context.type = .heading1
        case "h2": context.type = .heading2
        case "h3", "h4", "h5", "h6": context.type = .heading3
        case "blockquote": context.type = .quote
        case "ul", "ol":
            if [.bullet, .numbered, .todo].contains(parent.type) { context.depth = min(6, parent.depth + 1) }
            context.type = tag == "ul" ? .bullet : .numbered
            context.checked = nil
        case "li":
            if let checked = checkbox(element) {
                context.type = .todo
                context.checked = checked
            }
        case "pre":
            let code = element.elements(forName: "code").first
            let language = code?.attribute(forName: "class")?.stringValue?.split(separator: " ")
                .first { $0.hasPrefix("language-") }.map { String($0.dropFirst(9)) }
            highlightedSource = code == nil && children.contains { $0.name == "span" || $0.name == "font" }
            blocks.append(Block(.code, preformatted(element), depth: context.depth, props: BlockProps(language: language)))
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
            if let href = element.attribute(forName: "href")?.stringValue, let url = URLComponents(string: href),
               let scheme = url.scheme?.lowercased(), scheme == "mailto" || (["http", "https"].contains(scheme) && url.host?.isEmpty == false) {
                context.link = href
            }
        case "img": append(element.attribute(forName: "alt")?.stringValue ?? "", context)
        case "td", "th": if !runs.isEmpty { append(" ", context) }
        default: break
        }
        if let style = element.attribute(forName: "style")?.stringValue {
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

    private func preformatted(_ node: XMLNode) -> String {
        if node.kind == .text { return node.stringValue ?? "" }
        if node.name == "br" { return "\n" }
        if node.name == "script" || node.name == "style" { return "" }
        return (node.children ?? []).map(preformatted).joined()
    }

    private func checkbox(_ element: XMLElement) -> Bool? {
        if element.name == "input", element.attribute(forName: "type")?.stringValue == "checkbox" {
            return element.attribute(forName: "checked") != nil
        }
        if let value = element.attribute(forName: "data-checked") ?? element.attribute(forName: "aria-checked") {
            return value.stringValue == "true"
        }
        for child in element.children ?? [] {
            if let child = child as? XMLElement, child.name != "ul", child.name != "ol", let checked = checkbox(child) { return checked }
        }
        return nil
    }
}
