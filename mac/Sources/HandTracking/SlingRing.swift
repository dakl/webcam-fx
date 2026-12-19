import Foundation

// The sling ring portal: both hands hold the portal pose, one hand draws a circle, and a portal
// opens there. More circles make it bigger. A finger snap closes it.

/// Finger shapes from a hand's world points (metres), so they do not depend on the distance to the camera.
public enum HandShape {
    static let extendedRatio: Float = 1.15  // tip at least this much farther from the wrist than the middle joint
    static let curledRatio: Float = 0.95  // tip nearer to the wrist than this times the middle joint
    static let thumbOutCm: Float = 3.5  // thumb tip at least this far from the index knuckle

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

    /// For the terminal: each part of the pose test, with its number and limit.
    public static func describe(_ hand: Hand) -> String {
        let r = (0..<4).map { reach(hand, finger: $0) }
        func mark(_ ok: Bool) -> String { ok ? "ok" : "NO" }
        return String(
            format: "thumb %.1f cm (min %.1f) %@, index %.2f %@, middle %.2f %@ (min %.2f), ring %.2f %@, little %.2f %@ (max %.2f)",
            flatCm(hand.world[4], hand.world[5]), thumbOutCm, mark(isThumbOut(hand)), r[0], mark(r[0] > extendedRatio),
            r[1], mark(r[1] > extendedRatio), extendedRatio, r[2], mark(r[2] < curledRatio), r[3], mark(r[3] < curledRatio),
            curledRatio)
    }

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
    public static let windowSeconds = 2.5  // a circle must take less than this
    public static let minTurn: Float = 1.6 * .pi  // the path must turn at least this far around its middle
    public static let maxGap: Float = 0.8  // end at most this many radii from the start
    public static let maxSpread: Float = 0.5  // radius standard deviation, as a share of the mean radius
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

    /// How round a path is: its middle, mean radius, how much the radius varies and how far the
    /// ends are apart (both as shares of the radius), and how far it turns round its middle.
    struct Shape {
        var center: SIMD2<Float>, radius: Float, spread: Float, gap: Float, turn: Float

        init(_ path: [SIMD2<Float>]) {
            center = path.reduce(SIMD2<Float>(), +) / Float(path.count)
            let c = center
            let radii = path.map { p -> Float in
                let d = p - c
                return (d * d).sum().squareRoot()
            }
            radius = radii.reduce(0, +) / Float(radii.count)
            let r = max(radius, 1e-3)
            spread = (radii.reduce(0) { $0 + ($1 - r) * ($1 - r) } / Float(radii.count)).squareRoot() / r
            let d = path.last! - path.first!
            gap = (d * d).sum().squareRoot() / r
            turn = 0
            for (a, b) in zip(path, path.dropFirst()) {
                let (da, db) = (a - c, b - c)
                turn += normalizeAngle(atan2(db.y, db.x) - atan2(da.y, da.x))
            }
            turn = abs(turn)
        }
    }

    static func loop(_ path: [SIMD2<Float>], minRadius: Float) -> Loop? {
        let shape = Shape(path)
        guard shape.radius >= minRadius, shape.spread <= maxSpread, shape.gap <= maxGap, shape.turn >= minTurn
        else { return nil }
        return Loop(center: shape.center, radius: shape.radius)
    }

