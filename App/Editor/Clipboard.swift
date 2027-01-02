import AppKit
import FlotionCore
import FlotionEditor

@MainActor
enum Clipboard {
    static let blocksType = NSPasteboard.PasteboardType("app.flotion.blocks")

    static func matchStyle(in window: NSWindow?, from board: NSPasteboard) {
        if let view = window?.firstResponder as? BlockTextView {
            _ = view.paste(from: board, matchingStyle: true)
        } else if let range = window?.firstResponder as? PageSelectionInput {
            _ = range.paste(from: board, matchingStyle: true)
        } else {
            NSApp.sendAction(#selector(NSTextView.pasteAsPlainText(_:)), to: nil, from: nil)
        }
    }

    static func write(_ blocks: [Block], to board: NSPasteboard) -> Bool {
        guard let first = blocks.first, let data = try? JSONEncoder().encode(blocks) else { return false }
        let text = blocks.count == 1 ? first.plainText : MarkdownCodec.render(blocks)
        let rich = NSMutableAttributedString()
        var lists: [NSTextList] = []
        for (index, block) in blocks.enumerated() {
            let start = rich.length
            rich.append(RichText.attributed(block))
            // RTF distinguishes a soft break inside a block from the end of a paragraph.
            if block.runs.contains(where: { $0.text.utf8.contains(10) }) {
                rich.mutableString.replaceOccurrences(of: "\n", with: "\u{2028}", range: NSRange(location: start, length: rich.length - start))
            }
            if index + 1 < blocks.count { rich.append(NSAttributedString(string: "\n")) }
            guard block.type == .bullet || block.type == .numbered else {
                lists.removeAll()
                continue
            }
            let ordered = block.type == .numbered
            let depth = min(6, max(0, block.depth))
            while lists.count > depth + 1 { lists.removeLast() }
            if lists.count > depth, lists[depth].isOrdered != ordered { lists.removeLast() }
            while lists.count <= depth {
                lists.append(NSTextList(markerFormat: ordered ? .init(rawValue: "{decimal}.") : .disc, options: 0))
            }
            let style = NSMutableParagraphStyle()
            style.textLists = lists
            rich.addAttribute(.paragraphStyle, value: style, range: NSRange(location: start, length: rich.length - start))
        }
        let range = NSRange(location: 0, length: rich.length)
        rich.enumerateAttribute(RichText.linkKey, in: range) { value, part, _ in
            if let link = value as? String { rich.addAttribute(.link, value: link, range: part) }
        }
        guard let rtf = rich.rtf(from: range, documentAttributes: [:]) else { return false }
        board.declareTypes([blocksType, .string, .rtf], owner: nil)
        return board.setData(data, forType: blocksType) && board.setString(text, forType: .string)
            && board.setData(rtf, forType: .rtf)
    }

    /// An address by itself is a destination. Longer text still goes through the paste parsers.
    static func pasteAddress(from board: NSPasteboard, into state: EditorState, at focus: Focus? = nil,
                             marks: Marks = []) -> Bool {
        guard let source = board.string(forType: .string) ?? board.string(forType: .URL) else { return false }
        let text = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let address = LinkAddress.fromPaste(text) else { return false }
        if let focus {
            state.focus = focus
            if focus.length == 0 {
                let label = TextRun(text, marks: marks, link: address)
                state.replaceText(in: focus.blockID, range: focus.offset..<focus.offset,
                                  with: [Block(runs: [label])], pasting: true)
                return true
            }
        }
        return state.setLink(address)
    }

    static func blocks(from board: NSPasteboard, startingAt number: Int, literal: Bool,
                       marks: Marks, link: String?) -> [Block]? {
        if !literal, let data = board.data(forType: blocksType),
           let blocks = try? JSONDecoder().decode([Block].self, from: data), !blocks.isEmpty {
            return blocks
        }
        var plain = board.string(forType: .string)
        let editor = board.types?.contains { type in
            let name = type.rawValue.lowercased()
            return ["vscode", "com.apple.dt.xcode", "jetbrains", "com.apple.terminal"].contains { name.contains($0) }
        } ?? false
        let formatted = !literal && !editor
        if formatted {
            if let plain, let blocks = MarkdownCodec.pastedMarkdown(plain, startingAt: number), !blocks.isEmpty { return blocks }
            if let html = board.string(forType: .html),
               let blocks = HTMLPaste.blocks(html, hasPlainText: plain?.isEmpty == false) { return blocks }
        }
        if formatted || plain == nil, let rich = richText(from: board) {
            if formatted, let blocks = richBlocks(rich) { return blocks }
            if plain == nil { plain = rich.string.replacingOccurrences(of: "\u{2028}", with: "\n") }
        }
        if formatted, let plain, let blocks = Block.pastedParagraphs(plain, marks: marks, link: link) { return blocks }
        guard let text = plain, !text.isEmpty else { return nil }
        return [Block(runs: [TextRun(text, marks: marks, link: link)])]
    }

    private static func richText(from board: NSPasteboard) -> NSAttributedString? {
        if let data = board.data(forType: .rtf), let text = NSAttributedString(rtf: data, documentAttributes: nil) {
            return text
        }
        // A flat RTFD is a file wrapper. Read only its RTF member, never the attachments.
        guard let data = board.data(forType: .rtfd), let folder = FileWrapper(serializedRepresentation: data),
              folder.isDirectory, let files = folder.fileWrappers, let file = files["TXT.rtf"] ?? files["public.rtf"],
              file.isRegularFile, let rtf = file.regularFileContents else { return nil }
        return NSAttributedString(rtf: rtf, documentAttributes: nil)
    }

    private static func richBlocks(_ rich: NSAttributedString) -> [Block]? {
        guard rich.length > 0 else { return nil }
        var fontRange = NSRange()
        let all = NSRange(location: 0, length: rich.length)
        if let font = rich.attribute(.font, at: 0, longestEffectiveRange: &fontRange, in: all) as? NSFont,
           font.isFixedPitch, fontRange == all { return nil }

        let text = rich.string as NSString
        var blocks: [Block] = []
        var formatted = false
        var start = 0
        while start < text.length {
            var end = 0, contentEnd = 0
            text.getParagraphStart(nil, end: &end, contentsEnd: &contentEnd, for: NSRange(location: start, length: 0))
            // AppKit consumes the RTF listtext marker and its tabs, leaving the list hierarchy here.
            let style = rich.attribute(.paragraphStyle, at: start, effectiveRange: nil) as? NSParagraphStyle
            let lists = style?.textLists ?? []
            let type: BlockType = lists.last.map { $0.isOrdered ? .numbered : .bullet } ?? .paragraph
            var runs: [TextRun] = []
            rich.enumerateAttributes(in: NSRange(location: start, length: contentEnd - start)) { attrs, range, _ in
                guard attrs[.attachment] == nil else { return }
                let traits = (attrs[.font] as? NSFont)?.fontDescriptor.symbolicTraits ?? []
                var marks: Marks = []
                if traits.contains(.bold) { marks.insert(.bold) }
                if traits.contains(.italic) { marks.insert(.italic) }
                if (attrs[.strikethroughStyle] as? Int ?? 0) != 0 { marks.insert(.strike) }
                let value = text.substring(with: range).replacingOccurrences(of: "\u{2028}", with: "\n")
                let href = (attrs[.link] as? URL)?.absoluteString ?? attrs[.link] as? String
                runs.append(TextRun(value, marks: marks, link: href.flatMap(LinkAddress.validated)))
            }
            if !lists.isEmpty || !runs.isPlain { formatted = true }
            blocks.append(Block(type: type, depth: min(6, max(0, lists.count - 1)), runs: runs.normalized()))
            start = end
        }
        return formatted ? blocks : nil
    }
}

extension BlockTextView {
    override func writeSelection(to board: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
        let range = selectedRange()
        guard range.length > 0 else { return false }
        if isTitle {
            return Clipboard.write([Block(.paragraph, (string as NSString).substring(with: range))], to: board)
        }
        guard let state = controller?.state, let i = state.index(of: blockID) else { return false }
        return Clipboard.write(state.blocks[i...i].copiedBlocks(from: range.location, to: NSMaxRange(range)), to: board)
    }

    override func copy(_ sender: Any?) {
        _ = writeSelection(to: .general, types: writablePasteboardTypes)
    }

    override func cut(_ sender: Any?) { cut(to: .general) }

    func cut(to board: NSPasteboard) {
        guard isEditable, writeSelection(to: board, types: writablePasteboardTypes) else { return }
        let range = selectedRange()
        if isTitle {
            insertText("", replacementRange: range)
        } else {
            controller?.state?.replaceText(in: blockID, range: range.location..<NSMaxRange(range), with: [Block()])
        }
    }
}
