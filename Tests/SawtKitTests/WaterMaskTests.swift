import AppKit
import Testing
@testable import SawtKit

/// Opacity of the image at a point, y up.
func opacity(of image: NSImage, x: Int, y: Int) throws -> Double {
    let size = image.size
    let bitmap = try #require(NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: Int(size.width),
        pixelsHigh: Int(size.height),
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ))
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    image.draw(in: NSRect(origin: .zero, size: size))
    NSGraphicsContext.restoreGraphicsState()
    return try #require(bitmap.colorAt(x: x, y: Int(size.height) - 1 - y)).alphaComponent
}

@Suite struct WaterMaskTests {
    @Test func coversTheBlobsAndNothingElse() throws {
        let blobs = [WaterModel.Blob(x: 30, y: 10, halfWidth: 20, halfHeight: 20)]
        let image = WaterMask.image(of: blobs, size: NSSize(width: 200, height: 100))
        #expect(try opacity(of: image, x: 130, y: 60) == 1)
        #expect(try opacity(of: image, x: 100, y: 50) == 0)
        #expect(try opacity(of: image, x: 145, y: 60) == 1)
        #expect(try opacity(of: image, x: 155, y: 60) == 0)
        // Inside the blob's rectangle, past its rounded corner.
        #expect(try opacity(of: image, x: 112, y: 42) == 0)
    }

    @Test func emptyBlobsDrawNothing() throws {
        let blobs = [WaterModel.Blob(x: 0, y: 0, halfWidth: 0, halfHeight: 0)]
        let image = WaterMask.image(of: blobs, size: NSSize(width: 40, height: 40))
        #expect(try opacity(of: image, x: 20, y: 20) == 0)
    }
}
