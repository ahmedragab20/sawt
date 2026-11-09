import Foundation
import Testing
@testable import SawtKit

@Suite struct ReleaseTailTests {
    private let rate = 16000.0

    /// A recording that ends in `quiet` seconds without a voice.
    private func trail(voiced: Int = 16000, quiet: TimeInterval) -> VoiceTrail {
        var trail = VoiceTrail()
        if voiced > 0 { trail.add(voiced, level: 0.6) }
        trail.add(Int(quiet * rate), level: 0)
        return trail
    }

    /// True if `step` waits `seconds`, give or take rounding.
    private func waits(_ step: ReleaseTail.Step, _ seconds: TimeInterval) -> Bool {
        guard case let .wait(left) = step else { return false }
        return abs(left - seconds) < 1e-9
    }

    @Test func lettingGoMidWordKeepsTheFullTail() {
        let speaking = trail(quiet: 0.1)
        let tail = ReleaseTail(trail: speaking, rate: rate, releasedAt: 10)
        #expect(waits(tail.step(trail: speaking, heardUntil: 10.05, now: 10), ReleaseTail.full))
        #expect(tail.step(trail: speaking, heardUntil: 10.2, now: 10 + ReleaseTail.full) == .end)
    }

    @Test func afterAPauseItOnlyWaitsForWhatWasAlreadyHeard() {
        let paused = trail(quiet: 0.4)
        let tail = ReleaseTail(trail: paused, rate: rate, releasedAt: 10)
        #expect(waits(tail.step(trail: paused, heardUntil: 9.95, now: 10), ReleaseTail.poll))
        #expect(waits(tail.step(trail: paused, heardUntil: 9.99, now: 10.03), ReleaseTail.poll))
        #expect(tail.step(trail: paused, heardUntil: 10.02, now: 10.06) == .end)
    }

    @Test func aVoiceThatWasStillOnItsWayBringsBackTheFullTail() {
        let paused = trail(quiet: 0.4)
        let tail = ReleaseTail(trail: paused, rate: rate, releasedAt: 10)
        var late = paused
        late.add(1600, level: 0.5)
        #expect(waits(tail.step(trail: late, heardUntil: 10.02, now: 10.05), 0.15))
    }

    @Test func aRecordingWithNoVoiceYetKeepsTheFullTail() {
        let empty = trail(voiced: 0, quiet: 0.5)
        let tail = ReleaseTail(trail: empty, rate: rate, releasedAt: 10)
        #expect(waits(tail.step(trail: empty, heardUntil: 10.1, now: 10), ReleaseTail.full))
    }

    /// The microphone stalled, so the audio from before the release never comes.
    @Test func itNeverOutlastsTheFullTail() {
        let paused = trail(quiet: 0.4)
        let tail = ReleaseTail(trail: paused, rate: rate, releasedAt: 10)
        #expect(waits(tail.step(trail: paused, heardUntil: 9.9, now: 10.195), 0.005))
        #expect(tail.step(trail: paused, heardUntil: 9.9, now: 10.21) == .end)
    }
}
