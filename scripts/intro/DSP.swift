import Foundation

/// Small sound tools: filters, noise, and a reverb.
enum DSP {
    static let rate = CueSound.sampleRate

    static func noise(seconds: Double, seed: UInt64) -> [Float] {
        var random = Seeded(seed)
        return (0 ..< Int(seconds * rate)).map { _ in Float(random.next() * 2 - 1) }
    }

    /// Multiplies `samples` by `envelope(t)`, t in seconds from the start.
    static func shaped(_ samples: [Float], _ envelope: (Double) -> Double) -> [Float] {
        samples.enumerated().map { $1 * Float(envelope(Double($0) / rate)) }
    }

    /// A rising-then-falling hump over `length` seconds.
    static func swell(_ t: Double, attack: Double, length: Double) -> Double {
        guard t >= 0, t <= length else { return 0 }
        return t < attack ? Ease.inOutSine(t / attack) : Ease.inOutSine(1 - (t - attack) / (length - attack))
    }
}

/// An RBJ biquad.
struct Biquad {
    private var b0: Float = 1, b1: Float = 0, b2: Float = 0, a1: Float = 0, a2: Float = 0
    private var x1: Float = 0, x2: Float = 0, y1: Float = 0, y2: Float = 0

    enum Kind { case lowpass, highpass, bandpass }

    init(_ kind: Kind, frequency: Double, q: Double = 0.707) { set(kind, frequency: frequency, q: q) }

    mutating func set(_ kind: Kind, frequency: Double, q: Double) {
        let w = 2 * Double.pi * min(frequency, DSP.rate * 0.45) / DSP.rate
        let alpha = sin(w) / (2 * q), c = cos(w)
        let a0 = 1 + alpha
        var n0: Double, n1: Double, n2: Double
        switch kind {
        case .lowpass: (n0, n1, n2) = ((1 - c) / 2, 1 - c, (1 - c) / 2)
        case .highpass: (n0, n1, n2) = ((1 + c) / 2, -(1 + c), (1 + c) / 2)
        case .bandpass: (n0, n1, n2) = (alpha, 0, -alpha)
        }
        b0 = Float(n0 / a0); b1 = Float(n1 / a0); b2 = Float(n2 / a0)
        a1 = Float(-2 * c / a0); a2 = Float((1 - alpha) / a0)
    }

    mutating func process(_ x: Float) -> Float {
        let y = b0 * x + b1 * x1 + b2 * x2 - a1 * y1 - a2 * y2
        x2 = x1; x1 = x; y2 = y1; y1 = y
        return y
    }

    static func run(_ samples: [Float], _ kind: Kind, frequency: Double, q: Double = 0.707) -> [Float] {
        var filter = Biquad(kind, frequency: frequency, q: q)
        return samples.map { filter.process($0) }
    }
}

/// Freeverb: eight damped combs into four allpasses, per side.
struct Reverb {
    private struct Comb {
        var buffer: [Float]
        var index = 0
        var store: Float = 0
        mutating func process(_ x: Float, feedback: Float, damp: Float) -> Float {
            let out = buffer[index]
            store = out * (1 - damp) + store * damp
            buffer[index] = x + store * feedback
            index = (index + 1) % buffer.count
            return out
        }
    }

    private struct Allpass {
        var buffer: [Float]
        var index = 0
        mutating func process(_ x: Float) -> Float {
            let held = buffer[index]
            buffer[index] = x + held * 0.5
            index = (index + 1) % buffer.count
            return held - x
        }
    }

    private var combs: [[Comb]]
    private var allpasses: [[Allpass]]
    private let feedback: Float
    private let damp: Float

    init(room: Float = 0.84, damping: Float = 0.45) {
        let combTunings = [1116, 1188, 1277, 1356, 1422, 1491, 1557, 1617]
        let allpassTunings = [556, 441, 341, 225]
        combs = [0, 23].map { spread in combTunings.map { Comb(buffer: [Float](repeating: 0, count: $0 + spread)) } }
        allpasses = [0, 23].map { spread in allpassTunings.map { Allpass(buffer: [Float](repeating: 0, count: $0 + spread)) } }
        feedback = room * 0.28 + 0.7
        damp = damping * 0.4
    }

    /// The wet signal for a mono send, as left and right.
    mutating func process(_ send: [Float]) -> ([Float], [Float]) {
        var out: [[Float]] = [[Float](repeating: 0, count: send.count), [Float](repeating: 0, count: send.count)]
        for side in 0 ..< 2 {
            for i in send.indices {
                let input = send[i] * 0.015
                var sum: Float = 0
                for c in combs[side].indices { sum += combs[side][c].process(input, feedback: feedback, damp: damp) }
                for a in allpasses[side].indices { sum = allpasses[side][a].process(sum) }
                out[side][i] = sum * 3
            }
        }
        return (out[0], out[1])
    }
}
