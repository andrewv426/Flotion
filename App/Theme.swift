import AppKit
import SwiftUI
import FlotionCore

extension NSColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }

    static func dynamic(light: NSColor, dark: NSColor) -> NSColor {
        NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light }
    }
}

extension NSView {
    /// Layer colours are plain CGColors and do not follow the appearance by themselves. Runs `apply`
    /// with this view's appearance current; call it again from `viewDidChangeEffectiveAppearance`.
    func withEffectiveAppearance(_ apply: () -> Void) {
        effectiveAppearance.performAsCurrentDrawingAppearance(apply)
    }
}

extension View {
    func menuShadow() -> some View {
        shadow(color: Color(nsColor: Theme.shadow).opacity(0.5), radius: 2, y: 1)
    }
}

/// The "Textbook" design: colours, type scale and spacing.
/// The accent marks only where you are and what is moving or selected, checked boxes, links and send.
@MainActor
enum Theme {
    // MARK: Colour

    static let page = NSColor.dynamic(light: NSColor(hex: 0xFCFBF8), dark: NSColor(hex: 0x181715))
    static let sidebar = NSColor.dynamic(light: NSColor(hex: 0xF7F5F0), dark: NSColor(hex: 0x1D1C19))
    /// Menus, quick find, the composer.
    static let raised = NSColor.dynamic(light: .white, dark: NSColor(hex: 0x23211E))
    static let ink = NSColor.dynamic(light: NSColor(hex: 0x1C1B18), dark: NSColor(hex: 0xE9E6DF))
    /// Labels, idle rows, meta lines.
    static let secondary = NSColor.dynamic(light: NSColor(hex: 0x69655C), dark: NSColor(hex: 0xA09B90))
    static let placeholder = NSColor.dynamic(light: NSColor(hex: 0x746F64), dark: NSColor(hex: 0x918B7F))
    /// Unchecked boxes and resting outlines. Never for real text.
    static let quiet = NSColor.dynamic(light: NSColor(hex: 0x8C877B), dark: NSColor(hex: 0x777268))
    /// Hairlines.
    static let rule = NSColor.dynamic(light: NSColor(hex: 0xE3DFD6), dark: NSColor(hex: 0x312F2A))
    /// Hover and the code background.
    static let wash = NSColor.dynamic(light: NSColor(hex: 0x1C1B18, alpha: 0.05), dark: NSColor(hex: 0xE9E6DF, alpha: 0.07))
    static let accent = NSColor.dynamic(light: NSColor(hex: 0x2F45C5), dark: NSColor(hex: 0x9DAAFF))
    /// The selected row in a menu, the selected figure.
    static let accentWash = NSColor.dynamic(light: NSColor(hex: 0x2F45C5, alpha: 0.09), dark: NSColor(hex: 0x9DAAFF, alpha: 0.13))
    /// A glyph on the accent.
    static let onAccent = NSColor.dynamic(light: .white, dark: NSColor(hex: 0x15141F))
    /// Under floating menus, the only things with a shadow.
    static let shadow = NSColor.dynamic(light: NSColor(white: 0, alpha: 0.12), dark: NSColor(white: 0, alpha: 0.5))

    // MARK: Type

    /// New York, the system serif, for the title, headings 1 and 2, quotes and figure numbers.
    static func serif(_ size: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
        let font = NSFont.systemFont(ofSize: size, weight: weight)
        return font.fontDescriptor.withDesign(.serif).flatMap { NSFont(descriptor: $0, size: size) } ?? font
    }

    struct BlockStyle {
        var font: NSFont
        var lineHeight: CGFloat
        var top: CGFloat
        var bottom: CGFloat
        var boldFont: NSFont?

        /// Every run shares the block's baseline, even when inline code uses a smaller font.
        var baselineOffset: CGFloat { (lineHeight - (font.ascender - font.descender + font.leading)) / 2 }
    }

    // Fonts are looked up for every row measured, so each style is made once.
    static let titleStyle = BlockStyle(font: serif(34, weight: .medium), lineHeight: 42, top: 28, bottom: 0)
    private static let heading1 = BlockStyle(font: serif(26, weight: .semibold), lineHeight: 34, top: 28, bottom: 4,
                                             boldFont: serif(26, weight: .heavy))
    private static let heading2 = BlockStyle(font: serif(21, weight: .semibold), lineHeight: 28, top: 22, bottom: 3,
                                             boldFont: serif(21, weight: .heavy))
    private static let heading3 = BlockStyle(font: .systemFont(ofSize: 17, weight: .semibold), lineHeight: 24, top: 16, bottom: 3,
                                             boldFont: .systemFont(ofSize: 17, weight: .heavy))
    private static let code = BlockStyle(font: .monospacedSystemFont(ofSize: 13.5, weight: .regular), lineHeight: 21, top: 14, bottom: 14)
    private static let quote = BlockStyle(font: serif(17), lineHeight: 26, top: 2, bottom: 2)
    private static let list = BlockStyle(font: body.font, lineHeight: body.lineHeight, top: 1, bottom: 1)
    private static let body = BlockStyle(font: .systemFont(ofSize: 16), lineHeight: 25, top: 3, bottom: 3)

    static func style(for type: BlockType) -> BlockStyle {
        switch type {
        case .heading1: heading1
        case .heading2: heading2
        case .heading3: heading3
        case .code: code
        case .quote: quote
        case .bullet, .numbered, .todo: list
        default: body
        }
    }

