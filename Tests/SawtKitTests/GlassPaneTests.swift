import AppKit
import Testing
@testable import SawtKit

private let hasGlass = ConditionTrait.enabled("Needs the private layers") {
    await MainActor.run { GlassPane() != nil }
}

@Suite struct GlassVeilTests {
    private func linear(_ channel: Double) -> Double {
        channel <= 0.04045 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
    }

    private func contrast(_ first: Double, _ second: Double) -> Double {
        let (a, b) = (linear(first), linear(second))
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    /// Grey text over a pixel of one brightness, seen through the veil.
    private func textContrast(brightness: Double, isDark: Bool, text: Double, thickness: Double) -> Double {
        let veil = GlassVeil.opacity(brightness: brightness, isDark: isDark, thickness: thickness)
        // Measured behind a real window: a black veil lets more through than its
        // opacity says, and a white one less, so light mode is the safe sum.
        let glass = isDark ? pow(1 - veil, 0.81) * brightness : veil + (1 - veil) * brightness
        return contrast(text * (isDark ? 1 : 0) + (1 - text) * glass, glass)
    }

    @Test(arguments: [true, false], [GlassVeil.softText, GlassVeil.faintText])
    func textReadsOverAnyPixel(isDark: Bool, text: Double) {
        for thickness in [1, GlassVeil.poolThickness] {
            for step in 0...20 {
                let brightness = Double(step) / 20
                let contrast = textContrast(brightness: brightness, isDark: isDark, text: text, thickness: thickness)
                #expect(contrast >= 4.5, "at \(brightness), thickness \(thickness)")
            }
        }
    }

    /// Darker in dark mode and paler in light mode only as far as the pixel needs.
    @Test func aDifficultPixelGetsTheThickerVeil() {
        #expect(GlassVeil.opacity(brightness: 1, isDark: true) > GlassVeil.opacity(brightness: 0, isDark: true))
        #expect(GlassVeil.opacity(brightness: 0, isDark: false) > GlassVeil.opacity(brightness: 1, isDark: false))
    }

    /// What this exists for: flat grey is the one thing the window must not be.
    @Test func aWhitePageBehindADarkWindowTurnsDark() {
        let veil = GlassVeil.opacity(brightness: 1, isDark: true)
        #expect(pow(1 - veil, 0.81) < 0.2)
    }

    /// Red, green and blue over black, white and a blue sky.
    @Test(arguments: [true, false], [(0.0, 0.0, 0.0), (1.0, 1.0, 1.0), (0.3, 0.6, 1.0)])
    func theMatrixIsTheOpacity(isDark: Bool, pixel: (red: Double, green: Double, blue: Double)) {
        let matrix = GlassVeil.matrix(isDark: isDark, thickness: 0.9).map(Double.init)
        let brightness = 0.2126 * pixel.red + 0.7152 * pixel.green + 0.0722 * pixel.blue
        let alpha = matrix[15] * pixel.red + matrix[16] * pixel.green + matrix[17] * pixel.blue + matrix[18] + matrix[19]
        #expect(abs(alpha - GlassVeil.opacity(brightness: brightness, isDark: isDark, thickness: 0.9)) < 0.0001)
    }

    @Test(arguments: [(true, Float(0)), (false, Float(1))])
    func theVeilIsBlackInDarkModeAndWhiteInLight(isDark: Bool, ink: Float) {
        let matrix = GlassVeil.matrix(isDark: isDark)
        #expect(matrix[4] == ink && matrix[9] == ink && matrix[14] == ink)
        #expect(matrix[0..<4].allSatisfy { $0 == 0 } && matrix[5..<9].allSatisfy { $0 == 0 } && matrix[10..<14].allSatisfy { $0 == 0 })
    }
}

@MainActor
@Suite struct GlassPaneTests {
    private func pane(pool: CGRect = CGRect(x: 14, y: 100, width: 300, height: 120)) throws -> GlassPane {
        let pane = try #require(GlassPane())
        pane.frame = NSRect(x: 0, y: 0, width: 400, height: 500)
        pane.pool = pool
        pane.layout()
        return pane
    }

