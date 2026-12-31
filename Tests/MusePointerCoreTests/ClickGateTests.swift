import XCTest
@testable import MusePointerCore

final class ClickGateTests: XCTestCase {
    let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)

    /// A frame right after a wink at `onset`, with the click position at (100, 200).
    func wink(count: Int, sent: Double, onset: Double) -> Frame {
        Frame(count: count, xy: CGPoint(x: 110, y: 210), ring: CGPoint(x: 100, y: 200),
              age: 0.02, onsetAge: sent - onset, sent: sent)
    }

    func testClicksOnlyWhenArmed() {
        var gate = ClickGate()
        XCTAssertNil(gate.accept(wink(count: 1, sent: 10, onset: 9.7), now: 10, bounds: screen))
        gate.arm(now: 10, count: 1)
        XCTAssertEqual(gate.accept(wink(count: 2, sent: 11, onset: 10.7), now: 11, bounds: screen),
                       CGPoint(x: 100, y: 200))
        // The same wink in the next frame does not click again.
        XCTAssertNil(gate.accept(wink(count: 2, sent: 11.02, onset: 10.7), now: 11.02, bounds: screen))
    }

    func testIgnoresAWinkThatStartedBeforeArming() {
        var gate = ClickGate()
        gate.arm(now: 10, count: 0)
        // The pulse began 0.5 s after arming, inside the 0.6 s guard.
        XCTAssertNil(gate.accept(wink(count: 1, sent: 10.75, onset: 10.5), now: 10.75, bounds: screen))
        XCTAssertTrue(gate.live)
    }

    func testSpacesClicksByAtLeast0_8Seconds() {
        var gate = ClickGate()
        gate.arm(now: 0, count: 0)
        XCTAssertNotNil(gate.accept(wink(count: 1, sent: 5, onset: 4.7), now: 5, bounds: screen))
        XCTAssertNil(gate.accept(wink(count: 2, sent: 5.7, onset: 5.4), now: 5.7, bounds: screen))
        XCTAssertNotNil(gate.accept(wink(count: 3, sent: 6.6, onset: 6.3), now: 6.6, bounds: screen))
    }

    func testStaleOrPausedFramesDisarm() {
        var gate = ClickGate()
        gate.arm(now: 0, count: 0)
        XCTAssertNil(gate.accept(wink(count: 1, sent: 5, onset: 4.7), now: 5.3, bounds: screen))
        XCTAssertFalse(gate.live)

        gate.arm(now: 0, count: 0)
        var paused = wink(count: 1, sent: 5, onset: 4.7)
        paused.paused = true
        XCTAssertNil(gate.accept(paused, now: 5, bounds: screen))
        XCTAssertFalse(gate.live)
    }

    func testWheelCarriesFractionalPixels() {
        var wheel = VerticalWheel()
        var frame = Frame(xy: CGPoint(x: 50, y: 50), scroll: 30)
        XCTAssertNil(wheel.pixels(frame, at: 1.00, bounds: screen))
        // 30 px/s for 20 ms is 0.6 px: nothing yet, then a whole pixel on the next frame.
        XCTAssertNil(wheel.pixels(frame, at: 1.02, bounds: screen))
        XCTAssertEqual(wheel.pixels(frame, at: 1.04, bounds: screen)?.1, 1)
        frame.scroll = -5000
        // Reversing clears the remainder; the speed is capped at 1050 px/s.
        XCTAssertEqual(wheel.pixels(frame, at: 1.06, bounds: screen)?.1, -21)
    }
}
