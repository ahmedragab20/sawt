import AppKit

/// Reuse the app's water and text rendering. The script supplies the words
/// and their timing for each take.
@MainActor
final class Demo {
    static let hud = CGPoint(x: 960, y: 958)
    static let hudScale: CGFloat = 1.5
    /// How long the bead takes to run down and fade once the text lands.
    static let runOff = 0.45

    private struct Syllable {
        var onset: Double
        var length: Double
        var peak: Double
    }

    private let backdrop: CGImage
    private let desktop: Desktop
    private let captions: [TextLine]
    private let texts: [TextLine]
    private let voices: [[Syllable]]
    private let words = CaptionText(frame: CGRect(x: 0, y: 0, width: 460, height: 140))
    private let label = NSTextField(labelWithString: "")
    private var water = WaterModel()
    private var follower = LevelFollower()
    private var last: Double?

    init(scale: CGFloat, backdrop: CGImage) {
        self.backdrop = backdrop
        desktop = Desktop(scale: scale)
        label.textColor = .white
        captions = Timeline.captions.map { TextLine($0.text, size: 46, weight: .semibold, color: color(0xFFFFFF), tracking: -0.6) }
        texts = Timeline.takes.map { TextLine($0.text, size: $0.rightToLeft ? 44 : 40, color: color(0x2A3338)) }
        voices = Timeline.takes.enumerated().map { index, take in
            var random = Seeded(UInt64(90 + index))
            var syllables: [Syllable] = []
            var at = take.listen + 0.18
            while at < take.keyUp - 0.25 {
                for _ in 0 ..< Int(random.next(1, 3.99)) where at < take.keyUp - 0.25 {
                    let length = random.next(0.13, 0.24)
                    syllables.append(Syllable(onset: at, length: length * 1.35, peak: random.next(0.55, 1)))
                    at += length
                }
                at += random.next(0.06, 0.2)
            }
            return syllables
        }
    }

    /// How loud the speaker is at `t`, from 0 to 1.
    private func voice(_ take: Int, at t: Double) -> Double {
        voices[take].reduce(0) { level, s in
            guard t >= s.onset, t < s.onset + s.length else { return level }
            return max(level, s.peak * sin(.pi * (t - s.onset) / s.length))
        }
    }

