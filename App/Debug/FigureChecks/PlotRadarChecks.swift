#if DEBUG || SELFTEST
import FlotionCore

/// Form-specific checks for `plot radar`. Implemented in P7.
enum PlotRadarChecks: FormFigureCheck {
    static let formName = "plot radar"
    static func extraChecks(scene: FlowScene) -> [String] { [] }
}
#endif
