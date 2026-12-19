import Accelerate
import AppKit
import CoreGraphics
import SwiftUI

/// The sawt mark: the Arabic letter ص (Sād, first letter of صوت, "voice"),
/// drawn as two strokes. Never add a dot above it: that makes it ض.
///
/// Geometry lives on a 120 × 120, y-down canvas. This file is self-contained
/// (no other SawtKit types) because `scripts/make-icon` compiles it on its own.
public enum SadMark {
    public static let canvas: CGFloat = 120
    public static let largeStroke: CGFloat = 13
    public static let smallStroke: CGFloat = 14

    /// How much water fills the loop.
    public enum Water: CaseIterable, Sendable {
        case empty, half, full
    }

    // MARK: Geometry

    public static var loopPath: CGPath {
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 62, y: 45))
        path.addArc(center: CGPoint(x: 77, y: 45), radius: 15, startAngle: .pi, endAngle: 1.5 * .pi, clockwise: false)
        path.addLine(to: CGPoint(x: 95, y: 30))
        path.addArc(center: CGPoint(x: 95, y: 45), radius: 15, startAngle: 1.5 * .pi, endAngle: 2 * .pi, clockwise: false)
        path.addArc(center: CGPoint(x: 95, y: 45), radius: 15, startAngle: 0, endAngle: 0.5 * .pi, clockwise: false)
        path.addLine(to: CGPoint(x: 62, y: 60))
        path.closeSubpath()
        return path
    }

    public static var bowlPath: CGPath {
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 62, y: 60))
        path.addLine(to: CGPoint(x: 62, y: 66))
        path.addArc(center: CGPoint(x: 26, y: 66), radius: 36, startAngle: 0, endAngle: 0.5 * .pi, clockwise: false)
        path.addArc(center: CGPoint(x: 26, y: 85), radius: 17, startAngle: 0.5 * .pi, endAngle: .pi, clockwise: false)
        path.addLine(to: CGPoint(x: 9, y: 68))
        return path
    }

    /// The round end of the drip.
    static let dripBulb = (center: CGPoint(x: 34, y: 125.8), radius: CGFloat(4.2))

    /// A drip hanging from the bowl (icon only, large sizes).
    static var dripPath: CGPath {
        let x = dripBulb.center.x, top: CGFloat = 102, r = dripBulb.radius, bottom = dripBulb.center.y + r, t: CGFloat = 0.6
        let path = CGMutablePath()
        path.move(to: CGPoint(x: x - t, y: top))
        path.addCurve(
            to: CGPoint(x: x - r, y: bottom - r),
            control1: CGPoint(x: x - t, y: bottom - 2.4 * r),
            control2: CGPoint(x: x - r, y: bottom - 1.7 * r)
        )
        // The bulb: from angle π down to 0 through π/2 (decreasing angle).
        path.addArc(center: CGPoint(x: x, y: bottom - r), radius: r, startAngle: .pi, endAngle: 0, clockwise: true)
        path.addCurve(
            to: CGPoint(x: x + t, y: top),
            control1: CGPoint(x: x + r, y: bottom - 1.7 * r),
            control2: CGPoint(x: x + t, y: bottom - 2.4 * r)
        )
        path.closeSubpath()
        return path
    }

    private static func waterPath(_ water: Water) -> CGPath? {
        switch water {
        case .empty: nil
        case .half: CGPath(rect: CGRect(x: 66, y: 45, width: 40, height: 14), transform: nil)
        case .full:
            CGPath(
                roundedRect: CGRect(x: 66, y: 34, width: 40, height: 24),
                cornerWidth: 6, cornerHeight: 6, transform: nil
            )
        }
    }

    /// Draws the mark in canvas coordinates (y-down, 0...120). The caller sets
    /// up the transform; the water is filled with the same ink after the strokes.
    public static func draw(in ctx: CGContext, water: Water, strokeWidth: CGFloat, ink: CGColor) {
        ctx.saveGState()
        ctx.setStrokeColor(ink)
        ctx.setFillColor(ink)
        ctx.setLineWidth(strokeWidth)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.addPath(loopPath)
        ctx.strokePath()
        ctx.addPath(bowlPath)
        ctx.strokePath()
        if let fill = waterPath(water) {
            ctx.addPath(fill)
            ctx.fillPath()
        }
        ctx.restoreGState()
    }

    // MARK: Menu bar

    /// An 18 × 18 pt template image, drawn at any scale. Prefer `SadMarkMenuBar.image(_:)`,
    /// which builds each state once.
    ///
    /// Not main-actor isolated on purpose: AppKit runs the drawing handler wherever it likes.
    public static func menuBarImage(_ water: Water) -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            ctx.scaleBy(x: rect.width / canvas, y: rect.height / canvas)
            draw(in: ctx, water: water, strokeWidth: smallStroke, ink: CGColor(gray: 0, alpha: 1))
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "sawt"
        return image
    }

    // MARK: App icon

    private static var sRGB: CGColorSpace { CGColorSpace(name: CGColorSpace.sRGB)! }

    private static func grey(_ value: CGFloat, alpha: CGFloat = 1) -> CGColor {
        CGColor(srgbRed: value, green: value, blue: value, alpha: alpha)
    }

    private static func bitmap(side: Int) -> CGContext {
        let ctx = CGContext(
            data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
            space: sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        // y-down: row 0 is the top.
        ctx.translateBy(x: 0, y: CGFloat(side))
        ctx.scaleBy(x: 1, y: -1)
        return ctx
    }

    /// Apple's icon shape: a rounded square whose corners ease into its sides.
    static func iconShape(_ rect: CGRect, radius: CGFloat) -> CGPath {
        RoundedRectangle(cornerRadius: radius, style: .continuous).path(in: rect).cgPath
    }

    /// A graphite mark traced in condensation on a clear pane. Small icons
    /// keep the frost opaque to separate the mark from a busy background.
    /// The 120 canvas is the body; at 1024 px the body is 824 px at offset 100
    /// with corner radius 185.
    ///
    /// Sizes of 32 pt and below use the heavier stroke and no drip or shading.
    public static func appIcon(pixels: Int, pointSize: Int) -> CGImage {
        let small = pointSize <= 32
        let k = CGFloat(pixels) / 1024
        let offset = 100 * k
        let bodySide = 824 * k
        let body = CGRect(x: offset, y: offset, width: bodySide, height: bodySide)
        let bodyPath = iconShape(body, radius: 185 * k)

        let ctx = bitmap(side: pixels)

        if pixels >= 64 {
            // The context is flipped, but shadow offsets live in base space (y up).
            ctx.saveGState()
            // Keep the shadow's source outside the translucent body.
            ctx.addRect(CGRect(x: 0, y: 0, width: pixels, height: pixels))
            ctx.addPath(bodyPath)
            ctx.clip(using: .evenOdd)
            ctx.setShadow(offset: CGSize(width: 0, height: -10 * k), blur: 20 * k, color: grey(0, alpha: 0.26))
            ctx.setFillColor(grey(0))
            ctx.addPath(bodyPath)
            ctx.fillPath()
            ctx.restoreGState()
        }

        if let fog = fogLayer(bodySide: Int((bodySide).rounded()), small: small) {
            ctx.saveGState()
            ctx.addPath(bodyPath)
            ctx.clip()
            // The layer is upright (row 0 on top); undo the context flip for it.
            ctx.translateBy(x: body.minX, y: body.maxY)
            ctx.scaleBy(x: 1, y: -1)
            ctx.interpolationQuality = .high
            ctx.draw(fog, in: CGRect(x: 0, y: 0, width: bodySide, height: bodySide))
            ctx.restoreGState()
        }

        return ctx.makeImage()!
    }

    /// Puts the mark where it sits on the icon's body, in canvas units:
    /// p' = (60 + 0.78 (p.x - 60), 60 + 0.78 (p.y - 60) - 5).
    private static func placeMark(in ctx: CGContext) {
        let placement: CGFloat = 0.78
        ctx.translateBy(x: 60 - 60 * placement, y: 60 - 60 * placement - 5)
        ctx.scaleBy(x: placement, y: placement)
    }

    /// Clear glass with an opaque mark. Large sizes also shade
    /// the wiped channel, darker under its top edge and lit along its bottom
    /// one, so it reads as cut into the fog, and put a glint on the drip.
    private static func fogLayer(bodySide: Int, small: Bool) -> CGImage? {
        let scale = CGFloat(bodySide) / canvas

        // Mask: white everywhere, the mark black.
        let maskContext = bitmap(side: bodySide)
        maskContext.setFillColor(CGColor(gray: 1, alpha: 1))
        maskContext.fill(CGRect(x: 0, y: 0, width: bodySide, height: bodySide))
        maskContext.scaleBy(x: scale, y: scale)
        placeMark(in: maskContext)
        let black = CGColor(gray: 0, alpha: 1)
        draw(in: maskContext, water: .empty, strokeWidth: small ? smallStroke : largeStroke, ink: black)
        if !small {
            maskContext.setFillColor(black)
            maskContext.addPath(dripPath)
            maskContext.fillPath()
        }
        // Work on the bitmap directly. Core Image can fail to create its
        // rendering context in a headless build, leaving only the shadow.
        guard let data = maskContext.data else { return nil }
        let pixels = data.assumingMemoryBound(to: UInt8.self)
        var mask = stride(from: 0, to: bodySide * bodySide * 4, by: 4).map { pixels[$0] }
        func fogAmount(sigma: CGFloat) -> [UInt8] {
            let deviation = Float(sigma * scale)
            let radius = Int(ceil(3 * deviation))
            let weights = (-radius...radius).map { exp(-0.5 * pow(Float($0) / deviation, 2)) }
            let sum = weights.reduce(0, +)
            let kernel = weights.map { $0 / sum }
            let length = UInt32(kernel.count)
            let size = vImagePixelCount(bodySide)
            var blurred = [UInt8](repeating: 0, count: mask.count)
            let result = mask.withUnsafeMutableBytes { input in
                blurred.withUnsafeMutableBytes { output in
                    var src = vImage_Buffer(data: input.baseAddress, height: size, width: size, rowBytes: bodySide)
                    var dst = vImage_Buffer(data: output.baseAddress, height: size, width: size, rowBytes: bodySide)
                    return vImageSepConvolve_Planar8(&src, &dst, nil, 0, 0, kernel, length, kernel, length,
                                                     0, 0, vImage_Flags(kvImageEdgeExtend))
                }
            }
            return result == kvImageNoError ? blurred : mask
        }

        // Sample the same soft mask one canvas unit above and below the
        // channel to shade just the edges facing the light.
        let fog = fogAmount(sigma: small ? 0.25 : 0.18)
        let soft = small ? nil : fogAmount(sigma: 0.7)
        let step = Int(scale.rounded()) * bodySide

        // Keep a solid reflection along the top. The desk shows through the
        // centre and the bottom picks up a little light from the rim.
        let frost = CGGradient(
            colorsSpace: sRGB,
            colors: [
                grey(1), grey(0.96), grey(1, alpha: small ? 1 : 0.66),
                grey(0.87, alpha: small ? 1 : 0.52), grey(0.99, alpha: small ? 1 : 0.72),
            ] as CFArray,
            locations: [0, 0.11, 0.42, 0.84, 1]
        )!
        let fogContext = bitmap(side: bodySide)
        fogContext.drawLinearGradient(frost, start: .zero, end: CGPoint(x: 0, y: CGFloat(bodySide)), options: [])
        guard let fogData = fogContext.data else { return nil }
        let fogPixels = fogData.assumingMemoryBound(to: UInt8.self)
        for i in 0 ..< bodySide * bodySide {
            let kept = Double(fog[i]) / 255
            let wiped = 1 - kept
            let level = Double(soft?[i] ?? 0)
            let above = Double(soft?[max(0, i - step)] ?? 0)
            let below = Double(soft?[min(fog.count - 1, i + step)] ?? 0)
            let dark = wiped * max(above - level, 0) / 255 * 0.9
            let lit = wiped * max(below - level, 0) / 255 * 0.35
            // Premultiplied grey. Only the wiped channel has opaque ink.
            let graphite = 22 + 65 * Double(i / bodySide) / Double(bodySide)
            let ink = graphite * (wiped - dark - lit) + 255 * lit
            let value = UInt8((Double(fogPixels[i * 4]) * kept + ink).rounded())
            for c in 0 ..< 3 { fogPixels[i * 4 + c] = value }
            fogPixels[i * 4 + 3] = UInt8((Double(fogPixels[i * 4 + 3]) * kept + 255 * wiped).rounded())
        }

        if !small {
            fogContext.saveGState()
            fogContext.scaleBy(x: scale, y: scale)
            placeMark(in: fogContext)
            let glint = CGPoint(x: dripBulb.center.x - 1.5, y: dripBulb.center.y - 1.3)
            fogContext.drawRadialGradient(
                CGGradient(
                    colorsSpace: sRGB,
                    colors: [grey(1, alpha: 0.75), grey(1, alpha: 0)] as CFArray,
                    locations: [0, 1]
                )!,
                startCenter: glint, startRadius: 0, endCenter: glint, endRadius: 1.7, options: []
            )
            fogContext.restoreGState()
        }
        return fogContext.makeImage()
    }
}

/// The three menu bar images, built once and reused: the status item updates on every state change.
@MainActor
public enum SadMarkMenuBar {
    private static var cache: [SadMark.Water: NSImage] = [:]

    public static func image(_ water: SadMark.Water) -> NSImage {
        if let cached = cache[water] { return cached }
        let image = SadMark.menuBarImage(water)
        cache[water] = image
        return image
    }
}
