import AppKit
import CoreGraphics
import Testing
@testable import SawtKit

@Suite struct SadMarkTests {
    /// Renders the mark into an alpha-only bitmap, 4 px per canvas unit, with a
    /// 20-unit margin on every side. Row 0 is the top. Returns (alpha, width, margin px).
    private func renderInk(
        water: SadMark.Water,
        strokeWidth: CGFloat = 13
    ) -> (alpha: [UInt8], side: Int, margin: Int) {
        let scale = 4
        let marginUnits = 20
        let side = (120 + 2 * marginUnits) * scale
        var alpha = [UInt8](repeating: 0, count: side * side)
        alpha.withUnsafeMutableBytes { buffer in
            let ctx = CGContext(
                data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8,
                bytesPerRow: side, space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue
            )!
            ctx.translateBy(x: 0, y: CGFloat(side))
            ctx.scaleBy(x: 1, y: -1)
            ctx.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
            ctx.translateBy(x: CGFloat(marginUnits), y: CGFloat(marginUnits))
            SadMark.draw(in: ctx, water: water, strokeWidth: strokeWidth, ink: CGColor(gray: 0, alpha: 1))
        }
        return (alpha, side, marginUnits * scale)
    }

    private func inkCount(_ water: SadMark.Water) -> Int {
        renderInk(water: water).alpha.filter { $0 > 128 }.count
    }

    @MainActor @Test func menuBarImageIsEighteenPointTemplate() {
        for water in SadMark.Water.allCases {
            let image = SadMarkMenuBar.image(water)
            #expect(image.size == NSSize(width: 18, height: 18))
            #expect(image.isTemplate)
            #expect(image.accessibilityDescription == "sawt")
        }
    }

    @MainActor @Test func menuBarImagesAreBuiltOnce() {
        #expect(SadMarkMenuBar.image(.half) === SadMarkMenuBar.image(.half))
    }

