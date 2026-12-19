import AVFoundation
import CoreImage
import CoreImage.CIFilterBuiltins
import HandTracking

/// The room without you: it learns each pixel when the person mask says you are not on it. Where it
/// has never seen the room (you sat there all the time), it fills in a blur of what is around.
///
/// Camera queue only.
final class RoomPlate {
    static let rate: CGFloat = 0.1  // share of a new frame mixed in where the room shows

    private let context: CIContext
    private var accumulator: CIImageAccumulator?
    private var learned = false

    init(context: CIContext) { self.context = context }

    func reset() {
        accumulator = nil
        learned = false
    }

    /// Mix in the parts of `picture` where `person` (white = you) is black.
    func learn(_ picture: CIImage, person: CIImage) {
        let extent = picture.extent
        if accumulator?.extent != extent {
            accumulator = CIImageAccumulator(extent: extent, format: .RGBAh)
            accumulator?.setImage(CIImage(color: .clear).cropped(to: extent))
        }
        guard let accumulator else { return }
        // A wide margin round you: the mask's edge is soft, and hair and shadows go past it.
        // A weak mask (a hand near the camera, a blur) still means you: learn only where it is near 0.
        let room = grown(person, by: 14)
            .applyingFilter(
                "CIColorMatrix",
                parameters: [
                    "inputRVector": CIVector(x: -4 * Self.rate, y: 0, z: 0, w: 0),
                    "inputBiasVector": CIVector(x: Self.rate, y: 0, z: 0, w: 0),
                ]
            ).applyingFilter("CIColorClamp")
        // In premultiplied colour: old·(1−m) + picture·m. Alpha counts how much of the room it has seen.
        let mixed = picture.applyingFilter(
            "CIBlendWithRedMask", parameters: [kCIInputBackgroundImageKey: accumulator.image(), kCIInputMaskImageKey: room]
        ).cropped(to: extent)
        accumulator.setImage(mixed)
        learned = true
    }

