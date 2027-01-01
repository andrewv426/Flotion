import AppKit
import FlotionCore
import FlotionEditor

extension BlockTextView {
    /// A link can cross font and mark boundaries.
    private func link(at index: Int) -> (label: Focus, address: String)? {
        guard let storage = textStorage, index >= 0, index < storage.length else { return nil }
        var range = NSRange()
        guard let address = storage.attribute(RichText.linkKey, at: index, longestEffectiveRange: &range,
                                              in: NSRange(location: 0, length: storage.length)) as? String else { return nil }
        return (Focus(blockID: blockID, offset: range.location, length: range.length), address)
    }

    func linkUnderPointer(_ event: NSEvent) -> (label: Focus, address: String)? {
        guard let window else { return nil }
        let point = convert(event.locationInWindow, from: nil)
        let index = characterIndexForInsertion(at: point)
        for i in [index, index - 1] {
            guard let hit = link(at: i) else { continue }
            let range = (string as NSString).rangeOfComposedCharacterSequence(at: i)
            let rect = firstRect(forCharacterRange: range, actualRange: nil)
            if window.convertFromScreen(rect).contains(event.locationInWindow) { return hit }
        }
        return nil
    }

    @objc func editLink(_ sender: Any?) {
        if let item = sender as? NSMenuItem, let label = item.representedObject as? Focus {
            _ = controller?.showLinkField(in: label)
        } else {
            _ = beginLink()
        }
    }

    func beginLink() -> Bool {
        guard !isTitle, !hasMarkedText(), let controller else { return false }
        let range = selectedRange()
        controller.state?.focus = Focus(blockID: blockID, offset: range.location, length: range.length)
        if range.length > 0 { return controller.showLinkField() }
        guard let hit = link(at: range.location), hit.label.offset < range.location else { return false }
        return controller.showLinkField(in: hit.label)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let hit = linkUnderPointer(event) else { return super.menu(for: event) }
        let menu = NSMenu()
        let actions = [("Open Link", #selector(openAddress(_:))), ("Edit Link…", #selector(editLink(_:))),
                       ("Copy Link", #selector(copyAddress(_:))), ("Remove Link", #selector(removeAddress(_:)))]
        for (title, action) in actions {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            item.target = self
            item.representedObject = hit.label
        }
        return menu
    }

    @objc private func openAddress(_ sender: NSMenuItem) {
        guard let label = sender.representedObject as? Focus, let hit = link(at: label.offset),
              let url = LinkAddress.url(hit.address) else { return }
        controller?.openLink(url)
    }

    @objc private func copyAddress(_ sender: NSMenuItem) {
        guard let label = sender.representedObject as? Focus, let hit = link(at: label.offset) else { return }
        controller?.copyLink(hit.address)
    }

    @objc private func removeAddress(_ sender: NSMenuItem) {
        guard let label = sender.representedObject as? Focus else { return }
        controller?.state?.setLink(nil, in: label)
    }

    override func insertText(_ string: Any, replacementRange: NSRange) {
        if !isTitle, !hasMarkedText(), let storage = textStorage {
            let range = replacementRange.location == NSNotFound ? selectedRange() : replacementRange
            let address = storage.interiorLink(at: range)
            let attrs = typingAttributes
            if attrs[RichText.linkKey] as? String != address {
                let marks = Marks(rawValue: attrs[RichText.marksKey] as? Int ?? 0)
                typingAttributes = RichText.attributes(style: blockStyle, marks: marks, link: address)
            }
        }
        // Check composition before insertText commits it. Pasting and multi-character input stay literal.
        let canConvert = allowsMarks
        super.insertText(string, replacementRange: replacementRange)
        if canConvert, let typed = string as? String, typed.utf8.count == 1, "*_`~)".contains(typed),
           controller?.state?.convertTypedInline(in: blockID, at: selectedRange().location) == true {
            typingAttributes = RichText.attributes(style: blockStyle)
        }
    }
}

extension NSAttributedString {
    @MainActor func interiorLink(at range: NSRange) -> String? {
        guard range.location > 0, NSMaxRange(range) < length,
              let left = attribute(RichText.linkKey, at: range.location - 1, effectiveRange: nil) as? String,
              attribute(RichText.linkKey, at: NSMaxRange(range), effectiveRange: nil) as? String == left else { return nil }
        return left
    }
}

extension EditorController {
    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
        // The mouse handler already distinguishes a click from a drag or a double-click.
        true
    }
}
