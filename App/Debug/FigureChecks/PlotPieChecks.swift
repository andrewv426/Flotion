#if DEBUG || SELFTEST
import FlotionCore

/// Form-specific checks for `plot pie`. Implemented in P6.
enum PlotPieChecks: FormFigureCheck {
    static let formName = "plot pie"
    static func extraChecks(scene: FlowScene) -> [String] { [] }
}
#endif
