import AppKit

/// The whole film: picks the scene for a moment and finishes the frame.
final class Film {
    let scale: CGFloat
    private let opening: Opening
    private var scenes: [(end: Double, draw: @MainActor (Double, Frame) -> Void)] = []
    private let vignette: [Float]

    @MainActor init(scale: CGFloat) {
        self.scale = scale
        let backdrop = Backdrop.dusk(scale: scale, softness: 1)
        opening = Opening(scale: scale, backdrop: backdrop)
        scenes.append((Timeline.desktopIn, opening.draw))
        for scene in Scenes.make(scale: scale, backdrop: backdrop) { scenes.append(scene) }

        let w = Int(Stage.width * scale), h = Int(Stage.height * scale)
        var vignette = [Float](repeating: 1, count: w * h)
        for row in 0 ..< h {
            let dy = (Float(row) / Float(h) - 0.5) * 2
            for col in 0 ..< w {
                let dx = (Float(col) / Float(w) - 0.5) * 2
                let d = (dx * dx * 0.8 + dy * dy) / 1.8
                vignette[row * w + col] = 1 - 0.32 * pow(d, 1.4)
            }
        }
        self.vignette = vignette
    }

    @MainActor func render(_ t: Double, index: Int, into frame: Frame) {
        let scene = scenes.first { t < $0.end } ?? scenes[scenes.count - 1]
        scene.draw(t, frame)
        let fadeIn = Ease.outCubic(Ease.span(t, 0, 0.9))
        let fadeOut = 1 - Ease.inOutSine(Ease.span(t, Timeline.fadeOut, Timeline.fadeOutLength))
        finish(frame, light: Float(fadeIn * fadeOut), seed: UInt64(index))
    }

    /// Vignette, the fade from and to black, and fine grain that also keeps
    /// the gradients from banding once encoded.
    private func finish(_ frame: Frame, light: Float, seed: UInt64) {
        let w = frame.width, data = frame.bytes
        vignette.withUnsafeBufferPointer { vignette in
            DispatchQueue.concurrentPerform(iterations: frame.height) { row in
                var state = (seed &* 0x2545_F491_4F6C_DD1D) ^ (UInt64(row) &* 0x9E37_79B9_7F4A_7C15) | 1
                for col in 0 ..< w {
                    state ^= state << 13
                    state ^= state >> 7
                    state ^= state << 17
                    let grain = Float(Int(state & 0xFF) - 128) / 128 * 2.4
                    let k = vignette[row * w + col] * light
                    let o = (row * w + col) * 4
                    for c in 0 ..< 3 {
                        let v = Float(data[o + c]) * k + grain * light
                        data[o + c] = UInt8(min(max(v.rounded(), 0), 255))
                    }
                    data[o + 3] = 255
                }
            }
        }
    }
}
