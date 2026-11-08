import Accelerate
import Foundation

/// Gaussian-like blurs made of three box blurs.
enum Blur {
    /// Box sizes whose three passes add up to a Gaussian of `sigma` pixels.
    private static func boxSize(_ sigma: Double) -> Int {
        let size = Int(sqrt(4 * sigma * sigma + 1).rounded())
        return max(size | 1, 1)
    }

    static func bgra(_ data: UnsafeMutablePointer<UInt8>, width: Int, height: Int, sigma: Double) {
        let size = UInt32(boxSize(sigma))
        guard size > 1 else { return }
        let rowBytes = width * 4
        let scratch = UnsafeMutablePointer<UInt8>.allocate(capacity: rowBytes * height)
        defer { scratch.deallocate() }
        var a = vImage_Buffer(data: data, height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: rowBytes)
        var b = vImage_Buffer(data: scratch, height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: rowBytes)
        let flags = vImage_Flags(kvImageEdgeExtend)
        vImageBoxConvolve_ARGB8888(&a, &b, nil, 0, 0, size, size, nil, flags)
        vImageBoxConvolve_ARGB8888(&b, &a, nil, 0, 0, size, size, nil, flags)
        vImageBoxConvolve_ARGB8888(&a, &b, nil, 0, 0, size, size, nil, flags)
        data.update(from: scratch, count: rowBytes * height)
    }

    /// Blurs a plane of floats in place, extending its edges.
    static func plane(_ values: inout [Float], width: Int, height: Int, sigma: Double) {
        let radius = boxSize(sigma) / 2
        guard radius > 0 else { return }
        var scratch = [Float](repeating: 0, count: values.count)
        for _ in 0 ..< 3 {
            pass(values, into: &scratch, count: width, lines: height, step: 1, lineStep: width, radius: radius)
            pass(scratch, into: &values, count: height, lines: width, step: width, lineStep: 1, radius: radius)
        }
    }

    /// One box pass along each line, as a running sum.
    private static func pass(
        _ source: [Float], into target: inout [Float], count: Int, lines: Int, step: Int, lineStep: Int, radius: Int
    ) {
        let scale = 1 / Float(2 * radius + 1)
        source.withUnsafeBufferPointer { src in
            target.withUnsafeMutableBufferPointer { dst in
                DispatchQueue.concurrentPerform(iterations: lines) { line in
                    let base = line * lineStep
                    var sum: Float = 0
                    for i in -radius ... radius { sum += src[base + min(max(i, 0), count - 1) * step] }
                    for i in 0 ..< count {
                        dst[base + i * step] = sum * scale
                        let entering = src[base + min(i + radius + 1, count - 1) * step]
                        let leaving = src[base + max(i - radius, 0) * step]
                        sum += entering - leaving
                    }
                }
            }
        }
    }
}
