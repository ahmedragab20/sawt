import Foundation

/// Microphone loudness, for the water to follow.
public enum VoiceLevel {
    /// Room noise stays below this, in dBFS.
    private static let quiet: Float = -50
    /// Close speech reaches this, in dBFS.
    private static let loud: Float = -20

    /// From 0 for silence to 1 for full speech. It's measured in decibels
    /// because that is how loudness is heard.
    public static func normalized(_ samples: some Collection<Float>) -> Float {
        measure(samples).level
    }

    /// `decibels` is nil for digital silence.
    fileprivate static func measure(_ samples: some Collection<Float>) -> (level: Float, decibels: Float?) {
        guard !samples.isEmpty else { return (0, nil) }
        let energy = samples.reduce(0) { $0 + $1 * $1 } / Float(samples.count)
        guard energy > 0 else { return (0, nil) }
        let decibels = 10 * log10(energy)
        return (min(max((decibels - quiet) / (loud - quiet), 0), 1), decibels)
    }

    fileprivate static func decibels(at level: Float) -> Float? {
        level > 0 ? quiet + level * (loud - quiet) : nil
    }
}

/// Where the voice last was in a recording, going by how loud each buffer is,
/// so a pause can be told from speech as it happens, without running a model.
public struct VoiceTrail: Equatable, Sendable {
    /// A buffer no louder than this holds no voice. It sits just above the
    /// level room noise gets, so in a loud room nothing counts as a pause.
    public static let floor: Float = 0.1
    /// Nor does one this far below the loudest, in dB. A soft voice, and the end
    /// of many words, stays under `floor`.
    private static let fade: Float = 20

    /// All samples so far.
    public private(set) var samples = 0
    /// Samples up to the end of the last buffer with a voice in it.
    public private(set) var voiced = 0
    /// The same, counting soft speech under `floor` as a voice too. In a noisy
    /// room it can miss a pause, so it only decides when it's safe to stop.
    public private(set) var spoken = 0
    private var loudest = -Float.infinity
    /// The speech detector can hear words below the meter's noise floor.
    private(set) var signal = 0

    public init() {}

    /// Give live recognition the unthresholded signal without changing what
    /// counts as a pause for the release tail or a full preview.
    @discardableResult
    public mutating func add(_ buffer: some Collection<Float>) -> Float {
        let reading = VoiceLevel.measure(buffer)
        add(buffer.count, level: reading.level, decibels: reading.decibels)
        return reading.level
    }

    /// Adds a buffer of `count` samples whose `VoiceLevel` is `level`.
    public mutating func add(_ count: Int, level: Float) {
        add(count, level: level, decibels: VoiceLevel.decibels(at: level))
    }

    private mutating func add(_ count: Int, level: Float, decibels: Float?) {
        samples += count
        if level > Self.floor {
            voiced = samples
            spoken = samples
        }
        guard let decibels else { return }
        signal = samples
        loudest = max(loudest, decibels)
        if decibels > loudest - Self.fade { spoken = samples }
    }

    /// Seconds of quiet at the end, at `rate` samples a second.
    public func quiet(at rate: Double) -> TimeInterval {
        Double(samples - voiced) / rate
    }

    /// Seconds at the end without even a soft voice.
    func hushed(at rate: Double) -> TimeInterval {
        Double(samples - spoken) / rate
    }
}

/// Smooths a level so the water rises with the voice and falls back slowly.
struct LevelFollower: Sendable {
    private static let rise = 0.04
    private static let fall = 0.13

    private(set) var value = 0.0

    init() {}

    /// Moves toward `target` over `seconds`, whatever the frame rate.
    mutating func follow(_ target: Double, over seconds: Double) -> Double {
        let time = target > value ? Self.rise : Self.fall
        value += (target - value) * (1 - exp(-seconds / time))
        return value
    }
}
