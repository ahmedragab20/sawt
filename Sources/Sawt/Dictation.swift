import AppKit
import AVFoundation
import SawtKit

/// Runs one dictation: record while the key is held, transcribe, paste.
@MainActor
final class Dictation {
    enum Status: Equatable {
        case needsModel
        case loading
        case ready
        case listening
        case transcribing
        case failed(String)
    }

    /// Keeps recording briefly after release, so the last word isn't clipped.
    private static let releaseTail: TimeInterval = 0.2

    private(set) var status = Status.needsModel {
        didSet { onStatusChange?() }
    }
    var onStatusChange: (() -> Void)?

    private let hud: StatusHUD
    private let cues: CuePlayer
    private let settings: AppSettings
    /// Everything that touches the engine runs here, one job at a time.
    private let worker = DispatchQueue(label: "sawt.engine", qos: .userInitiated)
    private var engine: SpeechEngine?
    /// Open while the key is held.
    private var recorder: Recorder?
    /// Released, but still capturing the release tail.
    private var tail: (recorder: Recorder, engine: SpeechEngine, end: DispatchWorkItem)?
    private var pendingTranscriptions = 0
    private var loadGeneration = 0

    private var isBusy: Bool {
        recorder != nil || pendingTranscriptions > 0
    }

    /// The status implied by what is running right now.
    private var currentStatus: Status {
        if recorder != nil { return .listening }
        if pendingTranscriptions > 0 { return .transcribing }
        return engine == nil ? .needsModel : .ready
    }

    init(hud: StatusHUD, cues: CuePlayer, settings: AppSettings) {
        self.hud = hud
        self.cues = cues
        self.settings = settings
        cues.onSound = { [weak self] seconds in
            self?.leaveOut(seconds)
        }
    }

    /// Loads `id` to replace the current model. The old one stays in place until
    /// the new one is ready, or for good if loading fails, but dictation queues
    /// behind the load on `worker`. Only the latest request completes. `announce`
    /// marks a load that worked with a cue; a failure always shows.
    func load(_ id: String, announce: Bool = true, completion: @escaping @MainActor (Error?) -> Void) {
        loadGeneration += 1
        let generation = loadGeneration
        status = .loading
        worker.async { [self] in
            let result = Result { try SpeechEngine(modelID: id) }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard generation == self.loadGeneration else { return }
                    switch result {
                    case let .success(engine):
                        // Freeing a large model can take a moment.
                        let previous = self.engine
                        self.engine = engine
                        self.worker.async { _ = previous }
                        self.status = self.currentStatus
                        if announce { self.cues.play(.success) }
                        completion(nil)
                    case let .failure(error):
                        let message = error.localizedDescription
                        self.status = self.engine == nil ? .failed(message) : self.currentStatus
                        self.fail(message)
                        completion(error)
                    }
                }
            }
        }
    }

    /// `begin` comes only once the key has been held, so taps and ⌥ shortcuts
    /// never reach the microphone or the pill.
    func handle(_ action: HoldGesture.Action) {
        switch action {
        case .begin:
            begin()
        case .finish:
            finish()
        case .cancel:
            cancel()
        }
    }

    private func begin() {
        guard recorder == nil else { return }
        // This hold needs the microphone, so the last one's tail ends now.
        endTail()
        guard engine != nil else {
            fail(status == .loading ? "The model is still loading" : "Choose a model first", for: 2.5)
            return
        }
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
            fail("Allow microphone access for sawt", for: 3)
            return
        }
        let recorder = Recorder()
        do {
            try recorder.start()
        } catch {
            fail(error.localizedDescription, for: 3)
            return
        }
        self.recorder = recorder
        status = .listening
        hud.listen { recorder.level }
        cues.play(.start)
    }

    private func cancel() {
        guard let recorder else { return }
        _ = recorder.stop()
        self.recorder = nil
        hud.stopListening(transcribing: pendingTranscriptions > 0)
        cues.play(.notice)
        settle()
    }

    private func finish() {
        guard let recorder, let engine else { return }
        self.recorder = nil
        hud.transcribing()
        // The tap comes now, and the sound once the microphone has closed, so
        // that the tail doesn't record it.
        cues.play(.step, sound: false)
        status = .transcribing
        pendingTranscriptions += 1
        let end = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.endTail()
                self.cues.play(.step, haptic: false)
            }
        }
        tail = (recorder, engine, end)
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.releaseTail, execute: end)
    }

    private func endTail() {
        guard let tail else { return }
        self.tail = nil
        tail.end.cancel()
        transcribe(tail.recorder.stop(), with: tail.engine)
    }

    private func transcribe(_ samples: [Float], with engine: SpeechEngine) {
        let language = settings.language(for: engine.modelID)
        let formatsLists = settings.formatsLists
        worker.async { [self] in
            let result = Result {
                let text = try engine.transcribe(samples, language: language)
                return formatsLists ? formattingLists(in: text) : text
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.deliver(result)
                }
            }
        }
    }

    private func deliver(_ result: Result<String, Error>) {
        pendingTranscriptions -= 1
        switch result {
        // A take that lands during the next hold stays out of its way, on the glass and under the finger.
        case let .success(text) where text.isEmpty:
            if !isBusy {
                hud.show("No speech heard", for: 1.5)
                cues.play(.notice)
            }
        case let .success(text):
            Paster.paste(text)
            // Takes the bead away, not an earlier take's error.
            if !isBusy {
                hud.stopListening(transcribing: false)
                cues.play(.success)
            }
        case let .failure(error):
            fail(error.localizedDescription)
        }
        settle()
    }

    /// Says what went wrong on the glass, under the finger, and out loud.
    private func fail(_ message: String, for duration: TimeInterval = 4) {
        hud.show(message, for: duration)
        cues.play(.failure)
    }

    /// Keeps sawt's own sounds out of what the microphone records, as `seconds`
    /// of silence from now. Users start speaking once they've heard the cue, so
    /// the start's sound costs no words.
    private func leaveOut(_ seconds: TimeInterval) {
        // Allows for the speaker's and the microphone's delays.
        let span = seconds + 0.05
        recorder?.mute(for: span)
        tail?.recorder.mute(for: span)
    }

    /// A load in progress or a failed one keeps its status until it's replaced.
    private func settle() {
        switch status {
        case .listening, .transcribing:
            status = currentStatus
        default:
            break
        }
    }
}