    func draw(_ t: Double, into frame: Frame) {
        let ctx = frame.ctx
        let arrive = Ease.outCubic(Ease.span(t, Timeline.desktopIn, Timeline.desktopInLength))
        let leave = Ease.inOutSine(Ease.span(t, Timeline.desktopOut, Timeline.desktopOutLength))

        let zoom = 1.05 - 0.05 * CGFloat(arrive) + 0.03 * CGFloat(leave)
        drawImage(
            backdrop,
            in: CGRect(x: Stage.center.x - Stage.width * zoom / 2, y: Stage.center.y - Stage.height * zoom / 2, width: Stage.width * zoom, height: Stage.height * zoom),
            ctx: ctx
        )

        // Which take is on, and what the water is doing.
        let index = Timeline.takes.lastIndex { t >= $0.keyDown - 0.4 }
        var shape = WaterModel.Shape.dry
        var level = 0.0
        var menu = SadMark.Water.empty
        var opacity = 1.0
        var pressed = 0.0, glow = 0.0
        if let index {
            let take = Timeline.takes[index]
            if t >= take.listen, t < take.keyUp {
                shape = .pool
                level = voice(index, at: t)
                menu = .full
            } else if t >= take.keyUp, t < take.paste {
                shape = .bead
                menu = .half
            } else if t >= take.paste, t < take.paste + Self.runOff {
                shape = .running
                opacity = 1 - (t - take.paste) / Self.runOff
            }
            pressed = Ease.smooth(Ease.span(t, take.keyDown, 0.07)) * (1 - Ease.smooth(Ease.span(t, take.keyUp, 0.09)))
            glow = Ease.smooth(Ease.span(t, take.listen, 0.25)) * (1 - Ease.smooth(Ease.span(t, take.keyUp, 0.3)))
        }
        let step = last.map { min(max(t - $0, 0), 0.1) } ?? 0
        last = t
        if shape == .pool, water.shape != .pool { words.clear() }
        water.become(shape)
        if shape == .pool, let index {
            let take = Timeline.takes[index]
            let tokens = take.text.split(separator: " ")
            let progress = Ease.span(t, take.listen, take.keyUp - take.listen - 0.35)
            let count = Int(progress * Double(tokens.count))
            let phrase = tokens.prefix(count).joined(separator: " ")
            words.set(phrase, calm: false)
        }
        water.advance(by: step, level: follower.follow(level, over: step))
        words.advance(by: step, matching: label, water: water)

        desktop.drawMenuBar(in: ctx, water: menu)
        desktop.drawWindow(in: ctx)
        drawDocument(t, in: frame)
        desktop.drawKey(in: ctx, pressed: pressed, glow: glow)
        drawCaptions(t, in: frame)

        if shape != .dry {
            let blobs = water.blobs
            let k = Self.hudScale
            let rect = CGRect(x: Self.hud.x - words.bounds.midX * k, y: Self.hud.y - words.bounds.midY * k,
                              width: words.bounds.width * k, height: words.bounds.height * k)
            let transform = CGAffineTransform(translationX: rect.minX, y: rect.maxY).scaledBy(x: k, y: -k)
            frame.water(bounds: rect, dome: 16 * k, bend: 1.15, opacity: opacity) { mask in
                mask.concatenate(transform)
                for b in blobs where min(b.halfWidth, b.halfHeight) >= 3.5 {
                    let drop = CGRect(x: words.bounds.midX + b.x - b.halfWidth,
                                      y: words.bounds.midY + b.y - b.halfHeight,
                                      width: 2 * b.halfWidth, height: 2 * b.halfHeight)
                    let radius = min(b.halfWidth, b.halfHeight)
                    mask.addPath(CGPath(roundedRect: drop, cornerWidth: radius, cornerHeight: radius, transform: nil))
                    mask.fillPath()
                }
            }
            ctx.saveGState()
            ctx.concatenate(transform)
            ctx.setAlpha(opacity)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
            words.draw(words.bounds)
            NSGraphicsContext.restoreGraphicsState()
            ctx.restoreGState()
        }

        let dark = max(1 - arrive, leave)
        if dark > 0 {
            ctx.setFillColor(color(Palette.night, CGFloat(dark)))
            ctx.fill(Stage.bounds)
        }
    }

    private func drawDocument(_ t: Double, in frame: Frame) {
        let english = texts[0], arabic = texts[1]
        let first = Timeline.takes[0], second = Timeline.takes[1]
        frame.text(english, x: Desktop.textLeft, baseline: Desktop.firstBaseline, shown: Ease.span(t, first.paste, 0.4), rise: 10, blur: 10)
        frame.text(arabic, x: Desktop.textRight - arabic.width, baseline: Desktop.secondBaseline, shown: Ease.span(t, second.paste, 0.4), rise: 10, blur: 10)

        // The insertion point: it moves with each paste, and blinks while it waits.
        var caret: CGPoint
        var lastMove: Double
        if t < first.paste {
            caret = CGPoint(x: Desktop.textLeft, y: Desktop.firstBaseline)
            lastMove = Timeline.desktopIn
        } else if t < second.keyDown - 0.5 {
            caret = CGPoint(x: Desktop.textLeft + english.width + 3, y: Desktop.firstBaseline)
            lastMove = first.paste
        } else if t < second.paste {
            caret = CGPoint(x: Desktop.textRight, y: Desktop.secondBaseline)
            lastMove = second.keyDown - 0.5
        } else {
            caret = CGPoint(x: Desktop.textRight - arabic.width - 4, y: Desktop.secondBaseline)
            lastMove = second.paste
        }
        let on = (t - lastMove).truncatingRemainder(dividingBy: 1.06) < 0.58
        if on {
            frame.ctx.setFillColor(color(Palette.ink))
            frame.ctx.fill(CGRect(x: caret.x, y: caret.y - 38, width: 3, height: 48))
        }
    }

    private func drawCaptions(_ t: Double, in frame: Frame) {
        for (index, caption) in Timeline.captions.enumerated() {
            let end = index + 1 < Timeline.captions.count ? Timeline.captions[index + 1].time - 0.4 : Timeline.desktopOut - 0.2
            frame.text(
                captions[index], centeredAt: Stage.width / 2, baseline: 116,
                shown: Ease.span(t, caption.time, 0.7), gone: Ease.span(t, end, 0.35), rise: 18, blur: 14
            )
        }
    }
}