    /// The room, the size of `extent`; nil before the first `learn`.
    func room(_ extent: CGRect) -> CIImage? {
        guard learned, let plate = accumulator?.image() else { return nil }
        // Holes: blur the premultiplied plate and divide by its alpha, at two sizes, at a quarter size.
        let small = plate.transformed(by: CGAffineTransform(scaleX: 0.25, y: 0.25))
        func blur(_ sigma: Double) -> CIImage {
            small.clampedToExtent().applyingGaussianBlur(sigma: sigma).cropped(to: small.extent)
                .transformed(by: CGAffineTransform(scaleX: 4, y: 4))
        }
        let (near, far) = (blur(4), blur(30))
        let grey = CIImage(color: CIColor(red: 0.35, green: 0.35, blue: 0.35)).cropped(to: extent)
        let farFilled = colour(far).applyingFilter(
            "CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: grey, kCIInputMaskImageKey: alphaMask(far, gain: 6, bias: 0)])
        let filled = colour(near).applyingFilter(
            "CIBlendWithMask",
            parameters: [kCIInputBackgroundImageKey: farFilled, kCIInputMaskImageKey: alphaMask(near, gain: 3, bias: -0.6)])
        // The sharp plate where it has seen enough, else the fill.
        return colour(plate).applyingFilter(
            "CIBlendWithMask",
            parameters: [kCIInputBackgroundImageKey: filled, kCIInputMaskImageKey: alphaMask(plate, gain: 3, bias: -0.5)]
        ).cropped(to: extent)
    }

    /// The colour of a premultiplied image, opaque.
    private func colour(_ image: CIImage) -> CIImage {
        image.applyingFilter("CIUnpremultiply").applyingFilter(
            "CIColorMatrix",
            parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0), "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 1)])
    }

    /// Grey from an image's alpha: alpha·gain + bias, clamped, opaque.
    private func alphaMask(_ image: CIImage, gain: CGFloat, bias: CGFloat) -> CIImage {
        image.applyingFilter(
            "CIColorMatrix",
            parameters: [
                "inputRVector": CIVector(x: 0, y: 0, z: 0, w: gain), "inputGVector": CIVector(x: 0, y: 0, z: 0, w: gain),
                "inputBVector": CIVector(x: 0, y: 0, z: 0, w: gain), "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                "inputBiasVector": CIVector(x: bias, y: bias, z: bias, w: 1),
            ]
        ).applyingFilter("CIColorClamp")
    }
}

/// The time of day with tenths, for terminal lines, to match them with a screen recording.
func timeOfDay() -> String {
    let f = DateFormatter()
    f.dateFormat = "HH:mm:ss.S"
    return f.string(from: Date())
}

/// A white-on-black mask made bigger by `radius` pixels.
func grown(_ mask: CIImage, by radius: Double) -> CIImage {
    mask.clampedToExtent().applyingFilter("CIMorphologyMaximum", parameters: [kCIInputRadiusKey: radius])
        .cropped(to: mask.extent)
}

/// The parts of the jump that need Core Image: you cut out, pulled and cut by the portal's edge.
enum JumpLayers {
    /// You, cut out of `picture` (premultiplied, clear round you), pulled toward the portal's middle
    /// and cut by its edge. Also the mask that was used, for how much of you still shows.
    static func traveller(
        picture: CIImage, person: CIImage, portal: Portal?, openness: Float, pull: Float, clip: Float, roomSideRight: Bool
    ) -> (image: CIImage, mask: CIImage) {
        let extent = picture.extent
        guard let portal else { return (CIImage.empty().cropped(to: extent), CIImage(color: .black).cropped(to: extent)) }
        let h = extent.height
        let c = CGPoint(x: CGFloat(portal.center.x), y: h - CGFloat(portal.center.y))
        let ry = CGFloat(portal.radius * openness)
        let rx = ry * 0.8

        // The pull: everything scales toward the portal's middle. Below 0 it is the crouch, a little bigger.
        // The picture's edges cut you (most often at the bottom): fade them while you are pulled, or
        // the cut shows as a straight line when you shrink.
        let person = person.applyingFilter(
            "CIMultiplyCompositing",
            parameters: [kCIInputBackgroundImageKey: edgeFade(extent, amount: CGFloat(min(1, abs(pull) * 6)))])
        let s = CGFloat(max(0.001, 1 - pull))
        let move = CGAffineTransform(translationX: -c.x, y: -c.y).concatenating(CGAffineTransform(scaleX: s, y: s))
            .concatenating(CGAffineTransform(translationX: c.x, y: c.y))
        let you = picture.applyingFilter(
            "CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: CIImage.empty(), kCIInputMaskImageKey: person]
        ).transformed(by: move)
        let yourMask = person.transformed(by: move).composited(over: CIImage(color: .black)).cropped(to: extent)

        // The cut: the inside of the portal and the room side of its middle line show; the far side does not.
        let inside = CIFilter.radialGradient()
        inside.center = .zero
        inside.radius0 = Float(ry * 0.96)
        inside.radius1 = Float(ry)
        inside.color0 = CIColor(red: 1, green: 1, blue: 1)
        inside.color1 = CIColor(red: 0, green: 0, blue: 0)
        let ellipse = inside.outputImage!.transformed(
            by: CGAffineTransform(scaleX: rx / max(ry, 1), y: 1).concatenating(CGAffineTransform(translationX: c.x, y: c.y)))
        let side = CIFilter.linearGradient()
        let soft: CGFloat = 12
        side.point0 = CGPoint(x: c.x + (roomSideRight ? soft : -soft), y: 0)
        side.point1 = CGPoint(x: c.x - (roomSideRight ? soft : -soft), y: 0)
        side.color0 = CIColor(red: 1, green: 1, blue: 1)
        side.color1 = CIColor(red: 0, green: 0, blue: 0)
        let door = ellipse.applyingFilter("CIMaximumCompositing", parameters: [kCIInputBackgroundImageKey: side.outputImage!])
        // clip 0 → all white; 1 → the door.
        let cut = door.applyingFilter(
            "CIColorMatrix",
            parameters: [
                "inputRVector": CIVector(x: CGFloat(clip), y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: CGFloat(clip), z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: CGFloat(clip), w: 0),
                "inputBiasVector": CIVector(x: CGFloat(1 - clip), y: CGFloat(1 - clip), z: CGFloat(1 - clip), w: 0),
            ]
        ).cropped(to: extent)

        // Fade out the last bit of the pull, so the dot does not pop.
        let fade = CGFloat(min(1, max(0, (1 - pull) / 0.15)))
        let mask = yourMask.applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: cut])
            .applyingFilter("CIColorMatrix", parameters: ["inputRVector": CIVector(x: fade, y: 0, z: 0, w: 0)])
            .cropped(to: extent)
        // Core Image's colour matrix works on unpremultiplied colour: scaling alpha fades the picture.
        let image = you.applyingFilter(
            "CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: CIImage.empty(), kCIInputMaskImageKey: cut]
        ).applyingFilter("CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: fade)])
            .cropped(to: extent)
        return (image, mask)
    }

