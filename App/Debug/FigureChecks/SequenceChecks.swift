#if DEBUG || SELFTEST
import FlotionCore

/// Form-specific checks for `sequence`. Implemented in P4.
enum SequenceChecks: FormFigureCheck {
    static let formName = "sequence"
    static func extraChecks(scene: FlowScene) -> [String] { [] }
}
#endif
