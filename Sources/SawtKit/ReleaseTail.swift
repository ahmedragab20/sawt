import Foundation

/// How long recording goes on after the key comes up.
///
/// A speaker who lets go mid-word needs the full tail, so the word isn't
/// clipped. One who paused first has said everything, so the tail only waits
/// for what the microphone heard before the release and hasn't handed over yet.
public struct ReleaseTail: Sendable {
    public enum Step: Equatable, Sendable {
        case end
        /// Look again after this many seconds.
        case wait(TimeInterval)
    }

    /// The longest the tail lasts.
    public static let full: TimeInterval = 0.2
    /// After this much quiet, the last word is over.
    public static let quietBefore: TimeInterval = 0.25
    /// How soon to look again for audio that is still on its way.
    static let poll: TimeInterval = 0.01

    private let releasedAt: TimeInterval
    /// How much voice the recording held at release, or nil if the speaker
    /// hadn't paused. A recording with no voice yet isn't a pause: the first
    /// word may still be on its way.
    private let voicedAtRelease: Int?

    /// `trail` is the recording as the key came up, at `releasedAt` on the
    /// recording's clock, with `rate` samples a second.
    public init(trail: VoiceTrail, rate: Double, releasedAt: TimeInterval) {
        self.releasedAt = releasedAt
        let paused = trail.voiced > 0 && trail.quiet(at: rate) >= Self.quietBefore
        voicedAtRelease = paused ? trail.voiced : nil
    }

    /// What to do at `now`, when the recording has `trail` and holds all the
    /// microphone heard up to `heardUntil`.
    public func step(trail: VoiceTrail, heardUntil: TimeInterval, now: TimeInterval) -> Step {
        let left = releasedAt + Self.full - now
        guard left > 0 else { return .end }
        // Mid-word at release, or a voice was still on its way: the full tail.
        guard trail.voiced == voicedAtRelease else { return .wait(left) }
        return heardUntil >= releasedAt ? .end : .wait(min(Self.poll, left))
    }
}