    /// White, going to black near the picture's edges (most at the bottom) as `amount` goes 0 → 1.
    static func edgeFade(_ e: CGRect, amount: CGFloat) -> CIImage {
        func ramp(_ from: CGPoint, _ to: CGPoint) -> CIImage {
            let g = CIFilter.linearGradient()
            (g.point0, g.point1) = (from, to)
            g.color0 = CIColor(red: 1 - amount, green: 1 - amount, blue: 1 - amount)
            g.color1 = CIColor(red: 1, green: 1, blue: 1)
            return g.outputImage!
        }
        let (w, h) = (e.width, e.height)
        let ramps = [
            ramp(CGPoint(x: 0, y: e.minY), CGPoint(x: 0, y: e.minY + h * 0.25)),  // bottom
            ramp(CGPoint(x: 0, y: e.maxY), CGPoint(x: 0, y: e.maxY - h * 0.06)),  // top
            ramp(CGPoint(x: e.minX, y: 0), CGPoint(x: e.minX + w * 0.06, y: 0)),
            ramp(CGPoint(x: e.maxX, y: 0), CGPoint(x: e.maxX - w * 0.06, y: 0)),
        ]
        return ramps.dropFirst().reduce(ramps[0]) {
            $1.applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: $0])
        }.cropped(to: e)
    }

    /// `picture` with you replaced by the room, where `person` is white (a little grown).
    static func emptyRoom(picture: CIImage, person: CIImage, room: CIImage?) -> CIImage {
        guard let room else { return picture }
        return room.applyingFilter(
            "CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: picture, kCIInputMaskImageKey: grown(person, by: 6)]
        ).cropped(to: picture.extent)
    }

    /// Mean of a white-on-black mask: the share of the picture that is white. Reads back from the GPU.
    static func share(_ mask: CIImage, context: CIContext) -> Float {
        let e = mask.extent
        let small = mask.transformed(by: CGAffineTransform(scaleX: 64 / e.width, y: 36 / e.height))
        let avg = small.applyingFilter("CIAreaAverage", parameters: [kCIInputExtentKey: CIVector(cgRect: small.extent)])
        var px = [Float](repeating: 0, count: 4)
        context.render(
            avg, toBitmap: &px, rowBytes: 16, bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .RGBAf, colorSpace: nil)
        return px[0]
    }

    /// Mean x of a white-on-black mask, in pixels from the left, or nil when it is all black.
    static func centreX(_ mask: CIImage, context: CIContext) -> Float? {
        let e = mask.extent
        let ramp = CIFilter.linearGradient()
        ramp.point0 = CGPoint(x: e.minX, y: 0)
        ramp.point1 = CGPoint(x: e.maxX, y: 0)
        ramp.color0 = CIColor(red: 0, green: 0, blue: 0)
        ramp.color1 = CIColor(red: 1, green: 1, blue: 1)
        let weighted = mask.applyingFilter(
            "CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: ramp.outputImage!.cropped(to: e)])
        let all = share(mask, context: context)
        guard all > 0.002 else { return nil }
        return share(weighted, context: context) / all * Float(e.width)
    }
}

/// Runs a jump from frame to frame: learns the room, opens a portal if needed, and draws you going in
/// and coming out. Camera queue only.
final class JumpDirector {
    static let portalRadius: Float = 0.4  // share of the picture's height, for a portal the jump opens

    private let context: CIContext
    let plate: RoomPlate
    private(set) var steps = Jump()
    private var roomSideRight = true
    private var lastPortal: Portal?
    private var lastPerson: CIImage?
    private var logged = Jump.Phase.idle
    private var samePlace = false  // a portal for the way back: it shows the place you went to

    /// Print each step to the terminal, so a run shows what the jump did.
    private func log(_ now: Double, _ extra: String = "") {
        guard steps.phase != logged else { return }
        logged = steps.phase
        let name = "\(steps.phase)".split(separator: "(").first ?? ""
        print(String(format: "%@ jump: %@ at %.2f s%@", timeOfDay(), String(name), now, extra))
    }

    init(context: CIContext) {
        self.context = context
        plate = RoomPlate(context: context)
    }

    func reset() { steps.reset() }

    /// The `j` key. `extent` is the camera picture's.
    func press(ring: inout SlingRing, extent: CGRect, now: Double) {
        var delay = 0.0
        switch steps.phase {
        case .idle: prepare(ring: &ring, extent: extent, now: now, openIfShut: true)
        case .pulling, .gone: delay = reopen(ring: &ring, now: now)
        case .walking, .returning: break
        }
        steps.press(now: now, returnDelay: delay)
        log(now, " (j)")
    }

    /// A left-hand snap: the portal closes. In the walk-in, the jump stops too.
    func leftSnap(ring: inout SlingRing, now: Double) {
        switch steps.phase {
        case .idle: ring.close(now: now)
        case .walking:
            steps.reset()
            ring.close(now: now)
        case .pulling, .gone, .returning: return
        }
        log(now, " (left snap)")
    }

