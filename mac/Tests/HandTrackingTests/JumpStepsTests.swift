import XCTest

@testable import HandTracking

final class JumpStepsTests: XCTestCase {
    func testPressesGoWalkPullBack() {
        var jump = Jump()
        XCTAssertFalse(jump.isOn)
        jump.press(now: 0)
        XCTAssertEqual(jump.phase, .walking(since: 0))
        jump.press(now: 1)
        XCTAssertEqual(jump.phase, .pulling(since: 1))
        jump.press(now: 1.5)
        XCTAssertEqual(jump.phase, .returning(since: 1.5))
        jump.press(now: 1.6)  // nothing while you come back
        XCTAssertEqual(jump.phase, .returning(since: 1.5))
    }

    func testWalkingIsGoneOnlyAfterYouStayOutOfSight() {
        var jump = Jump()
        jump.press(now: 0)
        XCTAssertNil(jump.update(visibleShare: 0.2, now: 0.1))
        XCTAssertNil(jump.update(visibleShare: 0, now: 0.2))
        XCTAssertNil(jump.update(visibleShare: 0.1, now: 0.5))  // seen again: the wait starts over
        XCTAssertNil(jump.update(visibleShare: 0, now: 0.6))
        XCTAssertNil(jump.update(visibleShare: 0, now: 1.0))
        XCTAssertEqual(jump.update(visibleShare: 0, now: 1.1), .gone)
        XCTAssertEqual(jump.phase, .gone(since: 1.1))
    }

    func testPullInSkipsTheWalk() {
        var jump = Jump()
        jump.pullIn(now: 2)
        XCTAssertEqual(jump.phase, .pulling(since: 2))
        jump.pullIn(now: 2.5)  // nothing while you are pulled
        XCTAssertEqual(jump.phase, .pulling(since: 2))
    }

    func testReturnWaitsForThePortalToOpen() {
        var jump = Jump()
        jump.pullIn(now: 0)
        _ = jump.update(visibleShare: 0, now: Jump.pullSeconds)
        jump.press(now: 5, returnDelay: 0.6)
        XCTAssertEqual(jump.pull(now: 5.3), 1)  // still gone while the portal opens
        XCTAssertNil(jump.update(visibleShare: 0, now: 5.6 + Jump.returnSeconds - 0.05))
        XCTAssertEqual(jump.update(visibleShare: 0, now: 5.6 + Jump.returnSeconds), .back)
    }

    func testWalkingTurnsIntoAPullWhenYouStay() {
        var jump = Jump()
        jump.press(now: 0)
        XCTAssertNil(jump.update(visibleShare: 0.2, now: Jump.walkSeconds - 0.1))
        XCTAssertEqual(jump.phase, .walking(since: 0))
        XCTAssertNil(jump.update(visibleShare: 0.2, now: Jump.walkSeconds))
        XCTAssertEqual(jump.phase, .pulling(since: Jump.walkSeconds))
    }

    func testPullEndsGoneAndReturnEndsBack() {
        var jump = Jump()
        jump.press(now: 0)
        jump.press(now: 0)
        XCTAssertNil(jump.update(visibleShare: 1, now: Jump.pullSeconds / 2))
        XCTAssertEqual(jump.update(visibleShare: 1, now: Jump.pullSeconds), .gone)
        XCTAssertEqual(jump.pull(now: 5), 1)
        jump.press(now: 10)
        XCTAssertNil(jump.update(visibleShare: 1, now: 10.5))
        XCTAssertEqual(jump.update(visibleShare: 1, now: 10 + Jump.returnSeconds), .back)
        XCTAssertFalse(jump.isOn)
    }

    func testPullCrouchesThenGoesAllTheWay() {
        XCTAssertEqual(Jump.pullCurve(0), 0, accuracy: 1e-6)
        XCTAssertLessThan(Jump.pullCurve(0.15), 0)  // a little bigger first
        XCTAssertEqual(Jump.pullCurve(1), 1, accuracy: 1e-6)
        XCTAssertEqual(Jump.returnCurve(0), 0, accuracy: 1e-6)
        XCTAssertEqual(Jump.returnCurve(1), 1, accuracy: 1e-6)
    }

    func testClipComesInAndGoesAfterTheReturn() {
        var jump = Jump()
        XCTAssertEqual(jump.clip(now: 0), 0)
        jump.press(now: 0)
        XCTAssertEqual(jump.clip(now: Jump.clipSeconds), 1)
        jump.press(now: 1)
        jump.press(now: 2)
        XCTAssertEqual(jump.clip(now: 2.1), 1)  // still cut while you come out of the portal
        XCTAssertEqual(jump.clip(now: 2 + Jump.returnSeconds), 0, accuracy: 1e-6)
    }

    func testRingOpensAndClosesWithoutTheGesture() {
        var ring = SlingRing()
        ring.open(center: [100, 100], radius: 50, now: 0)
        XCTAssertEqual(ring.openness(now: SlingRing.openSeconds), 1)
        ring.close(now: 1)
        XCTAssertEqual(ring.portal?.closingAt, 1)
        _ = ring.update(smoothed: [], raw: [], imageHeight: 720, now: 1.01 + SlingRing.closeSeconds)
        XCTAssertNil(ring.portal)
    }
}
