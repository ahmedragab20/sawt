import Foundation

/// The sound of each cue, made from sine waves when the app starts, so no audio
/// files ship with it. Each beat's note starts with its tap.
public enum CueSound {
    public static let sampleRate = 44_100.0
    /// A note is rendered until it falls this low, about −60 dB, so it ends without a click.
    private static let silent = 0.001
    /// A note counts as heard by the microphone until it falls this low, about −40 dB.
    private static let unheard = 0.01
    /// How long a drop takes to come in: quick enough to land like one, slow enough not to click.
    static let attack = 0.005
    /// A trace of the second harmonic, which carries a note on small laptop speakers
    /// without making it bright.
    private static let overtone = 0.05

    /// Mono samples from −1 to 1, at `sampleRate`.
    public static func samples(for cue: Cue) -> [Float] {
        samples(of: cue.beats)
    }

    /// `beats`' notes, each starting at its beat's delay.
    static func samples(of beats: [Cue.Beat]) -> [Float] {
        let duration = beats.map { $0.delay + length(of: $0.note, down: silent) }.max() ?? 0
        var samples = [Float](repeating: 0, count: Int((duration * sampleRate).rounded(.up)))
        for beat in beats {
            add(beat.note, at: Int((beat.delay * sampleRate).rounded()), to: &samples)
        }
        return samples
    }

    /// How long after it starts a microphone could still hear `cue`.
    public static func audibleLength(of cue: Cue) -> TimeInterval {
        cue.beats.map { $0.delay + length(of: $0.note, down: unheard) }.max() ?? 0
    }

    /// Seconds until `note` falls to `quiet`.
    private static func length(of note: Cue.Note, down quiet: Double) -> TimeInterval {
        attack + note.ring * log(note.level / quiet)
    }

    private static func add(_ note: Cue.Note, at start: Int, to samples: inout [Float]) {
        let count = min(Int((length(of: note, down: silent) * sampleRate).rounded(.up)), samples.count - start)
        var phase = 0.0
        for index in 0 ..< max(count, 0) {
            let time = Double(index) / sampleRate
            // The pitch rises evenly in octaves.
            let pitch = note.from * pow(note.to / note.from, min(time / note.glide, 1))
            phase += 2 * .pi * pitch / sampleRate
            let loudness = note.level * min(time / attack, 1) * exp(-max(time - attack, 0) / note.ring)
            let wave = (sin(phase) + overtone * sin(2 * phase)) / (1 + overtone)
            samples[start + index] += Float(loudness * wave)
        }
    }

    /// `samples` as a 16-bit mono WAV file.
    public static func wav(_ samples: [Float]) -> Data {
        let rate = UInt32(sampleRate)
        let bytes = UInt32(samples.count * 2)
        var data = Data()
        func append<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        data.append(contentsOf: Array("RIFF".utf8))
        append(36 + bytes)
        data.append(contentsOf: Array("WAVEfmt ".utf8))
        append(UInt32(16))
        append(UInt16(1)) // PCM
        append(UInt16(1)) // mono
        append(rate)
        append(rate * 2) // bytes per second
        append(UInt16(2)) // bytes per frame
        append(UInt16(16)) // bits per sample
        data.append(contentsOf: Array("data".utf8))
        append(bytes)
        for sample in samples {
            append(Int16((max(-1, min(1, sample)) * Float(Int16.max)).rounded()))
        }
        return data
    }
}

/// Stretches of time a recording leaves out, so sawt never hears its own sounds.
/// Times are in seconds on one clock, such as the audio host time.
public struct QuietSpans: Sendable {
    private var spans: [ClosedRange<Double>] = []

    public init() {}

    public mutating func add(from start: Double, to end: Double) {
        guard end > start else { return }
        spans.append(start ... end)
    }

    /// Zeroes each of `samples` that falls in a span, where the first was heard at
    /// `start` and the rest follow at `rate` per second. Forgets spans that have passed.
    public mutating func silence(_ samples: UnsafeMutableBufferPointer<Float>, heardAt start: Double, rate: Double) {
        guard !spans.isEmpty, !samples.isEmpty else { return }
        for span in spans {
            let first = max(Int(((span.lowerBound - start) * rate).rounded(.up)), 0)
            let last = min(Int(((span.upperBound - start) * rate).rounded(.down)), samples.count - 1)
            guard first <= last else { continue }
            for index in first ... last {
                samples[index] = 0
            }
        }
        let end = start + Double(samples.count) / rate
        spans.removeAll { $0.upperBound < end }
    }
}
