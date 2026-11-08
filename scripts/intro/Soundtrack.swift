import AppKit

/// The film's sound. No music: sawt's own drops, made by the app's cue synth,
/// with breath on glass, a finger through fog, key clicks, and room air, in a
/// small reverberant room.
enum Soundtrack {
    private final class Mix {
        var left: [Float]
        var right: [Float]
        var send: [Float]

        init(seconds: Double) {
            left = [Float](repeating: 0, count: Int(seconds * DSP.rate))
            right = left
            send = left
        }

        /// Places `samples` at `time`, panned from -1 (left) to 1 (right), with
        /// `wet` of it sent to the reverb.
        func add(_ samples: [Float], at time: Double, gain: Float, pan: Double = 0, wet: Float = 0.3) {
            let start = Int(time * DSP.rate)
            let angle = (pan + 1) * .pi / 4
            let l = gain * Float(cos(angle)) * 1.414, r = gain * Float(sin(angle)) * 1.414
            for (offset, x) in samples.enumerated() {
                let i = start + offset
                guard i >= 0, i < left.count else { continue }
                left[i] += x * l
                right[i] += x * r
                send[i] += x * gain * wet
            }
        }
    }

    private static func drop(_ from: Double, _ to: Double, glide: Double = 0.05, ring: Double = 0.06, level: Double = 0.1) -> [Float] {
        CueSound.samples(of: [Cue.Beat(tap: .generic, note: Cue.Note(from: from, to: to, glide: glide, ring: ring, level: level), delay: 0)])
    }

    /// A key on a laptop keyboard: a short bright tick over a soft body.
    private static func keyClick(down: Bool, seed: UInt64) -> [Float] {
        let tick = Biquad.run(DSP.noise(seconds: 0.03, seed: seed), .bandpass, frequency: down ? 3200 : 4200, q: 1.1)
        return (0 ..< Int(0.06 * DSP.rate)).map { i in
            let t = Double(i) / DSP.rate
            let click = i < tick.count ? tick[i] * Float(exp(-t / 0.004)) : 0
            let body = Float(sin(2 * .pi * (down ? 190 : 240) * t) * exp(-t / 0.012)) * (down ? 0.35 : 0.2)
            return click * (down ? 0.9 : 0.6) + body
        }
    }

    /// Air moving: noise through a lowpass that opens and closes over `length`.
    private static func whoosh(length: Double, from low: Double, peak: Double, seed: UInt64) -> [Float] {
        let source = DSP.noise(seconds: length, seed: seed)
        var filter = Biquad(.lowpass, frequency: low, q: 0.9)
        return source.enumerated().map { i, x in
            let t = Double(i) / DSP.rate, shape = DSP.swell(t, attack: length * 0.55, length: length)
            if i % 64 == 0 { filter.set(.lowpass, frequency: low + (peak - low) * shape, q: 0.9) }
            return filter.process(x) * Float(shape)
        }
    }

    /// A soft, low landing: a sine that sinks in pitch as it fades.
    private static func thump() -> [Float] {
        var phase = 0.0
        return (0 ..< Int(0.9 * DSP.rate)).map { i in
            let t = Double(i) / DSP.rate
            phase += 2 * .pi * (48 + 40 * exp(-t / 0.08)) / DSP.rate
            return Float(sin(phase) * min(t / 0.012, 1) * exp(-t / 0.28))
        }
    }

