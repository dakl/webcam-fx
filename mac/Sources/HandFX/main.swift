import AVFoundation
import AppKit
import CoreImage
import HandTracking
import PixelGrid

// HandFX: make a rectangle with the thumbs and index fingers of both hands; the picture inside
// gets an effect. The blue hand's pinch switches to the next effect; pinch and hold it to open
// the effect list, move down or up to pick, and open the fingers to keep it. The pink hand's
// pinch turns the picture outside the frame black, or back.
//
//   swift run -c release HandFX                          window, MacBook Pro Camera
//   swift run -c release HandFX --camera iPhone          another camera, by part of its name
//   swift run -c release HandFX --cpu                    ONNX Runtime on the CPU instead of Core ML
//   swift run -c release HandFX --check a.png b.png      print the hands found in pictures, as JSON lines
//   swift run -c release HandFX --effects a.png out/     render every effect on a picture, for a look
//   swift run -c release HandFX --portal a.png out.png   render the portal on a picture, for a look
//   swift run -c release HandFX --portal-video beach.mp4 the video inside the portal
//   swift run -c release HandFX --places out/            write the ten drawn places in the portal, for a look
//   swift run -c release HandFX --video in.mp4           the window with a video on a loop instead of the camera
//   swift run -c release HandFX --jump in.mp4 out.mp4    render a jump into the portal on a video, for a look
//
// Portal mode (toolbar, or key p) swaps the finger frame for the sling ring portal: hold thumb, index and middle finger out and the other two folded, on both
// hands. Draw a circle with one hand to open a portal; more circles make it bigger. Snap the
// right hand to go through it, and again to come back; snap the left hand to close it. The video inside is ~/Library/Application Support/HandFX/portal.mp4.
// Jump (key j, or the toolbar): walk or lean into the portal and you are gone; stay, or press j
// again, and it pulls you in; j once more and you come back out. It opens a portal beside you if none is open.
//
// Keys in the window: p frame or portal mode, j jump into the portal, n next effect, b black outside, h hide or show help, s save the camera
// picture to mac/captures/, q quit.

setvbuf(stdout, nil, _IOLBF, 0)  // print each line at once, also into a pipe or file
let args = CommandLine.arguments
func option(_ name: String) -> String? {
    args.firstIndex(of: name).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil }
}

// Used from the camera queue as well as the main thread. CIContext is thread-safe; the effects are
// fixed after start; pixelArt, asciiArt, the tracker and virtualCamera's frame sending run only on the camera
// queue, and virtualCamera guards its status with a lock.
let ciContext = CIContext()
nonisolated(unsafe) let pixelArt = PixelArt(context: ciContext)  // shared: its palette and block size are settings
nonisolated(unsafe) let asciiArt = AsciiArt(context: ciContext)  // shared: its characters, colour and columns are settings
nonisolated(unsafe) let effects = Effects(context: ciContext)
nonisolated(unsafe) let virtualCamera = VirtualCamera()
let portalVideo =
    option("--portal-video").map { URL(fileURLWithPath: $0) }
    ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    .appendingPathComponent("HandFX/portal.mp4")
nonisolated(unsafe) let portalRenderer = PortalRenderer(
    context: ciContext, video: portalVideo,
    folder: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("HandFX/portals"))  // camera queue only

if let i = args.firstIndex(of: "--effects"), i + 2 < args.count {
    renderEffects(picture: args[i + 1], into: args[i + 2])
    exit(0)
}

