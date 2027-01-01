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
    }
}
#endif
