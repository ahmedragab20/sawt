import AppKit
import CoreGraphics
import CoreImage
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

    private static func color(_ hex: UInt32, alpha: CGFloat = 1) -> CGColor {
        CGColor(
            colorSpace: sRGB,
            components: [
                CGFloat((hex >> 16) & 0xFF) / 255,
                CGFloat((hex >> 8) & 0xFF) / 255,
                CGFloat(hex & 0xFF) / 255,
                alpha,
            ]
        )!
    }

    private static func gradient(_ stops: [(CGFloat, UInt32)]) -> CGGradient {
        CGGradient(
            colorsSpace: sRGB,
            colors: stops.map { color($0.1) } as CFArray,
            locations: stops.map(\.0)
        )!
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

    /// Renders the icon: a dusk gradient body with a fog layer over it, wiped
    /// away where the mark is, as if drawn with a finger on a fogged window.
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

        let dusk = gradient([(0, 0x0B2A45), (0.55, 0x14566B), (1, 0x2F8C8F)])
        let top = CGPoint(x: 0, y: body.minY), bottom = CGPoint(x: 0, y: body.maxY)

        if pixels >= 64 {
            // The context is flipped, but shadow offsets live in base space (y up).
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: -10 * k), blur: 20 * k, color: color(0x06141E, alpha: 0.28))
            ctx.setFillColor(color(0x14566B))
            ctx.addPath(bodyPath)
            ctx.fillPath()
            ctx.restoreGState()
        }

        ctx.saveGState()
        ctx.addPath(bodyPath)
        ctx.clip()
        ctx.drawLinearGradient(dusk, start: top, end: bottom, options: [])
        ctx.restoreGState()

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

        if pixels >= 64 {
            drawEdge(of: bodyPath, body: body, in: ctx, width: 5 * k)
        }

        return ctx.makeImage()!
    }

    /// The glass's edge: light along the top, a little shade along the bottom.
    private static func drawEdge(of shape: CGPath, body: CGRect, in ctx: CGContext, width: CGFloat) {
        ctx.saveGState()
        ctx.addPath(shape)
        ctx.clip()
        // Twice the width, because the half outside the body is clipped away.
        ctx.addPath(shape.copy(strokingWithWidth: width * 2, lineCap: .butt, lineJoin: .round, miterLimit: 10))
        ctx.clip()
        let edge = CGGradient(
            colorsSpace: sRGB,
            colors: [color(0xFFFFFF, alpha: 0.9), color(0xFFFFFF, alpha: 0), color(0x0B2A45, alpha: 0.14)] as CFArray,
            locations: [0, 0.45, 1]
        )!
        ctx.drawLinearGradient(edge, start: CGPoint(x: 0, y: body.minY), end: CGPoint(x: 0, y: body.maxY), options: [])
        ctx.restoreGState()
    }

    /// Puts the mark where it sits on the icon's body, in canvas units:
    /// p' = (60 + 0.78 (p.x - 60), 60 + 0.78 (p.y - 60) - 5).
    private static func placeMark(in ctx: CGContext) {
        let placement: CGFloat = 0.78
        ctx.translateBy(x: 60 - 60 * placement, y: 60 - 60 * placement - 5)
        ctx.scaleBy(x: placement, y: placement)
    }

    /// Fog gradient, made transparent where the mark is. Large sizes also shade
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
        guard let maskImage = maskContext.makeImage() else { return nil }

        let source = CIImage(cgImage: maskImage)
        let renderer = CIContext()
        /// The mask's red channel blurred by `sigma` and moved down by `drop`,
        /// both in canvas units, one byte per pixel with row 0 on top.
        func fogAmount(sigma: CGFloat, drop: CGFloat = 0) -> [UInt8]? {
            // CIImage's y runs up, so a drop moves it by a negative y.
            let moved = source.clampedToExtent()
                .transformed(by: CGAffineTransform(translationX: 0, y: -drop * scale))
                .applyingGaussianBlur(sigma: Double(sigma * scale))
                .cropped(to: source.extent)
            guard let image = renderer.createCGImage(moved, from: source.extent, format: .RGBA8, colorSpace: sRGB) else {
                return nil
            }
            var pixels = [UInt8](repeating: 0, count: bodySide * bodySide * 4)
            pixels.withUnsafeMutableBytes { buffer in
                let reader = CGContext(
                    data: buffer.baseAddress, width: bodySide, height: bodySide, bitsPerComponent: 8,
                    bytesPerRow: bodySide * 4, space: sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                )!
                reader.draw(image, in: CGRect(x: 0, y: 0, width: bodySide, height: bodySide))
            }
            return stride(from: 0, to: pixels.count, by: 4).map { pixels[$0] }
        }

        // A finger leaves a clean edge in fog, softened only a little.
        guard let fog = fogAmount(sigma: small ? 0.25 : 0.18) else { return nil }
        // Fog from just above the channel and from just below it, less what's
        // level with it, so only edges that face up or down get shade or light.
        let soft = small ? nil : fogAmount(sigma: 0.7)
        let shade = small ? nil : fogAmount(sigma: 0.7, drop: 1)
        let light = small ? nil : fogAmount(sigma: 0.7, drop: -1)

        // Fog gradient, then multiply by the mask. Fog is opaque, so premultiplied
        // channels scale uniformly with alpha. Shade and light only fall where the
        // fog has gone, so the alphas never add up past 1.
        let fogContext = bitmap(side: bodySide)
        fogContext.drawLinearGradient(
            gradient([(0, 0xF2F6F7), (1, 0xCCDAE0)]),
            start: .zero, end: CGPoint(x: 0, y: CGFloat(bodySide)), options: []
        )
        guard let fogData = fogContext.data else { return nil }
        let fogPixels = fogData.assumingMemoryBound(to: UInt8.self)
        for i in 0 ..< bodySide * bodySide {
            let kept = Double(fog[i]) / 255
            let wiped = 1 - kept
            let level = Double(soft?[i] ?? 0)
            let dark = wiped * max(Double(shade?[i] ?? 0) - level, 0) / 255 * 0.9
            let lit = wiped * max(Double(light?[i] ?? 0) - level, 0) / 255 * 0.35
            for c in 0 ..< 3 {
                fogPixels[i * 4 + c] = UInt8((Double(fogPixels[i * 4 + c]) * kept + 255 * lit).rounded())
            }
            fogPixels[i * 4 + 3] = UInt8((255 * (kept + dark + lit)).rounded())
        }

        if !small {
            fogContext.saveGState()
            fogContext.scaleBy(x: scale, y: scale)
            placeMark(in: fogContext)
            let glint = CGPoint(x: dripBulb.center.x - 1.5, y: dripBulb.center.y - 1.3)
            fogContext.drawRadialGradient(
                CGGradient(
                    colorsSpace: sRGB,
                    colors: [color(0xFFFFFF, alpha: 0.75), color(0xFFFFFF, alpha: 0)] as CFArray,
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
