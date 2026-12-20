import AVFoundation
import CoreImage
import CoreImage.CIFilterBuiltins
import HandTracking
import Vision

/// Draws the sling ring portal: a beach video inside an ellipse, a hot rim, spinning sparks, orange
/// light on the room, and the person cut out and put in front, so the portal opens behind them.
///
/// Positions are image pixels, origin top-left, like the hand points; Core Image's origin is bottom-left.
final class PortalRenderer {
    private let context: CIContext
    /// The places to see through the portal; a new portal shows one at random.
    private enum Place {
        case video(String, BeachVideo)
        case still(String, CIImage)

        var name: String {
            switch self {
            case .video(let name, _), .still(let name, _): name
            }
        }
    }
    private let places: [Place]
    private var current = 0
    private var shownFor: Double?  // the openedAt of the portal the current place is for
    private var freeze = false  // a still of each video instead of the playing video
    /// The next new portal keeps the place: the way back from a jump leads from where you went.
    var keepNextPlace = false
    private var stills: [Int: CIImage] = [:]
    private var sparks = Sparks()
    private var lastTime: Double?
    private let segmentation: VNGeneratePersonSegmentationRequest = {
        let r = VNGeneratePersonSegmentationRequest()
        r.qualityLevel = .balanced
        r.outputPixelFormat = kCVPixelFormatType_OneComponent8
        return r
    }()

