import AppKit

/// Fixed textures for the fog, one value per pixel: where it condenses first, and its grain.
final class FogPlanes {
    let width: Int
    let height: Int
    let condense: [Float]
    let grain: [Float]

    init(scale: CGFloat) {
        let width = Int(Stage.width * scale), height = Int(Stage.height * scale)
        self.width = width
        self.height = height
        let early = NoiseField(seed: 3, cell: 150), fine = NoiseField(seed: 11, cell: 6)
        var condense = [Float](repeating: 0, count: width * height)
        var grain = condense
        let w = width
        condense.withUnsafeMutableBufferPointer { c in
            grain.withUnsafeMutableBufferPointer { g in
                DispatchQueue.concurrentPerform(iterations: height) { row in
                    let y = CGFloat(row) / scale
                    for col in 0 ..< w {
                        let x = CGFloat(col) / scale
                        // Breath reaches the middle of the glass first.
                        let far = Float(hypot((x - 960) / 960, (y - 600) / 700))
                        c[row * w + col] = early(x, y) * 0.55 + min(far, 1.2) * 0.45
                        g[row * w + col] = fine(x, y)
                    }
                }
            }
        }
        self.condense = condense
        self.grain = grain
    }
}

extension Opening {
    /// Fog on the glass, wiped clear where the finger has been and where drops sit.
    /// Shading follows the icon: the wiped channel is darker under its top edge and
    /// lit along its bottom one.
    func drawFog(_ t: Double, area: CGRect) {
        let frame = picture, scale = frame.scale
        let w = frame.width, h = frame.height
        let unit = Self.body.width / SadMark.canvas

        let mask = CGContext(
            data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
        )!
        mask.translateBy(x: 0, y: CGFloat(h))
        mask.scaleBy(x: scale, y: -scale)
        mask.setFillColor(gray: 1, alpha: 1)
        // Fog closes back over the drops as the glass becomes the icon.
        let open = CGFloat(1 - Ease.smooth(Ease.span(t, Timeline.shrinkStart, Timeline.shrinkLength * 0.45)))
        for drop in dropShapes(t) where open > 0.02 {
            let grow = drop.width * (0.58 * open - 0.5)
            mask.fillEllipse(in: drop.insetBy(dx: -grow, dy: -grow * drop.height / drop.width))
        }
        mask.concatenate(markTransform)
        mask.setStrokeColor(gray: 1, alpha: 1)
        mask.setLineWidth(SadMark.largeStroke)
        mask.setLineCap(.round)
        mask.setLineJoin(.round)
        let loop = Ease.inOutSine(Ease.span(t, Timeline.loopStart, Timeline.loopLength))
        let bowl = Ease.inOutSine(Ease.span(t, Timeline.bowlStart, Timeline.bowlLength))
        for (path, length, drawn) in [(SadMark.loopPath, loopLength, loop), (SadMark.bowlPath, bowlLength, bowl)] where drawn > 0 {
            let part = drawn >= 1 ? path : path.copy(dashingWithPhase: 0, lengths: [length * CGFloat(drawn), 10_000])
            mask.addPath(part)
            mask.strokePath()
        }
        let drip = Ease.outCubic(Ease.span(t, Timeline.dripStart, Timeline.dripLength))
        if drip > 0 {
            mask.addPath(dripPath(grown: drip))
            mask.fillPath()
        }

        let bytes = mask.data!.assumingMemoryBound(to: UInt8.self)
        var sharp = [Float](repeating: 0, count: w * h)
        for i in 0 ..< w * h { sharp[i] = Float(bytes[i]) / 255 }
        var soft = sharp
        Blur.plane(&sharp, width: w, height: h, sigma: Double(0.18 * unit * scale))
        Blur.plane(&soft, width: w, height: h, sigma: Double(0.7 * unit * scale))

        let breath = Float(Ease.span(t, Timeline.fogStart, Timeline.fogLength))
        // Thin enough at first that the city still glows through; opaque by the time it's the icon.
        let thickness = Float(0.86 + 0.14 * Ease.smooth(Ease.span(t, Timeline.shrinkStart, Timeline.shrinkLength * 0.6)))
        let step = Int((unit * scale).rounded())
        let top = Float(area.minY * scale), span = Float(area.height * scale)
        let dst = frame.bytes
        let planes = fog
        sharp.withUnsafeBufferPointer { sharp in
            soft.withUnsafeBufferPointer { soft in
                planes.condense.withUnsafeBufferPointer { condense in
                    planes.grain.withUnsafeBufferPointer { grain in
                        DispatchQueue.concurrentPerform(iterations: h) { row in
                            let down: Float = min(max((Float(row) - top) / span, 0), 1)
                            // Fog gradient, #F2F6F7 to #CCDAE0, in BGR order.
                            let fogB: Float = 247 - 23 * down
                            let fogG: Float = 246 - 28 * down
                            let fogR: Float = 242 - 38 * down
                            let above = max(row - step, 0) * w, below = min(row + step, h - 1) * w
                            for col in 0 ..< w {
                                let i = row * w + col
                                let rising: Float = (breath * 1.7 - condense[i] * 0.7) * 3
                                let grown: Float = breath >= 1 ? 1 : min(max(rising, 0), 1)
                                let cover: Float = grown * grown * (3 - 2 * grown) * thickness
                                guard cover > 0.002 else { continue }
                                let wiped: Float = sharp[i]
                                let kept: Float = 1 - wiped
                                let level: Float = 1 - soft[i]
                                let shadeEdge: Float = max(1 - soft[above + col] - level, 0)
                                let dark: Float = wiped * shadeEdge * 0.9
                                let litEdge: Float = max(1 - soft[below + col] - level, 0)
                                let lit: Float = wiped * litEdge * 0.35
                                let tex: Float = 0.9 + 0.1 * grain[i]
                                let alpha: Float = min(cover * (kept * tex + dark + lit), 1)
                                let o = i * 4
                                let back: Float = 1 - alpha
                                let fogPart: Float = cover * kept * tex
                                let glow: Float = cover * 255 * lit
                                dst[o] = UInt8(min(Float(dst[o]) * back + fogB * fogPart + glow, 255))
                                dst[o + 1] = UInt8(min(Float(dst[o + 1]) * back + fogG * fogPart + glow, 255))
                                dst[o + 2] = UInt8(min(Float(dst[o + 2]) * back + fogR * fogPart + glow, 255))
                            }
                        }
                    }
                }
            }
        }

        if drip > 0.6 {
            // The drip's glint, as on the icon.
            let ctx = frame.ctx
            ctx.saveGState()
            ctx.concatenate(markTransform)
            let glint = CGPoint(x: SadMark.dripBulb.center.x - 1.5, y: SadMark.dripBulb.center.y - 1.3)
            ctx.setAlpha(CGFloat(Ease.smooth((drip - 0.6) / 0.4)))
            ctx.drawRadialGradient(
                gradient([(0, color(0xFFFFFF, 0.75)), (1, color(0xFFFFFF, 0))]),
                startCenter: glint, startRadius: 0, endCenter: glint, endRadius: 1.7, options: []
            )
            ctx.restoreGState()
        }
    }

    /// The icon's drip, `grown` from a bump on the bowl (0) to full length (1).
    func dripPath(grown: Double) -> CGPath {
        let full = SadMark.dripBulb
        let r = mix(1.6, full.radius, grown)
        let bottom = mix(104.5, full.center.y + full.radius, grown)
        let x = full.center.x, top: CGFloat = 100, t: CGFloat = 0.6
        let path = CGMutablePath()
        path.move(to: CGPoint(x: x - t, y: top))
        path.addCurve(to: CGPoint(x: x - r, y: bottom - r), control1: CGPoint(x: x - t, y: bottom - 2.4 * r), control2: CGPoint(x: x - r, y: bottom - 1.7 * r))
        path.addArc(center: CGPoint(x: x, y: bottom - r), radius: r, startAngle: .pi, endAngle: 0, clockwise: true)
        path.addCurve(to: CGPoint(x: x + t, y: top), control1: CGPoint(x: x + r, y: bottom - 1.7 * r), control2: CGPoint(x: x + t, y: bottom - 2.4 * r))
        path.closeSubpath()
        return path
    }
}
