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
        cell.frame.size = NSSize(width: 408, height: 27)
        for ordinal in [1, 100, 1000, 10000] {
            cell.configure(Block(.numbered, "Item"), number: ordinal, controller: controller)
            cell.layoutSubtreeIfNeeded()
            let label = cell.subviews.compactMap { $0 as? NSTextField }.first
            check(label.map { $0.frame.minX >= 0 && $0.frame.width >= $0.intrinsicContentSize.width &&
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

        for type in BlockType.allCases where type.hasText {
            let style = Theme.style(for: type)
            let code = RichText.attributes(style: style, marks: .code)
            check(code[.baselineOffset] as? CGFloat == RichText.attributes(style: style)[.baselineOffset] as? CGFloat,
                  "Inline code shares the baseline in \(type)")
        }
        for depth in 0...6 {
            for type in [BlockType.numbered, .bullet, .todo, .toggle] {
                cell.configure(Block(type, "x\nnext", depth: depth), number: 100, controller: controller)
                cell.layoutSubtreeIfNeeded()
                let field = cell.blockTextView
                guard let layout = field.textLayoutManager,
                      let line = layout.textLayoutFragment(for: layout.documentRange.location)?.textLineFragments.first,
                      let marker = cell.subviews.first(where: { !$0.isHidden && $0 !== field }) else {
                    check(false, "Missing marker or text for \(type)")
                    continue
                }
                let baseline = field.frame.minY + line.glyphOrigin.y - field.blockStyle.baselineOffset
                let position = type == .numbered ? marker.frame.minY + marker.firstBaselineOffsetFromTop
                    : marker.frame.midY + field.blockStyle.font.xHeight / 2
                check(abs(position - baseline) <= 0.25, "\(type) aligns with the first line at depth \(depth)")
            }
        }

        for type in BlockType.allCases {
            check(Theme.titleRowBottom + Theme.topPadding(for: Block(type: type), after: nil) == 17,
                  "The first \(type) starts 17 pt below the edited line")
        }
        for (first, next, gap) in [(BlockType.bullet, BlockType.bullet, 2), (.numbered, .numbered, 2),
                                   (.todo, .todo, 2), (.quote, .quote, 4), (.heading1, .heading2, 10),
                                   (.heading1, .heading3, 10), (.heading2, .heading3, 10), (.paragraph, .paragraph, 6)] {
            check(Theme.style(for: first).bottom + Theme.topPadding(for: Block(type: next), after: Block(type: first)) == CGFloat(gap),
                  "\(gap) pt between \(first) and \(next)")
        }

        for width: CGFloat in [820, 1009, 1010, 1100] {
            let sidebar = width >= Theme.minimumWidthForBothPanels
            let editor = width - Theme.assistantWidth - 1 - (sidebar ? Theme.sidebarWidth + 1 : 0)
            check(Theme.contentColumn(in: editor).width >= 360 && sidebar == (width >= 1010),
                  "The sidebar leaves a writing column of at least 360 pt at \(Int(width)) pt")
        }
    }
}
#endif
