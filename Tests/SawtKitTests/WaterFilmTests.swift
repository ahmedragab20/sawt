import SwiftUI
import Testing
@testable import SawtKit

@Suite struct WaterFilmTests {
    private let row = CGRect(x: 0, y: 0, width: 400, height: 60)

    @Test func noProgressDrawsNothing() {
        #expect(WaterFilm(fraction: 0).path(in: row).isEmpty)
    }

    @Test func aFinishedFilmCoversTheRow() {
        #expect(WaterFilm(fraction: 1).path(in: row).boundingRect == row)
    }

    @Test(arguments: [0.1, 0.25, 0.5, 0.75, 0.9])
    func itCoversItsShareOfTheRow(fraction: Double) {
        let bounds = WaterFilm(fraction: fraction).path(in: row).boundingRect
        #expect(bounds.minX == 0)
        #expect(abs(bounds.maxX - row.width * fraction) < 8)
    }

    /// The front stays inside the row at the ends of a download, where it would
    /// otherwise bulge out of the row's corners.
    @Test(arguments: [0.001, 0.005, 0.995, 0.999, -0.5, 1.5])
    func itNeverLeavesTheRow(fraction: Double) {
        #expect(row.contains(WaterFilm(fraction: fraction).path(in: row).boundingRect))
    }

    @Test func itHasAWavyFront() {
        let film = WaterFilm(fraction: 0.5).path(in: row)
        #expect(film.contains(CGPoint(x: 202, y: 20)))
        #expect(!film.contains(CGPoint(x: 202, y: 40)))
    }

    @Test func itAnimatesAlongItsFraction() {
        var film = WaterFilm(fraction: 0.2)
        film.animatableData = 0.7
        #expect(film.fraction == 0.7)
    }
}
