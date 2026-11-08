import SwiftUI

/// Water coming in from the left as a download lands, with a wavy front.
public struct WaterFilm: Shape {
    private static let wave: CGFloat = 18

    /// How far it has come, from 0 to 1.
    public var fraction: Double

    public var animatableData: Double {
        get { fraction }
        set { fraction = newValue }
    }

    public init(fraction: Double) {
        self.fraction = fraction
    }

    public func path(in rect: CGRect) -> Path {
        let front = rect.minX + rect.width * min(max(fraction, 0), 1)
        // The wave flattens against the sides, so it never leaves the row.
        let reach = min(Self.wave, front - rect.minX, rect.maxX - front)
        var path = Path()
        guard front > rect.minX else { return path }
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: front, y: rect.minY))
        path.addCurve(
            to: CGPoint(x: front, y: rect.maxY),
            control1: CGPoint(x: front + reach, y: rect.minY + rect.height / 3),
            control2: CGPoint(x: front - reach, y: rect.minY + rect.height * 2 / 3)
        )
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}
