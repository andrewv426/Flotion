#if DEBUG || SELFTEST
import AppKit
import FlotionCore
import FlotionEditor

extension SelfTest {
    static func checkEditorSpacing(_ check: (Bool, String) -> Void) {
        for type in [BlockType.heading1, .heading2, .heading3] {
            let style = Theme.style(for: type)
            let bold = RichText.attributes(style: style, marks: .bold)[.font] as? NSFont
            check(bold?.familyName == style.font.familyName && bold?.pointSize == style.font.pointSize &&
                  bold.map { NSFontManager.shared.weight(of: $0) > NSFontManager.shared.weight(of: style.font) } == true,
                  "Bold in \(type) uses a heavier weight of the heading face")
        }

        let controller = EditorController()
        let cell = TextBlockCell(frame: NSRect(x: 0, y: 0, width: 708, height: 31))
        cell.frame.size.height = 66
        cell.configure(Block(.heading1, "Á\u{302}"), number: 0, controller: controller)
        cell.layoutSubtreeIfNeeded()
        let heading = cell.blockTextView
        if let layout = heading.textLayoutManager,
           let fragment = layout.textLayoutFragment(for: layout.documentRange.location) {
            check(heading.textContainerOrigin.y + fragment.renderingSurfaceBounds.minY >= 0,
                  "The first heading line has room for a stacked accent")
        } else {
            check(false, "The heading has a text fragment")
        }
        cell.frame.size.height = 31
        for ordinal in [1, 100, 1000] {
            cell.configure(Block(.numbered, "Item"), number: ordinal, controller: controller)
            cell.layoutSubtreeIfNeeded()
            let label = cell.subviews.compactMap { $0 as? NSTextField }.first
            check(label.map { $0.frame.width >= $0.intrinsicContentSize.width &&
                $0.frame.maxX < cell.blockTextView.frame.minX } == true, "List number \(ordinal) fits to the left of the text")
        }
        for ai in [false, true] {
            let commands = SlashMenu.commands(includingAI: ai, figure: ai)
            let menu = SlashMenuSession(blockID: "test", anchor: 0, commands: commands)
            let header = CGFloat(SlashMenuView.sections(for: menu).count) * SlashMenuPresenter.headerHeight
            let rows = SlashMenuPresenter.listHeight(for: menu) - header - 2 * SlashMenuPresenter.listPadding
            check(rows.truncatingRemainder(dividingBy: SlashMenuPresenter.rowHeight) == 0,
                  "The slash menu opens on whole rows with assistant \(ai ? "on" : "off")")
        }
    }
}
#endif