    static func render() -> Data {
        let mix = Mix(seconds: Timeline.duration)
        var random = Seeded(501)

        // Rain far off, fading as the glass fogs.
        let rain = Biquad.run(DSP.noise(seconds: 4.2, seed: 2), .lowpass, frequency: 1800)
        mix.add(DSP.shaped(rain) { t in Ease.smooth(t / 1.2) * (1 - Ease.smooth((t - 2.4) / 1.6)) }, at: 0, gain: 0.05, wet: 0.4)
        for _ in 0 ..< 26 {
            let pitch = random.next(1300, 2600)
            mix.add(drop(pitch, pitch * 1.45, glide: 0.03, ring: 0.02, level: random.next(0.01, 0.03)), at: random.next(0.2, 3.4), gain: 1, pan: random.next(-0.9, 0.9), wet: 0.6)
        }

        // Drops land on the glass: bigger drops sound lower.
        let notes: [(Double, Double, Double, Double)] = [(500, 820, 0.08, 0.12), (900, 1400, 0.045, 0.08), (640, 1020, 0.06, 0.1)]
        for (drop, note) in zip(Timeline.drops, notes) {
            mix.add(Self.drop(note.0, note.1, glide: 0.06, ring: note.2, level: note.3), at: drop.time, gain: 2.6, pan: drop.pan, wet: 0.4)
            mix.add(Biquad.run(DSP.noise(seconds: 0.006, seed: 9), .highpass, frequency: 3000), at: drop.time, gain: 0.05, pan: drop.pan, wet: 0.2)
        }

        // Breath fogs the glass.
        let breath = Biquad.run(Biquad.run(DSP.noise(seconds: 2, seed: 4), .bandpass, frequency: 950, q: 0.6), .lowpass, frequency: 2600)
        mix.add(DSP.shaped(breath) { DSP.swell($0, attack: 0.5, length: 1.9) }, at: Timeline.fogStart - 0.2, gain: 0.32, wet: 0.25)

        // A finger through the fog, louder where it moves faster.
        for (start, length, seed) in [(Timeline.loopStart, Timeline.loopLength, UInt64(5)), (Timeline.bowlStart, Timeline.bowlLength, UInt64(6))] {
            let rub = Biquad.run(DSP.noise(seconds: length, seed: seed), .bandpass, frequency: 2300, q: 1.3)
            mix.add(DSP.shaped(rub) { sin(.pi * min(max($0 / length, 0), 1)) }, at: start, gain: 0.07, pan: -0.1, wet: 0.15)
        }

        // The drip gathers, the glass becomes the icon, and the icon lands.
        mix.add(drop(560, 900, ring: 0.07, level: 0.1), at: Timeline.dripStart + Timeline.dripLength - 0.05, gain: 2.4, pan: -0.15, wet: 0.45)
        mix.add(whoosh(length: Timeline.shrinkLength + 0.2, from: 300, peak: 2600, seed: 7), at: Timeline.shrinkStart - 0.1, gain: 0.07, wet: 0.2)
        let landed = Timeline.shrinkStart + Timeline.shrinkLength
        mix.add(thump(), at: landed - 0.03, gain: 0.2, wet: 0.15)
        mix.add(CueSound.samples(for: .success), at: landed, gain: 2.5, pan: -0.2, wet: 0.45)

        // sawt at work: the same cues the app plays.
        mix.add(whoosh(length: 0.9, from: 200, peak: 1400, seed: 8), at: Timeline.desktopIn - 0.1, gain: 0.04, wet: 0.2)
        for (index, take) in Timeline.takes.enumerated() {
            mix.add(keyClick(down: true, seed: UInt64(20 + index)), at: take.keyDown, gain: 0.22, pan: -0.3, wet: 0.05)
            mix.add(CueSound.samples(for: .start), at: take.listen, gain: 2.5, wet: 0.35)
            mix.add(keyClick(down: false, seed: UInt64(30 + index)), at: take.keyUp, gain: 0.18, pan: -0.3, wet: 0.05)
            mix.add(CueSound.samples(for: .step), at: take.keyUp + 0.2, gain: 2.5, wet: 0.35)
            mix.add(CueSound.samples(for: .success), at: take.paste, gain: 2.5, wet: 0.4)
        }

        // A drop for each promise.
        mix.add(whoosh(length: 0.9, from: 200, peak: 1200, seed: 10), at: Timeline.desktopOut, gain: 0.035, wet: 0.2)
        let cardNotes: [(Double, Double)] = [(560, 900), (680, 1080), (800, 1260)]
        for (card, note) in zip(Timeline.cards, cardNotes) {
            mix.add(drop(note.0, note.1, ring: 0.065, level: 0.1), at: card.time, gain: 2.4, pan: card.time < 24 ? -0.5 : 0.5, wet: 0.45)
        }

        // The end card.
        mix.add(thump(), at: Timeline.endIn, gain: 0.16, wet: 0.2)
        mix.add(CueSound.samples(for: .success), at: Timeline.endIn + 0.05, gain: 2.6, wet: 0.5)

        // Room air under everything.
        let air = Biquad.run(DSP.noise(seconds: Timeline.duration, seed: 12), .lowpass, frequency: 260)
        mix.add(air, at: 0, gain: 0.03, wet: 0)

        var reverb = Reverb()
        let (wetL, wetR) = reverb.process(mix.send)
        let wet: Float = 0.3
        var left = zip(mix.left, wetL).map { $0 + $1 * wet }
        var right = zip(mix.right, wetR).map { $0 + $1 * wet }

        let fadeEnd = Timeline.fadeOut + Timeline.fadeOutLength + 0.3
        for i in left.indices {
            let t = Double(i) / DSP.rate
            let level = Float(Ease.smooth(t / 0.4) * (1 - Ease.smooth((t - Timeline.fadeOut) / (fadeEnd - Timeline.fadeOut))))
            left[i] *= level
            right[i] *= level
        }
        let peak = max(left.map(abs).max() ?? 1, right.map(abs).max() ?? 1, 1e-6)
        // Level so the loudest drop would peak at +3.5 dB, then a look-ahead limiter
        // rounds just the tips of the drops off at -2 dBFS.
        let gain = 1.07 / peak
        limit(&left, &right, gain: gain, ceiling: 0.8)
        return wav(left, right)
    }

