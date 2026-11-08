import AppKit

extension Frame {
    /// Water on the glass over `bounds`. It bends what's under it like a lens,
    /// catches a highlight near the top, darkens at its rim, and gathers light
    /// along its lower edge. `shape` fills the outline in white, in stage points.
    /// `dome` is roughly how far, in points, the water takes to reach full depth.
    func water(bounds: CGRect, dome: CGFloat, bend: CGFloat = 1, opacity: Double = 1, shape: (CGContext) -> Void) {
        guard opacity > 0.003 else { return }
        let (x0, y0, x1, y1) = pixels(bounds.insetBy(dx: -dome, dy: -dome))
        let w = x1 - x0, h = y1 - y0
        guard w > 2, h > 2 else { return }

        let maskContext = CGContext(
            data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
        )!
        maskContext.translateBy(x: 0, y: CGFloat(h))
        maskContext.scaleBy(x: scale, y: -scale)
        maskContext.translateBy(x: -CGFloat(x0) / scale, y: -CGFloat(y0) / scale)
        maskContext.setFillColor(gray: 1, alpha: 1)
        maskContext.setStrokeColor(gray: 1, alpha: 1)
        shape(maskContext)
        let maskBytes = maskContext.data!.assumingMemoryBound(to: UInt8.self)
        var edge = (0 ..< w * h).map { Float(maskBytes[$0]) / 255 }
        var depth = edge
        Blur.plane(&edge, width: w, height: h, sigma: Double(0.6 * scale))
        let domePixels = Double(dome * scale)
        Blur.plane(&depth, width: w, height: h, sigma: domePixels * 0.45)

        saveBackup()
        let src = UnsafePointer(backup), dst = bytes
        let width = self.width, height = self.height
        let reach = Float(domePixels * 0.55 * Double(bend))
        let slopeScale = Float(domePixels)
        // Light from the upper left, toward the viewer; y runs down.
        let light = normalize((-0.45, -0.62, 0.64))
        let half = normalize((light.0, light.1, light.2 + 1))
        let alphaScale = Float(opacity)

        edge.withUnsafeBufferPointer { edge in
            depth.withUnsafeBufferPointer { depth in
                DispatchQueue.concurrentPerform(iterations: h) { row in
                    let py = y0 + row
                    for col in 0 ..< w {
                        let i = row * w + col
                        let a = min(edge[i] * 1.15, 1) * alphaScale
                        guard a > 0.004 else { continue }
                        let left = depth[col > 0 ? i - 1 : i], right = depth[col < w - 1 ? i + 1 : i]
                        let up = depth[row > 0 ? i - w : i], down = depth[row < h - 1 ? i + w : i]
                        let gx = (right - left) * 0.5 * slopeScale, gy = (down - up) * 0.5 * slopeScale
                        let px = x0 + col
                        var (b, g, r) = sample(src, width: width, height: height, x: Float(px) + gx * reach, y: Float(py) + gy * reach)

                        let n = normalize((-gx * 1.7, -gy * 1.7, 1))
                        let facing = max(n.0 * half.0 + n.1 * half.1 + n.2 * half.2, 0)
                        let spec = pow(facing, 90) * 1.1 + pow(facing, 14) * 0.08
                        let below = max(n.0 * 0.4 + n.1 * 0.75, 0)
                        let caustic = min(below * 1.4, 1) * min(depth[i] * 3, 1) * 0.42
                        let slope = min(sqrt(gx * gx + gy * gy) * 0.8, 1)
                        let rim = slope * (1 - min(depth[i] * 2.2, 1)) * (1 - caustic) * 0.55
                        let keep = 1 - rim
                        b = (b * 1.0 * keep + caustic * 235) + spec * 255
                        g = (g * 0.985 * keep + caustic * 246) + spec * 255
                        r = (r * 0.95 * keep + caustic * 250) + spec * 255

                        let o = (py * width + px) * 4
                        dst[o] = UInt8(min(Float(src[o]) * (1 - a) + b * a, 255))
                        dst[o + 1] = UInt8(min(Float(src[o + 1]) * (1 - a) + g * a, 255))
                        dst[o + 2] = UInt8(min(Float(src[o + 2]) * (1 - a) + r * a, 255))
                    }
                }
            }
        }
    }
}

@inline(__always)
func normalize(_ v: (Float, Float, Float)) -> (Float, Float, Float) {
    let length = sqrt(v.0 * v.0 + v.1 * v.1 + v.2 * v.2)
    return (v.0 / length, v.1 / length, v.2 / length)
}

/// Bilinear sample of a BGRA frame, clamped to its edges.
@inline(__always)
func sample(_ data: UnsafePointer<UInt8>, width: Int, height: Int, x: Float, y: Float) -> (Float, Float, Float) {
    let cx = min(max(x, 0), Float(width - 1)), cy = min(max(y, 0), Float(height - 1))
    let ix = min(Int(cx), width - 2), iy = min(Int(cy), height - 2)
    let fx = cx - Float(ix), fy = cy - Float(iy)
    let o00 = (iy * width + ix) * 4, o10 = o00 + 4, o01 = o00 + width * 4, o11 = o01 + 4
    func channel(_ c: Int) -> Float {
        let top = Float(data[o00 + c]) * (1 - fx) + Float(data[o10 + c]) * fx
        let bottom = Float(data[o01 + c]) * (1 - fx) + Float(data[o11 + c]) * fx
        return top * (1 - fy) + bottom * fy
    }
    return (channel(0), channel(1), channel(2))
}
