#if DEBUG || SELFTEST
import FlotionCore

/// Form-specific checks for `lanes git`. Implemented in P9.
enum LanesGitChecks: FormFigureCheck {
    static let formName = "lanes git"
    static func extraChecks(scene: FlowScene) -> [String] { [] }
}
#endif
