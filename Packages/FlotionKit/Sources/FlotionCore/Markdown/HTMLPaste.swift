import Foundation
import Markdown

/// Read a clipboard fragment as data. No web view, resource requests or CSS engine.
public enum HTMLPaste {
    /// HTML and native rich text accept the same external addresses.
    public static func allowedLink(_ href: String) -> String? {
        guard let url = URLComponents(string: href), let scheme = url.scheme?.lowercased(),
              scheme == "mailto" || (["http", "https"].contains(scheme) && url.host?.isEmpty == false) else { return nil }
        return href
    }

    public static func blocks(_ html: String, hasPlainText: Bool) -> [Block]? {
        var scanner = HTMLScanner(html)
        guard let root = scanner.fragment() else { return nil }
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
}

private extension UInt8 {
    var htmlSpace: Bool { self == UInt8(ascii: " ") || (9...13).contains(self) }
    var asciiDigit: Bool { (48...57).contains(self) }
    var quote: Bool { self == UInt8(ascii: "'") || self == UInt8(ascii: "\"") }
    var unquoted: Bool {
        !htmlSpace && !quote && self != UInt8(ascii: "=") && self != UInt8(ascii: "<") && self != UInt8(ascii: ">")
    }
    var asciiLetter: Bool { (65...90).contains(self) || (97...122).contains(self) }
}

/// HTML syntax is ASCII. Keep a slice of the unread bytes and decode only the
/// values we retain. No repairing or reparenting the browser's elements.
private struct HTMLScanner {
    private var rest: ArraySlice<UInt8>
    private var entities: [String: String] = [:]

    init(_ source: String) { rest = Array(source.utf8)[...] }

    private mutating func take(while matches: (UInt8) -> Bool) -> ArraySlice<UInt8> {
        let start = rest.startIndex
        let end = rest.firstIndex { !matches($0) } ?? rest.endIndex
        let result = rest[start..<end]
        rest = rest[end...]
        return result
    }

    private mutating func skipSpace() {
        while rest.first?.htmlSpace == true { rest.removeFirst() }
    }

    private mutating func consume(_ token: String) -> Bool {
        guard rest.starts(with: token.utf8) else { return false }
        rest.removeFirst(token.utf8.count)
        return true
    }

    private mutating func name() -> String {
        let bytes = take { $0.asciiLetter || $0.asciiDigit || $0 == UInt8(ascii: "-") || $0 == UInt8(ascii: ":") }
        return String(decoding: bytes, as: UTF8.self).lowercased()
    }

    // Only isolated references go through CommonMark's entity table, so
    // Markdown punctuation in the surrounding labels and code stays literal.
    private mutating func decoded(_ bytes: ArraySlice<UInt8>) -> String {
        guard bytes.contains(UInt8(ascii: "&")) else { return String(decoding: bytes, as: UTF8.self) }
        var result = ""
        var tail = bytes
        while let amp = tail.firstIndex(of: UInt8(ascii: "&")) {
            result += String(decoding: tail[..<amp], as: UTF8.self)
            tail = tail[(amp + 1)...]
            let body = tail.prefix(32).prefix { $0.asciiLetter || $0.asciiDigit || $0 == UInt8(ascii: "#") }
            guard !body.isEmpty, body.endIndex < tail.endIndex, tail[body.endIndex] == UInt8(ascii: ";") else {
                result += "&"
                continue
            }
            let key = String(decoding: bytes[amp...body.endIndex], as: UTF8.self)
            if let cached = entities[key] {
                result += cached
            } else {
                let document = Document(parsing: key, options: .disableSmartOpts)
                let text = (document.child(at: 0)?.child(at: 0) as? Markdown.Text)?.string ?? key
                entities[key] = text
                result += text
            }
            tail = tail[(body.endIndex + 1)...]
        }
        return result + String(decoding: tail, as: UTF8.self)
    }

    private mutating func attributes(of node: HTMLNode) -> Bool {
        while rest.first?.htmlSpace == true {
            skipSpace()
            if rest.first == UInt8(ascii: ">") || rest.first == UInt8(ascii: "/") { break }
            let key = take { $0.unquoted && $0 != UInt8(ascii: "/") }
            guard !key.isEmpty else { return false }
            let afterKey = rest
            skipSpace()
            var value = ""
            if consume("=") {
                skipSpace()
                guard let first = rest.first else { return false }
                if first.quote {
                    rest.removeFirst()
                    let bytes = take { $0 != first }
                    guard !rest.isEmpty else { return false }
                    rest.removeFirst()
                    value = decoded(bytes)
                } else {
                    let bytes = take { $0.unquoted }
                    guard !bytes.isEmpty else { return false }
                    value = decoded(bytes)
                }
            } else {
                rest = afterKey // boolean attribute, such as checked
            }
            node.attributes[String(decoding: key, as: UTF8.self).lowercased()] = value
        }
        return true
    }

