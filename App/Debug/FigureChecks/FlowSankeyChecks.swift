#if DEBUG || SELFTEST
import FlotionCore

/// Form-specific checks for `flow sankey`. Implemented in P10.
enum FlowSankeyChecks: FormFigureCheck {
    static let formName = "flow sankey"
    static func extraChecks(scene: FlowScene) -> [String] { [] }
}
#endif
