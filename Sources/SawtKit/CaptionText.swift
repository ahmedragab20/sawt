import AppKit
import CoreText

/// Shape the whole line when speech changes, keeping connected scripts and
/// mixed writing directions intact. Only the position and opacity animate.
@MainActor
final class CaptionText: NSView {
    private struct Pose {
        var x: CGFloat = 0
        var y: CGFloat = 0
        var opacity: CGFloat = 0
    }

    private struct Word {
        static let fadeOut: CGFloat = 0.4
        let text: String
        var runs: [CTRun] = []
        var origin: CGFloat = 0
        var width: CGFloat = 0
        var start = Pose()
        var end = Pose()
        var delay: CGFloat = 0

        func pose(at t: CGFloat) -> Pose {
            if t == 0 { return start }
            if t == 1 { return end }
            // Make space early, then coast to a stop while the ink settles.
            let u = 1 - t
            let distance = u * u * u * (1 + 3 * t)
            let fade = end.opacity == 0 ? min(1, t / Self.fadeOut) : max(0, (t - delay) / (1 - delay))
            let opacity = start.opacity + (end.opacity - start.opacity) * ease(fade)
            return Pose(x: end.x + (start.x - end.x) * distance, y: start.y * distance, opacity: opacity)
        }
    }

    private static let font = NSFont.systemFont(ofSize: 13, weight: .regular)
    private static let wordIndex = NSAttributedString.Key("SawtCaptionWord")
    private static let ink = NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String)
    private static let pearl = NSColor(srgbRed: 0.82, green: 0.82, blue: 0.82, alpha: 1).cgColor
    private static let charcoal = NSColor(srgbRed: 0.15, green: 0.15, blue: 0.15, alpha: 1).cgColor
    // Leave both moving ends of the original pool free.
    private static let readingWidth: CGFloat = 156
    private static let halfSpan = readingWidth / 2 + 8
    private var phrase = ""
    private var words: [Word] = []
    private var departing: [(word: Word, age: CGFloat)] = []
    private var darkInk = false
    private var reveal = 1.0
    private var collapse = 0.0
    private var room: CGFloat = 0
    private(set) var rightToLeft = false

    static func suffix(of words: String, fitting width: CGFloat) -> String {
        var visible = words.split(separator: " ").suffix(5).joined(separator: " ")[...]
        while let space = visible.firstIndex(of: " ") {
            if measure(String(visible)) <= width { return String(visible) }
            visible = visible[visible.index(after: space)...]
        }
        // A single long token or a script without word spaces.
        visible = visible.suffix(80)
        while visible.count > 1, measure(String(visible)) > width { visible.removeFirst() }
        return String(visible)
    }

    private static func measure(_ text: String) -> CGFloat {
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font]))
        return CTLineGetTypographicBounds(line, nil, nil, nil)
    }

    private func layout(_ text: String) -> [Word] {
        let attributed = NSMutableAttributedString(string: text, attributes: [.font: Self.font, Self.ink: true])
        var result = text.split(separator: " ").enumerated().map { index, token in
            attributed.addAttribute(Self.wordIndex, value: index, range: NSRange(token.startIndex..<token.endIndex, in: text))
            return Word(text: String(token))
        }
        let line = CTLineCreateWithAttributedString(attributed)
        rightToLeft = CTLineGetOffsetForStringIndex(line, 0, nil) > CTLineGetOffsetForStringIndex(line, text.utf16.count, nil)
        let center = CTLineGetTypographicBounds(line, nil, nil, nil) / 2
        // Runs arrive in visual order. A single word may have multiple runs
        // (for instance, numerals or a fallback font). Move them as one.
        var x: CGFloat = 0
        for run in CTLineGetGlyphRuns(line) as! [CTRun] {
            let width = CTRunGetTypographicBounds(run, CFRange(), nil, nil, nil)
            if let i = (CTRunGetAttributes(run) as NSDictionary)[Self.wordIndex] as? Int {
                if result[i].runs.isEmpty {
                    result[i].origin = x
                    result[i].end.x = x - center
                    result[i].end.opacity = i == result.count - 1 ? 1 : (i == 0 && result.count >= 4 ? 0.74 : 0.9)
                }
                result[i].runs.append(run)
                result[i].width += width
            }
            x += width
        }
        return result
    }

    func clear() {
        phrase = ""
        words.removeAll()
        departing.removeAll()
        collapse = 0
        room = 0
        isHidden = true
    }

    func set(_ speech: String, calm: Bool) {
        let next = Self.suffix(of: speech, fitting: Self.readingWidth)
        guard !next.isEmpty, next != phrase else { return }
        var incoming = layout(next)
        if calm {
            departing.removeAll()
        } else {
            // A correction or the next word can arrive mid-slide. Carry each
            // surviving word forward from exactly where it is on screen.
            var starts = words.map { Optional($0.pose(at: reveal)) }
            let firstDeparture = departing.count
            for change in incoming.map(\.text).difference(from: words.map(\.text)) {
                switch change {
                case .remove(let i, _, _):
                    starts.remove(at: i)
                    var old = words[i]
                    old.start = old.pose(at: reveal)
                    guard old.start.opacity > 0 else { continue }
                    old.end = Pose(x: old.start.x)
                    departing.append((old, 0))
                case .insert(let i, _, _):
                    starts.insert(nil, at: i)
                }
            }
            // Keep the spacing of the shared phrase as it slides. The new
            // word settles onto its baseline with a small inward drift.
            var shift: CGFloat = 0
            for i in incoming.indices {
                if let start = starts[i] {
                    incoming[i].start = start
                    shift = start.x - incoming[i].end.x
                } else {
                    let drift: CGFloat = rightToLeft ? -2 : 2
                    let x = incoming[i].end.x + shift + drift
                    incoming[i].start = Pose(x: x, y: -1.5)
                    // Let an old spelling recede and give a long word time
                    // to slide inside the pool before it starts brightening.
                    let overflow = max(-x, x + incoming[i].width) - Self.halfSpan
                    let wait = min(0.5, 0.6 * overflow / max(1, abs(shift)))
                    incoming[i].delay = max(departing.isEmpty ? 0 : 0.18, wait)
                }
            }
            for i in firstDeparture..<departing.count { departing[i].word.end.x -= shift }
        }
        reveal = calm ? 1 : 0
        words = incoming
        phrase = next
        isHidden = false
        needsDisplay = true
    }

    func advance(by elapsed: TimeInterval, matching label: NSTextField, water: WaterModel) {
        guard !isHidden, !hasCollapsed else { return }
        let dark = (label.textColor?.usingColorSpace(.genericGray)?.whiteComponent ?? 1) < 0.5
        if dark != darkInk {
            darkInk = dark
            needsDisplay = true
        }
        if room < Self.halfSpan || water.shape != .pool {
            let blobs = water.blobs
            let span = min(-blobs[0].x, blobs[blobs.count - 1].x)
            room = min(Self.halfSpan, max(0, span - 4))
            needsDisplay = true
        }
        if water.shape == .bead || water.shape == .running {
            collapse = water.calm ? 1 : min(1, collapse + elapsed / 0.095)
            needsDisplay = true
        } else if reveal < 1 {
            let step = elapsed / 0.2
            reveal = min(1, reveal + step)
            // A second update can land before the previous spelling fades.
            for i in departing.indices { departing[i].age += step }
            departing.removeAll { $0.age >= Word.fadeOut }
            needsDisplay = true
        }
    }

    var hasCollapsed: Bool { collapse >= 1 }

    nonisolated private static func ease(_ t: CGFloat) -> CGFloat { t * t * (3 - 2 * t) }

    override func draw(_ dirtyRect: NSRect) {
        guard !isHidden, !words.isEmpty, !hasCollapsed, room > 0,
              let ctx = NSGraphicsContext.current?.cgContext else { return }
        let center = bounds.midX
        let baseline = (bounds.midY - Self.font.capHeight / 2).rounded()
        let opacity = 1 - Self.ease(collapse)
        ctx.saveGState()
        ctx.textMatrix = .identity
        ctx.setShouldSubpixelPositionFonts(true)
        ctx.setFillColor(darkInk ? Self.charcoal : Self.pearl)
        ctx.setShadow(offset: .zero, blur: 2.5, color: CGColor(gray: darkInk ? 1 : 0, alpha: 0.66))
        func drawWord(_ word: Word, at age: CGFloat) {
            let pose = word.pose(at: age)
            // Fade a whole word while it still fits, before a clipped
            // fragment could appear at either moving edge of the pool.
            let inset: CGFloat = word.end.opacity == 0 ? 5 : 0
            let margin = room - inset - max(-pose.x, pose.x + word.width)
            guard margin > 0, pose.opacity > 0 else { return }
            ctx.setAlpha(opacity * pose.opacity * Self.ease(min(1, margin / (8 - inset))))
            for run in word.runs {
                ctx.textPosition = CGPoint(x: center + pose.x - word.origin, y: baseline + pose.y)
                CTRunDraw(run, ctx, CFRange())
            }
        }
        for word in words { drawWord(word, at: reveal) }
        for (word, age) in departing { drawWord(word, at: age) }
        ctx.restoreGState()
    }
}