    private mutating func skipRawText(_ tag: String) -> Bool {
        while let index = rest.firstIndex(of: UInt8(ascii: "<")) {
            rest = rest[(index + 1)...]
            if consume("/"), name() == tag {
                skipSpace()
                if consume(">") { return true }
            }
        }
        return false
    }

    mutating func fragment() -> HTMLNode? {
        let void: Set<String> = ["area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta",
                                 "param", "source", "track", "wbr"]
        let ignored: Set<String> = ["head", "noscript", "template", "iframe", "object", "svg", "button"]
        let root = HTMLNode("div")
        var parents: [HTMLNode] = []
        var current = root
        var hasElement = false
        while !rest.isEmpty {
            if !consume("<") {
                let text = take { $0 != UInt8(ascii: "<") }
                current.children.append(HTMLNode("#text", text: decoded(text)))
                continue
            }
            if consume("!--") {
                while !consume("-->") {
                    guard !rest.isEmpty else { return nil }
                    rest.removeFirst()
                }
                continue
            }
            if consume("!") {
                guard name() == "doctype", rest.first?.htmlSpace == true else { return nil }
                skipSpace()
                guard name() == "html" else { return nil }
                skipSpace()
                guard consume(">") else { return nil }
                continue
            }
            let closing = consume("/")
            guard rest.first?.asciiLetter == true else { return nil }
            let tag = name()
            if closing {
                skipSpace()
                guard current.name == tag, let parent = parents.popLast(), consume(">") else { return nil }
                current = parent
                continue
            }
            let node = HTMLNode(tag)
            guard attributes(of: node) else { return nil }
            let closed = consume("/")
            guard consume(">") else { return nil }
            if tag == "meta" { continue }
            if tag == "script" || tag == "style" {
                guard closed || skipRawText(tag) else { return nil }
                continue
            }
            hasElement = true
            if !ignored.contains(tag) { current.children.append(node) }
            if !closed, !void.contains(tag) {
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
        // The browser uses a final br to hold an otherwise empty line open.
        if runs.last?.text == "\n" { runs.removeLast() }
        if runs.last?.text.last == " " {
            runs[runs.count - 1].text.removeLast()
            if runs.last?.text.isEmpty == true { runs.removeLast() }
        }
        blocks.append(Block(type: current.type, depth: current.depth, runs: runs.normalized(), props: BlockProps(checked: current.checked)))
        runs = []
    }

    private func append(_ value: String, _ context: Context) {
        var text = value
        let previous = runs.last?.text.utf8.last
        if value.utf8.contains(where: { $0.htmlSpace }) {
            var bytes: [UInt8] = []
            bytes.reserveCapacity(value.utf8.count)
            var space = previous == nil || previous == UInt8(ascii: " ") || previous == UInt8(ascii: "\n")
            for byte in value.utf8 {
                if !byte.htmlSpace { bytes.append(byte) }
                else if !space { bytes.append(UInt8(ascii: " ")) }
                space = byte.htmlSpace
            }
            text = String(decoding: bytes, as: UTF8.self)
        }
        guard !text.isEmpty else { return }
        if runs.isEmpty { current = context }
        if previous != UInt8(ascii: "\n"), runs.last?.marks == context.marks, runs.last?.link == context.link {
            runs[runs.count - 1].text += text
        } else {
            runs.append(TextRun(text, marks: context.marks, link: context.link))
        }
    }

    func visit(_ element: HTMLNode, _ parent: Context = Context(), parentTag: String? = nil) {
        if let text = element.text { append(text, parent); return }
        let tag = element.name
        let children = element.children
        var context = parent
        let block = ["h1", "h2", "h3", "h4", "h5", "h6", "p", "div", "section", "article", "blockquote",
                     "ul", "ol", "li", "pre", "hr", "tr"].contains(tag)
        if block { flush() }
        // Only the first paragraph labels the item. Other blocks are its
        // children, so they cannot interrupt the surrounding list's numbering.
        if block, let first = parent.itemStart, tag != "li" {
            let label = tag == "p" || tag == "div"
            if !label || blocks.count > first {
                if blocks.count == first {
                    blocks.append(Block(type: parent.type, depth: parent.depth, props: BlockProps(checked: parent.checked)))
                }
                context.type = .paragraph
                context.checked = nil
                context.depth = min(6, parent.depth + 1)
                context.itemStart = nil
            }
        }
        switch tag {
        case "h1": context.type = .heading1
        case "h2": context.type = .heading2
        case "h3", "h4", "h5", "h6": context.type = .heading3
        case "blockquote": context.type = .quote
        case "ul", "ol":
            // Docs puts a sublist beside the item. Lists inside an item already gained a level above.
            if parentTag == "ul" || parentTag == "ol" { context.depth = min(6, parent.depth + 1) }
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
            if let href = element.attributes["href"].flatMap(HTMLPaste.allowedLink) { context.link = href }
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
        for child in children { visit(child, context, parentTag: tag) }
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
