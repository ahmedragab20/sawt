import SawtKit
import SwiftUI

/// The fine lines catch the light at the edge of a pool. During a comparison
/// they open with the microphone level. A still pool never needs a timer.
struct VoiceWave: View {
    var level: Double = 0.66
    @Environment(\.colorScheme) private var appearance

    var body: some View {
        Canvas { context, size in
            let height = size.height
            let width = size.width
            let dark = appearance == .dark
            let peak = height * (0.17 + 0.28 * level)
            let stroke = GraphicsContext.Shading.linearGradient(
                Gradient(colors: [ink.opacity(0), ink.opacity(0.52), ink, ink.opacity(0.36), ink.opacity(0.7)]),
                startPoint: .init(x: width * 0.04, y: 0), endPoint: .init(x: width, y: height)
            )
            // Phase and amplitude vary across strands. Both curves are
            // continuous at their crossings, including when the level changes.
            for strand in 0...23 {
                let t = Double(strand) / 23
                var curve = Path()
                for sample in 0...96 {
                    let x = Double(sample) / 96
                    let wave = sin(8.6 * x + t * 2.8 - 0.45) * (0.26 + 0.74 * t)
                    let ripple = cos(10.5 * x - t * 1.65) * 0.26
                    let y = height * 0.5 + (wave + ripple) * peak * (0.28 + 0.68 * x)
                    let point = CGPoint(x: x * width, y: y)
                    if sample == 0 { curve.move(to: point) } else { curve.addLine(to: point) }
                }
                context.opacity = (dark ? 0.44 : 0.32) * (1 - 0.4 * sin(.pi * t))
                context.stroke(curve, with: stroke, lineWidth: 0.78)
            }
        }
        .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.36)],
                             startPoint: .leading, endPoint: .trailing))
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}

/// A single pool under the active model or recording, on top of GlassPane.
struct PoolLight: View {
    var level: Double = 0.66
    @Environment(\.colorScheme) private var appearance

    var body: some View {
        let edge = RoundedRectangle(cornerRadius: GlassPane.poolCornerRadius, style: .continuous)
        let dark = appearance == .dark
        GeometryReader { proxy in
            ZStack(alignment: .topTrailing) {
                LinearGradient(
                    colors: [.white.opacity(dark ? 0.045 : 0.4), .clear, .black.opacity(dark ? 0.08 : 0.06)],
                    startPoint: .topLeading, endPoint: .bottomTrailing
                )
                RadialGradient(colors: [.white.opacity(dark ? 0.15 : 0.6), .clear], center: .topTrailing,
                               startRadius: 0, endRadius: proxy.size.width * 0.55)
                VoiceWave(level: level)
                    .frame(width: proxy.size.width * 0.45, height: proxy.size.height * 0.73)
            }
            .clipShape(edge)
        }
        .allowsHitTesting(false)
    }
}
