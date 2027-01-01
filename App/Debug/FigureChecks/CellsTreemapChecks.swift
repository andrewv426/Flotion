#if DEBUG || SELFTEST
import FlotionCore

/// Form-specific checks for `cells treemap`. Implemented in P8.
enum CellsTreemapChecks: FormFigureCheck {
    static let formName = "cells treemap"
    static func extraChecks(scene: FlowScene) -> [String] { [] }
}
#endif
