import XCTest

@testable import HandTracking

/// A hand in world metres (wrist at the origin, fingers up = negative y), with each finger out or folded.
private func hand(
    thumbOut: Bool = true, out: [Bool] = [true, true, false, false], isRight: Bool = true,
    thumbTip: SIMD3<Float>? = nil, at tip: SIMD2<Float> = [640, 360]
) -> Hand {
    var w = [SIMD3<Float>](repeating: .zero, count: 21)
    w[1] = [-0.03, -0.03, 0]
    w[2] = [-0.05, -0.05, 0]
    w[3] = [-0.07, -0.07, 0]
    w[4] = thumbTip ?? (thumbOut ? [-0.10, -0.07, 0] : [-0.03, -0.10, 0])
    for f in 0..<4 {
        let x = -0.03 + 0.02 * Float(f)
        let base = 5 + 4 * f
        w[base] = [x, -0.09, 0]
        if out[f] {
            w[base + 1] = [x, -0.13, 0]
            w[base + 2] = [x, -0.155, 0]
            w[base + 3] = [x, -0.175, 0]
        } else {
            w[base + 1] = [x, -0.12, 0]
            w[base + 2] = [x, -0.10, -0.02]
            w[base + 3] = [x, -0.085, -0.02]
        }
    }
    var landmarks = [SIMD3<Float>](repeating: SIMD3(tip.x, tip.y, 0), count: 21)
    landmarks[8] = SIMD3(tip.x, tip.y, 0)
    return Hand(
        landmarks: landmarks, world: w, presence: 1, rightScore: isRight ? 1 : 0,
        rect: RotatedRect(cx: tip.x, cy: tip.y, w: 200, h: 200, angle: 0))
}

/// Points on a circle, starting at angle 0.
private func circle(center: SIMD2<Float>, radius: Float, steps: Int, turns: Float = 1) -> [SIMD2<Float>] {
    (0...steps).map { i in
        let a = Float(i) / Float(steps) * 2 * .pi * turns
        return center + radius * SIMD2(cos(a), sin(a))
    }
}

final class HandShapeTests: XCTestCase {
    func testThumbIndexMiddleOutRingLittleFoldedIsPortalPose() {
        XCTAssertTrue(HandShape.isPortalPose(hand()))
    }

    func testOpenHandIsNotPortalPose() {
        XCTAssertFalse(HandShape.isPortalPose(hand(out: [true, true, true, true])))
    }

    func testThumbTuckedInIsNotPortalPose() {
        XCTAssertFalse(HandShape.isPortalPose(hand(thumbOut: false)))
    }

    func testFistIsNotPortalPose() {
        XCTAssertFalse(HandShape.isPortalPose(hand(out: [false, false, false, false])))
    }
}

final class LoopDetectorTests: XCTestCase {
    func testFullCircleIsFoundWithItsCentreAndRadius() {
        var detector = LoopDetector()
        let found = circle(center: [400, 300], radius: 80, steps: 30).enumerated().compactMap {
            detector.update($1, imageHeight: 720, now: Double($0) / 30)
        }

        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(found[0].center.x, 400, accuracy: 6)
        XCTAssertEqual(found[0].center.y, 300, accuracy: 6)
        XCTAssertEqual(found[0].radius, 80, accuracy: 6)
    }

    func testAlmostClosedCircleIsALoop() {
        var detector = LoopDetector()
        let found = circle(center: [400, 300], radius: 80, steps: 30, turns: 0.88).enumerated().compactMap {
            detector.update($1, imageHeight: 720, now: Double($0) / 30)
        }

        XCTAssertEqual(found.count, 1)
    }

    func testMissSaysWhichCheckFailed() {
        var detector = LoopDetector()
        for (i, p) in circle(center: [400, 300], radius: 10, steps: 30).enumerated() {
            _ = detector.update(p, imageHeight: 720, now: Double(i) / 30)
        }
        let miss = detector.miss(imageHeight: 720) ?? ""

        XCTAssertTrue(miss.contains("radius 10 px (min 29) NO"), miss)
    }

    func testHalfCircleIsNotALoop() {
        var detector = LoopDetector()
        let found = circle(center: [400, 300], radius: 80, steps: 15, turns: 0.5).enumerated().compactMap {
            detector.update($1, imageHeight: 720, now: Double($0) / 30)
        }

        XCTAssertTrue(found.isEmpty)
    }

    func testTinyJitterCircleIsNotALoop() {
        var detector = LoopDetector()
        let found = circle(center: [400, 300], radius: 5, steps: 30).enumerated().compactMap {
            detector.update($1, imageHeight: 720, now: Double($0) / 30)
        }

        XCTAssertTrue(found.isEmpty)
    }

    func testStraightLineBackAndForthIsNotALoop() {
        var detector = LoopDetector()
        let line = (0...30).map { i -> SIMD2<Float> in [300 + 200 * abs(Float(i - 15)) / 15, 300] }
        let found = line.enumerated().compactMap { detector.update($1, imageHeight: 720, now: Double($0) / 30) }

        XCTAssertTrue(found.isEmpty)
    }