    /// `video` and the videos and pictures in `folder`; the ten drawn places only when there are none.
    init(context: CIContext, video: URL?, folder: URL?) {
        self.context = context
        var places: [Place] = []
        var files = video.map { [$0] } ?? []
        if let folder, let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) {
            files += names.sorted().map { folder.appendingPathComponent($0) }
        }
        for url in files {
            let name = url.deletingPathExtension().lastPathComponent
            switch url.pathExtension.lowercased() {
            case "mp4", "mov", "m4v": if let v = BeachVideo(url: url) { places.append(.video(name, v)) }
            case "jpg", "jpeg", "png", "heic": if let i = CIImage(contentsOf: url) { places.append(.still(name, i)) }
            default: break
            }
        }
        if places.isEmpty { places = PortalScenes.all.map { .still($0.name, $0.image) } }
        self.places = places
    }

    /// Use one picture from each video, for a still render.
    func freezeVideo() { freeze = true }

    /// The place the portal shows now.
    var placeName: String { places[current].name }

    /// A new portal: another place, at random, not the one before.
    private func pickPlace() {
        if case .video(_, let v) = places[current] { v.pause() }
        if places.count > 1 {
            var next = current
            while next == current { next = Int.random(in: 0..<places.count) }
            current = next
        }
        if case .video(_, let v) = places[current] { v.play() }
        print("\(timeOfDay()) portal: \(places[current].name)")
    }

    /// The person in the camera picture as a white-on-black mask the size of `picture`.
    func personMask(_ buffer: CVPixelBuffer) -> CIImage? {
        try? VNImageRequestHandler(cvPixelBuffer: buffer).perform([segmentation])
        return mask(
            from: segmentation.results?.first?.pixelBuffer,
            size: CGSize(width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer)))
    }

    func personMask(_ image: CGImage) -> CIImage? {
        try? VNImageRequestHandler(cgImage: image).perform([segmentation])
        return mask(from: segmentation.results?.first?.pixelBuffer, size: CGSize(width: image.width, height: image.height))
    }

    private func mask(from buffer: CVPixelBuffer?, size: CGSize) -> CIImage? {
        guard let buffer else { return nil }
        let m = CIImage(cvPixelBuffer: buffer)
        let scaled = m.transformed(by: CGAffineTransform(scaleX: size.width / m.extent.width, y: size.height / m.extent.height))
        let firm = scaled.applyingFilter(
            "CIColorMatrix",
            parameters: [
                "inputRVector": CIVector(x: 2.5, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 2.5, y: 0, z: 0, w: 0),
                "inputBVector": CIVector(x: 2.5, y: 0, z: 0, w: 0), "inputBiasVector": CIVector(x: -0.6, y: -0.6, z: -0.6, w: 0),
            ]
        ).applyingFilter("CIColorClamp")
        return firm.clampedToExtent().applyingGaussianBlur(sigma: 1.5).cropped(to: CGRect(origin: .zero, size: size))
    }

    /// Move the sparks on by the time since the last frame.
    func step(_ portal: Portal, openness: Float, now: Double) {
        let dt = Float(min(max(now - (lastTime ?? now), 0), 0.1))
        lastTime = now
        if shownFor != portal.openedAt {
            shownFor = portal.openedAt
            if keepNextPlace {
                keepNextPlace = false
                if case .video(_, let v) = places[current] { v.play() }
                print("\(timeOfDay()) portal: \(places[current].name) again")
            } else {
                pickPlace()
            }
        }
        sparks.step(dt: dt, portal: portal, openness: openness)
    }

    /// `traveller` (you, cut out, during a jump) goes in front of everything, as `person` does, so the
    /// portal stays behind you when a jump starts.
    func render(
        _ picture: CIImage, portal: Portal, openness: Float, person: CIImage?, traveller: CIImage? = nil, now: Double
    ) -> CIImage {
        let extent = picture.extent
        let h = extent.height
        let open = easeOutBack(openness)
        let ry = CGFloat(portal.radius * open)
        let rx = ry * 0.8
        guard ry > 1 else { return traveller.map { $0.composited(over: picture) } ?? picture }
        let c = CGPoint(x: CGFloat(portal.center.x), y: h - CGFloat(portal.center.y))

        // Orange light on the room, strongest near the rim.
        let spill = radial(
            c, inner: ry * 0.9, outer: ry * 1.8, colour: CIColor(red: 1, green: 0.45, blue: 0.08, alpha: CGFloat(0.22 * openness))
        )
        .cropped(to: extent)
        let lit = spill.applyingFilter("CIAdditionCompositing", parameters: [kCIInputBackgroundImageKey: picture])

        // The beach, cut to the ellipse with a soft edge.
        let inside = beachImage(now: now, covering: CGRect(x: c.x - rx, y: c.y - ry, width: 2 * rx, height: 2 * ry))
        let ellipse = radial(.zero, inner: ry * 0.93, outer: ry, colour: CIColor(red: 1, green: 1, blue: 1))
            .transformed(by: CGAffineTransform(scaleX: rx / ry, y: 1).concatenating(CGAffineTransform(translationX: c.x, y: c.y)))
            .cropped(to: extent)
        let withBeach = inside.applyingFilter(
            "CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: lit, kCIInputMaskImageKey: ellipse])

        // Rim and sparks, drawn at half size, then a glow, all added as light.
        let fire = sparks.image(size: extent.size, portal: portal, rx: Float(rx), ry: Float(ry), now: now)
        let glow = fire.clampedToExtent().applyingGaussianBlur(sigma: 7).cropped(to: extent)
            .applyingFilter("CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0.9)])
        let light = fire.applyingFilter("CIAdditionCompositing", parameters: [kCIInputBackgroundImageKey: glow])
        let withFire = light.applyingFilter("CIAdditionCompositing", parameters: [kCIInputBackgroundImageKey: withBeach])
            .cropped(to: extent)

        // The person in front, lit a little by the portal.
        if let traveller { return traveller.composited(over: withFire).cropped(to: extent) }
        guard let person else { return withFire }
        let litPerson = spill.applyingFilter(
            "CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0.6)]
        ).applyingFilter("CIAdditionCompositing", parameters: [kCIInputBackgroundImageKey: picture])
        return litPerson.applyingFilter(
            "CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: withFire, kCIInputMaskImageKey: person]
        ).cropped(to: extent)
    }

    /// The video frame (or a drawn beach without one), scaled to cover `rect` and centred on it.
    private func beachImage(now: Double, covering rect: CGRect) -> CIImage {
        let frame: CIImage
        switch places[current] {
        case .still(_, let image): frame = image
        case .video(_, let video) where freeze:
            if stills[current] == nil { stills[current] = video.still() }
            frame = stills[current] ?? PortalScenes.all[0].image
        case .video(_, let video): frame = video.frame() ?? PortalScenes.all[0].image
        }
        let e = frame.extent
        let scale = max(rect.width / e.width, rect.height / e.height) * 1.15
        let scaled = frame.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let s = scaled.extent
        return scaled.transformed(by: CGAffineTransform(translationX: rect.midX - s.midX, y: rect.midY - s.midY))
    }
}

/// A radial gradient from `colour` at `inner` to clear at `outer`.
private func radial(_ c: CGPoint, inner: CGFloat, outer: CGFloat, colour: CIColor) -> CIImage {
    let g = CIFilter.radialGradient()
    g.center = c
    g.radius0 = Float(inner)
    g.radius1 = Float(outer)
    g.color0 = colour
    g.color1 = CIColor(red: colour.red, green: colour.green, blue: colour.blue, alpha: 0)
    return g.outputImage!
}

/// 0 → 1 with a small overshoot, so the portal pops open.
func easeOutBack(_ t: Float) -> Float {
    let k: Float = 1.4
    let u = t - 1
    return 1 + (k + 1) * u * u * u + k * u * u
}

// MARK: - Sparks

/// Sparks thrown off the rim along its edge, all spinning one way, falling and cooling.
private struct Sparks {
    struct Spark {
        var p: SIMD2<Float>  // image pixels, origin top-left
        var v: SIMD2<Float>  // pixels per second
        var age: Float
        var life: Float
    }

    static let maxCount = 6000
    static let perPixelPerSecond: Float = 6  // along the rim
    static let gravity: Float = 900  // pixels per second², down
    static let drag: Float = 1.6  // speed lost per second, as a share

    private var all: [Spark] = []
    private var spawnDebt: Float = 0
    private var random = SystemRandomNumberGenerator()

    mutating func step(dt: Float, portal: Portal, openness: Float) {
        for i in all.indices {
            all[i].age += dt
            all[i].v.y += Self.gravity * dt
            all[i].v *= max(0, 1 - Self.drag * dt)
            all[i].p += all[i].v * dt
        }
        all.removeAll { $0.age >= $0.life }

        let ry = portal.radius * easeOutBack(openness)
        let rx = ry * 0.8
        guard ry > 1, openness > 0.02 else { return }
        let rim = 2 * Float.pi * ((rx * rx + ry * ry) / 2).squareRoot()
        spawnDebt += rim * Self.perPixelPerSecond * openness * dt
        let scale = portal.radius / 250  // bigger portals throw faster sparks
        while spawnDebt >= 1, all.count < Self.maxCount {
            spawnDebt -= 1
            let a = Float.random(in: 0..<(2 * .pi), using: &random)
            let (c, s) = (cos(a), sin(a))
            let p = portal.center + SIMD2(rx * c, ry * s)
            let tangent = normalized(SIMD2(-rx * s, ry * c))  // clockwise on screen
            let outward = normalized(SIMD2(c / max(rx, 1), s / max(ry, 1)))
            let speed = Float.random(in: 250...750, using: &random) * scale
            let v = tangent * speed + outward * Float.random(in: 20...220, using: &random) * scale
            all.append(Spark(p: p, v: v, age: 0, life: Float.random(in: 0.35...1.0, using: &random)))
        }
        spawnDebt = min(spawnDebt, 1)
    }

    /// Rim and sparks as light on black, the size of the picture.
    func image(size: CGSize, portal: Portal, rx: Float, ry: Float, now: Double) -> CIImage {
        let k: CGFloat = 0.5  // drawn at half size for speed; the glow hides it
        let (w, h) = (Int(size.width * k), Int(size.height * k))
        guard
            let ctx = CGContext(
                data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return CIImage.empty() }
        // Top-left origin, like the hand points.
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: k, y: -k)
        ctx.setBlendMode(.plusLighter)
        ctx.setLineCap(.round)

        drawRim(ctx, portal: portal, rx: CGFloat(rx), ry: CGFloat(ry), now: now)
        for spark in all {
            let t = spark.age / spark.life
            let (r, g, b) = heat(1 - t)
            let alpha = CGFloat(pow(1 - t, 1.5))
            let tail = spark.p - spark.v * 0.045  // a streak, as if the camera blurred it
            ctx.setStrokeColor(red: r, green: g, blue: b, alpha: alpha)
            ctx.setLineWidth(t < 0.3 ? 3.2 : 2.2)
            ctx.move(to: CGPoint(x: CGFloat(tail.x), y: CGFloat(tail.y)))
            ctx.addLine(to: CGPoint(x: CGFloat(spark.p.x), y: CGFloat(spark.p.y)))
            ctx.strokePath()
        }
        guard let cg = ctx.makeImage() else { return CIImage.empty() }
        return CIImage(cgImage: cg).transformed(by: CGAffineTransform(scaleX: 1 / k, y: 1 / k))
    }

    /// A wide orange glow, then a narrow bright core, in short arcs that flicker.
    private func drawRim(_ ctx: CGContext, portal: Portal, rx: CGFloat, ry: CGFloat, now: Double) {
        let c = CGPoint(x: CGFloat(portal.center.x), y: CGFloat(portal.center.y))
        let segments = 96
        let layers: [(width: CGFloat, r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat)] = [
            (30, 1, 0.42, 0.05, 0.25), (14, 1, 0.6, 0.15, 0.6), (7, 1, 0.85, 0.5, 1), (3.5, 1, 0.98, 0.9, 1),
        ]
        for layer in layers {
            ctx.setLineWidth(layer.width)
            for i in 0..<segments {
                let a0 = CGFloat(i) / CGFloat(segments) * 2 * .pi
                let a1 = CGFloat(i + 1) / CGFloat(segments) * 2 * .pi
                let flicker = 0.7 + 0.3 * sin(CGFloat(now) * 23 + CGFloat(i) * 2.7) * sin(CGFloat(now) * 7 + CGFloat(i) * 1.3)
                ctx.setStrokeColor(red: layer.r, green: layer.g, blue: layer.b, alpha: layer.a * flicker)
                ctx.move(to: CGPoint(x: c.x + rx * cos(a0), y: c.y + ry * sin(a0)))
                ctx.addLine(to: CGPoint(x: c.x + rx * cos(a1), y: c.y + ry * sin(a1)))
                ctx.strokePath()
            }
        }
    }
}

