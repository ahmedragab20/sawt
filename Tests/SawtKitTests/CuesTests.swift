import AppKit
import Testing
@testable import SawtKit

/// A trackpad and a speaker that write down what they play, and a clock a test moves by hand.
@MainActor
private final class Senses: CueSpeaker {
    enum Sound: Equatable {
        case played(Cue)
        case stopped
    }

    private(set) var felt: [(tap: NSHapticFeedbackManager.FeedbackPattern, at: TimeInterval)] = []
    private(set) var heard: [Sound] = []
    private(set) var leftOut: [TimeInterval] = []
    private var now: TimeInterval = 0
    private var pending: [(due: TimeInterval, work: @MainActor () -> Void)] = []
    var hapticsOn = true
    var soundsOn = true

    lazy var player: CuePlayer = {
        let player = CuePlayer(
            haptics: { [unowned self] in hapticsOn },
            sounds: { [unowned self] in soundsOn },
            speaker: self,
            perform: { [unowned self] in felt.append(($0, now)) },
            schedule: { [unowned self] delay, work in pending.append((now + delay, work)) }
        )
        player.onSound = { [unowned self] in leftOut.append($0) }
        return player
    }()

    var taps: [NSHapticFeedbackManager.FeedbackPattern] { felt.map(\.tap) }
    var played: [Cue] {
        heard.compactMap { if case let .played(cue) = $0 { cue } else { nil } }
    }

    func play(_ cue: Cue) { heard.append(.played(cue)) }
    func stop() { heard.append(.stopped) }

    func advance(by seconds: TimeInterval) {
        let end = now + seconds
        while let next = pending.indices.filter({ pending[$0].due <= end }).min(by: { pending[$0].due < pending[$1].due }) {
            let (due, work) = pending.remove(at: next)
            now = due
            work()
        }
        now = end
    }
}

@MainActor
@Suite struct CuesTests {
    @Test(arguments: Cue.allCases)
    func playsEveryTapOnTimeAndItsSound(_ cue: Cue) {
        let senses = Senses()
        senses.player.play(cue)
        senses.advance(by: 1)
        #expect(senses.taps == cue.beats.map(\.tap))
        #expect(senses.felt.map(\.at) == cue.beats.map(\.delay))
        #expect(senses.played == [cue])
    }

    @Test func eachMomentFeelsAndSoundsDifferent() {
        let taps = Cue.allCases.map { $0.beats.map(\.tap) }
        let notes = Cue.allCases.map { $0.beats.map(\.note) }
        for index in Cue.allCases.indices {
            #expect(!taps[(index + 1)...].contains(taps[index]), "\(Cue.allCases[index]) feels like another cue")
            #expect(!notes[(index + 1)...].contains(notes[index]), "\(Cue.allCases[index]) sounds like another cue")
        }
    }

    @Test(arguments: Cue.allCases)
    func beatsAreFeltApartAndEndQuickly(_ cue: Cue) {
        let delays = cue.beats.map(\.delay)
        #expect(delays.first == 0)
        for (earlier, later) in zip(delays, delays.dropFirst()) {
            #expect(later - earlier >= Cue.shortestGap - 1e-9)
        }
        #expect((delays.last ?? 0) <= Cue.longestRun)
    }

    @Test func listeningStartsWithOneFirmClickAndOneDrop() {
        let beats = Cue.start.beats
        #expect(beats.map(\.tap) == [.levelChange])
        #expect(beats.allSatisfy { $0.note.to > $0.note.from })
    }

    /// Each of failure's drops is lower than the last, and success's second is higher.
    @Test func failureFallsAndSuccessRises() {
        let failure = Cue.failure.beats.map(\.note.from)
        #expect(failure.count == 3)
        #expect(failure == failure.sorted(by: >))
        let success = Cue.success.beats.map(\.note.from)
        #expect(success == success.sorted())
    }

    @Test func aNewCueCutsOffTheRestOfTheLast() {
        let senses = Senses()
        senses.player.play(.failure)
        senses.advance(by: 0.05)
        senses.player.play(.start)
        senses.advance(by: 1)
        #expect(senses.taps == [.generic, .levelChange])
        #expect(senses.heard == [.stopped, .played(.failure), .stopped, .played(.start)])
    }

    @Test func soundsOffStillTaps() {
        let senses = Senses()
        senses.soundsOn = false
        senses.player.play(.success)
        senses.advance(by: 1)
        #expect(senses.taps == [.alignment, .levelChange])
        #expect(senses.played.isEmpty)
        #expect(senses.leftOut.isEmpty)
    }

    @Test func theListeningCueCanPlayWithoutErasingSpeech() {
        let senses = Senses()
        senses.player.play(.start, muteMicrophone: false)
        #expect(senses.played == [.start])
        #expect(senses.taps == [.levelChange])
        #expect(senses.leftOut.isEmpty)
    }

    @Test func hapticsOffStillSounds() {
        let senses = Senses()
        senses.hapticsOn = false
        senses.player.play(.success)
        senses.advance(by: 1)
        #expect(senses.felt.isEmpty)
        #expect(senses.played == [.success])
    }

    @Test func eitherHalfCanBeLeftOut() {
        let senses = Senses()
        senses.player.play(.step, sound: false)
        #expect(senses.taps == [.alignment])
        #expect(senses.played.isEmpty)
        senses.player.play(.step, haptic: false)
        #expect(senses.taps == [.alignment])
        #expect(senses.played == [.step])
    }

    @Test func playsNothingWhenBothAreOff() {
        let senses = Senses()
        senses.hapticsOn = false
        senses.soundsOn = false
        for cue in Cue.allCases {
            senses.player.play(cue)
        }
        senses.advance(by: 1)
        #expect(senses.felt.isEmpty)
        #expect(senses.played.isEmpty)
    }

    @Test func turningOffMidwayStillCutsOffWhatWasPlaying() {
        let senses = Senses()
        senses.player.play(.failure)
        senses.hapticsOn = false
        senses.soundsOn = false
        senses.player.play(.start)
        senses.advance(by: 1)
        #expect(senses.taps == [.generic])
        #expect(senses.heard.last == .stopped)
    }

    @Test(arguments: Cue.allCases)
    func saysHowLongTheMicrophoneCouldHearEachSound(_ cue: Cue) {
        let senses = Senses()
        senses.player.play(cue)
        #expect(senses.leftOut == [CueSound.audibleLength(of: cue)])
    }
}
