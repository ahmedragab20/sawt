import AppKit

enum Scenes {
    @MainActor static func make(scale: CGFloat, backdrop: CGImage) -> [(end: Double, draw: @MainActor (Double, Frame) -> Void)] {
        let demo = Demo(scale: scale, backdrop: backdrop)
        let cards = Cards(scale: scale)
        let ending = Ending(scale: scale)
        return [
            (Timeline.desktopOut + Timeline.desktopOutLength, demo.draw),
            (Timeline.endIn, cards.draw),
            (Timeline.duration + 1, ending.draw),
        ]
    }
}

/// What sawt promises, one line at a time, as drops gather on the glass.
final class Cards {
    private static let drops: [(x: CGFloat, y: CGFloat, radius: CGFloat)] = [(330, 770, 40), (1600, 290, 30), (1520, 840, 24)]
    private let backdrop: CGImage
    private let symbols: [CGImage?]
    private let titles: [TextLine]
    private let details: [TextLine]
    private var start: Double { Timeline.desktopOut + Timeline.desktopOutLength - 0.1 }

    init(scale: CGFloat) {
        backdrop = Backdrop.dusk(scale: scale, softness: 2.4)
        symbols = Timeline.cards.map { symbolImage($0.symbol, pointSize: 74, weight: .light, color: color(Palette.mist), scale: scale) }
        titles = Timeline.cards.map { TextLine($0.title, size: 80, weight: .semibold, color: color(0xFFFFFF), tracking: -1.6) }
        details = Timeline.cards.map { TextLine($0.detail, size: 36, color: color(Palette.mist)) }
    }

    func draw(_ t: Double, into frame: Frame) {
        let ctx = frame.ctx
        let drift = 1.06 - 0.04 * CGFloat(Ease.span(t, start, Timeline.endIn - start))
        drawImage(
            backdrop,
            in: CGRect(x: Stage.center.x - Stage.width * drift / 2, y: Stage.center.y - Stage.height * drift / 2, width: Stage.width * drift, height: Stage.height * drift),
            ctx: ctx
        )
        ctx.setFillColor(color(Palette.night, 0.38))
        ctx.fill(Stage.bounds)

        for (index, card) in Timeline.cards.enumerated() {
            let shown = Ease.span(t, card.time + 0.12, 0.9)
            let gone = Ease.span(t, card.time + Timeline.cardLength - 0.5, 0.45)
            if let symbol = symbols[index], shown > 0, gone < 1 {
                let size = CGSize(width: CGFloat(symbol.width) / frame.scale, height: CGFloat(symbol.height) / frame.scale)
                let rise = 20 * CGFloat(1 - Ease.outCubic(shown))
                let rect = CGRect(x: Stage.width / 2 - size.width / 2, y: 360 - size.height / 2 + rise, width: size.width, height: size.height)
                let soft = 14 * CGFloat(1 - Ease.outCubic(shown) + Ease.inCubic(gone))
                frame.layer(rect, blur: soft, alpha: CGFloat(Ease.smooth(shown * (1 - gone)))) { drawImage(symbol, in: rect, ctx: $0) }
            }
            frame.text(titles[index], centeredAt: Stage.width / 2, baseline: 540, shown: Ease.span(t, card.time + 0.2, 0.9), gone: gone)
            frame.text(details[index], centeredAt: Stage.width / 2, baseline: 612, shown: Ease.span(t, card.time + 0.45, 0.8), gone: gone)
        }

        var shapes: [CGRect] = []
        for (index, card) in Timeline.cards.enumerated() where t >= card.time {
            let drop = Self.drops[index]
            let r = drop.radius * CGFloat(0.3 + 0.7 * Ease.outBack(Ease.span(t, card.time, 0.24)))
            let y = drop.y + 6 * CGFloat(max(t - card.time - 0.4, 0))
            shapes.append(CGRect(x: drop.x - r, y: y - r * 0.94, width: 2 * r, height: 2 * r * 1.05))
        }
        if !shapes.isEmpty {
            frame.water(bounds: shapes.reduce(CGRect.null) { $0.union($1) }, dome: 16) { mask in
                for shape in shapes { mask.fillEllipse(in: shape) }
            }
        }

        let dark = max(1 - Ease.outCubic(Ease.span(t, start, 0.7)), Ease.inOutSine(Ease.span(t, Timeline.endIn - 0.6, 0.6)))
        if dark > 0 {
            ctx.setFillColor(color(Palette.night, CGFloat(dark)))
            ctx.fill(Stage.bounds)
        }
    }
}

/// The icon, the name, and the promise, in English and Arabic.
final class Ending {
    private static let side: CGFloat = 250
    private static let iconCenter = CGPoint(x: Stage.width / 2, y: 330)
    private let icon: CGImage
    private let wordmark = TextLine("sawt", size: 128, weight: .semibold, color: color(Palette.pane), tracking: -3)
    private let tagline = TextLine("Your voice, written.", size: 46, weight: .medium, color: color(0xFFFFFF, 0.95), tracking: -0.4)
    private let arabic = TextLine("صوتك، مكتوب.", size: 42, color: color(Palette.mist))
    private let footer = TextLine("LOCAL VOICE DICTATION FOR MACOS", size: 19, weight: .semibold, color: color(Palette.mist, 0.75), tracking: 3.8)

    init(scale: CGFloat) {
        icon = SadMark.appIcon(pixels: Int((Self.side * 1024 / 824 * scale).rounded()), pointSize: 512)
    }

    func draw(_ t: Double, into frame: Frame) {
        let ctx = frame.ctx
        let start = Timeline.endIn
        ctx.setFillColor(color(Palette.night))
        ctx.fill(Stage.bounds)
        let glow = Ease.smooth(Ease.span(t, start, 1.6))
        ctx.saveGState()
        ctx.setAlpha(CGFloat(glow))
        ctx.drawRadialGradient(
            gradient([(0, color(Palette.glow, 0.38)), (1, color(Palette.glow, 0))]),
            startCenter: Self.iconCenter, startRadius: 0, endCenter: Self.iconCenter, endRadius: 820, options: []
        )
        ctx.restoreGState()

        let shown = Ease.span(t, start, 1.1)
        let grow = 0.94 + 0.06 * CGFloat(Ease.outCubic(shown))
        let side = Self.side * 1024 / 824 * grow
        let rect = CGRect(x: Self.iconCenter.x - side / 2, y: Self.iconCenter.y - side / 2, width: side, height: side)
        frame.layer(rect, blur: 22 * CGFloat(1 - Ease.outCubic(shown)), alpha: CGFloat(Ease.smooth(shown))) {
            drawImage(icon, in: rect, ctx: $0)
        }
        frame.text(wordmark, centeredAt: Stage.width / 2, baseline: 628, shown: Ease.span(t, start + 0.4, 1.0), rise: 0, blur: 22)
        frame.text(tagline, centeredAt: Stage.width / 2, baseline: 718, shown: Ease.span(t, start + 0.8, 0.9))
        frame.text(arabic, centeredAt: Stage.width / 2, baseline: 790, shown: Ease.span(t, start + 1.1, 0.9))
        frame.text(footer, centeredAt: Stage.width / 2, baseline: 950, shown: Ease.span(t, start + 1.6, 0.9), rise: 10)
    }
}