    func testCircleSlowerThanTheWindowIsNotALoop() {
        var detector = LoopDetector()
        let found = circle(center: [400, 300], radius: 80, steps: 30).enumerated().compactMap {
            detector.update($1, imageHeight: 720, now: Double($0) * 0.1)  // 3 seconds
        }

        XCTAssertTrue(found.isEmpty)
    }
}

final class SnapDetectorTests: XCTestCase {
    private let touching = hand(out: [true, true, true, true], thumbTip: [-0.01, -0.175, 0])
    private let snapped = hand(out: [true, false, true, true], thumbTip: [-0.06, -0.14, 0])

    func testTouchThenMiddleFoldedSoonAfterIsASnap() {
        var snap = SnapDetector()
        _ = snap.update(touching, imageHeight: 720, now: 0)

        XCTAssertTrue(snap.update(snapped, imageHeight: 720, now: 0.1))
    }

    func testMiddleFoldedLongAfterTheTouchIsNotASnap() {
        var snap = SnapDetector()
        _ = snap.update(touching, imageHeight: 720, now: 0)

        XCTAssertFalse(snap.update(snapped, imageHeight: 720, now: 1.0))
    }

    func testMiddleFoldedWithoutATouchIsNotASnap() {
        var snap = SnapDetector()

        XCTAssertFalse(snap.update(snapped, imageHeight: 720, now: 0))
    }

    func testTouchThenOpenWhileTheHandDropsIsNotASnap() {
        var snap = SnapDetector()
        _ = snap.update(touching, imageHeight: 720, now: 0)
        let dropped = hand(out: [true, false, true, true], thumbTip: [-0.06, -0.14, 0], at: [640, 520])

        XCTAssertFalse(snap.update(dropped, imageHeight: 720, now: 0.1))
    }

    func testHoldingTheAfterPoseSnapsOnce() {
        var snap = SnapDetector()
        _ = snap.update(touching, imageHeight: 720, now: 0)
        _ = snap.update(snapped, imageHeight: 720, now: 0.1)

        XCTAssertFalse(snap.update(snapped, imageHeight: 720, now: 0.15))
    }
}

final class SlingRingTests: XCTestCase {
    /// Both hands in the pose for a few frames, then the right hand draws `turns` circles.
    private func drawCircles(_ ring: inout SlingRing, turns: Int, from start: Double = 0) -> [SlingRing.Event] {
        var events: [SlingRing.Event] = []
        var now = start
        let still = hand(isRight: false, at: [900, 360])
        for _ in 0..<4 {
            let right = hand(at: [400 + 80, 300])
            if let e = ring.update(smoothed: [right, still], raw: [right, still], imageHeight: 720, now: now) {
                events.append(e)
            }
            now += 1.0 / 30
        }
        for _ in 0..<turns {
            for p in circle(center: [400, 300], radius: 80, steps: 30).dropFirst() {
                let right = hand(at: p)
                if let e = ring.update(smoothed: [right, still], raw: [right, still], imageHeight: 720, now: now) {
                    events.append(e)
                }
                now += 1.0 / 30
            }
        }
        return events
    }

    func testCircleWithBothHandsInPoseOpensPortalAtTheCircle() {
        var ring = SlingRing()

        XCTAssertEqual(drawCircles(&ring, turns: 1), [.opened])
        XCTAssertEqual(ring.portal?.center.x ?? 0, 400, accuracy: 6)
        XCTAssertEqual(ring.portal?.radius ?? 0, 200, accuracy: 15)
    }

    func testSecondCircleMakesThePortalBigger() {
        var ring = SlingRing()

        XCTAssertEqual(drawCircles(&ring, turns: 2), [.opened, .grew])
        XCTAssertEqual(ring.portal?.radius ?? 0, 260, accuracy: 20)
    }

    func testCircleWithOneHandOutOfPoseOpensNothing() {
        var ring = SlingRing()
        let open = hand(out: [true, true, true, true], isRight: false, at: [900, 360])
        for (i, p) in circle(center: [400, 300], radius: 80, steps: 30).enumerated() {
            let right = hand(at: p)
            _ = ring.update(smoothed: [right, open], raw: [right, open], imageHeight: 720, now: Double(i) / 30)
        }

        XCTAssertNil(ring.portal)
    }

    /// Pose for a few frames, then a circle drawn with `drawing(i)` as the right hand at step i (nil: lost).
    private func circleAfterPose(_ ring: inout SlingRing, drawing: (Int, SIMD2<Float>) -> Hand?) {
        let still = hand(isRight: false, at: [900, 360])
        var now = 0.0
        for _ in 0..<4 {
            _ = ring.update(smoothed: [hand(at: [480, 300]), still], raw: [], imageHeight: 720, now: now)
            now += 1.0 / 30
        }
        for (i, p) in circle(center: [400, 300], radius: 80, steps: 30).dropFirst().enumerated() {
            let hands = [drawing(i, p), still].compactMap { $0 }
            _ = ring.update(smoothed: hands, raw: [], imageHeight: 720, now: now)
            now += 1.0 / 30
        }
    }

