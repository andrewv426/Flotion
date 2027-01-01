#if DEBUG || SELFTEST
import FlotionCore

/// Form-specific checks for `plot`. Implemented in P5.
enum PlotChecks: FormFigureCheck {
    static let formName = "plot"
    static func extraChecks(scene: FlowScene) -> [String] { [] }
}
#endif