    @Test(hasGlass)
    func itSeesPastItsOwnWindowWithColourKept() throws {
        let backdrop = try pane().backdrop
        #expect(backdrop.value(forKey: "windowServerAware") as? Bool == true)
        #expect((backdrop.value(forKeyPath: "filters.gaussianBlur.inputRadius") as? Double ?? 0) > 0)
        #expect((backdrop.value(forKeyPath: "filters.colorSaturate.inputAmount") as? Double ?? 0) > 1)
    }

    @Test(hasGlass)
    func theSheetFillsTheView() throws {
        let pane = try pane()
        #expect(pane.backdrop.frame == pane.bounds)
        #expect(pane.veil.frame == pane.bounds)
    }

    /// `pool` runs down from the top, like the window's layout.
    @Test(hasGlass)
    func theWaterSitsWherePoolSays() throws {
        let pane = try pane()
        let expected = CGRect(x: 14, y: 280, width: 300, height: 120)
        #expect(pane.water.drops[0].frame == expected)
        #expect(pane.waterVeil.frame == expected)
        #expect(pane.water.drops[0].cornerRadius == GlassPane.poolCornerRadius)
    }

    @Test(hasGlass)
    func theSheetHasAHoleForTheWater() throws {
        let pane = try pane()
        let path = try #require((pane.backdrop.superlayer?.mask as? CAShapeLayer)?.path)
        #expect(!path.contains(CGPoint(x: 150, y: 340), using: .evenOdd))
        #expect(path.contains(CGPoint(x: 150, y: 100), using: .evenOdd))
    }

    @Test(hasGlass)
    func noPoolMeansNoWaterAndNoHole() throws {
        let pane = try pane(pool: .zero)
        #expect(pane.water.backdrop.isHidden)
        #expect(pane.waterVeil.isHidden)
        let path = try #require((pane.backdrop.superlayer?.mask as? CAShapeLayer)?.path)
        #expect(path.contains(CGPoint(x: 150, y: 340), using: .evenOdd))
    }

    @Test(hasGlass)
    func thePoolMovesWhenTheWindowDoes() throws {
        let pane = try pane()
        pane.frame.size.height = 800
        pane.layout()
        #expect(pane.water.drops[0].frame.minY == 580)
    }

    private func matrix(of veil: CALayer) throws -> [Float] {
        let value = try #require(veil.value(forKeyPath: "filters.colorMatrix.inputColorMatrix") as? NSValue)
        var matrix = [Float](repeating: 0, count: 20)
        value.getValue(&matrix, size: 20 * MemoryLayout<Float>.size)
        return matrix
    }

    @Test(hasGlass)
    func theVeilsSeeTheGlassBelowThem() throws {
        let pane = try pane()
        #expect(pane.veil.value(forKey: "windowServerAware") as? Bool == true)
        #expect(pane.waterVeil.value(forKey: "windowServerAware") as? Bool == true)
        #expect(pane.veil.superlayer === pane.backdrop.superlayer)
        let layers = try #require(pane.veil.superlayer?.sublayers)
        #expect(layers.firstIndex(of: pane.veil)! > layers.firstIndex(of: pane.backdrop)!)
    }

    @Test(hasGlass)
    func thePoolsVeilIsThinnerThanTheSheets() throws {
        let pane = try pane()
        pane.appearance = NSAppearance(named: .darkAqua)
        pane.viewDidChangeEffectiveAppearance()
        #expect(try matrix(of: pane.veil) == GlassVeil.matrix(isDark: true))
        #expect(try matrix(of: pane.waterVeil) == GlassVeil.matrix(isDark: true, thickness: GlassVeil.poolThickness))
    }

    @Test(hasGlass, arguments: [(NSAppearance.Name.darkAqua, true), (.aqua, false)])
    func theVeilFollowsTheAppearance(name: NSAppearance.Name, isDark: Bool) throws {
        let pane = try pane()
        pane.appearance = NSAppearance(named: name)
        pane.viewDidChangeEffectiveAppearance()
        #expect(try matrix(of: pane.veil) == GlassVeil.matrix(isDark: isDark))
    }

    @Test(hasGlass)
    func thePoolsVeilKeepsTheWatersCorners() throws {
        let pane = try pane()
        #expect(pane.waterVeil.masksToBounds)
        #expect(pane.waterVeil.cornerRadius == GlassPane.poolCornerRadius)
    }

    @Test func aSystemWithoutTheBlurGetsNoGlass() {
        #expect(GlassPane(blurType: "noSuchFilter") == nil)
    }
}