    func testCircleStillOpensWhenTheDrawingHandLosesTheShape() {
        var ring = SlingRing()
        // Halfway round, ring and little finger come out: not the pose, but the index still points.
        circleAfterPose(&ring) { i, p in hand(out: i < 10 ? [true, true, false, false] : [true, true, true, true], at: p) }

        XCTAssertNotNil(ring.portal)
    }

    func testCircleStillOpensAfterAShortTrackingDropout() {
        var ring = SlingRing()
        circleAfterPose(&ring) { i, p in (12..<17).contains(i) ? nil : hand(at: p) }

        XCTAssertNotNil(ring.portal)
    }

    func testAFistEndsThePoseAfterTheHoldTime() {
        var ring = SlingRing()
        let still = hand(isRight: false, at: [900, 360])
        let fist = hand(out: [false, false, false, false], at: [480, 300])
        for i in 0..<4 { _ = ring.update(smoothed: [hand(at: [480, 300]), still], raw: [], imageHeight: 720, now: Double(i) / 30) }
        XCTAssertTrue(ring.armed)
        _ = ring.update(smoothed: [fist, still], raw: [], imageHeight: 720, now: 0.5)
        XCTAssertTrue(ring.armed)  // within the hold time
        _ = ring.update(smoothed: [fist, still], raw: [], imageHeight: 720, now: 0.2 + SlingRing.holdSeconds)

        XCTAssertFalse(ring.armed)
    }

    func testPortalStaysOpenWhenHandsDrop() {
        var ring = SlingRing()
        _ = drawCircles(&ring, turns: 1)
        _ = ring.update(smoothed: [], raw: [], imageHeight: 720, now: 5)

        XCTAssertNotNil(ring.portal)
        XCTAssertEqual(ring.openness(now: 5), 1)
    }

    func testSnapRightAfterTheCircleDoesNotCloseThePortal() {
        var ring = SlingRing()
        _ = drawCircles(&ring, turns: 1)  // ends at about 1.13 s
        let touching = hand(out: [true, true, true, true], thumbTip: [-0.01, -0.175, 0])
        let snapped = hand(out: [true, false, true, true], thumbTip: [-0.06, -0.14, 0])
        _ = ring.update(smoothed: [touching], raw: [touching], imageHeight: 720, now: 1.3)
        let event = ring.update(smoothed: [snapped], raw: [snapped], imageHeight: 720, now: 1.4)

        XCTAssertNil(event)
        XCTAssertNil(ring.portal?.closingAt)
    }

    func testSnapCanReportTheHandAndLeaveThePortalOpen() {
        var ring = SlingRing()
        ring.snapCloses = false
        _ = drawCircles(&ring, turns: 1)
        let touching = hand(out: [true, true, true, true], isRight: false, thumbTip: [-0.01, -0.175, 0])
        let snapped = hand(out: [true, false, true, true], isRight: false, thumbTip: [-0.06, -0.14, 0])
        _ = ring.update(smoothed: [touching], raw: [touching], imageHeight: 720, now: 5)
        let event = ring.update(smoothed: [snapped], raw: [snapped], imageHeight: 720, now: 5.1)

        XCTAssertEqual(event, .snapped(isRight: false))
        XCTAssertNil(ring.portal?.closingAt)
    }

    func testASecondSnapSoonAfterDoesNothing() {
        var ring = SlingRing()
        ring.snapCloses = false
        let touching = hand(out: [true, true, true, true], thumbTip: [-0.01, -0.175, 0])
        let snapped = hand(out: [true, false, true, true], thumbTip: [-0.06, -0.14, 0])
        func snap(at t: Double) -> SlingRing.Event? {
            _ = ring.update(smoothed: [touching], raw: [touching], imageHeight: 720, now: t)
            return ring.update(smoothed: [snapped], raw: [snapped], imageHeight: 720, now: t + 0.1)
        }

        XCTAssertEqual(snap(at: 5), .snapped(isRight: true))
        XCTAssertNil(snap(at: 5.5))
        XCTAssertEqual(snap(at: 5 + SlingRing.snapRepeatSeconds), .snapped(isRight: true))
    }

    func testSnapClosesThePortal() {
        var ring = SlingRing()
        _ = drawCircles(&ring, turns: 1)
        let touching = hand(out: [true, true, true, true], thumbTip: [-0.01, -0.175, 0])
        let snapped = hand(out: [true, false, true, true], thumbTip: [-0.06, -0.14, 0])
        _ = ring.update(smoothed: [touching], raw: [touching], imageHeight: 720, now: 5)
        let event = ring.update(smoothed: [snapped], raw: [snapped], imageHeight: 720, now: 5.1)
        _ = ring.update(smoothed: [], raw: [], imageHeight: 720, now: 5.1 + SlingRing.closeSeconds)

        XCTAssertEqual(event, .closing)
        XCTAssertNil(ring.portal)
    }
}
