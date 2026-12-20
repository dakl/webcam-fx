import Foundation

// Jump into the portal: you walk or lean into it, or it pulls you in, and you are gone. The room
// stays. Jump again and you come back out.

/// The steps of one jump, in time. The renderer reads `pull` and `clip`; the camera feeds
/// `update` with the share of the picture that still shows you.
public struct Jump {
    public static let pullSeconds = 1.3  // the portal pulls you in this fast
    public static let returnSeconds = 1.0  // and gives you back this fast
    public static let goneShare: Float = 0.004  // less of you than this share of the picture: gone
    public static let goneSeconds = 0.5  // for this long
    public static let walkSeconds = 3.0  // still there after this long: the portal pulls you in
    public static let clipSeconds = 0.3  // the portal's edge starts to cut you over this time

    public enum Phase: Equatable {
        case idle
        case walking(since: Double)  // you move into the portal yourself
        case pulling(since: Double)  // the portal pulls you in
        case gone(since: Double)
        case returning(since: Double)
    }

    public enum Event: Equatable { case gone, back }

    public private(set) var phase = Phase.idle
    private var lowSince: Double?

    public init() {}

    /// Not idle: the room replaces the live you, and only the cut-out you is drawn.
    public var isOn: Bool { phase != .idle }

    /// The `j` key: in by walking; then pulled in; then out again. You come out `returnDelay` seconds
    /// after the press, so a portal can open first.
    public mutating func press(now: Double, returnDelay: Double = 0) {
        switch phase {
        case .idle: phase = .walking(since: now)
        case .walking: phase = .pulling(since: now)
        case .pulling, .gone: phase = .returning(since: now + returnDelay)
        case .returning: break
        }
        lowSince = nil
    }

    /// A snap with the portal open: pulled in at once, without the walk.
    public mutating func pullIn(now: Double) {
        switch phase {
        case .idle, .walking: phase = .pulling(since: now)
        case .pulling, .gone, .returning: break
        }
        lowSince = nil
    }

    public mutating func reset() { (phase, lowSince) = (.idle, nil) }

    /// Feed one frame. `visibleShare` is the share of the picture that shows you after the cut.
    public mutating func update(visibleShare: Float, now: Double) -> Event? {
        switch phase {
        case .idle, .gone: return nil
        case .walking(let walked):
            guard visibleShare < Self.goneShare else {
                lowSince = nil
                if now - walked >= Self.walkSeconds { phase = .pulling(since: now) }
                return nil
            }
            let since = lowSince ?? now
            lowSince = since
            guard now - since >= Self.goneSeconds else { return nil }
            phase = .gone(since: now)
            return .gone
        case .pulling(let since):
            guard now - since >= Self.pullSeconds else { return nil }
            phase = .gone(since: now)
            return .gone
        case .returning(let since):
            guard now - since >= Self.returnSeconds else { return nil }
            phase = .idle
            return .back
        }
    }

    /// How far you are pulled in: 0 = where you are, 1 = a dot at the portal's middle.
    public func pull(now: Double) -> Float {
        switch phase {
        case .idle, .walking: return 0
        case .gone: return 1
        case .pulling(let since): return Self.pullCurve(Float((now - since) / Self.pullSeconds))
        case .returning(let since): return 1 - Self.returnCurve(Float((now - since) / Self.returnSeconds))
        }
    }

    /// How much the portal's edge cuts you: 0 = not at all, 1 = only the room side and the inside show.
    public func clip(now: Double) -> Float {
        switch phase {
        case .idle: return 0
        case .gone: return 1
        case .walking(let since), .pulling(let since):
            return Float(min(1, max(0, (now - since) / Self.clipSeconds)))
        case .returning(let since):
            // Out of the portal first, then the cut goes.
            let t = Float((now - since) / Self.returnSeconds)
            return 1 - smoothstep(0.6, 1, t)
        }
    }

    /// A small crouch first, then fast in: ease in, cubic.
    static func pullCurve(_ t: Float) -> Float {
        let x = min(max(t, 0), 1)
        guard x > 0.15 else { return -0.06 * smoothstep(0, 0.15, x) }  // a crouch: a little bigger
        let u = (x - 0.15) / 0.85
        return -0.06 * (1 - u) + u * u * u
    }

    /// Out fast, then slow down: ease out, cubic.
    static func returnCurve(_ t: Float) -> Float {
        let x = min(max(t, 0), 1)
        let u = 1 - x
        return 1 - u * u * u
    }
}

func smoothstep(_ a: Float, _ b: Float, _ x: Float) -> Float {
    let t = min(max((x - a) / (b - a), 0), 1)
    return t * t * (3 - 2 * t)
}
