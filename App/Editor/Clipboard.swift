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
        for block in blocks {
            if rich.length > 0 { rich.append(NSAttributedString(string: "\n")) }
            rich.append(RichText.attributed(block))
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
        let plain = board.string(forType: .string)
        let editor = board.types?.contains { type in
            let name = type.rawValue.lowercased()
            return ["vscode", "com.apple.dt.xcode", "jetbrains", "com.apple.terminal"].contains { name.contains($0) }
        } ?? false
        if !literal, !editor {
            if let plain, let blocks = MarkdownCodec.pastedMarkdown(plain, startingAt: number), !blocks.isEmpty { return blocks }
            if let html = board.string(forType: .html),
               let blocks = HTMLPaste.blocks(html, hasPlainText: plain?.isEmpty == false) { return blocks }
            if let plain, let blocks = Block.pastedParagraphs(plain, marks: marks, link: link) { return blocks }
        }
        guard let text = plain, !text.isEmpty else { return nil }
        return [Block(runs: [TextRun(text, marks: marks, link: link)])]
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
