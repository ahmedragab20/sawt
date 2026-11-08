import AppKit
import Testing
@testable import SawtKit

private let hasGlass = ConditionTrait.enabled("Needs the water's private layers") {
    await MainActor.run { GlassSurface() != nil }
}

@MainActor
@Suite struct WaterSurfaceTests {
    private func panel(holding surface: NSView) -> NSPanel {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 460, height: 140),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        panel.contentView = surface
        return panel
    }

    private let longText = String(repeating: "connection lost, run again to resume ", count: 30)

    @Test func longTextCannotStretchTheFrostWindow() {
        let surface = FrostSurface()
        let panel = panel(holding: surface)
        surface.label.stringValue = longText
        panel.layoutIfNeeded()
        #expect(panel.frame.width == 460)
        // Auto Layout limits the alignment rect, which sits inside the label's frame.
        let limited = surface.label.alignmentRect(forFrame: surface.label.frame)
        #expect(limited.width <= 460 - 88)
        #expect(surface.bounds.contains(surface.label.frame))
    }

    @Test(hasGlass) func longTextCannotStretchTheGlassWindow() throws {
        let surface = try #require(GlassSurface())
        let panel = panel(holding: surface)
        surface.label.stringValue = longText
        panel.layoutIfNeeded()
        #expect(panel.frame.width == 460)
        #expect(surface.label.alignmentRect(forFrame: surface.label.frame).width <= 460 - 88)
    }

    @Test func frostMasksToTheWaterAroundItsCentre() throws {
        let surface = FrostSurface()
        _ = panel(holding: surface)
        surface.render([WaterModel.Blob(x: 30, y: 10, halfWidth: 25, halfHeight: 28)])
        let mask = try #require(surface.maskImage)
        #expect(mask.size == NSSize(width: 460, height: 140))
        #expect(try opacity(of: mask, x: 260, y: 80) == 1)
        #expect(try opacity(of: mask, x: 200, y: 70) == 0)
        #expect(try opacity(of: mask, x: 5, y: 5) == 0)
    }

    @Test func aPuddleStaysBetweenItsLimits() {
        let surface = FrostSurface()
        surface.label.stringValue = "Hi"
        #expect(surface.puddleHalfWidth(within: 1000) == 70)
        surface.label.stringValue = longText
        #expect(surface.puddleHalfWidth(within: 300) == 150)
    }

    @Test(hasGlass) func glassPlacesEachBlobAroundItsCentre() throws {
        let surface = try #require(GlassSurface())
        _ = panel(holding: surface)
        var blobs = [WaterModel.Blob](
            repeating: WaterModel.Blob(x: 0, y: 0, halfWidth: 0, halfHeight: 0),
            count: WaterModel.blobCount
        )
        blobs[WaterModel.mainIndex] = WaterModel.Blob(x: 10, y: -20, halfWidth: 25, halfHeight: 28)
        surface.render(blobs)

        let main = surface.drops[WaterModel.mainIndex]
        #expect(surface.backdrop.superlayer != nil)
        #expect(surface.backdrop.frame == surface.bounds)
        #expect(surface.backdrop.sublayers?.first?.frame == surface.bounds)
        #expect((surface.backdrop.value(forKey: "lumaSubrect") as? NSValue)?.rectValue == main.frame)
        #expect(main.frame == NSRect(x: 215, y: 22, width: 50, height: 56))
        #expect(main.cornerRadius == 25)
        #expect(!main.isHidden)
        #expect(surface.drops.filter { !$0.isHidden }.count == 1)
    }

    @Test(hasGlass) func aBeadsPartsHideInsteadOfShowingAsSpecks() throws {
        let surface = try #require(GlassSurface())
        _ = panel(holding: surface)
        var water = WaterModel()
        water.become(.bead)
        water.advance(by: 2.5, level: 0)
        surface.render(water.blobs)
        #expect(surface.drops.filter { !$0.isHidden }.count == 1)
    }

    private func blur(of surface: GlassSurface) -> Double? {
        surface.backdrop.value(forKeyPath: "filters.glassBackground.inputBlurRadius") as? Double
    }

    @Test(hasGlass) func waterStaysClearUntilItHoldsText() throws {
        let surface = try #require(GlassSurface())
        #expect(blur(of: surface) == 0.5)
        surface.holdsText = true
        #expect(blur(of: surface) == 3)
        surface.holdsText = false
        #expect(blur(of: surface) == 0.5)
    }

    /// Without this it would bend only its own window, which shows nothing.
    @Test(hasGlass) func waterReachesPastItsOwnWindow() throws {
        let surface = try #require(GlassSurface())
        #expect(surface.backdrop.value(forKey: "windowServerAware") as? Bool == true)
    }

    /// The filter finds the shape that cuts it out by name.
    @Test(hasGlass) func waterTakesTheShapeOfItsDrops() throws {
        let surface = try #require(GlassSurface())
        let name = surface.backdrop.value(forKeyPath: "filters.glassBackground.inputSourceSublayerName") as? String
        let shape = try #require(surface.backdrop.sublayers?.first { $0.name == name && name != nil })
        #expect(surface.drops.allSatisfy { $0.superlayer === shape })
        #expect(shape.value(forKey: "effect") != nil)
        #expect((shape.value(forKey: "smoothness") as? Double ?? 0) > 0)
    }

    /// The window server calls this by a private name, and nothing else would
    /// show that it stopped arriving except text in the wrong colour.
    @Test(hasGlass) func theBrightnessOfTheScreenReachesTheText() async throws {
        let surface = try #require(GlassSurface())
        #expect(surface.backdrop.value(forKey: "tracksLuma") as? Bool == true)
        #expect(surface.backdrop.value(forKey: "lumaUpdateRate") as? Double == 0.25)
        let delegate = try #require(surface.backdrop.delegate as? NSObject)
        let selector = NSSelectorFromString("backdropLayer:didChangeLuma:")
        try #require(delegate.responds(to: selector))

        typealias Report = @convention(c) (NSObject, Selector, CALayer, Double) -> Void
        unsafeBitCast(delegate.method(for: selector), to: Report.self)(delegate, selector, surface.backdrop, 0.9)
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
        #expect(surface.textIsDark)
    }

    /// Without this, losing the glass here would only skip the tests that need it.
    @Test func theSystemThisWasCheckedOnHasTheGlass() {
        if #available(macOS 27, *) {
            #expect(GlassSurface() != nil)
        }
    }

    /// Setting a key it lacks raises, which Swift can't catch.
    @Test func aSystemWhoseEdgeLacksTheSettingsGetsNoGlass() {
        #expect(GlassSurface(edgeType: "CASDFEffect") == nil)
    }

    /// One filter that doesn't exist, and one without the water's settings.
    @Test(arguments: ["noSuchFilter", "gaussianBlur"])
    func aSystemWithoutTheFilterGetsNoGlass(filterType: String) {
        #expect(GlassSurface(filterType: filterType) == nil)
    }

    /// Each row is a brightness and the text it leaves, starting from light text.
    @Test(hasGlass, arguments: [
        ([0.9], true),
        ([0.1], false),
        ([0.46], false),
        ([0.6], true),
        ([0.9, 0.46], true),
        ([0.9, 0.3], false),
        ([0.9, 0.1], false),
        ([0.9, 0.1, 0.46], false),
    ])
    func textTakesTheColourThatReadsOverTheScreen(brightness: [Double], isDark: Bool) throws {
        let surface = try #require(GlassSurface())
        brightness.forEach(surface.screenBehind)
        #expect(surface.textIsDark == isDark)
        #expect(surface.label.textColor == (isDark ? .black : .white))
        let haze = try #require(surface.label.shadow?.shadowColor)
        #expect(haze == (isDark ? NSColor.white : .black).withAlphaComponent(0.9))
    }

    @Test(hasGlass) func aMessageIsCentredInsideTheMainDrop() throws {
        let surface = try #require(GlassSurface())
        let panel = panel(holding: surface)
        var blobs = [WaterModel.Blob](
            repeating: WaterModel.Blob(x: 0, y: 0, halfWidth: 0, halfHeight: 0),
            count: WaterModel.blobCount
        )
        blobs[WaterModel.mainIndex] = WaterModel.Blob(x: 0, y: 0, halfWidth: 80, halfHeight: 23)
        surface.label.stringValue = "No speech heard"
        surface.render(blobs)
        panel.layoutIfNeeded()

        let main = surface.drops[WaterModel.mainIndex].frame
        let frame = surface.label.convert(surface.label.bounds, to: surface)
        #expect(abs(frame.midX - main.midX) < 1.5)
        #expect(abs(frame.midY - main.midY) < 1.5)
    }
}
