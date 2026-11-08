import AppKit

/// Shapes for masking a frosted view, which only an image can do without
/// breaking its blur of what's behind the window.
public enum WaterMask {
    /// The outline of `blobs` around the centre of an image of `size`.
    static func image(of blobs: [WaterModel.Blob], size: NSSize) -> NSImage {
        NSImage(size: size, flipped: false) { _ in
            NSColor.black.setFill()
            for blob in blobs {
                let rect = NSRect(
                    x: size.width / 2 + blob.x - blob.halfWidth,
                    y: size.height / 2 + blob.y - blob.halfHeight,
                    width: blob.halfWidth * 2,
                    height: blob.halfHeight * 2
                )
                let radius = min(blob.halfWidth, blob.halfHeight)
                NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            }
            return true
        }
    }
}
