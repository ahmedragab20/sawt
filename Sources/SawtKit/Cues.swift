import AppKit

/// How sawt tells you what happened without your looking: a tap on a Force Touch
/// trackpad and drops of water for each kind of moment. A Mac plays the taps only
/// while a finger rests on its trackpad, and plays none without one.
///
/// Every sound is made of drips: a soft tone whose pitch rises as it fades, the
/// "bloop" of a drop falling into still water. Smaller drops sound higher. They're
/// kept calm: quiet, eased in, and rising gently, never chirping.
public enum Cue: CaseIterable, Sendable {
    /// Something began, like the microphone turning on: a firm click, one drop.
    case start
    /// A step on the way, like the microphone closing: a light tick, a smaller, quieter droplet.
    case step
    /// It worked, like text landing: a tick then a firm click, a drop and the lighter one it throws up.
    case success
    /// Nothing happened, by choice or by chance, like a cancel or silence: a soft tap, one slow, low drop.
    case notice
    /// It didn't work, or sawt needs something first: three quick taps, three drops, each lower.
    case failure

    /// A drop of water: a sine whose pitch rises from `from` to `to`, in hertz,
    /// over `glide` seconds, while it dies away by a factor of e every `ring`
    /// seconds from a peak of `level`, out of 1.
    public struct Note: Equatable, Sendable {
        public var from: Double
        public var to: Double
        public var glide: TimeInterval
        public var ring: TimeInterval
        public var level: Double
    }

    /// One beat of a cue: a tap and a note together.
    public struct Beat: Equatable, Sendable {
        public var tap: NSHapticFeedbackManager.FeedbackPattern
        public var note: Note
        /// Seconds after the first beat.
        public var delay: TimeInterval
    }

    /// Beats stay at least this far apart, so each one is felt on its own.
    public static let shortestGap: TimeInterval = 0.08
    /// The last beat comes within this, so a cue stays tied to the moment it marks.
    public static let longestRun: TimeInterval = 0.2

    public var beats: [Beat] {
        switch self {
        // Short, so the microphone, which is already on, leaves out little.
        case .start: [
                Beat(tap: .levelChange, note: Note(from: 600, to: 960, glide: 0.05, ring: 0.035, level: 0.11), delay: 0),
            ]
        case .step: [
                Beat(tap: .alignment, note: Note(from: 880, to: 1320, glide: 0.04, ring: 0.03, level: 0.06), delay: 0),
            ]
        case .success: [
                Beat(tap: .alignment, note: Note(from: 560, to: 880, glide: 0.05, ring: 0.04, level: 0.09), delay: 0),
                Beat(tap: .levelChange, note: Note(from: 780, to: 1250, glide: 0.05, ring: 0.06, level: 0.08), delay: 0.09),
            ]
        case .notice: [
                Beat(tap: .generic, note: Note(from: 400, to: 560, glide: 0.06, ring: 0.05, level: 0.08), delay: 0),
            ]
        case .failure: [
                Beat(tap: .generic, note: Note(from: 520, to: 740, glide: 0.05, ring: 0.04, level: 0.08), delay: 0),
                Beat(tap: .generic, note: Note(from: 430, to: 610, glide: 0.05, ring: 0.04, level: 0.08), delay: 0.08),
                Beat(tap: .generic, note: Note(from: 350, to: 500, glide: 0.05, ring: 0.05, level: 0.08), delay: 0.16),
            ]
        }
    }
}

/// Plays a cue's sound, cutting off whatever cue sound is still ringing.
@MainActor
public protocol CueSpeaker: AnyObject {
    func play(_ cue: Cue)
    func stop()
}

/// Each cue's sound, made once from `CueSound` and played with `NSSound`.
@MainActor
public final class CueSounds: CueSpeaker {
    private var sounds: [Cue: NSSound] = [:]
    private var playing: NSSound?

    public init() {
        for cue in Cue.allCases {
            sounds[cue] = NSSound(data: CueSound.wav(CueSound.samples(for: cue)))
        }
    }

    public func play(_ cue: Cue) {
        stop()
        playing = sounds[cue]
        playing?.play()
    }

    public func stop() {
        playing?.stop()
        playing = nil
    }
}

/// Plays one cue at a time: a new one cuts off what's left of the last, so a
/// failure's taps never run into the click of the next hold.
@MainActor
public final class CuePlayer {
    public typealias Perform = @MainActor (NSHapticFeedbackManager.FeedbackPattern) -> Void
    public typealias Schedule = @MainActor (TimeInterval, @escaping @MainActor () -> Void) -> Void

    private let hapticsOn: @MainActor () -> Bool
    private let soundsOn: @MainActor () -> Bool
    private let speaker: any CueSpeaker
    private let perform: Perform
    private let schedule: Schedule
    private var generation = 0
    /// Told, just before a sound plays, for how long a microphone could hear it,
    /// so a recording can leave it out.
    public var onSound: (@MainActor (TimeInterval) -> Void)?

    /// `speaker`, `perform` and `schedule` are here so a test can hear the
    /// sounds, feel the taps and run the clock.
    public init(
        haptics hapticsOn: @escaping @MainActor () -> Bool = { true },
        sounds soundsOn: @escaping @MainActor () -> Bool = { true },
        speaker: (any CueSpeaker)? = nil,
        perform: Perform? = nil,
        schedule: Schedule? = nil
    ) {
        self.hapticsOn = hapticsOn
        self.soundsOn = soundsOn
        self.speaker = speaker ?? CueSounds()
        self.perform = perform ?? { pattern in
            NSHapticFeedbackManager.defaultPerformer.perform(pattern, performanceTime: .now)
        }
        self.schedule = schedule ?? { delay, work in
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                MainActor.assumeIsolated { work() }
            }
        }
    }

    /// `haptic` and `sound` false leave that half out, for a moment that has
    /// to be marked in two places.
    public func play(_ cue: Cue, haptic: Bool = true, sound: Bool = true) {
        generation += 1
        speaker.stop()
        if sound, soundsOn() {
            onSound?(CueSound.audibleLength(of: cue))
            speaker.play(cue)
        }
        guard haptic, hapticsOn() else { return }
        let generation = generation
        for beat in cue.beats {
            guard beat.delay > 0 else {
                perform(beat.tap)
                continue
            }
            schedule(beat.delay) { [weak self] in
                guard let self, self.generation == generation else { return }
                self.perform(beat.tap)
            }
        }
    }
}
