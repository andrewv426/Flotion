#if DEBUG || SELFTEST
import FlotionCore

/// Form-specific checks for `cells`. Implemented in P8.
enum CellsChecks: FormFigureCheck {
    static let formName = "cells"
    static func extraChecks(scene: FlowScene) -> [String] { [] }
}
#endif