    @MainActor @Test func menuBarImageActuallyDraws() throws {
        func opaquePixels(_ water: SadMark.Water) throws -> Int {
            let tiff = try #require(SadMarkMenuBar.image(water).tiffRepresentation)
            let rep = try #require(NSBitmapImageRep(data: tiff))
            var count = 0
            for y in 0 ..< rep.pixelsHigh {
                for x in 0 ..< rep.pixelsWide where (rep.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.5 {
                    count += 1
                }
            }
            return count
        }
        let empty = try opaquePixels(.empty)
        let half = try opaquePixels(.half)
        let full = try opaquePixels(.full)
        #expect(empty > 0)
        #expect(half > empty)
        #expect(full > half)
    }

    @Test func inkGrowsAsWaterRises() {
        let empty = inkCount(.empty)
        let half = inkCount(.half)
        let full = inkCount(.full)
        #expect(empty > 0)
        #expect(half > empty)
        #expect(full > half)
    }

    @Test func nothingIsDrawnAboveTheLoop() {
        // A dot above the mark would turn ص into ض. The loop's top edge is at
        // y 30 minus half the stroke, so canvas y < 20 must stay empty.
        for water in SadMark.Water.allCases {
            let (alpha, side, margin) = renderInk(water: water, strokeWidth: 14)
            let cutoffRow = margin + 20 * 4
            let above = alpha[0 ..< cutoffRow * side].filter { $0 > 0 }.count
            #expect(above == 0)
        }
    }

    @Test func strokedGlyphStaysInsideTheCanvas() {
        for width in [CGFloat(13), 14] {
            let (alpha, side, margin) = renderInk(water: .full, strokeWidth: width)
            var outside = 0
            var inside = 0
            for row in 0 ..< side {
                for col in 0 ..< side where alpha[row * side + col] > 0 {
                    let within = (margin ..< side - margin).contains(row) && (margin ..< side - margin).contains(col)
                    if within { inside += 1 } else { outside += 1 }
                }
            }
            #expect(inside > 0)
            #expect(outside == 0)
        }
    }

    // MARK: App icon

    private struct Pixels {
        let data: [UInt8]
        let side: Int

        func rgba(_ x: Int, _ y: Int) -> (r: Int, g: Int, b: Int, a: Int) {
            let i = (y * side + x) * 4
            return (Int(data[i]), Int(data[i + 1]), Int(data[i + 2]), Int(data[i + 3]))
        }
    }

    private func pixels(of image: CGImage) -> Pixels {
        let side = image.width
        var data = [UInt8](repeating: 0, count: side * side * 4)
        data.withUnsafeMutableBytes { buffer in
            let ctx = CGContext(
                data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8,
                bytesPerRow: side * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )!
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        }
        return Pixels(data: data, side: side)
    }

    @Test func iconHasTheRequestedPixelSize() {
        let image = SadMark.appIcon(pixels: 256, pointSize: 128)
        #expect(image.width == 256)
        #expect(image.height == 256)
    }

    @Test func largeIconHasClearGlassWithANeutralMarkAndTransparentCorners() {
        let icon = pixels(of: SadMark.appIcon(pixels: 1024, pointSize: 512))

        // Corner is outside the rounded body.
        #expect(icon.rgba(2, 2).a == 0)

        // The upper reflection is solid, while the middle admits the desktop.
        let fog = icon.rgba(169, 169)
        #expect(fog.a == 255)
        #expect(fog.r > 0xE0 && fog.g > 0xE0 && fog.b > 0xE0)
        let glass = icon.rgba(169, 512)
        #expect((105...210).contains(glass.a))
        #expect(glass.r == glass.g && glass.g == glass.b)

        // Loop top stroke at canvas (85, 30), after p' = 60 + 0.78 (p - 60) - 5 on y.
        let x = 100 + Int((60 + 0.78 * 25) * 824 / 120)
        let y = 100 + Int((60 + 0.78 * -30 - 5) * 824 / 120)
        let ink = icon.rgba(x, y)
        #expect(ink.a == 255)
        #expect(ink.r < 0x40 && ink.g < 0x80 && ink.b < 0x90)
        #expect(ink.r == ink.g && ink.g == ink.b)
    }

    @Test func largeIconShadesTheTopOfTheWipedChannel() {
        // The loop's top stroke runs from canvas y 23.5 to 36.5 at x 85.
        func brightness(canvasY: Double, point: Int) -> Int {
            let icon = pixels(of: SadMark.appIcon(pixels: 1024, pointSize: point))
            let x = 100 + Int((60 + 0.78 * 25) * 824 / 120)
            let y = 100 + Int((60 + 0.78 * (canvasY - 60) - 5) * 824 / 120)
            let pixel = icon.rgba(x, y)
            return pixel.r + pixel.g + pixel.b
        }
        let underTheEdge = brightness(canvasY: 25, point: 512)
        let middle = brightness(canvasY: 30, point: 512)
        #expect(middle - underTheEdge > 20)
        // Small sizes are left flat, where shading would only smudge.
        #expect(abs(brightness(canvasY: 25, point: 32) - brightness(canvasY: 30, point: 32)) < 10)
    }

    @Test func largeIconHasADripAndSmallIconDoesNot() {
        // Drip: canvas x 34, y 115 -> placed (60 + 0.78 * -26, 60 + 0.78 * 55 - 5).
        func dripPixel(_ pixels: Int, _ point: Int) -> (r: Int, g: Int, b: Int, a: Int) {
            let icon = self.pixels(of: SadMark.appIcon(pixels: pixels, pointSize: point))
            let k = Double(pixels) / 1024
            let x = Int((100 + (60 + 0.78 * -26) * 824 / 120) * k)
            let y = Int((100 + (60 + 0.78 * 55 - 5) * 824 / 120) * k)
            return icon.rgba(x, y)
        }
        let large = dripPixel(1024, 512)
        #expect(large.r < 0x80)
        let small = dripPixel(1024, 32)
        #expect(small.r > 0xC0)
    }
}
