import Testing
@testable import FlotionCore

@Suite struct FlowValueTests {
    @Test(arguments: [
        (1500.0, "$", "$1500"),
        (-40.0, "$", "\u{2212}$40"),
        (2.5, "€", "€2.5"),
        (900.0, "£", "£900"),
        (120.0, "¥", "¥120"),
        (14.0, "%", "14%"),
        (-6.0, "%", "\u{2212}6%"),
        (28.0, "ms", "28 ms"),
        (4.0, "GB", "4 GB"),
        (-3.0, "GB", "\u{2212}3 GB"),
        (1500.0, nil, "1500"),
        (-7.0, nil, "\u{2212}7"),
        (0.0, "%", "0%"),
        (-0.0, "$", "$0"),
    ] as [(Double, String?, String)])
    func formatsValueWithUnit(value: Double, unit: String?, expected: String) {
        #expect(FlowSyntax.formatValue(value, unit: unit) == expected)
    }

    @Test func emptyUnitIsNoUnit() {
        #expect(FlowSyntax.formatValue(5, unit: "") == "5")
    }
}
