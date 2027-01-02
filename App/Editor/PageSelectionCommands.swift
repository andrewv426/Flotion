import AppKit
import FlotionCore
import FlotionEditor

extension PageSelectionInput {
    override func insertText(_ string: Any, replacementRange: NSRange) {
        guard let text = (string as? NSAttributedString)?.string ?? string as? String else { return }
        editor?.state?.replaceSelection(with: [Block(runs: [TextRun(text, marks: insertionMarks)])])
    }

    var insertionMarks: Marks {
        guard let slice, let first = slice.blocks.first else { return [] }
        return first.runs.droppingUTF16Prefix(slice.start).first?.marks ?? first.runs.last?.marks ?? []
    }

    func beginTyping() -> BlockTextView? {
        guard let window, let state = editor?.state, slice != nil else { return nil }
        let marks = insertionMarks
        state.replaceSelection(with: [Block()])
        guard let view = window.firstResponder as? BlockTextView else { return nil }
        view.typingAttributes = RichText.attributes(style: view.blockStyle, marks: marks)
        view.replacingPageSelection = true
        return view
    }

    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        beginTyping()?.setMarkedText(string, selectedRange: selectedRange, replacementRange: NSRange(location: NSNotFound, length: 0))
    }

    override func doCommand(by selector: Selector) {
        guard let state = editor?.state else { return }
        switch selector {
        case #selector(deleteBackward(_:)), #selector(deleteForward(_:)),
             #selector(deleteWordBackward(_:)), #selector(deleteWordForward(_:)),
             #selector(deleteToBeginningOfLine(_:)), #selector(deleteToEndOfLine(_:)):
            state.deleteSelection()
        case #selector(insertNewline(_:)):
            state.splitSelection()
        case #selector(insertLineBreak(_:)):
            state.replaceSelection(with: [Block(.paragraph, "\n")])
        case #selector(insertTab(_:)):
            state.indentSelection()
        case #selector(insertBacktab(_:)):
            state.outdentSelection()
        default:
            super.doCommand(by: selector)
        }
    }

    override func delete(_ sender: Any?) { editor?.state?.deleteSelection() }

    @objc func toggleBold(_ sender: Any?) { editor?.state?.toggleSelectionMark(.bold) }
    @objc func toggleItalic(_ sender: Any?) { editor?.state?.toggleSelectionMark(.italic) }
    @objc func toggleCode(_ sender: Any?) { editor?.state?.toggleSelectionMark(.code) }
    @objc func toggleStrike(_ sender: Any?) { editor?.state?.toggleSelectionMark(.strike) }

    @objc func toggleFolding(_ sender: Any?) {
        if let id = editor?.state?.selection?.end.blockID { editor?.foldToggle(around: id) }
    }
}
