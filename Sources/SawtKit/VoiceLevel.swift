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
        guard !samples.isEmpty else { return 0 }
        let energy = samples.reduce(0) { $0 + $1 * $1 } / Float(samples.count)
        guard energy > 0 else { return 0 }
        return min(max((10 * log10(energy) - quiet) / (loud - quiet), 0), 1)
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
