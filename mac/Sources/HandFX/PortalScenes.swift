import CoreGraphics
import CoreImage

/// Ten places to see through the portal, drawn in code, so HandFX needs no pictures from others.
/// Each is a square picture; Core Image's origin (bottom-left) is the drawing's origin.
enum PortalScenes {
    static let size = 640

    static let all: [(name: String, image: CIImage)] = [
        ("beach", draw(beach)), ("desert", draw(desert)), ("mountains", draw(mountains)),
        ("night sky", draw(nightSky)), ("underwater", draw(underwater)), ("forest", draw(forest)),
        ("aurora", draw(aurora)), ("volcano", draw(volcano)), ("city at night", draw(city)),
        ("space", draw(space)),
    ]

    private static func draw(_ paint: (CGContext, inout Seeded) -> Void) -> CIImage {
        let ctx = CGContext(
            data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        var random = Seeded(seed: 7)
        paint(ctx, &random)
        return CIImage(cgImage: ctx.makeImage()!)
    }

    // MARK: Helpers

    private static let s = CGFloat(size)

    private static func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
        CGColor(srgbRed: r, green: g, blue: b, alpha: a)
    }

    /// A vertical gradient from `bottom` at y0 to `top` at y1, over the whole width.
    private static func sky(_ ctx: CGContext, _ y0: CGFloat, _ y1: CGFloat, _ bottom: CGColor, _ top: CGColor) {
        let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [bottom, top] as CFArray, locations: [0, 1])!
        ctx.saveGState()
        ctx.clip(to: CGRect(x: 0, y: y0, width: s, height: y1 - y0))
        ctx.drawLinearGradient(g, start: CGPoint(x: 0, y: y0), end: CGPoint(x: 0, y: y1), options: [])
        ctx.restoreGState()
    }

    private static func disc(_ ctx: CGContext, _ x: CGFloat, _ y: CGFloat, _ r: CGFloat, _ colour: CGColor) {
        ctx.setFillColor(colour)
        ctx.fillEllipse(in: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r))
    }

    /// A soft glow: a radial gradient from `colour` to clear.
    private static func glow(_ ctx: CGContext, _ x: CGFloat, _ y: CGFloat, _ r: CGFloat, _ colour: CGColor) {
        let clear = colour.copy(alpha: 0)!
        let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [colour, clear] as CFArray, locations: [0, 1])!
        ctx.drawRadialGradient(
            g, startCenter: CGPoint(x: x, y: y), startRadius: 0, endCenter: CGPoint(x: x, y: y), endRadius: r, options: [])
    }

    /// The land under a wavy line `height(x)`, filled with `colour`.
    private static func land(_ ctx: CGContext, _ colour: CGColor, _ height: (CGFloat) -> CGFloat) {
        ctx.setFillColor(colour)
        ctx.move(to: CGPoint(x: 0, y: 0))
        for x in stride(from: CGFloat(0), through: s, by: 4) { ctx.addLine(to: CGPoint(x: x, y: height(x))) }
        ctx.addLine(to: CGPoint(x: s, y: 0))
        ctx.fillPath()
    }

    private static func polygon(_ ctx: CGContext, _ points: [CGPoint], _ colour: CGColor) {
        ctx.setFillColor(colour)
        ctx.addLines(between: points)
        ctx.fillPath()
    }

    private static func stars(_ ctx: CGContext, _ random: inout Seeded, count: Int, above y0: CGFloat) {
        for _ in 0..<count {
            let r = random.next(0.6, 2.2)
            disc(ctx, random.next(0, s), random.next(y0, s), r, rgb(1, 1, 0.95, random.next(0.4, 1)))
        }
    }

    // MARK: Places

    private static func beach(_ ctx: CGContext, _ random: inout Seeded) {
        sky(ctx, 400, s, rgb(0.62, 0.85, 0.98), rgb(0.2, 0.55, 0.92))
        sky(ctx, 230, 400, rgb(0.0, 0.55, 0.62), rgb(0.1, 0.75, 0.8))
        sky(ctx, 0, 230, rgb(0.93, 0.82, 0.6), rgb(0.98, 0.9, 0.72))
        disc(ctx, 480, 540, 40, rgb(1, 0.97, 0.8))
        // A palm: a curved trunk and leaves.
        ctx.setStrokeColor(rgb(0.45, 0.3, 0.15))
        ctx.setLineWidth(16)
        ctx.move(to: CGPoint(x: 150, y: 120))
        ctx.addQuadCurve(to: CGPoint(x: 200, y: 470), control: CGPoint(x: 120, y: 320))
        ctx.strokePath()
        for a in stride(from: CGFloat(0), to: 2 * .pi, by: .pi / 4) {
            ctx.setStrokeColor(rgb(0.1, 0.5, 0.2))
            ctx.setLineWidth(14)
            ctx.move(to: CGPoint(x: 200, y: 470))
            ctx.addQuadCurve(
                to: CGPoint(x: 200 + 130 * cos(a), y: 470 + 60 * sin(a) - 40),
                control: CGPoint(x: 200 + 70 * cos(a), y: 470 + 70 * sin(a) + 20))
            ctx.strokePath()
        }
    }

    private static func desert(_ ctx: CGContext, _ random: inout Seeded) {
        sky(ctx, 0, s, rgb(1, 0.6, 0.3), rgb(0.45, 0.2, 0.45))
        glow(ctx, 320, 300, 200, rgb(1, 0.85, 0.4, 0.8))
        disc(ctx, 320, 300, 60, rgb(1, 0.9, 0.55))
        land(ctx, rgb(0.85, 0.5, 0.25)) { 260 + 40 * sin($0 / 90) }
        land(ctx, rgb(0.75, 0.4, 0.2)) { 180 + 50 * sin($0 / 70 + 2) }
        land(ctx, rgb(0.6, 0.3, 0.15)) { 90 + 30 * sin($0 / 50 + 4) }
    }

    private static func mountains(_ ctx: CGContext, _ random: inout Seeded) {
        sky(ctx, 0, s, rgb(0.85, 0.92, 1), rgb(0.35, 0.6, 0.95))
        for (x, h, w) in [(140.0, 470.0, 260.0), (400, 540, 300), (580, 420, 220)] as [(CGFloat, CGFloat, CGFloat)] {
            polygon(ctx, [CGPoint(x: x - w, y: 120), CGPoint(x: x, y: h), CGPoint(x: x + w, y: 120)], rgb(0.45, 0.5, 0.6))
            let snow = h - 90
            polygon(
                ctx,
                [
                    CGPoint(x: x - w * 90 / (h - 120), y: snow), CGPoint(x: x, y: h),
                    CGPoint(x: x + w * 90 / (h - 120), y: snow),
                ], rgb(0.97, 0.98, 1))
        }
        land(ctx, rgb(0.3, 0.55, 0.3)) { 140 + 25 * sin($0 / 80) }
        land(ctx, rgb(0.2, 0.42, 0.22)) { 70 + 20 * sin($0 / 60 + 1) }
    }

    private static func nightSky(_ ctx: CGContext, _ random: inout Seeded) {
        sky(ctx, 0, s, rgb(0.1, 0.12, 0.3), rgb(0.01, 0.02, 0.08))
        stars(ctx, &random, count: 260, above: 150)
        glow(ctx, 450, 470, 120, rgb(0.9, 0.9, 1, 0.35))
        disc(ctx, 450, 470, 45, rgb(0.96, 0.96, 0.88))
        disc(ctx, 470, 482, 40, rgb(0.06, 0.08, 0.22))  // a crescent
        land(ctx, rgb(0.03, 0.04, 0.08)) { 140 + 35 * sin($0 / 110) + 15 * sin($0 / 30) }
    }

    private static func underwater(_ ctx: CGContext, _ random: inout Seeded) {
        sky(ctx, 0, s, rgb(0.0, 0.2, 0.35), rgb(0.1, 0.6, 0.75))
        for i in 0..<6 {  // light from above
            let x = 60 + CGFloat(i) * 110
            polygon(
                ctx, [CGPoint(x: x - 20, y: s), CGPoint(x: x + 30, y: s), CGPoint(x: x + 120, y: 0), CGPoint(x: x + 40, y: 0)],
                rgb(0.7, 1, 1, 0.08))
        }
        land(ctx, rgb(0.75, 0.7, 0.5)) { 60 + 15 * sin($0 / 60) }
        for i in 0..<9 {  // weed
            let x = 30 + CGFloat(i) * 70 + random.next(-15, 15)
            ctx.setStrokeColor(rgb(0.1, random.next(0.45, 0.65), 0.3))
            ctx.setLineWidth(10)
            ctx.move(to: CGPoint(x: x, y: 50))
            ctx.addCurve(
                to: CGPoint(x: x + random.next(-20, 20), y: random.next(180, 300)), control1: CGPoint(x: x - 30, y: 120),
                control2: CGPoint(x: x + 30, y: 200))
            ctx.strokePath()
        }
        for _ in 0..<30 {
            let r = random.next(3, 10)
            ctx.setStrokeColor(rgb(0.85, 1, 1, 0.6))
            ctx.setLineWidth(2)
            ctx.strokeEllipse(in: CGRect(x: random.next(0, s), y: random.next(150, s), width: 2 * r, height: 2 * r))
        }
    }

    private static func forest(_ ctx: CGContext, _ random: inout Seeded) {
        sky(ctx, 0, s, rgb(0.75, 0.9, 0.75), rgb(0.5, 0.75, 0.9))
        for layer in 0..<3 {
            let shade = 0.45 - CGFloat(layer) * 0.12
            let base = 260 - CGFloat(layer) * 90
            for i in 0..<9 {
                let x = CGFloat(i) * 80 + random.next(-25, 25) + CGFloat(layer) * 30
                let h = random.next(220, 330)
                polygon(
                    ctx, [CGPoint(x: x - 55, y: base), CGPoint(x: x, y: base + h), CGPoint(x: x + 55, y: base)],
                    rgb(0.1, shade, 0.2))
            }
            land(ctx, rgb(0.15, shade - 0.05, 0.15)) { base + 8 * sin($0 / 40) }
        }
    }

    private static func aurora(_ ctx: CGContext, _ random: inout Seeded) {
        sky(ctx, 0, s, rgb(0.05, 0.1, 0.2), rgb(0.0, 0.02, 0.08))
        stars(ctx, &random, count: 160, above: 200)
        for (i, colour) in [rgb(0.2, 1, 0.5, 0.35), rgb(0.4, 1, 0.7, 0.3), rgb(0.7, 0.3, 1, 0.25)].enumerated() {
            ctx.setStrokeColor(colour)
            ctx.setLineWidth(60 - CGFloat(i) * 15)
            ctx.setLineCap(.round)
            ctx.move(to: CGPoint(x: -40, y: 380 + CGFloat(i) * 40))
            for x in stride(from: CGFloat(-40), through: s + 40, by: 20) {
                ctx.addLine(to: CGPoint(x: x, y: 380 + CGFloat(i) * 40 + 70 * sin(x / 120 + CGFloat(i))))
            }
            ctx.strokePath()
        }
        land(ctx, rgb(0.85, 0.9, 0.95)) { 120 + 20 * sin($0 / 100) }
        for i in 0..<7 {  // pines
            let x = 40 + CGFloat(i) * 95
            polygon(ctx, [CGPoint(x: x - 25, y: 110), CGPoint(x: x, y: 230), CGPoint(x: x + 25, y: 110)], rgb(0.02, 0.08, 0.06))
        }
    }

    private static func volcano(_ ctx: CGContext, _ random: inout Seeded) {
        sky(ctx, 0, s, rgb(0.5, 0.12, 0.05), rgb(0.1, 0.03, 0.05))
        glow(ctx, 320, 430, 220, rgb(1, 0.4, 0.05, 0.6))
        polygon(
            ctx, [CGPoint(x: 20, y: 80), CGPoint(x: 260, y: 420), CGPoint(x: 380, y: 420), CGPoint(x: 620, y: 80)],
            rgb(0.18, 0.1, 0.08))
        // Lava down the side.
        ctx.setStrokeColor(rgb(1, 0.55, 0.1))
        ctx.setLineWidth(10)
        ctx.move(to: CGPoint(x: 310, y: 420))
        ctx.addCurve(to: CGPoint(x: 230, y: 90), control1: CGPoint(x: 330, y: 300), control2: CGPoint(x: 200, y: 200))
        ctx.strokePath()
        for _ in 0..<40 {  // sparks
            disc(ctx, random.next(240, 400), random.next(430, 600), random.next(2, 5), rgb(1, random.next(0.4, 0.9), 0.1))
        }
        land(ctx, rgb(0.08, 0.05, 0.04)) { 90 + 15 * sin($0 / 50) }
    }

    private static func city(_ ctx: CGContext, _ random: inout Seeded) {
        sky(ctx, 0, s, rgb(0.45, 0.2, 0.5), rgb(0.05, 0.05, 0.15))
        stars(ctx, &random, count: 60, above: 420)
        var x: CGFloat = 0
        while x < s {
            let w = random.next(50, 100)
            let h = random.next(180, 470)
            ctx.setFillColor(rgb(0.08, 0.08, 0.14))
            ctx.fill(CGRect(x: x, y: 0, width: w - 6, height: h))
            for wy in stride(from: CGFloat(20), to: h - 20, by: 22) {
                for wx in stride(from: x + 8, to: x + w - 16, by: 16) where random.next(0, 1) < 0.45 {
                    ctx.setFillColor(rgb(1, random.next(0.75, 0.95), 0.5, 0.9))
                    ctx.fill(CGRect(x: wx, y: wy, width: 7, height: 10))
                }
            }
            x += w
        }
    }

    private static func space(_ ctx: CGContext, _ random: inout Seeded) {
        ctx.setFillColor(rgb(0.01, 0.0, 0.03))
        ctx.fill(CGRect(x: 0, y: 0, width: s, height: s))
        glow(ctx, 200, 420, 260, rgb(0.6, 0.15, 0.6, 0.5))
        glow(ctx, 420, 260, 220, rgb(0.1, 0.4, 0.8, 0.45))
        stars(ctx, &random, count: 350, above: 0)
        disc(ctx, 430, 180, 90, rgb(0.85, 0.6, 0.35))
        ctx.setStrokeColor(rgb(0.95, 0.85, 0.7, 0.8))
        ctx.setLineWidth(8)
        ctx.strokeEllipse(in: CGRect(x: 290, y: 150, width: 280, height: 60))
    }
}

/// A small random number source with a fixed seed, so the drawings are the same at each start.
struct Seeded {
    private var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next(_ low: CGFloat, _ high: CGFloat) -> CGFloat {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        let unit = CGFloat(state >> 11) / CGFloat(1 << 53)
        return low + (high - low) * unit
    }
}
