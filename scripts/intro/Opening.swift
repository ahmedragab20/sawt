import AppKit

/// Drops land on a window at dusk, breath fogs it, a finger writes ص in the fog,
/// and the glass shrinks into the app icon beside the wordmark.
final class Opening {
    /// Where the icon's body sits on the glass while it fills the screen.
    static let body = CGRect(x: 460, y: 40, width: 1000, height: 1000)
    static let iconSide: CGFloat = 236

    private let backdrop: CGImage
    let picture: Frame
    private let icon: CGImage
    private let iconBody: CGRect
    private let wordmark = TextLine("sawt", size: 156, weight: .semibold, color: color(Palette.pane), tracking: -4)
    private let subline = TextLine("Local voice dictation for macOS.", size: 34, color: color(Palette.mist))
    private let wordmarkOrigin: CGPoint
    lazy var fog = FogPlanes(scale: picture.scale)
    let loopLength = pathLength(SadMark.loopPath)
    let bowlLength = pathLength(SadMark.bowlPath)

    init(scale: CGFloat, backdrop: CGImage) {
        self.backdrop = backdrop
        picture = Frame(scale: scale)
        let gap: CGFloat = 50
        let total = Self.iconSide + gap + wordmark.width
        let left = Stage.width / 2 - total / 2
        iconBody = CGRect(x: left, y: 500 - Self.iconSide / 2, width: Self.iconSide, height: Self.iconSide)
        wordmarkOrigin = CGPoint(x: iconBody.maxX + gap, y: 500 + 156 * 0.27)
        let pixels = Int((Self.iconSide * 1024 / 824 * scale).rounded())
        icon = SadMark.appIcon(pixels: pixels, pointSize: 512)
    }

    /// From the icon's 120-unit canvas to the glass, as the mark sits on the icon.
    var markTransform: CGAffineTransform {
        let unit = Self.body.width / SadMark.canvas
        return CGAffineTransform(translationX: Self.body.minX, y: Self.body.minY)
            .scaledBy(x: unit, y: unit)
            .translatedBy(x: 60 - 60 * 0.78, y: 60 - 60 * 0.78 - 5)
            .scaledBy(x: 0.78, y: 0.78)
    }

    private var shrinkEnd: Double { Timeline.shrinkStart + Timeline.shrinkLength }

    func draw(_ t: Double, into frame: Frame) {
        let ctx = frame.ctx
        let e = Ease.inOutCubic(Ease.span(t, Timeline.shrinkStart, Timeline.shrinkLength))
        let gone = Ease.span(t, Timeline.lockupOut, Timeline.lockupOutLength)

        ctx.setFillColor(color(Palette.night))
        ctx.fill(Stage.bounds)
        ctx.saveGState()
        ctx.setAlpha(CGFloat(e * (1 - gone)))
        let glow = CGPoint(x: Stage.width / 2, y: 520)
        ctx.drawRadialGradient(
            gradient([(0, color(Palette.glow, 0.32)), (1, color(Palette.glow, 0))]),
            startCenter: glow, startRadius: 0, endCenter: glow, endRadius: 900, options: []
        )
        ctx.restoreGState()

        // Fade the picture underneath as the translucent icon takes over.
        let transition = Ease.smooth(Ease.span(t, shrinkEnd - 0.12, 0.2))
        if transition < 1 {
            ctx.saveGState()
            ctx.setAlpha(CGFloat(1 - transition))
            ctx.beginTransparencyLayer(auxiliaryInfo: nil)
            drawGlass(t, shrink: e)
            let s = CGFloat(exp(log(Double(Self.iconSide / Self.body.width)) * e))
            let center = CGPoint(x: mix(Stage.center.x, iconBody.midX, e), y: mix(Stage.center.y, iconBody.midY, e))
            func screen(_ r: CGRect) -> CGRect {
                CGRect(x: center.x + s * (r.minX - Stage.center.x), y: center.y + s * (r.minY - Stage.center.y), width: r.width * s, height: r.height * s)
            }
            let shown = screen(mix(Stage.bounds, Self.body, e))
            let radius = mix(0, Self.body.width * 185 / 824, e) * s
            let shape = SadMark.iconShape(shown, radius: radius)
            if e > 0 {
                ctx.saveGState()
                ctx.setShadow(offset: CGSize(width: 0, height: -14 * e), blur: 40 * e, color: color(0x000000, 0.45))
                ctx.setFillColor(color(Palette.glow))
                ctx.addPath(shape)
                ctx.fillPath()
                ctx.restoreGState()
            }
            ctx.saveGState()
            ctx.addPath(shape)
            ctx.clip()
            drawImage(picture.ctx.makeImage()!, in: screen(Stage.bounds), ctx: ctx)
            ctx.restoreGState()
            ctx.endTransparencyLayer()
            ctx.restoreGState()
        }

        let handoff = transition * (1 - Ease.smooth(gone))
        if handoff > 0 {
            let pad = Self.iconSide * 100 / 824
            drawImage(icon, in: iconBody.insetBy(dx: -pad, dy: -pad), ctx: ctx, alpha: CGFloat(handoff))
        }

        frame.text(wordmark, x: wordmarkOrigin.x, baseline: wordmarkOrigin.y, shown: Ease.span(t, Timeline.wordmarkIn, 0.9), gone: gone, rise: 0, blur: 22)
        frame.text(subline, centeredAt: Stage.width / 2, baseline: 760, shown: Ease.span(t, Timeline.sublineIn, 0.8), gone: gone)
    }