if let i = args.firstIndex(of: "--places"), i + 1 < args.count {
    try? FileManager.default.createDirectory(atPath: args[i + 1], withIntermediateDirectories: true)
    for (name, image) in PortalScenes.all {
        let url = URL(fileURLWithPath: args[i + 1]).appendingPathComponent("\(name).png")
        try! ciContext.writePNGRepresentation(of: image, to: url, format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
        print("wrote \(url.path)")
    }
    exit(0)
}

if let i = args.firstIndex(of: "--jump"), i + 2 < args.count {
    renderJump(video: args[i + 1], to: args[i + 2])
    exit(0)
}

if let i = args.firstIndex(of: "--portal"), i + 2 < args.count {
    renderPortal(picture: args[i + 1], to: args[i + 2])
    exit(0)
}

nonisolated(unsafe) let tracker: HandTracker
do {
    tracker = try HandTracker(coreML: !args.contains("--cpu"))
} catch {
    FileHandle.standardError.write("Cannot load the hand models: \(error)\n".data(using: .utf8)!)
    exit(1)
}

if let first = args.firstIndex(of: "--check") {
    for path in args[(first + 1)...] { checkPicture(path) }
    exit(0)
}

// MARK: - Picture checks

/// Print `{"file", "hands": [{"right", "presence", "landmarks", "world"}]}` for one picture.
func checkPicture(_ path: String) {
    guard let cg = NSImage(contentsOfFile: path)?.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
        print("{\"file\": \"\(path)\", \"error\": \"cannot read\"}")
        return
    }
    let (w, h) = (cg.width, cg.height)
    var pixels = [UInt8](repeating: 0, count: w * h * 4)
    let ctx = CGContext(
        data: &pixels, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
    ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))  // BGRA in memory
    let hands = pixels.withUnsafeBufferPointer { buf in
        try! tracker.detectOnly(PixelImage(base: buf.baseAddress!, width: w, height: h, bytesPerRow: w * 4))
    }
    let json = hands.map { hand in
        [
            "right": hand.rightScore, "presence": hand.presence,
            "landmarks": hand.landmarks.map { [$0.x, $0.y, $0.z] }, "world": hand.world.map { [$0.x, $0.y, $0.z] },
        ] as [String: Any]
    }
    let data = try! JSONSerialization.data(withJSONObject: ["file": path, "hands": json])
    print(String(data: data, encoding: .utf8)!)
}