    /// Applies `gain`, then holds both sides under `ceiling`: the gain drops
    /// ahead of each peak and recovers over 120 ms.
    private static func limit(_ left: inout [Float], _ right: inout [Float], gain: Float, ceiling: Float) {
        let ahead = Int(0.004 * DSP.rate)
        let recover = Float(exp(-1 / (0.12 * DSP.rate)))
        let count = left.count
        var needed = [Float](repeating: 1, count: count)
        for i in 0 ..< count {
            let level = max(abs(left[i]), abs(right[i])) * gain
            if level > ceiling { needed[i] = ceiling / level }
        }
        // The lowest gain any sample within the look-ahead needs.
        var window = needed
        for i in 0 ..< count {
            var low = needed[i]
            for j in i ..< min(i + ahead, count) where needed[j] < low { low = needed[j] }
            window[i] = low
        }
        var current: Float = 1
        for i in 0 ..< count {
            current = window[i] < current ? window[i] : min(window[i], 1 - (1 - current) * recover)
            left[i] *= gain * current
            right[i] *= gain * current
        }
    }

    /// 16-bit stereo PCM.
    private static func wav(_ left: [Float], _ right: [Float]) -> Data {
        var data = Data()
        func append<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        let rate = UInt32(DSP.rate), bytes = UInt32(left.count * 4)
        data.append(contentsOf: Array("RIFF".utf8)); append(36 + bytes)
        data.append(contentsOf: Array("WAVEfmt ".utf8)); append(UInt32(16)); append(UInt16(1)); append(UInt16(2))
        append(rate); append(rate * 4); append(UInt16(4)); append(UInt16(16))
        data.append(contentsOf: Array("data".utf8)); append(bytes)
        for i in left.indices {
            append(Int16(max(-1, min(1, left[i])) * 32767))
            append(Int16(max(-1, min(1, right[i])) * 32767))
        }
        return data
    }
}