    /// A right-hand snap: through an open portal at once; when you are gone, a portal opens and you
    /// come back out of it. A snap with no portal and no jump does nothing.
    func snap(ring: inout SlingRing, extent: CGRect, now: Double) {
        switch steps.phase {
        case .idle:
            guard ring.portal != nil, ring.portal?.closingAt == nil else { return }
            prepare(ring: &ring, extent: extent, now: now, openIfShut: false)
            steps.pullIn(now: now)
        case .walking: steps.pullIn(now: now)
        case .gone: steps.press(now: now, returnDelay: reopen(ring: &ring, now: now))
        case .pulling, .returning: return
        }
        log(now, " (right snap)")
    }

    /// Before a jump: a portal beside you if none is open, and which side of it is the room.
    private func prepare(ring: inout SlingRing, extent: CGRect, now: Double, openIfShut: Bool) {
        let (w, h) = (Float(extent.width), Float(extent.height))
        let youX = lastPerson.flatMap { JumpLayers.centreX($0, context: context) } ?? w / 2
        if openIfShut, ring.portal == nil || ring.portal?.closingAt != nil {
            // Beside you, on the side with more room.
            let x = youX > w / 2 ? w * 0.22 : w * 0.78
            ring.open(center: SIMD2(x, h * 0.48), radius: Self.portalRadius * h, now: now)
        }
        if let p = ring.portal { roomSideRight = youX > p.center.x }
    }

    /// The last portal again, for the way back; returns how long it takes to open.
    private func reopen(ring: inout SlingRing, now: Double) -> Double {
        guard ring.portal == nil || ring.portal?.closingAt != nil, let p = lastPortal else { return 0 }
        ring.open(center: p.center, radius: p.radius, now: now)
        samePlace = true
        return SlingRing.openSeconds
    }

    /// One frame. `person` is the live mask (white = you). Returns the picture, or nil when no jump is
    /// on, and an event for the flash.
    func frame(
        picture: CIImage, person: CIImage?, ring: inout SlingRing, renderer: PortalRenderer, now: Double, clock: Double
    ) -> (image: CIImage?, event: Jump.Event?) {
        if let person {
            plate.learn(picture, person: person)
            lastPerson = person
        }
        guard steps.isOn else { return (nil, nil) }
        guard let person else {
            print("jump: no person mask from Vision")
            return (nil, nil)
        }
        if let p = ring.portal { lastPortal = p }
        let openness = ring.openness(now: now)
        let traveller = JumpLayers.traveller(
            picture: picture, person: person, portal: ring.portal, openness: easeOutBack(openness),
            pull: steps.pull(now: now), clip: steps.clip(now: now), roomSideRight: roomSideRight)
        var share: Float = 0
        if case .walking = steps.phase { share = JumpLayers.share(traveller.mask, context: context) }
        let event = steps.update(visibleShare: share, now: now)
        log(now, String(format: ", %.1f%% of the picture shows you", share * 100))
        if event != nil { ring.close(now: now) }  // gone, or back: the portal shuts
        let room = JumpLayers.emptyRoom(picture: picture, person: person, room: plate.room(picture.extent))
        guard let portal = ring.portal else { return (traveller.image.composited(over: room), event) }
        if samePlace {
            renderer.keepNextPlace = true
            samePlace = false
        }
        renderer.step(portal, openness: openness, now: now)
        let image = renderer.render(
            room, portal: portal, openness: openness, person: nil, traveller: traveller.image, now: clock)
        return (image, event)
    }
}

/// What the toolbar's jump button does next.
enum JumpButton: Equatable {
    case idle, walking, inside, returning

    init(_ phase: Jump.Phase) {
        switch phase {
        case .idle: self = .idle
        case .walking: self = .walking
        case .pulling, .gone: self = .inside
        case .returning: self = .returning
        }
    }

    var title: String {
        switch self {
        case .idle: "Jump in"
        case .walking: "Pull me in"
        case .inside, .returning: "Come back"
        }
    }
}

/// A video's frames, one at a time, from the start again after the last. For `--video`.
final class VideoFrames: @unchecked Sendable {  // used on the camera queue only
    private let asset: AVURLAsset
    private let track: AVAssetTrack
    private var reader: AVAssetReader?
    private var output: AVAssetReaderTrackOutput?

    init?(url: URL) {
        asset = AVURLAsset(url: url)
        final class Box: @unchecked Sendable { var track: AVAssetTrack? }
        let box = Box()
        let done = DispatchSemaphore(value: 0)
        asset.loadTracks(withMediaType: .video) { tracks, _ in
            box.track = tracks?.first
            done.signal()
        }
        done.wait()
        guard let track = box.track else { return nil }
        self.track = track
    }

    func next() -> CMSampleBuffer? {
        if let sample = output?.copyNextSampleBuffer() { return sample }
        guard let reader = try? AVAssetReader(asset: asset) else { return nil }
        let output = AVAssetReaderTrackOutput(
            track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        reader.add(output)
        reader.startReading()
        (self.reader, self.output) = (reader, output)
        return output.copyNextSampleBuffer()
    }
}
