import AppKit
import FlotionCore
import FlotionEditor

extension PageSelectionInput {
    override func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(copy(_:)), #selector(cut(_:)), #selector(delete(_:)):
            return slice != nil
        default:
            return super.validateMenuItem(item)
        }
    }

    override func copy(_ sender: Any?) { _ = writeSelection(to: .general, types: writablePasteboardTypes) }
    override func cut(_ sender: Any?) { cut(to: .general) }
    override func paste(_ sender: Any?) { _ = paste(from: .general) }
    override func pasteAsPlainText(_ sender: Any?) { _ = paste(from: .general, matchingStyle: true) }

    func cut(to board: NSPasteboard) {
        if writeSelection(to: board, types: writablePasteboardTypes) { editor?.state?.deleteSelection() }
    }

    override func writeSelection(to board: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
        guard let slice else { return false }
        return Clipboard.write(slice.blocks.copiedBlocks(from: slice.start, to: slice.end), to: board)
    }

    override func readSelection(from board: NSPasteboard) -> Bool { paste(from: board) }

    func paste(from board: NSPasteboard, matchingStyle: Bool = false) -> Bool {
        if !matchingStyle, let state = editor?.state, Clipboard.pasteAddress(from: board, into: state) { return true }
        guard let state = editor?.state, let first = slice?.blocks.first, let i = state.index(of: first.id),
              let blocks = Clipboard.blocks(from: board, startingAt: state.listNumber(at: i),
                                            literal: matchingStyle || first.type == .code, marks: insertionMarks, link: nil)
        else { return false }
        state.replaceSelection(with: blocks, pasting: true)
        return true
    }

    override func validRequestor(forSendType sendType: NSPasteboard.PasteboardType?,
                                 returnType: NSPasteboard.PasteboardType?) -> Any? {
        if slice != nil, sendType == .string || sendType == .rtf, returnType == nil || returnType == .string { return self }
        return super.validRequestor(forSendType: sendType, returnType: returnType)
    }

    override func accessibilitySelectedText() -> String? {
        guard let slice else { return nil }
        return slice.blocks.copiedBlocks(from: slice.start, to: slice.end).map(\.plainText).joined(separator: "\n")
    }

    override func accessibilityValue() -> String? { accessibilitySelectedText() }

    override func accessibilitySelectedTextRange() -> NSRange {
        NSRange(location: 0, length: accessibilitySelectedText()?.utf16.count ?? 0)
    }
}