/// Write `<effect>.png` for each effect, applied to the middle half of the picture.
func renderEffects(picture: String, into folder: String) {
    guard let image = CIImage(contentsOf: URL(fileURLWithPath: picture)) else { return print("cannot read \(picture)") }
    let e = image.extent
    let box = SIMD4(Float(e.width * 0.25), Float(e.height * 0.25), Float(e.width * 0.75), Float(e.height * 0.75))
    try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
    for (name, apply) in effects.all {
        let out = compose(image, frame: box, effect: apply, blackOutside: name == "ascii", time: 3)
        let url = URL(fileURLWithPath: folder).appendingPathComponent("\(name).png")
        try! ciContext.writePNGRepresentation(of: out, to: url, format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
        print("wrote \(url.path)")
    }
}

/// Write the picture with an open portal in its middle, after a second of sparks.
func renderPortal(picture: String, to path: String) {
    guard let image = CIImage(contentsOf: URL(fileURLWithPath: picture)),
        let cg = ciContext.createCGImage(image, from: image.extent)
    else { return print("cannot read \(picture)") }
    let e = image.extent
    let portal = Portal(
        center: SIMD2(Float(e.width * 0.5), Float(e.height * 0.5)), radius: Float(e.height * 0.4), openedAt: 0, closingAt: nil)
    portalRenderer.freezeVideo()
    for frame in 0...30 { portalRenderer.step(portal, openness: 1, now: Double(frame) / 30) }
    let out = portalRenderer.render(image, portal: portal, openness: 1, person: portalRenderer.personMask(cg), now: 1)
    try! ciContext.writePNGRepresentation(
        of: out, to: URL(fileURLWithPath: path), format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
    print("wrote \(path)")
}

/// Play a video through a jump, as if from the camera, and write the result: a portal opens beside the
/// person (or at `--portal-x`, a share of the width) at 0.5 s, j at 1 s (walk in), j at `--pull-at` (default 2.5 s), j at `--back-at` (default 5 s).
func renderJump(video: String, to path: String) {
    let asset = AVURLAsset(url: URL(fileURLWithPath: video))
    let sem = DispatchSemaphore(value: 0)
    final class Box: @unchecked Sendable { var track: AVAssetTrack? }
    let box = Box()
    asset.loadTracks(withMediaType: .video) { tracks, _ in
        box.track = tracks?.first
        sem.signal()
    }
    sem.wait()
    guard let track = box.track, let reader = try? AVAssetReader(asset: asset) else { return print("cannot read \(video)") }
    let output = AVAssetReaderTrackOutput(
        track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
    reader.add(output)
    reader.startReading()
    let pullAt = option("--pull-at").flatMap(Double.init) ?? 2.5
    let backAt = option("--back-at").flatMap(Double.init) ?? 5
    let presses = [1.0, pullAt, backAt].sorted()

    let url = URL(fileURLWithPath: path)
    try? FileManager.default.removeItem(at: url)
    var writer: AVAssetWriter?
    var input: AVAssetWriterInput?
    var adaptor: AVAssetWriterInputPixelBufferAdaptor?
    var ring = SlingRing()
    let director = JumpDirector(context: ciContext)
    var pressed = 0
    var frames = 0
    var spent = 0.0
    portalRenderer.freezeVideo()
    while let sample = output.copyNextSampleBuffer(), let buffer = CMSampleBufferGetImageBuffer(sample) {
        let time = CMSampleBufferGetPresentationTimeStamp(sample)
        let t = time.seconds
        let picture = CIImage(cvPixelBuffer: buffer)
        if writer == nil {
            let w = try! AVAssetWriter(outputURL: url, fileType: .mp4)
            let i = AVAssetWriterInput(
                mediaType: .video,
                outputSettings: [
                    AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: Int(picture.extent.width),
                    AVVideoHeightKey: Int(picture.extent.height),
                ])
            let a = AVAssetWriterInputPixelBufferAdaptor(
                assetWriterInput: i,
                sourcePixelBufferAttributes: [
                    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                    kCVPixelBufferWidthKey as String: Int(picture.extent.width),
                    kCVPixelBufferHeightKey as String: Int(picture.extent.height),
                ])
            w.add(i)
            w.startWriting()
            w.startSession(atSourceTime: time)
            (writer, input, adaptor) = (w, i, a)
        }
        let started = CACurrentMediaTime()
        let person = portalRenderer.personMask(buffer)
        if t >= 0.5, ring.portal == nil, pressed == 0 {
            let e = picture.extent
            let youX = person.flatMap { JumpLayers.centreX($0, context: ciContext) } ?? Float(e.width / 2)
            let side = youX > Float(e.width / 2) ? Float(e.width) * 0.22 : Float(e.width) * 0.78
            let x = option("--portal-x").flatMap(Float.init).map { $0 * Float(e.width) } ?? side
            ring.open(center: SIMD2(x, Float(e.height) * 0.48), radius: JumpDirector.portalRadius * Float(e.height), now: t)
        }
        if pressed < presses.count, t >= presses[pressed] {
            director.press(ring: &ring, extent: picture.extent, now: t)
            pressed += 1
            print(String(format: "%.2f s: j, now %@", t, "\(director.steps.phase)"))
        }
        let jumped = director.frame(picture: picture, person: person, ring: &ring, renderer: portalRenderer, now: t, clock: t)
        if let event = jumped.event { print(String(format: "%.2f s: %@", t, "\(event)")) }
        var image = jumped.image
        if image == nil, let portal = ring.portal {
            portalRenderer.step(portal, openness: ring.openness(now: t), now: t)
            image = portalRenderer.render(picture, portal: portal, openness: ring.openness(now: t), person: person, now: t)
        }
        var out: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, adaptor!.pixelBufferPool!, &out)
        ciContext.render(image ?? picture, to: out!)
        spent += CACurrentMediaTime() - started
        frames += 1
        while !input!.isReadyForMoreMediaData { usleep(1000) }
        adaptor!.append(out!, withPresentationTime: time)
    }
    input?.markAsFinished()
    writer?.finishWriting { sem.signal() }
    sem.wait()
    print(String(format: "wrote %@: %d frames, %.1f ms a frame", path, frames, spent / Double(max(frames, 1)) * 1000))
}

// MARK: - Live window

/// Hand tracking, gestures and effects for each camera frame. Runs on its own queue.
final class Camera: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    let session = AVCaptureSession()
    let view: FrameView
    private let queue = DispatchQueue(label: "camera")
    private var pinches: [Bool: PinchState] = [:]  // by isRight
    private var smoothers: [Bool: HandSmoother] = [:]  // by isRight
    private var menu = PinchMenu(count: effects.all.count)
    private var frame = FingerFrame()
    private var slingRing = Camera.newRing()
    private let jump = JumpDirector(context: ciContext)

    /// In the app a snap is the jump: through the portal, or back out of one.
    private static func newRing() -> SlingRing {
        var ring = SlingRing()
        ring.snapCloses = false
        return ring
    }
    private var portalMode = Settings.bool("portalMode", or: false)  // the portal instead of the finger frame
    private var blackOutside = Settings.bool("blackOutside", or: false)
    private var gesturesOn = Settings.bool("gesturesOn", or: true)  // off: hands are not tracked and change nothing
    private var mouseBox: SIMD4<Float>?  // a frame drawn with the mouse wins over the hands' frame
    private var showHelp = Settings.bool("showHelp", or: true)
    private var flash: FlashHelp?
    private var menuAt = CGPoint.zero
    private var lastPicture: CIImage?
    private var lastTime = 0.0  // the last frame's time, the clock of the sling ring and the jump
    private var fps = 0.0
    private var last = CACurrentMediaTime()

    // MediaPipe's handedness label; with this unmirrored picture, "Left" is the user's left hand.
    private let effectsHandIsRight = false

    init(view: FrameView, name: String) throws {
        self.view = view
        super.init()
        if let saved = effects.all.firstIndex(where: { $0.name == Settings.effect }) { menu.selected = saved }
        if let saved = Palette.all.first(where: { $0.name == Settings.palette }) { pixelArt.palette = saved }
        if PixelArt.blockChoices.contains(Settings.blocksAcross) { pixelArt.blocksAcross = Settings.blocksAcross }
        if let saved = AsciiArt.characterSets.first(where: { $0.name == Settings.asciiCharacters }) { asciiArt.characters = saved }
        if let saved = Settings.asciiColour.flatMap(AsciiArt.Colour.init(rawValue:)) { asciiArt.colour = saved }
        if AsciiArt.columnChoices.contains(Settings.asciiColumns) { asciiArt.columns = Settings.asciiColumns }
        publishControls()
        let devices = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInWideAngleCamera, .external],
            mediaType: .video, position: .unspecified
        ).devices
        guard let device = devices.first(where: { $0.localizedName.localizedCaseInsensitiveContains(name) }) else {
            throw NSError(
                domain: "HandFX", code: 1,
                userInfo: [
                    NSLocalizedDescriptionKey:
                        "No camera matches \"\(name)\". Cameras: \(devices.map(\.localizedName).joined(separator: ", "))"
                ])
        }
        print("Camera: \(device.localizedName)")
        session.sessionPreset = .hd1280x720
        session.addInput(try AVCaptureDeviceInput(device: device))
        let output = AVCaptureVideoDataOutput()
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: queue)
        session.addOutput(output)
    }

    /// The effect chosen with the mouse.
    func select(_ index: Int) {
        queue.async { [self] in
            menu.selected = index
            publishControls()
        }
    }

    /// The settings as of the last change, for the toolbar. It reads this copy and never waits for
    /// the camera queue, which can be busy for a while with a slow effect.
    struct Controls: Equatable {
        var selected = 0, blackOutside = false, gesturesOn = true, showHelp = true, portalMode = false
        var jumpPhase = JumpButton.idle
        var palette = 0, blocksAcross = 64  // pixel art
        var asciiCharacters = 0, asciiColour = 0, asciiColumns = 80  // ascii
    }
    var controls: Controls { controlsLock.withLock { published } }
    private var published = Controls()
    private let controlsLock = NSLock()

    /// Call on the camera queue after changing a setting.
    private func publishControls() {
        let c = Controls(
            selected: menu.selected, blackOutside: blackOutside, gesturesOn: gesturesOn,
            showHelp: showHelp, portalMode: portalMode, jumpPhase: JumpButton(jump.steps.phase),
            palette: Palette.all.firstIndex(of: pixelArt.palette) ?? 0,
            blocksAcross: pixelArt.blocksAcross,
            asciiCharacters: AsciiArt.characterSets.firstIndex(of: asciiArt.characters) ?? 0,
            asciiColour: AsciiArt.Colour.allCases.firstIndex(of: asciiArt.colour) ?? 0, asciiColumns: asciiArt.columns)
        let changed = controlsLock.withLock {
            defer { published = c }
            return published != c
        }
        guard changed else { return }  // this runs every frame; save only a change
        Settings.effect = effects.all[c.selected].name
        Settings.set("blackOutside", c.blackOutside)
        Settings.set("gesturesOn", c.gesturesOn)
        Settings.set("showHelp", c.showHelp)
        Settings.set("portalMode", c.portalMode)
        Settings.palette = Palette.all[c.palette].name
        Settings.blocksAcross = c.blocksAcross
        Settings.asciiCharacters = AsciiArt.characterSets[c.asciiCharacters].name
        Settings.asciiColour = AsciiArt.Colour.allCases[c.asciiColour].rawValue
        Settings.asciiColumns = c.asciiColumns
    }

    /// A frame drawn with the mouse, in image pixels; nil removes it.
    func setMouseBox(_ box: SIMD4<Float>?) {
        queue.async { [self] in
            mouseBox = box
            publishControls()
        }
    }

    func setBlackOutside(_ on: Bool) { change { $0.blackOutside = on } }
    func setShowHelp(_ on: Bool) { change { $0.showHelp = on } }
    func setPalette(_ index: Int) { change { _ in pixelArt.palette = Palette.all[index] } }
    func setBlocksAcross(_ blocks: Int) { change { _ in pixelArt.blocksAcross = blocks } }
    func setAsciiCharacters(_ index: Int) { change { _ in asciiArt.characters = AsciiArt.characterSets[index] } }
    func setAsciiColour(_ index: Int) { change { _ in asciiArt.colour = AsciiArt.Colour.allCases[index] } }
    func setAsciiColumns(_ columns: Int) { change { _ in asciiArt.columns = columns } }
    func setGestures(_ on: Bool) { change { $0.applyGestures(on) } }
    func setPortalMode(_ on: Bool) { change { $0.applyPortalMode(on) } }
    func pressJump() { change { $0.applyJump() } }

    /// Into portal mode if needed, then the next step of the jump.
    private func applyJump() {
        guard let extent = lastPicture?.extent else { return }
        if !portalMode { applyPortalMode(true) }
        jump.press(ring: &slingRing, extent: extent, now: lastTime)
    }

    /// Switching mode drops what the other mode was doing: a portal, a frame, a pinch.
    private func applyPortalMode(_ on: Bool) {
        portalMode = on
        (pinches, frame, slingRing, flash) = ([:], FingerFrame(), Camera.newRing(), nil)
        jump.reset()
        menu = PinchMenu(count: effects.all.count, selected: menu.selected)
    }

    private func change(_ apply: @escaping (Camera) -> Void) {
        queue.async { [self] in
            apply(self)
            publishControls()
        }
    }

    /// Off: hands are not tracked, and pinches, the hands' frame and the list are dropped.
    private func applyGestures(_ on: Bool) {
        gesturesOn = on
        if !on { (pinches, smoothers, frame, slingRing, flash) = ([:], [:], FingerFrame(), Camera.newRing(), nil) }
    }

    func key(_ key: String) {
        queue.async { [self] in
            switch key {
            case "p": applyPortalMode(!portalMode)
            case "j": applyJump()
            case "n": menu.selected = (menu.selected + 1) % menu.count
            case "b": blackOutside.toggle()
            case "g": applyGestures(!gesturesOn)
            case "h": showHelp.toggle()
            case "s": save()
            case "q": DispatchQueue.main.async { NSApp.terminate(nil) }
            default: break
            }
            publishControls()
        }
    }

    /// The camera picture, without effects or help, to mac/captures/ (for `--check`).
    private func save() {
        guard let picture = lastPicture else { return }
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../captures").standardized
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = "frame-\(Int(Date().timeIntervalSince1970 * 1000)).png"
        try? ciContext.writePNGRepresentation(
            of: picture, to: folder.appendingPathComponent(name), format: .RGBA8,
            colorSpace: CGColorSpaceCreateDeviceRGB())
        print("saved captures/\(name)")
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sample: CMSampleBuffer, from connection: AVCaptureConnection) {
        process(sample, time: CMSampleBufferGetPresentationTimeStamp(sample).seconds)
    }

    private var videoTimer: DispatchSourceTimer?

    /// Play a video file in place of the camera, on a loop, at 30 frames a second (`--video`).
    func play(video: VideoFrames) {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: 1.0 / 30)
        timer.setEventHandler { [self] in
            if let sample = video.next() { process(sample, time: CACurrentMediaTime()) }
        }
        videoTimer = timer
        timer.resume()
    }

    private func process(_ sample: CMSampleBuffer, time: Double) {
        guard let buffer = CMSampleBufferGetImageBuffer(sample) else { return }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        let image = PixelImage(
            base: CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt8.self),
            width: width, height: height, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer))
        let raw = gesturesOn ? (try? tracker.process(image)) ?? [] : []
        CVPixelBufferUnlockBaseAddress(buffer, .readOnly)
        lastTime = time
        let now = CACurrentMediaTime()
        let hands = raw.map { smoothers[$0.isRight, default: HandSmoother()]($0, at: time) }

        let ringEvent = gesturesOn && portalMode ? slingRing.update(smoothed: hands, raw: raw, imageHeight: Float(height), now: time) : nil
        if gesturesOn, portalMode { for note in slingRing.notes { print("\(timeOfDay()) ring: \(note)") } }
        if let ringEvent { print("\(timeOfDay()) ring: \(ringEvent)") }
        // Left hand: the portal goes. Right hand: through it, or back out of one.
        if case .snapped(let isRight) = ringEvent {
            if isRight {
                jump.snap(ring: &slingRing, extent: CGRect(x: 0, y: 0, width: width, height: height), now: time)
            } else {
                jump.leftSnap(ring: &slingRing, now: time)
            }
        }
        if let ringEvent, let tip = hands.first?.landmarks[8] {
            let text =
                switch ringEvent {
                case .opened: "portal"
                case .grew: "bigger"
                case .closing, .snapped: "snap"
                }
            flash = FlashHelp(text: text, at: CGPoint(x: CGFloat(tip.x), y: CGFloat(tip.y)), started: now)
        }
        // Portal mode has no finger frame, drawn frame or pinches.
        let help = portalMode ? portalHelp(hands) : gestures(hands, imageHeight: Float(height), now: now)
        publishControls()
        let handBox = gesturesOn && !portalMode ? frame.update(hands, now: time) : nil
        let box = portalMode ? nil : mouseBox ?? handBox
        let picture = CIImage(cvPixelBuffer: buffer)
        lastPicture = picture
        let effect = effects.all[menu.selected]
        let composed: CIImage
        // Portal mode: the person mask every frame, so the room behind you is learned before a jump.
        let person = portalMode ? portalRenderer.personMask(buffer) : nil
        let jumped = jump.frame(
            picture: picture, person: person, ring: &slingRing, renderer: portalRenderer, now: time, clock: now)
        if let event = jumped.event {
            let at = CGPoint(x: picture.extent.midX, y: picture.extent.midY)
            flash = FlashHelp(text: event == .gone ? "gone" : "back", at: at, started: now)
        }
        if let image = jumped.image {
            composed = image
        } else if let portal = slingRing.portal {
            let openness = slingRing.openness(now: time)
            portalRenderer.step(portal, openness: openness, now: time)
            composed = portalRenderer.render(
                picture, portal: portal, openness: openness, person: person, now: now)
        } else {
            composed = compose(picture, frame: box, effect: effect.apply, blackOutside: blackOutside, time: now)
        }
        virtualCamera.send(composed, context: ciContext)  // effects, no help, not mirrored
        guard let cg = ciContext.createCGImage(composed, from: picture.extent) else { return }

        fps = 0.9 * fps + 0.1 / max(now - last, 1e-6)
        last = now
        var scene = Scene(image: cg, hands: help, flash: flash, showHelp: showHelp)
        if menu.isOpen {
            scene.menu = MenuHelp(
                names: effects.all.map(\.name), selected: menu.selected, anchor: menu.startIndex,
                at: menuAt, stepPx: CGFloat(PinchMenu.step) * CGFloat(height))
            scene.hint = "Move the pinch down or up to pick, open your fingers to keep it"
        } else {
            scene.hint = gesturesOn ? hint(handsSeen: hands.count, frameOK: box != nil) : ""
            if portalMode, let jumpHint = jumpHint() {
                scene.hint = jumpHint
            } else if gesturesOn, portalMode {
                scene.hint =
                    slingRing.portal != nil
                    ? "Right hand snap: go through  ·  left hand snap: close  ·  another circle: bigger"
                    : slingRing.armed
                        ? "Draw a circle with one hand to open a portal"
                        : "Both hands: thumb, index and middle finger out, the other two folded  ·  j: jump  ·  p: frame mode"
            }
        }
        scene.status = String(
            format: "%.0f fps · %@ · camera: %@", fps,
            gesturesOn ? "hands: \(hands.count)" : "gestures off", virtualCamera.status)
        DispatchQueue.main.async { [view] in
            view.scene = scene
            view.needsDisplay = true
        }
    }

    /// Pinch states, the effect list and black-outside; returns each hand's help.
    private func gestures(_ hands: [Hand], imageHeight: Float, now: Double) -> [HandHelp] {
        for side in [true, false] where !hands.contains(where: { $0.isRight == side }) {
            pinches[side, default: .init()].handLost()
            smoothers[side] = nil  // start fresh when the hand comes back
        }
        return hands.map { hand in
            let gap = Pinch.gapCm(hand)
            let triggered = pinches[hand.isRight, default: .init()].update(gap)
            let closed = pinches[hand.isRight]!.closed
            let tip = (hand.landmarks[4] + hand.landmarks[8]) / 2
            let at = CGPoint(x: CGFloat(tip.x), y: CGFloat(tip.y))
            let isEffects = hand.isRight == effectsHandIsRight
            if isEffects {
                let event = menu.update(pinched: closed, y: tip.y / imageHeight, now: now)
                if menu.isOpen { menuAt = CGPoint(x: at.x, y: CGFloat(menu.startY * imageHeight)) }
                if event != nil { flash = FlashHelp(text: effects.all[menu.selected].name, at: at, started: now) }
            } else if triggered {
                blackOutside.toggle()
                flash = FlashHelp(text: "black \(blackOutside ? "on" : "off")", at: at, started: now)
            }
            return HandHelp(
                points: hand.landmarks.map { CGPoint(x: CGFloat($0.x), y: CGFloat($0.y)) },
                colour: isEffects ? HelpColours.effects : HelpColours.black,
                action: isEffects ? "next effect" : "black outside", gapCm: gap, pinched: closed,
                pinchedText: isEffects
                    ? (menu.isOpen ? "" : "let go: next, hold: list")
                    : "black outside - open to pinch again")
        }
    }

    /// Skeletons only: pinches do nothing while the portal is on.
    private func portalHelp(_ hands: [Hand]) -> [HandHelp] {
        for side in [true, false] where !hands.contains(where: { $0.isRight == side }) { smoothers[side] = nil }
        return hands.map { hand in
            HandHelp(
                points: hand.landmarks.map { CGPoint(x: CGFloat($0.x), y: CGFloat($0.y)) },
                colour: NSColor(red: 1, green: 0.55, blue: 0.1, alpha: 1), action: "portal",
                gapCm: Pinch.gapCm(hand), pinched: false, pinchedText: "")
        }
    }

    private func jumpHint() -> String? {
        switch jump.steps.phase {
        case .idle: nil
        case .walking: "Lean or walk into the portal  ·  it pulls you in after 3 s  ·  right snap or j: now"
        case .pulling: "In you go"
        case .gone: "You are gone  ·  right hand snap or j: come back"
        case .returning: "Welcome back"
        }
    }

    private func hint(handsSeen: Int, frameOK: Bool) -> String {
        switch (handsSeen, frameOK) {
        case (0, _): "Show both hands, palms to the camera"
        case (1, _): "Show your other hand too, to make a frame"
        case (_, false): "Spread thumbs and index fingers to make a bigger frame"
        default: "Blue pinch: next effect (hold: list)  ·  Pink pinch: black outside  ·  h hides help"
        }
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.regular)
let window = NSWindow(
    contentRect: NSRect(x: 0, y: 0, width: 1280, height: 720),
    styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
window.title = "HandFX"
let frameView = FrameView()
window.center()
window.makeKeyAndOrderFront(nil)
window.makeFirstResponder(frameView)
app.activate(ignoringOtherApps: true)

final class Quitter: NSObject, NSWindowDelegate {
    func windowWillClose(_ notification: Notification) { NSApp.terminate(nil) }
}
let quitter = Quitter()
window.delegate = quitter

let camera: Camera
do {
    camera = try Camera(view: frameView, name: option("--camera") ?? "MacBook Pro Camera")
} catch {
    print(error.localizedDescription)
    exit(1)
}
frameView.onKey = { camera.key($0) }
frameView.onDrawBox = { camera.setMouseBox($0) }

let toolbar = Toolbar(camera: camera, frameView: frameView)
let content = NSView()
for v in [frameView, toolbar] as [NSView] {
    v.translatesAutoresizingMaskIntoConstraints = false
    content.addSubview(v)
}
NSLayoutConstraint.activate([
    frameView.topAnchor.constraint(equalTo: content.topAnchor),
    frameView.leadingAnchor.constraint(equalTo: content.leadingAnchor),
    frameView.trailingAnchor.constraint(equalTo: content.trailingAnchor),
    toolbar.topAnchor.constraint(equalTo: frameView.bottomAnchor),
    toolbar.leadingAnchor.constraint(equalTo: content.leadingAnchor),
    toolbar.trailingAnchor.constraint(equalTo: content.trailingAnchor),
    toolbar.bottomAnchor.constraint(equalTo: content.bottomAnchor),
])
window.contentView = content
window.makeFirstResponder(frameView)

let mainMenu = NSMenu()
let appItem = NSMenuItem()
appItem.submenu = NSMenu()
appItem.submenu!.addItem(withTitle: "Quit HandFX", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
mainMenu.items = [appItem]
app.mainMenu = mainMenu
virtualCamera.install()
// The flash and list animate between frames too.
Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { _ in
    frameView.needsDisplay = true
    toolbar.refresh()
}
if let path = option("--video") {
    guard let video = VideoFrames(url: URL(fileURLWithPath: path)) else {
        print("cannot read \(path)")
        exit(1)
    }
    camera.play(video: video)
} else {
    AVCaptureDevice.requestAccess(for: .video) { ok in
        guard ok else { return print("Camera access denied. Allow it in System Settings > Privacy & Security > Camera.") }
        camera.session.startRunning()
    }
}
app.run()
