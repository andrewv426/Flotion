#if DEBUG || SELFTEST
import FlotionCore

/// Form-specific checks for `lanes`. Implemented in P9.
enum LanesChecks: FormFigureCheck {
    static let formName = "lanes"
    static func extraChecks(scene: FlowScene) -> [String] { [] }
}
#endif
