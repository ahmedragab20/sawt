import AppKit
import CoreText

/// The stage is 1920 × 1080 points, y down. Frames render it at `scale` pixels per point.
enum Stage {
    static let width: CGFloat = 1920
    static let height: CGFloat = 1080
    static var bounds: CGRect { CGRect(x: 0, y: 0, width: width, height: height) }
    static var center: CGPoint { CGPoint(x: width / 2, y: height / 2) }
}

let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
/// BGRA in memory, premultiplied: what ffmpeg reads as `bgra`.
let bgraInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(
        colorSpace: sRGB,
        components: [
            CGFloat((hex >> 16) & 0xFF) / 255, CGFloat((hex >> 8) & 0xFF) / 255, CGFloat(hex & 0xFF) / 255, alpha,
        ]
    )!
}

func gradient(_ stops: [(CGFloat, CGColor)]) -> CGGradient {
    CGGradient(colorsSpace: sRGB, colors: stops.map(\.1) as CFArray, locations: stops.map(\.0))!
}

/// The brand's colours, from assets/brand/README.md.
enum Palette {
    static let ink: UInt32 = 0x101619
    static let teal: UInt32 = 0x0E6B72
    static let rain: UInt32 = 0xA9CDD0
    static let pane: UInt32 = 0xF3F5F4
    static let night: UInt32 = 0x050F18
    static var dusk: CGGradient { gradient([(0, color(0x0B2A45)), (0.55, color(0x14566B)), (1, color(0x2F8C8F))]) }
    static var fog: CGGradient { gradient([(0, color(0xF2F6F7)), (1, color(0xCCDAE0))]) }
}

/// Easing, on a clamped 0...1.
enum Ease {
    static func clamp(_ x: Double) -> Double { min(max(x, 0), 1) }
    /// 0 until `start`, 1 from `start + length`, straight between.
    static func span(_ t: Double, _ start: Double, _ length: Double) -> Double { clamp((t - start) / length) }
    static func outCubic(_ x: Double) -> Double { 1 - pow(1 - clamp(x), 3) }
    static func inCubic(_ x: Double) -> Double { pow(clamp(x), 3) }
    static func inOutCubic(_ x: Double) -> Double {
        let x = clamp(x)
        return x < 0.5 ? 4 * x * x * x : 1 - pow(-2 * x + 2, 3) / 2
    }
    static func outExpo(_ x: Double) -> Double { x >= 1 ? 1 : 1 - pow(2, -10 * clamp(x)) }
    static func inOutSine(_ x: Double) -> Double { -(cos(.pi * clamp(x)) - 1) / 2 }
    static func smooth(_ x: Double) -> Double { let x = clamp(x); return x * x * (3 - 2 * x) }
    /// Overshoots a little and settles, like a drop spreading.
    static func outBack(_ x: Double) -> Double {
        let x = clamp(x), c = 1.4
        return 1 + (c + 1) * pow(x - 1, 3) + c * pow(x - 1, 2)
    }
}

func mix(_ a: CGFloat, _ b: CGFloat, _ t: Double) -> CGFloat { a + (b - a) * CGFloat(t) }
func mix(_ a: CGRect, _ b: CGRect, _ t: Double) -> CGRect {
    CGRect(x: mix(a.minX, b.minX, t), y: mix(a.minY, b.minY, t), width: mix(a.width, b.width, t), height: mix(a.height, b.height, t))
}

/// A bitmap context in stage points, y down, `scale` pixels per point.
func bitmap(width: Int, height: Int, scale: CGFloat, origin: CGPoint = .zero) -> CGContext {
    let ctx = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
        space: sRGB, bitmapInfo: bgraInfo
    )!
    ctx.translateBy(x: 0, y: CGFloat(height))
    ctx.scaleBy(x: scale, y: -scale)
    ctx.translateBy(x: -origin.x, y: -origin.y)
    ctx.interpolationQuality = .high
    return ctx
}

/// Draws an upright image into a y-down context.
func drawImage(_ image: CGImage, in rect: CGRect, ctx: CGContext, alpha: CGFloat = 1) {
    ctx.saveGState()
    ctx.setAlpha(alpha)
    ctx.translateBy(x: rect.minX, y: rect.maxY)
    ctx.scaleBy(x: 1, y: -1)
    ctx.draw(image, in: CGRect(origin: .zero, size: rect.size))
    ctx.restoreGState()
}

final class Frame {
    let scale: CGFloat
    let width: Int
    let height: Int
    let ctx: CGContext
    let bytes: UnsafeMutablePointer<UInt8>
    /// A copy of the frame, for effects that read what they're about to cover.
    let backup: UnsafeMutablePointer<UInt8>

    init(scale: CGFloat) {
        self.scale = scale
        width = Int(Stage.width * scale)
        height = Int(Stage.height * scale)
        ctx = bitmap(width: width, height: height, scale: scale)
        bytes = ctx.data!.assumingMemoryBound(to: UInt8.self)
        backup = .allocate(capacity: width * height * 4)
    }

    func saveBackup() { backup.update(from: bytes, count: width * height * 4) }

    /// Pixels covered by `rect`, in stage points, clipped to the frame.
    func pixels(_ rect: CGRect) -> (x0: Int, y0: Int, x1: Int, y1: Int) {
        (
            max(Int((rect.minX * scale).rounded(.down)), 0), max(Int((rect.minY * scale).rounded(.down)), 0),
            min(Int((rect.maxX * scale).rounded(.up)), width), min(Int((rect.maxY * scale).rounded(.up)), height)
        )
    }

    /// Draws into a layer over `rect`, blurs it by `blur` points, and lays it on the frame.
    func layer(_ rect: CGRect, blur: CGFloat = 0, alpha: CGFloat = 1, draw: (CGContext) -> Void) {
        guard alpha > 0.002 else { return }
        let pad = ceil(blur * 3)
        let area = rect.insetBy(dx: -pad, dy: -pad).integral
        let w = Int(area.width * scale), h = Int(area.height * scale)
        guard w > 0, h > 0 else { return }
        let layer = bitmap(width: w, height: h, scale: scale, origin: area.origin)
        draw(layer)
        if blur * scale > 0.4 {
            Blur.bgra(layer.data!.assumingMemoryBound(to: UInt8.self), width: w, height: h, sigma: Double(blur * scale))
        }
        drawImage(layer.makeImage()!, in: area, ctx: ctx, alpha: alpha)
    }
}
