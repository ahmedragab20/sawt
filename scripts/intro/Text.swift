import AppKit
import CoreText

/// One line of type, set once and drawn anywhere.
struct TextLine {
    let line: CTLine
    let width: CGFloat
    let ascent: CGFloat
    let descent: CGFloat

    init(_ text: String, size: CGFloat, weight: NSFont.Weight = .regular, color: CGColor, tracking: CGFloat = 0) {
        let font = NSFont.systemFont(ofSize: size, weight: weight)
        let string = NSAttributedString(
            string: text,
            attributes: [
                .font: font,
                .foregroundColor: NSColor(cgColor: color)!,
                .kern: tracking,
            ]
        )
        line = CTLineCreateWithAttributedString(string)
        var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
        width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
        self.ascent = ascent
        self.descent = descent
    }

    /// Where the line sits when its baseline's left end is at `origin`.
    func bounds(at origin: CGPoint) -> CGRect {
        CGRect(x: origin.x, y: origin.y - ascent, width: width, height: ascent + descent)
    }

    func draw(at origin: CGPoint, in ctx: CGContext) {
        ctx.saveGState()
        ctx.textMatrix = .identity
        ctx.translateBy(x: origin.x, y: origin.y)
        ctx.scaleBy(x: 1, y: -1)
        ctx.textPosition = .zero
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }
}

extension Frame {
    /// Type that arrives out of focus and rising, and leaves the same way.
    /// `shown` runs 0...1 in, `gone` 0...1 out.
    func text(
        _ line: TextLine, centeredAt center: CGFloat? = nil, x: CGFloat = 0, baseline: CGFloat,
        shown: Double, gone: Double = 0, rise: CGFloat = 26, blur: CGFloat = 16
    ) {
        let visible = shown * (1 - gone)
        guard visible > 0.003 else { return }
        let left = center.map { $0 - line.width / 2 } ?? x
        let offset = rise * CGFloat(1 - Ease.outCubic(shown)) - rise * 0.6 * CGFloat(Ease.inCubic(gone))
        let origin = CGPoint(x: left, y: baseline + offset)
        let softness = blur * CGFloat(1 - Ease.outCubic(shown)) + blur * CGFloat(Ease.inCubic(gone))
        let area = line.bounds(at: origin).insetBy(dx: -4, dy: -6)
        if softness < 0.3 {
            ctx.saveGState()
            ctx.setAlpha(CGFloat(Ease.smooth(visible)))
            line.draw(at: origin, in: ctx)
            ctx.restoreGState()
        } else {
            layer(area, blur: softness, alpha: CGFloat(Ease.smooth(visible))) { line.draw(at: origin, in: $0) }
        }
    }
}

/// An SF Symbol as a tinted image.
func symbolImage(_ name: String, pointSize: CGFloat, weight: NSFont.Weight, color: CGColor, scale: CGFloat) -> CGImage? {
    let config = NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
    guard let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(config) else {
        return nil
    }
    let size = symbol.size
    let w = Int((size.width * scale).rounded(.up)), h = Int((size.height * scale).rounded(.up))
    let ctx = CGContext(
        data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: sRGB, bitmapInfo: bgraInfo
    )!
    let rect = CGRect(x: 0, y: 0, width: w, height: h)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
    symbol.draw(in: rect)
    NSGraphicsContext.restoreGraphicsState()
    ctx.setBlendMode(.sourceIn)
    ctx.setFillColor(color)
    ctx.fill(rect)
    return ctx.makeImage()
}
