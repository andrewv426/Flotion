#if DEBUG || SELFTEST
import AppKit

extension SelfTest {
    static func checkWheelEvent(_ check: (Bool, String) -> Void) {
        guard let turn = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: 120, wheel2: 0, wheel3: 0) else {
            return check(false, "create a pixel wheel turn")
        }
        turn.flags = [.maskShift, .maskCommand]
        let event = TestHost.unmodifiedWheelEvent(turn)
        check(event?.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty == true &&
              event?.hasPreciseScrollingDeltas == true && event?.scrollingDeltaY == 120,
              "a synthetic wheel turn keeps its pixel distance and ignores held modifiers")
    }
}
#endif
