import AppKit

/// A Mac desktop at dusk: menu bar, a writing window, and the Option key.
struct Desktop {
    static let window = CGRect(x: 430, y: 196, width: 1060, height: 430)
    static let textLeft = window.minX + 72
    static let textRight = window.maxX - 72
    static let headingBaseline = window.minY + 136
    static let firstBaseline = window.minY + 218
    static let secondBaseline = window.minY + 300
    static let key = CGRect(x: 548, y: 916, width: 136, height: 92)

    private let menuLeft = TextLine("Editor", size: 15, weight: .bold, color: color(0xFFFFFF, 0.95))
    private let menuItems = TextLine("File    Edit    Format    View    Window", size: 15, color: color(0xFFFFFF, 0.9))
    private let clock = TextLine("Tue 9:41 AM", size: 15, weight: .medium, color: color(0xFFFFFF, 0.95))
    private let title = TextLine("Launch Notes", size: 15, weight: .semibold, color: color(0x51595E))
    private let heading = TextLine("Launch notes", size: 46, weight: .bold, color: color(Palette.ink), tracking: -0.8)
    private let keyGlyph = TextLine("⌥", size: 26, color: color(0x3A4247))
    private let keyName = TextLine("option", size: 17, color: color(0x3A4247))
    private let wifi: CGImage?
    private let battery: CGImage?

    init(scale: CGFloat) {
        wifi = symbolImage("wifi", pointSize: 15, weight: .semibold, color: color(0xFFFFFF, 0.95), scale: scale)
        battery = symbolImage("battery.100percent", pointSize: 15, weight: .regular, color: color(0xFFFFFF, 0.95), scale: scale)
    }

    func drawMenuBar(in ctx: CGContext, water: SadMark.Water) {
        ctx.setFillColor(color(0xFFFFFF, 0.13))
        ctx.fill(CGRect(x: 0, y: 0, width: Stage.width, height: 34))
        menuLeft.draw(at: CGPoint(x: 24, y: 22.5), in: ctx)
        menuItems.draw(at: CGPoint(x: 24 + menuLeft.width + 26, y: 22.5), in: ctx)
        let clockX = Stage.width - 24 - clock.width
        clock.draw(at: CGPoint(x: clockX, y: 22.5), in: ctx)
        var x = clockX - 22
        for image in [battery, wifi].compactMap({ $0 }) {
            let size = CGSize(width: CGFloat(image.width) / CGFloat(image.height) * 15, height: 15)
            x -= size.width
            drawImage(image, in: CGRect(x: x, y: 17 - size.height / 2, width: size.width, height: size.height), ctx: ctx)
            x -= 20
        }
        // sawt's menu bar item, water filling its loop.
        ctx.saveGState()
        ctx.translateBy(x: x - 20, y: 7)
        ctx.scaleBy(x: 20 / SadMark.canvas, y: 20 / SadMark.canvas)
        SadMark.draw(in: ctx, water: water, strokeWidth: SadMark.smallStroke, ink: color(0xFFFFFF, 0.95))
        ctx.restoreGState()
    }

    func drawWindow(in ctx: CGContext) {
        let w = Self.window
        let body = CGPath(roundedRect: w, cornerWidth: 16, cornerHeight: 16, transform: nil)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -34), blur: 80, color: color(0x02080D, 0.55))
        ctx.setFillColor(color(0xF8F9F9))
        ctx.addPath(body)
        ctx.fillPath()
        ctx.restoreGState()

        ctx.saveGState()
        ctx.addPath(body)
        ctx.clip()
        ctx.setFillColor(color(0xEEF1F1))
        ctx.fill(CGRect(x: w.minX, y: w.minY, width: w.width, height: 54))
        ctx.setFillColor(color(0xDDE2E3))
        ctx.fill(CGRect(x: w.minX, y: w.minY + 54, width: w.width, height: 1))
        ctx.restoreGState()
        for (index, hex) in [0xFF5F57, 0xFEBC2E, 0x28C840].enumerated() {
            ctx.setFillColor(color(UInt32(hex)))
            ctx.fillEllipse(in: CGRect(x: w.minX + 22 + CGFloat(index) * 22, y: w.minY + 20, width: 14, height: 14))
        }
        title.draw(at: CGPoint(x: w.midX - title.width / 2, y: w.minY + 32), in: ctx)
        heading.draw(at: CGPoint(x: Self.textLeft, y: Self.headingBaseline), in: ctx)
        ctx.setStrokeColor(color(0xFFFFFF, 0.6))
        ctx.setLineWidth(1)
        ctx.addPath(CGPath(roundedRect: w.insetBy(dx: 0.5, dy: 0.5), cornerWidth: 15.5, cornerHeight: 15.5, transform: nil))
        ctx.strokePath()
    }

    /// The Option key, `pressed` from 0 (up) to 1 (down).
    func drawKey(in ctx: CGContext, pressed: Double, glow: Double) {
        let travel = CGFloat(pressed) * 5
        let key = Self.key.offsetBy(dx: 0, dy: travel)
        let shape = CGPath(roundedRect: key, cornerWidth: 16, cornerHeight: 16, transform: nil)
        if glow > 0 {
            ctx.saveGState()
            ctx.setShadow(offset: .zero, blur: 46, color: color(Palette.pane, 0.7 * CGFloat(glow)))
            ctx.setFillColor(color(Palette.pane, 0.5 * CGFloat(glow)))
            ctx.addPath(shape)
            ctx.fillPath()
            ctx.restoreGState()
        }
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -(9 - travel)), blur: 18 - travel * 1.6, color: color(0x02080D, 0.5))
        ctx.setFillColor(color(0xE9EDEE))
        ctx.addPath(shape)
        ctx.fillPath()
        ctx.restoreGState()
        ctx.saveGState()
        ctx.addPath(shape)
        ctx.clip()
        ctx.drawLinearGradient(
            gradient([(0, color(0xFDFEFE)), (1, color(mix(0xE3E8EA, 0xD3DADD, pressed)))]),
            start: CGPoint(x: 0, y: key.minY), end: CGPoint(x: 0, y: key.maxY), options: []
        )
        ctx.restoreGState()
        keyGlyph.draw(at: CGPoint(x: key.maxX - 16 - keyGlyph.width, y: key.minY + 34), in: ctx)
        keyName.draw(at: CGPoint(x: key.minX + 16, y: key.maxY - 16), in: ctx)
    }
}

/// Mixes two colours given as hex, channel by channel.
func mix(_ a: UInt32, _ b: UInt32, _ t: Double) -> UInt32 {
    var out: UInt32 = 0
    for shift in [16, 8, 0] as [UInt32] {
        let x = Double((a >> shift) & 0xFF), y = Double((b >> shift) & 0xFF)
        out |= UInt32((x + (y - x) * t).rounded()) << shift
    }
    return out
}
