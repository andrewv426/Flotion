#if DEBUG || SELFTEST
import FlotionCore

/// Form-specific checks for `flow mind`. Implemented in P10.
enum FlowMindChecks: FormFigureCheck {
    static let formName = "flow mind"
    static func extraChecks(scene: FlowScene) -> [String] { [] }
}
#endif