/// White-yellow when hot (1), through orange, to dark red when cool (0).
private func heat(_ h: Float) -> (CGFloat, CGFloat, CGFloat) {
    let stops: [(Float, SIMD3<Float>)] = [(0, [0.7, 0.1, 0.02]), (0.5, [1, 0.5, 0.08]), (1, [1, 0.95, 0.75])]
    let x = min(max(h, 0), 1)
    let i = x < 0.5 ? 0 : 1
    let (t0, c0) = stops[i]
    let (t1, c1) = stops[i + 1]
    let c = c0 + (c1 - c0) * ((x - t0) / (t1 - t0))
    return (CGFloat(c.x), CGFloat(c.y), CGFloat(c.z))
}

private func normalized(_ v: SIMD2<Float>) -> SIMD2<Float> {
    let n = (v * v).sum().squareRoot()
    return n > 0 ? v / n : v
}

// MARK: - Beach video

/// A muted video on a loop; `frame()` gives the newest picture.
private final class BeachVideo {
    private let player: AVPlayer
    private let output: AVPlayerItemVideoOutput
    private let asset: AVURLAsset
    private var last: CIImage?

    init?(url: URL) {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        asset = AVURLAsset(url: url)
        let item = AVPlayerItem(asset: asset)
        output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ])
        item.add(output)
        player = AVPlayer(playerItem: item)
        player.isMuted = true
        player.actionAtItemEnd = .pause
    }

    func play() { player.play() }
    func pause() { player.pause() }

    func frame() -> CIImage? {
        if player.rate == 0 {  // at the end: start again
            player.seek(to: .zero)
            player.play()
        }
        let time = output.itemTime(forHostTime: CACurrentMediaTime())
        if output.hasNewPixelBuffer(forItemTime: time),
            let buffer = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil)
        {
            last = CIImage(cvPixelBuffer: buffer)
        }
        return last
    }

    /// One picture from 2 seconds in, for `--portal`.
    func still() -> CIImage? {
        final class Box: @unchecked Sendable { var image: CGImage? }
        let box = Box()
        let done = DispatchSemaphore(value: 0)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.generateCGImageAsynchronously(for: CMTime(seconds: 2, preferredTimescale: 600)) { image, _, _ in
            box.image = image
            done.signal()
        }
        done.wait()
        return box.image.map(CIImage.init(cgImage:))
    }
}