    /// For the terminal: why the last `windowSeconds` of the path are not a circle. Nil when the path
    /// turned less than half a circle, which is just a hand that moves.
    public func miss(imageHeight: Float) -> String? {
        guard points.count >= 8 else { return nil }
        let s = Shape(points.map(\.p))
        guard s.turn >= .pi else { return nil }
        func check(_ ok: Bool) -> String { ok ? "ok" : "NO" }
        let minR = Self.minRadius * imageHeight
        return String(
            format:
                "circle missed: turn %.2f of %.2f turns %@, roundness %.2f (max %.2f) %@, ends apart %.2f (max %.2f) %@, radius %.0f px (min %.0f) %@",
            s.turn / (2 * .pi), Self.minTurn / (2 * .pi), check(s.turn >= Self.minTurn), s.spread, Self.maxSpread,
            check(s.spread <= Self.maxSpread), s.gap, Self.maxGap, check(s.gap <= Self.maxGap), s.radius, minR,
            check(s.radius >= minR))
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
    public static let maxWristMove: Float = 0.06  // share of the picture's height: a snap moves the fingers, not the hand

    private var touchedAt: Double?
    private var touchedWrist = SIMD2<Float>()

    public init() {}

    /// Feed one frame of a hand, unsmoothed; return true on the frame of a snap. A hand that drops or
    /// relaxes can touch thumb and middle finger and open them again, so the wrist must stay still.
    public mutating func update(_ hand: Hand, imageHeight: Float, now: Double) -> Bool {
        let gap = HandShape.flatCm(hand.world[4], hand.world[12])
        let wrist = SIMD2(hand.landmarks[0].x, hand.landmarks[0].y)
        if gap < Self.touchCm {
            (touchedAt, touchedWrist) = (now, wrist)
            return false
        }
        guard let t = touchedAt, now - t <= Self.withinSeconds else {
            touchedAt = nil
            return false
        }
        guard gap > Self.apartCm, HandShape.isCurled(hand, finger: 1) else { return false }
        touchedAt = nil
        let moved = wrist - touchedWrist
        return (moved * moved).sum().squareRoot() <= Self.maxWristMove * imageHeight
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
    public static let snapAfterSeconds = 1.0  // no snap this soon after a circle: the hand is still settling
    public static let snapRepeatSeconds = 2.0  // one snap can be seen several times: only the first counts

    public enum Event: Equatable {
        case opened, grew, closing
        case snapped(isRight: Bool)
    }

    /// True: a snap closes the portal (`.closing`). False: a snap only reports `.snapped` and which
    /// hand made it, with or without a portal, and the caller decides what it does.
    public var snapCloses = true

    public private(set) var portal: Portal?
    private var posed: [Bool: Int] = [:]  // frames in a row in the pose, by isRight
    private var heldUntil: [Bool: Double] = [:]  // a hand counts as posed until then, by isRight
    private var lastSeen: [Bool: Double] = [:]
    private var lastNow = 0.0
    private var lastCircleAt = -Double.infinity
    private var lastSnapAt = -Double.infinity

    /// What the gesture saw on the last frame, for the terminal: pose changes, arming, missed circles.
    public private(set) var notes: [String] = []
    private var poseShown: [Bool: (ok: Bool, at: Double)] = [:]
    private var armedShown = false
    private var missShownAt = -Double.infinity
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
        notes = []
        for side in [true, false] where !smoothed.contains(where: { $0.isRight == side }) {
            guard now - (lastSeen[side] ?? -.infinity) > Self.lostSeconds else { continue }  // a short dropout
            (posed[side], heldUntil[side]) = (nil, nil)
            loops[side]?.reset()
            snaps[side]?.reset()
        }
        for hand in smoothed {
            let side = hand.isRight
            lastSeen[side] = now
            let ok = HandShape.isPortalPose(hand)
            // A change, at most every half second, so a hand on the edge of the pose does not flood the terminal.
            if poseShown[side].map({ $0.ok != ok && now - $0.at >= 0.5 }) ?? true {
                poseShown[side] = (ok, now)
                let name = side ? "right hand" : "left hand"
                notes.append(ok ? "\(name): pose ok" : "\(name): not the pose: \(HandShape.describe(hand))")
            }
            if ok {
                posed[side, default: 0] += 1
                if posed[side]! >= Self.poseFrames { heldUntil[side] = now + Self.holdSeconds }
            } else {
                posed[side] = nil
                if let until = heldUntil[side], until >= now, HandShape.isDrawing(hand) {
                    heldUntil[side] = now + Self.holdSeconds
                }
            }
        }
        if armed != armedShown {
            armedShown = armed
            notes.append(armed ? "armed: draw a circle" : "not armed")
        }
        var event: Event?
        if armed {
            for hand in smoothed {
                let tip = SIMD2(hand.landmarks[8].x, hand.landmarks[8].y)
                guard let loop = loops[hand.isRight, default: .init()].update(tip, imageHeight: imageHeight, now: now)
                else {
                    if now - missShownAt >= 1, let miss = loops[hand.isRight]?.miss(imageHeight: imageHeight) {
                        missShownAt = now
                        notes.append("\(hand.isRight ? "right" : "left") hand \(miss)")
                    }
                    continue
                }
                event = drew(loop, imageHeight: imageHeight, now: now)
            }
        } else {
            for side in [true, false] { loops[side]?.reset() }
        }
        if !snapCloses || (portal != nil && portal?.closingAt == nil) {
            for hand in raw where snaps[hand.isRight, default: .init()].update(hand, imageHeight: imageHeight, now: now) {
                guard now - lastCircleAt >= Self.snapAfterSeconds, now - lastSnapAt >= Self.snapRepeatSeconds
                else { continue }
                lastSnapAt = now
                if snapCloses {
                    portal?.closingAt = now
                    event = .closing
                } else {
                    event = .snapped(isRight: hand.isRight)
                }
            }
        }
        return event
    }

    private mutating func drew(_ loop: Loop, imageHeight: Float, now: Double) -> Event {
        lastCircleAt = now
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
