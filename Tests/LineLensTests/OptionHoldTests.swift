import CoreGraphics
import XCTest
@testable import LineLens

final class OptionHoldTests: XCTestCase {
    func testShortTapDoesNotPeekAndLongPressEndsOnRelease() {
        var hold = OptionHold()
        let start = ContinuousClock.now
        XCTAssertFalse(hold.update(flags: .maskAlternate, keyDownCount: 0, at: start))
        XCTAssertFalse(hold.update(flags: [], keyDownCount: 0, at: start + .milliseconds(200)))
        let second = start + .seconds(1)
        let flags: CGEventFlags = [.maskAlternate, .maskAlphaShift]
        XCTAssertFalse(hold.update(flags: flags, keyDownCount: 0, at: second))
        XCTAssertFalse(hold.update(flags: flags, keyDownCount: 0, at: second + .milliseconds(299)))
        XCTAssertTrue(hold.update(flags: flags, keyDownCount: 0, at: second + .milliseconds(300)))
        XCTAssertFalse(hold.update(flags: .maskAlphaShift, keyDownCount: 0, at: second + .milliseconds(301)))
    }

    func testShortcutSuppressesPeekUntilOptionIsReleased() {
        for modifier in [CGEventFlags.maskCommand, .maskControl, .maskShift, .maskSecondaryFn] {
            var hold = OptionHold()
            let start = ContinuousClock.now
            XCTAssertFalse(hold.update(flags: .maskAlternate, keyDownCount: 0, at: start))
            XCTAssertTrue(hold.update(flags: .maskAlternate, keyDownCount: 0, at: start + .milliseconds(300)))
            XCTAssertFalse(hold.update(flags: [.maskAlternate, modifier], keyDownCount: 0, at: start + .milliseconds(400)))
            XCTAssertFalse(hold.update(flags: .maskAlternate, keyDownCount: 0, at: start + .seconds(1)))
            XCTAssertFalse(hold.update(flags: [], keyDownCount: 0, at: start + .seconds(2)))
            XCTAssertFalse(hold.update(flags: .maskAlternate, keyDownCount: 0, at: start + .seconds(3)))
            XCTAssertTrue(hold.update(flags: .maskAlternate, keyDownCount: 0, at: start + .seconds(4)))
        }
    }

    func testKeyDownDuringHoldSuppressesPeekEvenIfKeyWasReleasedBetweenTicks() {
        var hold = OptionHold()
        let start = ContinuousClock.now
        XCTAssertFalse(hold.update(flags: [], keyDownCount: 10, at: start))
        XCTAssertFalse(hold.update(flags: .maskAlternate, keyDownCount: 11, at: start + .milliseconds(100)))
        XCTAssertFalse(hold.update(flags: .maskAlternate, keyDownCount: 11, at: start + .seconds(1)))
        hold.reset()
        XCTAssertFalse(hold.update(flags: .maskAlternate, keyDownCount: 11, at: start + .seconds(2)))
        XCTAssertTrue(hold.update(flags: .maskAlternate, keyDownCount: 11, at: start + .seconds(3)))
        XCTAssertFalse(hold.update(flags: .maskAlternate, keyDownCount: 12, at: start + .seconds(4)))
    }
}
