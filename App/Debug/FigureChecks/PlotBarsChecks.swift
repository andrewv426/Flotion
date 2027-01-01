#if DEBUG || SELFTEST
import FlotionCore

/// Form-specific checks for `plot bars`. Implemented in P6.
enum PlotBarsChecks: FormFigureCheck {
    static let formName = "plot bars"
    static func extraChecks(scene: FlowScene) -> [String] { [] }
}
#endif
