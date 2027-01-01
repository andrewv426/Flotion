#if DEBUG || SELFTEST
import FlotionCore

/// Form-specific checks for `plot quadrant`. Implemented in P7.
enum PlotQuadrantChecks: FormFigureCheck {
    static let formName = "plot quadrant"
    static func extraChecks(scene: FlowScene) -> [String] { [] }
}
#endif
