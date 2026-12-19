import Foundation

// The sling ring portal: both hands hold the portal pose, one hand draws a circle, and a portal
// opens there. More circles make it bigger. A finger snap closes it.

/// Finger shapes from a hand's world points (metres), so they do not depend on the distance to the camera.
public enum HandShape {
    static let extendedRatio: Float = 1.15  // tip at least this much farther from the wrist than the middle joint
    static let curledRatio: Float = 0.95  // tip nearer to the wrist than this times the middle joint
    static let thumbOutCm: Float = 4.5  // thumb tip at least this far from the index knuckle

    /// Tip and middle joint (PIP) of index, middle, ring and little finger.
    static let fingers = [(tip: 8, pip: 6), (tip: 12, pip: 10), (tip: 16, pip: 14), (tip: 20, pip: 18)]

    static func distance(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Float {
        let d = a - b
        return (d * d).sum().squareRoot()
    }

    /// Distance across the picture, without depth: the model guesses depth poorly (see `Pinch.gapCm`).
    static func flatCm(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Float {
        let d = SIMD2(a.x - b.x, a.y - b.y)
        return (d * d).sum().squareRoot() * 100
    }

    /// How far a finger's tip is from the wrist, relative to its middle joint. 0 = index, 3 = little.
    static func reach(_ hand: Hand, finger: Int) -> Float {
        let f = fingers[finger]
        let wrist = hand.world[0]
        return distance(hand.world[f.tip], wrist) / max(distance(hand.world[f.pip], wrist), 1e-4)
    }

    public static func isExtended(_ hand: Hand, finger: Int) -> Bool { reach(hand, finger: finger) > extendedRatio }
    public static func isCurled(_ hand: Hand, finger: Int) -> Bool { reach(hand, finger: finger) < curledRatio }
    public static func isThumbOut(_ hand: Hand) -> Bool { flatCm(hand.world[4], hand.world[5]) > thumbOutCm }

    /// Looser, for a hand that already made the portal pose: the index finger still points out. A
    /// hand that draws a circle moves fast and blurs, so its other fingers often fail the full test.
    public static func isDrawing(_ hand: Hand) -> Bool { reach(hand, finger: 0) > 1.05 }

    /// The portal pose: thumb, index and middle finger out; ring and little finger folded.
    public static func isPortalPose(_ hand: Hand) -> Bool {
        isThumbOut(hand) && isExtended(hand, finger: 0) && isExtended(hand, finger: 1)
            && isCurled(hand, finger: 2) && isCurled(hand, finger: 3)
    }
}

/// A circle drawn with one fingertip, in image pixels.
public struct Loop: Equatable {
    public var center: SIMD2<Float>
    public var radius: Float
}

/// Finds a closed circle in a fingertip's recent path.
public struct LoopDetector {
    public static let windowSeconds = 2.0  // a circle must take less than this
    public static let minTurn: Float = 1.75 * .pi  // the path must turn at least this far around its middle
    public static let maxGap: Float = 0.6  // end at most this many radii from the start
    public static let maxSpread: Float = 0.4  // radius standard deviation, as a share of the mean radius
    public static let minRadius: Float = 0.04  // share of the picture's height

    private var points: [(p: SIMD2<Float>, t: Double)] = []

    public init() {}

    /// Feed one frame's fingertip; return the circle on the frame that closes it.
    public mutating func update(_ point: SIMD2<Float>, imageHeight: Float, now: Double) -> Loop? {
        points.append((point, now))
        points.removeAll { now - $0.t > Self.windowSeconds }
        guard points.count >= 8 else { return nil }
        // The newest start that closes a circle: the shortest path that is a full loop.
        for start in stride(from: points.count - 8, through: 0, by: -1) {
            if let loop = Self.loop(points[start...].map(\.p), minRadius: Self.minRadius * imageHeight) {
                points.removeAll()  // the next circle starts fresh
                return loop
            }
        }
        return nil
    }

    public mutating func reset() { points.removeAll() }

    static func loop(_ path: [SIMD2<Float>], minRadius: Float) -> Loop? {
        let center = path.reduce(SIMD2<Float>(), +) / Float(path.count)
        let radii = path.map { p -> Float in
            let d = p - center
            return (d * d).sum().squareRoot()
        }
        let mean = radii.reduce(0, +) / Float(radii.count)
        guard mean >= minRadius else { return nil }
        let variance = radii.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Float(radii.count)
        guard variance.squareRoot() <= maxSpread * mean else { return nil }
        let gap = path.last! - path.first!
        guard (gap * gap).sum().squareRoot() <= maxGap * mean else { return nil }
        var turn: Float = 0
        for (a, b) in zip(path, path.dropFirst()) {
            let (da, db) = (a - center, b - center)
            turn += normalizeAngle(atan2(db.y, db.x) - atan2(da.y, da.x))
        }
        guard abs(turn) >= minTurn else { return nil }
        return Loop(center: center, radius: mean)
    }
}

/// One hand's finger snap, from the camera alone: thumb and middle tip touch, then within a moment
/// the middle finger is folded onto the palm and the thumb is away from it.
///
/// The snap itself takes 2–4 frames and blurs, so this looks at the poses before and after it.
public struct SnapDetector {
    public static let touchCm: Float = 3  // thumb and middle tips closer than this: ready
    public static let apartCm: Float = 4.5  // after the snap, at least this far apart
    public static let withinSeconds = 0.35  // the after-pose must come this soon after the touch

    private var touchedAt: Double?

    public init() {}

    /// Feed one frame of a hand, unsmoothed; return true on the frame of a snap.
    public mutating func update(_ hand: Hand, now: Double) -> Bool {
        let gap = HandShape.flatCm(hand.world[4], hand.world[12])
        if gap < Self.touchCm {
            touchedAt = now
            return false
        }
        guard let t = touchedAt, now - t <= Self.withinSeconds else {
            touchedAt = nil
            return false
        }
        guard gap > Self.apartCm, HandShape.isCurled(hand, finger: 1) else { return false }
        touchedAt = nil
        return true
    }

    public mutating func reset() { touchedAt = nil }
}

/// An open portal, in image pixels.
public struct Portal: Equatable {
    public var center: SIMD2<Float>
    public var radius: Float  // half its height; it is an upright ellipse
    public var openedAt: Double
    public var closingAt: Double?

    public init(center: SIMD2<Float>, radius: Float, openedAt: Double, closingAt: Double?) {
        (self.center, self.radius, self.openedAt, self.closingAt) = (center, radius, openedAt, closingAt)
    }
}

/// The whole gesture: pose, circle, growth and snap.
public struct SlingRing {
    public static let poseFrames = 3  // frames in a row in the pose, so one noisy frame does not arm it
    public static let holdSeconds = 1.0  // a posed hand stays posed this long after it loses the shape
    public static let lostSeconds = 0.4  // a hand that tracking loses this briefly keeps its pose and circle
    public static let sizeFromLoop: Float = 2.5  // the portal is this much bigger than the drawn circle
    public static let growth: Float = 1.3  // each more circle makes it this much bigger
    public static let maxRadius: Float = 0.48  // share of the picture's height
    public static let openSeconds = 0.6
    public static let closeSeconds = 0.4

    public enum Event: Equatable { case opened, grew, closing }

    public private(set) var portal: Portal?
    private var posed: [Bool: Int] = [:]  // frames in a row in the pose, by isRight
    private var heldUntil: [Bool: Double] = [:]  // a hand counts as posed until then, by isRight
    private var lastSeen: [Bool: Double] = [:]
    private var lastNow = 0.0
    private var loops: [Bool: LoopDetector] = [:]
    private var snaps: [Bool: SnapDetector] = [:]

    public init() {}

    /// Both hands hold the portal pose: a circle now opens a portal or makes it bigger.
    /// A hand stays posed for `holdSeconds` after it loses the shape, and longer while its index finger
    /// still points out, so drawing the circle does not undo the pose.
    public var armed: Bool { [true, false].allSatisfy { (heldUntil[$0] ?? -.infinity) >= lastNow } }

    /// The portal or the pose is on: the finger frame and the pinches stay off.
    public var isActive: Bool { portal != nil || armed }

    /// Feed one frame. `smoothed` gives steadier circles; `raw` keeps the speed a snap needs.
    public mutating func update(smoothed: [Hand], raw: [Hand], imageHeight: Float, now: Double) -> Event? {
        if let closing = portal?.closingAt, now - closing >= Self.closeSeconds { portal = nil }
        lastNow = now
        for side in [true, false] where !smoothed.contains(where: { $0.isRight == side }) {
            guard now - (lastSeen[side] ?? -.infinity) > Self.lostSeconds else { continue }  // a short dropout
            (posed[side], heldUntil[side]) = (nil, nil)
            loops[side]?.reset()
            snaps[side]?.reset()
        }
        for hand in smoothed {
            let side = hand.isRight
            lastSeen[side] = now
            if HandShape.isPortalPose(hand) {
                posed[side, default: 0] += 1
                if posed[side]! >= Self.poseFrames { heldUntil[side] = now + Self.holdSeconds }
            } else {
                posed[side] = nil
                if let until = heldUntil[side], until >= now, HandShape.isDrawing(hand) {
                    heldUntil[side] = now + Self.holdSeconds
                }
            }
        }
        var event: Event?
        if armed {
            for hand in smoothed {
                let tip = SIMD2(hand.landmarks[8].x, hand.landmarks[8].y)
                guard let loop = loops[hand.isRight, default: .init()].update(tip, imageHeight: imageHeight, now: now)
                else { continue }
                event = drew(loop, imageHeight: imageHeight, now: now)
            }
        } else {
            for side in [true, false] { loops[side]?.reset() }
        }
        if portal != nil, portal?.closingAt == nil {
            for hand in raw where snaps[hand.isRight, default: .init()].update(hand, now: now) {
                portal?.closingAt = now
                event = .closing
            }
        }
        return event
    }

    private mutating func drew(_ loop: Loop, imageHeight: Float, now: Double) -> Event {
        let maxRadius = Self.maxRadius * imageHeight
        if var p = portal, p.closingAt == nil {
            p.radius = min(p.radius * Self.growth, maxRadius)
            portal = p
            return .grew
        }
        portal = Portal(
            center: loop.center, radius: min(loop.radius * Self.sizeFromLoop, maxRadius), openedAt: now, closingAt: nil)
        return .opened
    }

    /// 0 when shut, 1 when fully open, for the opening and closing animation.
    public func openness(now: Double) -> Float {
        guard let p = portal else { return 0 }
        if let c = p.closingAt { return Float(max(0, 1 - (now - c) / Self.closeSeconds)) }
        return Float(min(1, max(0, (now - p.openedAt) / Self.openSeconds)))
    }
}

extension SlingRing {
    /// Open a portal without the gesture, for the jump.
    public mutating func open(center: SIMD2<Float>, radius: Float, now: Double) {
        portal = Portal(center: center, radius: radius, openedAt: now, closingAt: nil)
    }

    /// Start to close the portal, as a snap does.
    public mutating func close(now: Double) {
        if portal != nil, portal?.closingAt == nil { portal?.closingAt = now }
    }
}
