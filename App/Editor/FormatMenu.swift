import AppKit
import FlotionCore
import FlotionEditor
import SwiftUI

extension BlockTextView {
    var allowsMarks: Bool {
        !isTitle && !isCodeBlock && !hasMarkedText()
    }

    private func changeCase(_ transform: (String) -> String) -> Bool {
        guard allowsMarks, let state = controller?.state else { return false }
        if selectedRange().length == 0 { selectWord(nil) }
        let range = selectedRange()
        guard range.length > 0 else { return false }
        state.focus = Focus(blockID: blockID, offset: range.location, length: range.length)
        state.changeCase(transform)
        return true
    }

    override func uppercaseWord(_ sender: Any?) {
        if !changeCase({ $0.uppercased() }) { super.uppercaseWord(sender) }
    }

    override func lowercaseWord(_ sender: Any?) {
        if !changeCase({ $0.lowercased() }) { super.lowercaseWord(sender) }
    }

    override func capitalizeWord(_ sender: Any?) {
        if !changeCase({ $0.capitalized }) { super.capitalizeWord(sender) }
    }
}

extension PageSelectionInput {
    override func uppercaseWord(_ sender: Any?) { editor?.state?.changeCase { $0.uppercased() } }
    override func lowercaseWord(_ sender: Any?) { editor?.state?.changeCase { $0.lowercased() } }
    override func capitalizeWord(_ sender: Any?) { editor?.state?.changeCase { $0.capitalized } }
}

struct FormatSelection: Equatable {
    var all: Marks = []
    var any: Marks = []
    var enabled = false
    var canLink = false

    @MainActor init(in window: NSWindow? = nil) {
        if let view = window?.firstResponder as? BlockTextView {
            if !view.isTitle, !view.isCodeBlock, view.hasMarkedText() {
                canLink = view.textStorage?.interiorLink(at: view.markedRange()) != nil
                return
            }
            guard view.allowsMarks else { return }
            let range = view.selectedRange()
            if range.length == 0 {
                include(Marks(rawValue: view.typingAttributes[RichText.marksKey] as? Int ?? 0))
                canLink = view.textStorage?.interiorLink(at: range) != nil
            } else {
                view.textStorage?.enumerateAttribute(RichText.marksKey, in: range) { value, _, _ in
                    include(Marks(rawValue: value as? Int ?? 0))
                }
                canLink = true
            }
        } else if let input = window?.firstResponder as? PageSelectionInput, let state = input.editor?.state {
            for (i, range) in state.formattingRanges() {
                var offset = 0
                for run in state.blocks[i].runs {
                    let end = offset + run.text.utf16.count
                    if range.overlaps(offset..<end) { include(run.marks) }
                    offset = end
                    if offset >= range.upperBound { break }
                }
            }
            canLink = enabled
        }
    }

    private mutating func include(_ marks: Marks) {
        all = enabled ? all.intersection(marks) : marks
        any.formUnion(marks)
        enabled = true
    }
}

@MainActor final class FormatMenu: ObservableObject {
    static let shared = FormatMenu()
    @Published private(set) var selection = FormatSelection()

    func update(in window: NSWindow?) {
        let next = FormatSelection(in: window)
        if selection != next { selection = next }
    }

    func item(_ title: String, _ mark: Marks, _ action: Selector) -> some View {
        // A multi-source Toggle shows a dash for a mixed selection. Only one binding sends the command.
        let all = Binding(get: { self.selection.all.contains(mark) }, set: { _ in
            NSApp.sendAction(action, to: nil, from: nil)
        })
        let any = Binding<Bool>.constant(selection.any.contains(mark))
        return Toggle(title, sources: [all, any], isOn: \.self)
            .disabled(!selection.enabled)
    }
}
