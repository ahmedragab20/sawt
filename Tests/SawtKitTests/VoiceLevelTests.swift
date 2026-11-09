import Foundation
import Testing
@testable import SawtKit

@Suite struct VoiceLevelTests {
    private func tone(amplitude: Float) -> [Float] {
        (0..<1600).map { amplitude * sin(Float($0) * 0.2) }
    }

    @Test func silenceIsZero() {
        #expect(VoiceLevel.normalized([Float]()) == 0)
        #expect(VoiceLevel.normalized([Float](repeating: 0, count: 100)) == 0)
    }

    @Test func roomNoiseIsZero() {
        #expect(VoiceLevel.normalized(tone(amplitude: 0.002)) == 0)
    }

    @Test func speechLandsBetweenTheEnds() {
        let level = VoiceLevel.normalized(tone(amplitude: 0.05))
        #expect(level > 0.4 && level < 0.8)
    }

    @Test func aFullSignalCapsAtOne() {
        #expect(VoiceLevel.normalized(tone(amplitude: 1)) == 1)
    }

    @Test func louderIsNeverLower() {
        let levels = [0.004, 0.01, 0.03, 0.08].map { VoiceLevel.normalized(tone(amplitude: $0)) }
        #expect(levels == levels.sorted())
        #expect(Set(levels).count == levels.count)
    }

    @Test func aBadSampleCannotBreakTheMeter() {
        #expect(VoiceLevel.normalized([Float.nan, 0.1]) == 0)
    }
}

@Suite struct VoiceTrailTests {
    @Test func quietGrowsAfterTheVoiceStops() {
        var trail = VoiceTrail()
        trail.add(1600, level: 0.6)
        #expect(trail.quiet(at: 16000) == 0)
        trail.add(1600, level: 0)
        trail.add(1600, level: 0.05)
        #expect(trail.quiet(at: 16000) == 0.2)
        #expect(trail.voiced == 1600)
        #expect(trail.samples == 4800)
    }

    @Test func aVoiceEndsTheQuiet() {
        var trail = VoiceTrail()
        trail.add(1600, level: 0)
        trail.add(1600, level: 0.3)
        #expect(trail.quiet(at: 16000) == 0)
        #expect(trail.voiced == 3200)
    }

    @Test func aRecordingWithNoVoiceIsAllQuiet() {
        var trail = VoiceTrail()
        #expect(trail.quiet(at: 16000) == 0)
        trail.add(8000, level: 0)
        #expect(trail.quiet(at: 16000) == 0.5)
        #expect(trail.voiced == 0)
    }

    @Test func roomNoiseAtTheFloorIsNotAVoice() {
        var trail = VoiceTrail()
        trail.add(1600, level: VoiceTrail.floor)
        #expect(trail.voiced == 0)
    }
}

@Suite struct LevelFollowerTests {
    @Test func risesFasterThanItFalls() {
        var rising = LevelFollower()
        let up = rising.follow(1, over: 0.05)

        var falling = LevelFollower()
        _ = falling.follow(1, over: 2)
        let down = 1 - falling.follow(0, over: 0.05)

        #expect(up > down * 1.5)
    }

    @Test func landsOnASteadyLevel() {
        var follower = LevelFollower()
        for _ in 0..<120 {
            _ = follower.follow(0.6, over: 1.0 / 60)
        }
        #expect(abs(follower.value - 0.6) < 0.001)
    }

    @Test func theFrameRateDoesNotChangeTheResponse() {
        var slow = LevelFollower()
        var fast = LevelFollower()
        for _ in 0..<6 {
            _ = slow.follow(1, over: 1.0 / 60)
        }
        for _ in 0..<12 {
            _ = fast.follow(1, over: 1.0 / 120)
        }
        #expect(abs(slow.value - fast.value) < 0.001)
    }
}
