import AppKit
import Testing
@testable import SawtKit

@Suite struct CueSoundTests {
    private func loudness(_ samples: [Float], from start: TimeInterval, for seconds: TimeInterval) -> Float {
        let first = Int(start * CueSound.sampleRate)
        let last = min(Int((start + seconds) * CueSound.sampleRate), samples.count)
        guard first < last else { return 0 }
        return samples[first ..< last].map(abs).max() ?? 0
    }

    @Test(arguments: Cue.allCases)
    func startsAtOnceAndEndsInSilence(_ cue: Cue) throws {
        let samples = CueSound.samples(for: cue)
        let first = try #require(cue.beats.first).note
        #expect(loudness(samples, from: 0, for: CueSound.attack + 0.005) > Float(0.8 * first.level))
        #expect(abs(try #require(samples.last)) < 0.002)
        #expect(Double(samples.count) / CueSound.sampleRate < 1)
    }

    /// Quiet, eased in rather than struck.
    @Test(arguments: Cue.allCases)
    func staysCalm(_ cue: Cue) {
        let samples = CueSound.samples(for: cue)
        let peak = loudness(samples, from: 0, for: 1)
        #expect(peak < 0.15)
        #expect(loudness(samples, from: 0, for: 0.001) < 0.3 * peak)
    }

    /// Every note rises as a drop does, but gently: by at most 0.7 octaves, over
    /// at least 40 ms, so it bloops rather than chirps.
    @Test(arguments: Cue.allCases)
    func everyNoteIsADrip(_ cue: Cue) {
        for note in cue.beats.map(\.note) {
            #expect(note.to > note.from, "\(cue) doesn't rise")
            #expect(log2(note.to / note.from) <= 0.7, "\(cue) rises too far")
            #expect(note.glide >= 0.04, "\(cue) rises too fast")
        }
    }

    /// The rise is heard, not hidden in the fade: the drop is still at a fifth of
    /// its level or more by the time it has risen halfway.
    @Test(arguments: Cue.allCases)
    func theRiseIsHeard(_ cue: Cue) {
        for note in cue.beats.map(\.note) {
            #expect(exp(-(note.glide / 2) / note.ring) >= 0.2, "\(cue) fades before it rises")
        }
    }

    /// Notes overlap as they ring, so each is found as what the cue loses without it:
    /// nothing before its tap, and close to its full level once it has faded in.
    @Test(arguments: Cue.allCases)
    func eachNoteStartsWithItsTap(_ cue: Cue) {
        let all = CueSound.samples(of: cue.beats)
        for (index, beat) in cue.beats.enumerated() {
            var others = cue.beats
            others.remove(at: index)
            let without = CueSound.samples(of: others)
            let note = all.indices.map { all[$0] - ($0 < without.count ? without[$0] : 0) }
            let start = Int((beat.delay * CueSound.sampleRate).rounded())
            let fadedIn = start + Int((CueSound.attack + 0.004) * CueSound.sampleRate)
            #expect(note[..<start].allSatisfy { $0 == 0 }, "\(cue) at \(beat.delay) s starts early")
            let peak = note[start ..< fadedIn].map(abs).max() ?? 0
            #expect(peak > Float(0.7 * beat.note.level), "\(cue) at \(beat.delay) s starts late")
        }
    }

    @Test(arguments: Cue.allCases)
    func theMicrophoneCanHearItForLessThanItRings(_ cue: Cue) {
        let length = CueSound.audibleLength(of: cue)
        let rings = Double(CueSound.samples(for: cue).count) / CueSound.sampleRate
        #expect(length > (cue.beats.last?.delay ?? 0))
        #expect(length < rings)
        // Past it, the sound is too faint to be heard.
        #expect(loudness(CueSound.samples(for: cue), from: length, for: 1) < 0.012)
    }

    @Test func listeningsSoundIsShortSoLittleOfTheRecordingIsLeftOut() {
        #expect(CueSound.audibleLength(of: .start) < 0.12)
    }

    @MainActor @Test(arguments: Cue.allCases)
    func makesAWavFileThatMacOSPlays(_ cue: Cue) throws {
        let samples = CueSound.samples(for: cue)
        let wav = CueSound.wav(samples)
        #expect(wav.prefix(4) == Data("RIFF".utf8))
        #expect(wav.count == 44 + samples.count * 2)
        let sound = try #require(NSSound(data: wav))
        #expect(abs(sound.duration - Double(samples.count) / CueSound.sampleRate) < 0.01)
    }
}

@Suite struct QuietSpansTests {
    /// Ten samples at 10 per second, heard from `start`, after `spans`.
    private func silenced(_ spans: [(Double, Double)], start: Double = 0) -> [Float] {
        var quiet = QuietSpans()
        for (from, to) in spans {
            quiet.add(from: from, to: to)
        }
        var samples = [Float](repeating: 1, count: 10)
        samples.withUnsafeMutableBufferPointer { quiet.silence($0, heardAt: start, rate: 10) }
        return samples
    }

    @Test func zeroesWhatFallsInASpanAndKeepsTheRest() {
        #expect(silenced([(0.2, 0.45)]) == [1, 1, 0, 0, 0, 1, 1, 1, 1, 1])
    }

    @Test func aSpanCanStartBeforeTheSamplesOrEndAfterThem() {
        #expect(silenced([(-1, 0.15)]) == [0, 0, 1, 1, 1, 1, 1, 1, 1, 1])
        #expect(silenced([(0.75, 3)]) == [1, 1, 1, 1, 1, 1, 1, 1, 0, 0])
        #expect(silenced([(10, 11)], start: 10.5) == [0, 0, 0, 0, 0, 0, 1, 1, 1, 1])
    }

    @Test func leavesSamplesOutsideEverySpanAlone() {
        #expect(silenced([(5, 6), (-3, -2)]) == [Float](repeating: 1, count: 10))
        #expect(silenced([]) == [Float](repeating: 1, count: 10))
    }

    @Test func aSpanReachesIntoTheNextBufferAndIsThenForgotten() {
        var quiet = QuietSpans()
        quiet.add(from: 0.5, to: 1.25)
        var first = [Float](repeating: 1, count: 10)
        var second = [Float](repeating: 1, count: 10)
        var third = [Float](repeating: 1, count: 10)
        first.withUnsafeMutableBufferPointer { quiet.silence($0, heardAt: 0, rate: 10) }
        second.withUnsafeMutableBufferPointer { quiet.silence($0, heardAt: 1, rate: 10) }
        third.withUnsafeMutableBufferPointer { quiet.silence($0, heardAt: 0.9, rate: 10) }
        #expect(first == [1, 1, 1, 1, 1, 0, 0, 0, 0, 0])
        #expect(second == [0, 0, 0, 1, 1, 1, 1, 1, 1, 1])
        // Gone once a buffer has passed it, even for a late buffer from before.
        #expect(third == [Float](repeating: 1, count: 10))
    }
}