    static let figurePadding: CGFloat = 10
    static let dividerPadding: CGFloat = 12

    static let codeInset: CGFloat = 10
    private static let groupGap: CGFloat = 10

    /// Changes to a block's own padding, kept separate from its cached height.
    struct BlockSpacing: Equatable {
        var topChange: CGFloat = 0
        var bottomChange: CGFloat = 0
        var joinsQuoteAbove = false
        var joinsQuoteBelow = false
    }

    private static func isList(_ type: BlockType) -> Bool {
        type == .bullet || type == .numbered || type == .todo
    }

    private static func separatesGroups(_ above: Block, _ below: Block) -> Bool {
        guard above.type != below.type else { return false }
        // A nested list belongs to its parent, even when the marker changes.
        if isList(above.type) && isList(below.type) { return above.depth == below.depth }
        return above.type == .quote || below.type == .quote || isList(above.type) || isList(below.type)
    }

    // Measure code from the edge of its fill. The inset inside it stays fixed.
    private static func outerPadding(_ type: BlockType) -> (top: CGFloat, bottom: CGFloat) {
        switch type {
        case .divider: return (dividerPadding, dividerPadding)
        case .diagram: return (figurePadding, figurePadding)
        case .code: return (code.top - codeInset, code.bottom - codeInset)
        default:
            let style = style(for: type)
            return (style.top, style.bottom)
        }
    }

    private static func bottomPadding(for block: Block, before next: Block?) -> CGFloat {
        let bottom = outerPadding(block.type).bottom
        // Leave room in the next row even after a figure or rule with a wide margin.
        guard let next, separatesGroups(block, next) else { return bottom }
        return min(bottom, groupGap / 2)
    }

    /// Space above the visible content, given the previous visible block.
    static func topPadding(for block: Block, after previous: Block?) -> CGFloat {
        guard let previous else { return 17 - titleRowBottom }
        let above = previous.type, type = block.type
        if isList(type) {
            switch above {
            case .heading1, .heading2, .heading3: return body.top
            case .paragraph where previous.runs.last?.text.last == ":": return body.top
            default: break
            }
        }
        switch (above, type) {
        case (.heading1, .heading2), (.heading1, .heading3), (.heading2, .heading3):
            return 10 - style(for: above).bottom
        default:
            if separatesGroups(previous, block) {
                return groupGap - bottomPadding(for: previous, before: block)
            }
            return outerPadding(type).top
        }
    }

    static func spacing(for block: Block, after previous: Block?, before next: Block?) -> BlockSpacing {
        let own = outerPadding(block.type)
        return BlockSpacing(topChange: topPadding(for: block, after: previous) - own.top,
                            bottomChange: bottomPadding(for: block, before: next) - own.bottom,
                            joinsQuoteAbove: block.type == .quote && previous?.type == .quote,
                            joinsQuoteBelow: block.type == .quote && next?.type == .quote)
    }

    /// The "Edited today at 14:02" line under the title: its font, line and the gap above it.
    static let metaFont = NSFont.systemFont(ofSize: 12.5)
    static let metaLineHeight: CGFloat = 18
    static let metaGap: CGFloat = 4
    /// The title takes 9 of the 17 pt gap so a first figure has 8 pt for its selection outline.
    static let titleRowBottom: CGFloat = 9

    /// The figure number and the figure's title above every diagram.
    static let figureNumberFont = serif(13, weight: .medium)
    static let figureTitleFont = NSFont.systemFont(ofSize: 13)

    // MARK: Spacing

    static let contentWidth: CGFloat = 708
    static let sidebarWidth: CGFloat = 240
    static let assistantWidth: CGFloat = 360
    /// The bar above the page (breadcrumb, Assistant) and the panel headers level with it.
    static let barHeight: CGFloat = 44
    /// Reserve the left end of the title bar for the three window buttons when the sidebar is hidden.
    static let windowControlsWidth: CGFloat = 88
    static let minimumSideMargin: CGFloat = 24
    static let maximumSideMargin: CGFloat = 64
    static let indentStep: CGFloat = 24
    static let markerWidth: CGFloat = 24
    static let markerGap: CGFloat = 8
    static let numberFont = NSFont.monospacedDigitSystemFont(ofSize: body.font.pointSize, weight: .regular)
    /// The least empty space below a page's last block (it grows to half the window).
    static let minimumEndSpace: CGFloat = 160

    /// Keep room for the writing column, its margins and both 1 pt panel dividers.
    static let minimumWidthForBothPanels = sidebarWidth + assistantWidth + 2 + 2 * minimumSideMargin + 360

    /// The horizontal extent of the centred content column in a view of the given width.
    /// The side margins give way first when the editor is narrow (the assistant open in a small window).
    static func contentColumn(in width: CGFloat) -> (x: CGFloat, width: CGFloat) {
        let margin = max(minimumSideMargin, min(maximumSideMargin, (width - contentWidth) / 2))
        let w = max(120, min(contentWidth, width - 2 * margin))
        return (((width - w) / 2).rounded(), w)
    }

    /// Where a block's text sits inside the content column.
    static func textInset(for block: Block) -> CGFloat {
        let hasMarker = block.type == .bullet || block.type == .numbered || block.type == .todo || block.type == .toggle
        let quoteOrCode: CGFloat = block.type == .quote ? 18 : block.type == .code ? 16 : 0
        return CGFloat(block.depth) * indentStep + (hasMarker ? markerWidth : 0) + quoteOrCode
    }
}
