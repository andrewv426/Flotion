#if DEBUG || SELFTEST
import FlotionCore

/// Form-specific checks for `sets`. Implemented in P11.
enum SetsChecks: FormFigureCheck {
    static let formName = "sets"
    static func extraChecks(scene: FlowScene) -> [String] { [] }
}
#endif
