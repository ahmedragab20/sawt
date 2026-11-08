import AppKit

/// A repeatable random sequence, so every render is the same film.
struct Seeded {
    private var state: UInt64

    init(_ seed: UInt64) {
        state = (seed &+ 0x632B_E59B_D9B4_E019) &* 0x9E37_79B9_7F4A_7C15 | 1
        for _ in 0 ..< 12 { _ = next() }
    }

    mutating func next() -> Double {
        state ^= state << 13
        state ^= state >> 7
        state ^= state << 17
        return Double(state >> 11) / Double(1 << 53)
    }

    mutating func next(_ low: Double, _ high: Double) -> Double { low + (high - low) * next() }
}

enum Backdrop {
    /// A window at dusk: the icon's dusk gradient, with city lights far out of focus.
    static func dusk(scale: CGFloat, softness: CGFloat) -> CGImage {
        let frame = Frame(scale: scale)
        let ctx = frame.ctx
        ctx.drawLinearGradient(
            gradient([(0, color(0x081F33)), (0.5, color(0x0F4257)), (1, color(0x23707A))]),
            start: .zero, end: CGPoint(x: 0, y: Stage.height), options: []
        )
        // A glow low on the horizon.
        ctx.drawRadialGradient(
            gradient([(0, color(0x6FB3B3, 0.35)), (1, color(0x6FB3B3, 0))]),
            startCenter: CGPoint(x: 1180, y: 1180), startRadius: 0,
            endCenter: CGPoint(x: 1180, y: 1180), endRadius: 900, options: []
        )

        var random = Seeded(7)
        let warm = [0xF6CF96, 0xF2B979, 0xFBE3BE] as [UInt32]
        let cool = [0xA9CDD0, 0xD6ECEE, 0x7FC1C4] as [UInt32]
        // Far lights: big, faint, very soft.
        frame.layer(Stage.bounds, blur: 38 * softness) { layer in
            for _ in 0 ..< 18 {
                let hue = random.next() < 0.5 ? warm : cool
                let tint = hue[Int(random.next(0, 2.99))]
                let r = random.next(60, 170)
                layer.setFillColor(color(tint, random.next(0.08, 0.2)))
                layer.fillEllipse(in: CGRect(x: random.next(-100, 2000) - r, y: random.next(250, 1150) - r, width: 2 * r, height: 2 * r))
            }
        }
        // Near lights: discs with soft edges, mostly low in the frame.
        frame.layer(Stage.bounds, blur: 4 * softness) { layer in
            for _ in 0 ..< 46 {
                let hue = random.next() < 0.62 ? warm : cool
                let tint = hue[Int(random.next(0, 2.99))]
                let r = random.next(9, 46)
                let y = 1080 - pow(random.next(), 1.6) * 760
                layer.setFillColor(color(tint, random.next(0.1, 0.42)))
                layer.fillEllipse(in: CGRect(x: random.next(-40, 1960) - r, y: y - r, width: 2 * r, height: 2 * r))
            }
        }
        return ctx.makeImage()!
    }
}

/// Smooth noise in 0...1 over the stage, sampled anywhere.
struct NoiseField {
    private let values: [Float]
    private let columns: Int
    private let rows: Int
    private let cell: CGFloat

    /// `cell` is the size of a random cell, in points, before smoothing.
    init(seed: UInt64, cell: CGFloat) {
        var random = Seeded(seed)
        columns = Int(Stage.width / cell) + 3
        rows = Int(Stage.height / cell) + 3
        self.cell = cell
        var values = (0 ..< columns * rows).map { _ in Float(random.next()) }
        Blur.plane(&values, width: columns, height: rows, sigma: 1.1)
        let low = values.min()!, high = values.max()!
        self.values = values.map { ($0 - low) / (high - low) }
    }

    func callAsFunction(_ x: CGFloat, _ y: CGFloat) -> Float {
        let fx = Float(x / cell) + 1, fy = Float(y / cell) + 1
        let ix = min(max(Int(fx), 0), columns - 2), iy = min(max(Int(fy), 0), rows - 2)
        let tx = Float(min(max(fx - Float(ix), 0), 1)), ty = Float(min(max(fy - Float(iy), 0), 1))
        let sx = tx * tx * (3 - 2 * tx), sy = ty * ty * (3 - 2 * ty)
        let i = iy * columns + ix
        let top = values[i] * (1 - sx) + values[i + 1] * sx
        let bottom = values[i + columns] * (1 - sx) + values[i + columns + 1] * sx
        return top * (1 - sy) + bottom * sy
    }
}
