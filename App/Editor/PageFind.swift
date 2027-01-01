import AppKit
import FlotionCore
import FlotionEditor
import SwiftUI

@MainActor @Observable
final class PageFind: NSObject, NSTextFieldDelegate {
    weak var editor: EditorController?
    private(set) var isOpen = false
    private(set) var count = ""
    private(set) var matches: [PageMatch] = []
    private var index = 0
    var current: PageMatch? { matches.indices.contains(index) ? matches[index] : nil }
    let field: NSTextField = FindInput()
    var editing: Bool { isOpen && field.currentEditor() != nil }

    override init() {
        super.init()
        field.delegate = self
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 13)
        field.textColor = Theme.ink
        field.placeholderString = "Find"
        field.setAccessibilityLabel("Find in page")
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
    }

    func open(moving direction: Int = 0) {
        guard let editor, editor.state != nil else { return }
        if isOpen {
            guard let text = editor.table.window?.firstResponder as? BlockTextView,
                  text.controller === editor, text.selectedRange().length > 0 else {
                field.selectText(nil)
                return
            }
        }
        // AppKit keeps a gray selection in each text view after focus moves to another row.
        // Leave page selections alone and keep the real caret in the model for Escape.
        editor.table.enumerateAvailableRowViews { row, _ in
            let cell = row.view(atColumn: 0)
            guard let text = (cell as? TextBlockCell)?.blockTextView ?? (cell as? TitleCell)?.textView else { return }
            let range = text.selectedRange()
            if range.length > 0 { text.setSelectedRange(NSRange(location: range.location, length: 0)) }
            if text.window?.firstResponder === text {
                editor.state?.focus = Focus(blockID: text.blockID, offset: range.location, length: range.length)
                if range.length > 0, direction == 0 || self.field.stringValue.isEmpty {
                    self.field.stringValue = (text.string as NSString).substring(with: range)
                }
            }
        }
        editor.clearSelection()
        isOpen = true
        if field.window != nil { field.selectText(nil) }
        update(moving: direction)
    }

    func dismiss() {
        guard isOpen else { return }
        isOpen = false
        matches = []
        repaint()
    }

    func finish() {
        guard let editor, let state = editor.state else { return }
        let match = current
        dismiss()
        if let match {
            if match.blockIndex >= 0, state.blocks[match.blockIndex].type == .diagram {
                _ = editor.selectDiagram(match.blockID)
                return
            }
            state.focus = Focus(blockID: match.blockID, offset: match.range.location, length: match.range.length)
        }
        editor.syncPageSelection()
        editor.applyFocus()
    }

    func controlTextDidChange(_ obj: Notification) { update() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.cancelOperation(_:)): finish()
        case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertLineBreak(_:)):
            move(control.window?.currentEvent?.modifierFlags.contains(.shift) == true ? -1 : 1)
        default: return false
        }
        return true
    }

    func move(_ direction: Int) {
        if !isOpen { open(moving: direction); return }
        guard !matches.isEmpty else { return }
        advance(direction)
        showCurrent()
    }

    private func advance(_ direction: Int) {
        index = (index + direction + matches.count) % matches.count
    }

    func update(afterEdit: Bool = false, moving direction: Int = 0) {
        guard isOpen, let editor, let state = editor.state else { return }
        let previous = afterEdit ? current : nil
        let query = field.stringValue
        matches = findInPage(query, title: editor.title, blocks: state.blocks) { editor.diagram($0)?.title }
        let id = previous?.blockID ?? state.focus?.blockID ?? ""
        let block = id.isEmpty ? -1 : state.index(of: id) ?? previous?.blockIndex ?? -1
        let offset = previous?.range.location ?? state.focus?.offset ?? 0
        let next = matches.firstIndex { ($0.blockIndex, $0.range.location) >= (block, offset) } ?? matches.count
        index = next == matches.count ? 0 : next
        // Include a match at the caret in either direction. Escape leaves it selected,
        // in which case the next command should continue past it.
        if direction != 0, let match = current {
            let atCaret = match.blockIndex == block && match.range.location == offset
            let selected = atCaret && state.focus?.length == match.range.length
            if selected || (direction < 0 && !atCaret) { advance(direction) }
        }
        if previous != nil, next > 0 {
            func distance(_ match: PageMatch) -> (Int, Int) {
                (abs(match.blockIndex - block), abs(match.range.location - offset))
            }
            if next == matches.count || distance(matches[next - 1]) < distance(matches[next]) { index = next - 1 }
        }
        showCurrent(reveal: !afterEdit)
    }

    private func showCurrent(reveal: Bool = true) {
        guard let editor, let state = editor.state else { return }
        count = matches.isEmpty ? (field.stringValue.isEmpty ? "" : "No results") : "\(index + 1) of \(matches.count)"
        if reveal, let match = current {
            var i = match.blockIndex
            while i >= 0, let parent = state.blocks.enclosingToggle(of: i) {
                if state.blocks[parent].props.collapsed == true { editor.toggleFolded(state.blocks[parent].id) }
                i = parent
            }
            editor.reveal(match)
        }
        repaint()
    }

    private func repaint() {
        guard let editor else { return }
        editor.table.enumerateAvailableRowViews { row, index in
            guard let cell = row.view(atColumn: 0) as? NSView, let block = index == 0 ? -1 : editor.blockIndex(ofRow: index) else { return }
            self.paint(cell, blockIndex: block)
        }
    }
}

struct FindCommands: View {
    let find: PageFind

    var body: some View {
        Divider()
        Button("Find…") { find.open() }.keyboardShortcut("f")
        Button("Find Next") { find.move(1) }.keyboardShortcut("g")
        Button("Find Previous") { find.move(-1) }.keyboardShortcut("g", modifiers: [.shift, .command])
    }
}

private final class FindInput: NSTextField {
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        DispatchQueue.main.async { [weak self] in self?.selectText(nil) }
    }
}

struct PageFindField: View {
    let find: PageFind

    var body: some View {
        HStack(spacing: 8) {
            Input(field: find.field)
            Text(find.count).font(.system(size: 12)).monospacedDigit()
                .foregroundStyle(Color(nsColor: Theme.secondary)).fixedSize()
        }
        .frame(minWidth: 125, maxWidth: 232, minHeight: 26)
        .overlay(alignment: .bottom) { Rectangle().fill(Color(nsColor: Theme.quiet)).frame(height: 1) }
        .padding(.horizontal, 8)
        .layoutPriority(2)
    }

    private struct Input: NSViewRepresentable {
        let field: NSTextField

        func makeNSView(context: Context) -> NSTextField {
            field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            return field
        }

        func updateNSView(_ nsView: NSTextField, context: Context) {}
    }
}