    // MARK: The glass

    private func drawGlass(_ t: Double, shrink e: Double) {
        let ctx = picture.ctx
        let push = 1 + 0.045 * CGFloat(Ease.inOutSine(t / 7))
        let back = CGRect(
            x: Stage.center.x - Stage.width * push / 2, y: Stage.center.y - Stage.height * push / 2,
            width: Stage.width * push, height: Stage.height * push
        )
        drawImage(backdrop, in: back, ctx: ctx)
        let area = mix(Stage.bounds, Self.body, e)
        ctx.saveGState()
        ctx.setAlpha(CGFloat(Ease.smooth(e * 1.5)))
        ctx.drawLinearGradient(Palette.graphite, start: CGPoint(x: 0, y: area.minY), end: CGPoint(x: 0, y: area.maxY), options: [])
        ctx.restoreGState()

        if t > Timeline.fogStart { drawFog(t, area: area) }

        let drops = dropShapes(t)
        let dropFade = 1 - Ease.smooth(e * 2.2)
        if !drops.isEmpty, dropFade > 0 {
            let bounds = drops.reduce(CGRect.null) { $0.union($1) }
            picture.water(bounds: bounds, dome: 16, opacity: dropFade) { mask in
                for drop in drops { mask.fillEllipse(in: drop) }
            }
        }
    }

    /// Each drop that has landed, and the droplets it threw, as ovals.
    func dropShapes(_ t: Double) -> [CGRect] {
        var shapes: [CGRect] = []
        for (index, drop) in Timeline.drops.enumerated() where t >= drop.time {
            let landed = Ease.span(t, drop.time, 0.24)
            let r = drop.radius * CGFloat(0.3 + 0.7 * Ease.outBack(landed))
            let y = drop.y + 7 * CGFloat(max(t - drop.time - 0.4, 0))
            shapes.append(CGRect(x: drop.x - r, y: y - r * 0.94, width: 2 * r, height: 2 * r * 1.05))
            var random = Seeded(UInt64(index + 40))
            for _ in 0 ..< 4 {
                let angle = random.next(0, 2 * .pi), distance = drop.radius * CGFloat(random.next(1.45, 2.3))
                let size = drop.radius * CGFloat(random.next(0.09, 0.2)) * CGFloat(Ease.outCubic(Ease.span(t, drop.time + 0.03, 0.18)))
                let c = CGPoint(x: drop.x + cos(angle) * distance, y: drop.y + sin(angle) * distance)
                if size > 0.3 { shapes.append(CGRect(x: c.x - size, y: c.y - size, width: 2 * size, height: 2 * size)) }
            }
        }
        return shapes
    }
}

/// A path's length, by walking it in short straight steps.
func pathLength(_ path: CGPath) -> CGFloat {
    var length: CGFloat = 0
    var current = CGPoint.zero, start = CGPoint.zero
    func walk(to end: CGPoint, _ c1: CGPoint, _ c2: CGPoint) {
        let p0 = current
        var last = p0
        for i in 1 ... 48 {
            let t = CGFloat(i) / 48, u: CGFloat = 1 - t
            let a: CGFloat = u * u * u, b: CGFloat = 3 * u * u * t, c: CGFloat = 3 * u * t * t, d: CGFloat = t * t * t
            let x: CGFloat = a * p0.x + b * c1.x + c * c2.x + d * end.x
            let y: CGFloat = a * p0.y + b * c1.y + c * c2.y + d * end.y
            length += hypot(x - last.x, y - last.y)
            last = CGPoint(x: x, y: y)
        }
        current = end
    }
    path.applyWithBlock { element in
        let e = element.pointee
        switch e.type {
        case .moveToPoint:
            current = e.points[0]
            start = current
        case .addLineToPoint:
            length += hypot(e.points[0].x - current.x, e.points[0].y - current.y)
            current = e.points[0]
        case .addQuadCurveToPoint:
            let c = e.points[0], end = e.points[1]
            let c1 = CGPoint(x: current.x + (c.x - current.x) * 2 / 3, y: current.y + (c.y - current.y) * 2 / 3)
            let c2 = CGPoint(x: end.x + (c.x - end.x) * 2 / 3, y: end.y + (c.y - end.y) * 2 / 3)
            walk(to: end, c1, c2)
        case .addCurveToPoint:
            walk(to: e.points[2], e.points[0], e.points[1])
        case .closeSubpath:
            length += hypot(start.x - current.x, start.y - current.y)
            current = start
        @unknown default:
            break
        }
    }
    return length
}
