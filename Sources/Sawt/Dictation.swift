import AppKit
import AVFoundation
import os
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

    private static let previewCheck: TimeInterval = 0.1
    /// Read with `log show --last 10m --predicate 'subsystem == "dev.sawt.app"'`.
    private nonisolated static let log = Logger(subsystem: "dev.sawt.app", category: "timing")

    private(set) var status = Status.needsModel {
        didSet { onStatusChange?() }
    }
    var onStatusChange: (() -> Void)?

    private let hud: StatusHUD
    private let cues: CuePlayer
    private let settings: AppSettings
    let sessions: VoiceSessions
    private let corrections: CorrectionWatch

    /// Everything that touches the engine runs here, one job at a time.
    private let worker = DispatchQueue(label: "sawt.engine", qos: .userInitiated)
    private var engine: SpeechEngine?
    /// Open while the key is held.
    private var recorder: Recorder?
    /// Set up, but off, while a press may still become a hold.
    private var nextRecorder: Recorder?
    /// Where the latest hold's text lands.
    private var landing: Landing?
    /// Released, but still capturing the release tail.
    private var tail: (
        recorder: Recorder, engine: SpeechEngine, landing: Landing, end: DispatchWorkItem, released: TimeInterval
    )?
    private var pendingTranscriptions = 0
    /// Keep delivery in recording order, even if the next draft needs no review.
    private var delivery: Task<Void, Never>?
    private(set) var history = DictationHistory()
    var lastDictation: DictationHistory.Entry? { history.entries.first }
    private let notice = PasteNotice()
    private var pendingNotice: Int?
    private var inserting = false
    private var loadGeneration = 0
    private var example: Task<Void, Never>?
    private var previewWatch: Timer?
    private var schedule = PreviewSchedule()
    /// At most one preview, even on a slow model. New audio supersedes any
    /// intermediate updates we missed while it was running.
    private var previewing: (recorder: Recorder, engine: SpeechEngine, kind: PreviewSchedule.Kind, voiced: Int)?
    /// Parks the model after a period of inactivity.
    private var parking: DispatchWorkItem?
    private let memoryPressure = DispatchSource.makeMemoryPressureSource(
        eventMask: [.normal, .warning, .critical], queue: .main
    )
    private var shortOnMemory = false

    var isBusy: Bool {
        recorder != nil || pendingTranscriptions > 0
    }

    /// The status implied by what is running right now.
    private var currentStatus: Status {
        if recorder != nil { return .listening }
        if pendingTranscriptions > 0 { return .transcribing }
        return engine == nil ? .needsModel : .ready
    }

    init(hud: StatusHUD, cues: CuePlayer, settings: AppSettings, sessions: VoiceSessions = VoiceSessions()) {
        self.sessions = sessions
        self.hud = hud
        self.cues = cues
        self.settings = settings
        corrections = CorrectionWatch(settings: settings)
        cues.onSound = { [weak self] seconds in
            self?.leaveOut(seconds)
        }
        memoryPressure.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.shortOnMemory = !self.memoryPressure.data.intersection([.warning, .critical]).isEmpty
                if self.shortOnMemory { self.parkWhenIdle() }
            }
        }
        memoryPressure.activate()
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
                        self.parkWhenIdle()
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
        case .prepare:
            prepare()
        case .begin:
            begin()
        case .finish:
            finish()
        case .cancel:
            cancel()
        }
    }

    func confirm(_ sample: VoiceSample, reference: String) {
        // Editable fields already have their own watcher. Never count the
        // same correction twice or infer edits from terminal scrollback.
        guard sample.terminal, sessions.enabled, settings.learnsCorrections else { return }
        corrections.learn(LearnedRules.corrections(pasted: sample.text, edited: reference), app: sample.app)
    }

    func previewLiveWords() {
        guard !isBusy else { return }
        notice.dismiss()
        example?.cancel()
        example = WaterDemo.example(on: hud)
    }

    /// Gets the microphone ready without turning it on, so that a press that
    /// becomes a hold starts recording sooner.
    private func prepare() {
        guard recorder == nil, engine != nil, AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
            return
        }
        let next = Recorder()
        nextRecorder = next
        DispatchQueue.global(qos: .userInteractive).async { try? next.prepare() }
        // A tap or a shortcut never uses it.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            MainActor.assumeIsolated {
                if self?.nextRecorder === next { self?.nextRecorder = nil }
            }
        }
    }

    private func begin() {
        example?.cancel()
        example = nil
        // Starting another dictation means the last one's text is done with.
        corrections.check()
        guard recorder == nil else { return }
        // This hold needs the microphone, so the last one's tail ends now.
        endTail()
        guard let engine else {
            fail(status == .loading ? "The model is still loading" : "Choose a model first", for: 2.5)
            return
        }
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
            fail("Allow microphone access for sawt", for: 3)
            return
        }
        // Resolve focus while the microphone opens, before showing any UI.
        let landing = Landing(front: NSWorkspace.shared.frontmostApplication, review: settings.reviewsDictation,
                              learn: sessions.enabled)
        var recorder = nextRecorder ?? Recorder()
        nextRecorder = nil
        let asked = Recorder.now
        do {
            do {
                try recorder.start()
            } catch {
                // The microphone may have changed since the key went down.
                recorder = Recorder()
                try recorder.start()
            }
        } catch {
            fail(error.localizedDescription, for: 3)
            return
        }
        Self.log.notice("microphone on in \(Int((Recorder.now - asked) * 1000)) ms")
        notice.dismiss()
        self.recorder = recorder
        status = .listening
        hud.listen { recorder.level }
        // A brief tone is ignored by the voice detector. Muting records
        // silence over the first word if the speaker starts immediately.
        cues.play(.start, muteMicrophone: false)
        // A parked model loads again while the key is held.
        parking?.cancel()
        worker.async { try? engine.wake() }
        readSurroundings(for: engine, landing: landing)
        schedule = PreviewSchedule()
        let language = settings.language(for: engine.modelID)
        let timer = Timer(timeInterval: Self.previewCheck, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.preview(with: engine, language: language) }
        }
        RunLoop.main.add(timer, forMode: .common)
        previewWatch = timer
    }

    /// Starts finding out where this hold's text lands, and gives the engine
    /// the terms it should expect there once that is known.
    private func readSurroundings(for engine: SpeechEngine, landing: Landing) {
        self.landing = landing
        let useContext = settings.usesScreenContext
        let allowOCR = settings.readsScreenText
        Task { [weak self] in
            let destination = await landing.focus.value
            if destination?.secure == true, self?.landing === landing {
                self?.cancel()
                self?.fail("Dictation is disabled in password fields")
                return
            }
            // A completed check can find no paste target at all. The user
            // can still see their words and choose where to insert them.
            landing.allowsCaptions = destination?.secure != true
            var around = landing.appOnly
            if useContext, let destination, !landing.cancelled {
                around.context = await Task.detached(priority: .userInitiated) {
                    await ScreenReader.snapshot(at: destination, allowOCR: allowOCR) { partial in
                        // Later reads can still help, but never hold up speech.
                        landing.update(Surroundings(context: partial, app: landing.appOnly.app))
                    }
                }.value
            }
            self?.arrived(around, for: landing, engine: engine)
        }
    }

    private func arrived(_ around: Surroundings, for landing: Landing, engine: SpeechEngine) {
        landing.update(around)
        // A later hold has its own; this one's would only drop its previews.
        guard self.landing === landing else { return }
        worker.async { engine.setVocabulary(contextTerms(around)) }
    }

    private func preview(with engine: SpeechEngine, language: String?, releasing: Bool = false) {
        guard let recorder, let landing, previewing == nil else { return }
        // Wait for the password-field check before putting any words on screen.
        let captions = !releasing && settings.showsLiveWords && landing.allowsCaptions
        let trail = recorder.heard.trail
        guard let kind = schedule.next(trail, rate: Recorder.sampleRate, captions: captions, releasing: releasing) else {
            return
        }
        previewing = (recorder, engine, kind, trail.voiced)
        let appliesEdits = settings.appliesEdits
        worker.async { [self] in
            let samples = recorder.snapshot()
            let words: String?
            let settled: Bool
            if captions, kind != .checkpoint {
                let raw = engine.caption(samples, language: language, clean: appliesEdits, paused: kind == .pause)
                settled = raw != nil
                // A pause can return many minutes of text. Only the end
                // is displayed. Keep context fixes out of the audio cache.
                words = raw.flatMap { text in
                    guard !text.isEmpty else { return nil }
                    return fittingContext(in: String(text.suffix(512)), landing.surroundings)
                }
            } else {
                settled = engine.preview(samples, language: language, clean: appliesEdits, checkpoint: kind == .checkpoint)
                words = nil
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.previewing = nil
                    guard self.landing === landing else { return }
                    if kind == .pause, !settled { self.schedule.unsettled() }
                    guard self.settings.showsLiveWords, let words else { return }
                    self.hud.caption(words, settled: kind == .pause)
                }
            }
        }
    }

    private func stopPreviews(for recorder: Recorder, cancelled: Bool) {
        previewWatch?.invalidate()
        previewWatch = nil
        if let previewing, previewing.recorder === recorder,
           cancelled || previewing.kind != .pause || recorder.heard.trail.voiced > previewing.voiced {
            previewing.engine.stopPreviews()
        }
        if cancelled, let engine {
            worker.async { engine.discardPreviews() }
        }
    }

    private func cancel() {
        guard let recorder else { return }
        _ = recorder.stop()
        landing?.cancelled = true
        landing = nil
        self.recorder = nil
        stopPreviews(for: recorder, cancelled: true)
        hud.stopListening(transcribing: pendingTranscriptions > 0)
        cues.play(.notice)
        settle()
    }

    private func finish() {
        guard let recorder, let engine, let landing else { return }
        let released = Recorder.now
        let trail = recorder.heard.trail
        preview(with: engine, language: settings.language(for: engine.modelID), releasing: true)
        self.landing = nil
        self.recorder = nil
        stopPreviews(for: recorder, cancelled: false)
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
        tail = (recorder, engine, landing, end, released)
        follow(ReleaseTail(trail: trail, rate: Recorder.sampleRate, releasedAt: released), of: recorder, to: end)
    }

    /// Keeps recording after the release for as long as `rule` says, then runs `end`.
    private func follow(_ rule: ReleaseTail, of recorder: Recorder, to end: DispatchWorkItem) {
        // A new hold has already ended this tail.
        guard !end.isCancelled else { return }
        let heard = recorder.heard
        switch rule.step(trail: heard.trail, heardUntil: heard.until, now: Recorder.now) {
        case .end:
            end.perform()
        case let .wait(seconds):
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
                MainActor.assumeIsolated { self?.follow(rule, of: recorder, to: end) }
            }
        }
    }

    private func endTail() {
        guard let tail else { return }
        self.tail = nil
        tail.end.cancel()
        let samples = tail.recorder.stop()
        // A late syllable invalidates the pause, including one already in
        // flight when the key came up. Keep every sample for the final pass.
        if let previewing, previewing.recorder === tail.recorder, previewing.kind == .pause,
           tail.recorder.heard.trail.voiced > previewing.voiced {
            previewing.engine.stopPreviews()
        }
        transcribe(samples, with: tail.engine, landing: tail.landing, releasedAt: tail.released)
    }

    private func transcribe(
        _ samples: [Float], with engine: SpeechEngine, landing: Landing, releasedAt released: TimeInterval
    ) {
        let language = settings.language(for: engine.modelID)
        let appliesEdits = settings.appliesEdits
        let formatsLists = settings.formatsLists
        worker.async { [self] in
            let started = Recorder.now
            // The terms set when the screen was read change nothing set again;
            // if it was read too late, or not at all, this hold gets its own here.
            engine.setVocabulary(contextTerms(landing.surroundings))
            let result = Result {
                let raw = try engine.transcribe(samples, language: language, clean: appliesEdits)
                // The field or window may have arrived during transcription.
                let draft = DictationDraft(raw: raw, around: landing.surroundings, appliesEdits: appliesEdits)
                Self.log.debug("heard \(raw.utf16.count) units, draft \(draft.draft.utf16.count) units")
                return draft
            }
            let drafted = Recorder.now
            let seconds = Double(samples.count) / Recorder.sampleRate
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    let previous = self.delivery
                    self.delivery = Task {
                        await previous?.value
                        Self.log.notice("""
                            tail and queue \(Int((started - released) * 1000)) ms, \
                            speech and draft \(Int((drafted - started) * 1000)) ms, \
                            delivery queue \(Int((Recorder.now - drafted) * 1000)) ms
                            """)
                        await self.deliver(result, samples: samples, landing: landing, language: language, formatsLists: formatsLists)
                        Self.log.notice(
                            "\(Int((Recorder.now - released) * 1000)) ms from release to text, \(seconds, format: .fixed(precision: 1)) s recorded"
                        )
                    }
                }
            }
        }
    }

    private func deliver(
        _ result: Result<DictationDraft, Error>, samples: [Float], landing: Landing, language: String?, formatsLists: Bool
    ) async {
        defer {
            pendingTranscriptions -= 1
            if pendingTranscriptions == 0 { delivery = nil }
            settle()
        }
        // A short hold can finish before Accessibility has answered. Wait
        // for that check only, never for the window text or OCR.
        let destination = await landing.focus.value
        guard destination?.secure != true else {
            fail("Dictation is disabled in password fields")
            return
        }
        do {
            let draft = try result.get()
            let started = Recorder.now
            let finished = await draft.finish(
                reviewer: landing.reviewer, language: language, formatsLists: formatsLists
            )
            let ready = Recorder.now
            guard !finished.text.isEmpty else {
                if recorder == nil && pendingTranscriptions == 1 {
                    hud.show("No speech heard", for: 1.5)
                    cues.play(.notice)
                }
                return
            }
            defer {
                Self.log.notice("""
                    \(finished.review, privacy: .public) in \(Int((ready - started) * 1000)) ms, \
                    paste attempt \(Int((Recorder.now - ready) * 1000)) ms
                    """)
            }
            let pasted: Bool
            if let destination {
                pasted = await corrections.paste(finished.text, into: destination)
            } else {
                Self.log.notice("Paste paused: no destination at the start of the hold")
                pasted = false
            }
            if pasted, let destination, landing.learn, sessions.enabled {
                sessions.pasted(VoiceSample(samples: samples, text: finished.text, app: landing.appOnly.app,
                                            terminal: destination.terminalBuffer))
            }
            let id = remember(finished, pasted: pasted)
            if !pasted { pendingNotice = id }
            if recorder == nil && pendingTranscriptions == 1 {
                hud.stopListening(transcribing: false)
                cues.play(pasted ? .success : .notice)
            }
        } catch {
            fail(error.localizedDescription)
        }
    }

    private func remember(_ finished: FinishedDictation, pasted: Bool) -> Int {
        let id = history.remember(
            text: finished.text, raw: finished.raw, review: finished.review, pasted: pasted, at: Date()
        )
        DispatchQueue.main.asyncAfter(deadline: .now() + 300) { [weak self] in
            self?.history.forget(id)
            self?.onStatusChange?()
        }
        return id
    }

    private func offerInsertion(_ id: Int, message: String = "Place your cursor, then click Insert") {
        guard history[id] != nil else { return }
        notice.show(message, insert: { [weak self] in self?.insert(id) }, copy: { [weak self] in self?.copy(id) })
    }

    /// Only an explicit click can choose a new destination. Recheck it
    /// before sending the shortcut, just as for an automatic paste.
    func insert(_ id: Int) {
        guard !inserting, !isBusy, let entry = history[id] else { return }
        inserting = true
        notice.dismiss()
        let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier
        Task {
            defer { inserting = false }
            let destination = await Task.detached(priority: .userInitiated) {
                pid.flatMap { ScreenReader.destination(pid: $0) }
            }.value
            guard !isBusy else { return }
            if let destination, !destination.secure, await corrections.paste(entry.text, into: destination) {
                history.pasted(id)
                onStatusChange?()
                if !isBusy { cues.play(.success) }
            } else if !isBusy {
                offerInsertion(id, message: "Choose another field or copy the text")
            }
        }
    }

    func copy(_ id: Int, original: Bool = false) {
        guard let entry = history[id] else { return }
        notice.dismiss()
        let clipboard = NSPasteboard.general
        clipboard.clearContents()
        if clipboard.setString(original ? entry.raw : entry.text, forType: .string) {
            if !isBusy { hud.show("Copied · Press ⌘V to paste", for: 2) }
        } else if !isBusy {
            offerInsertion(id, message: "Couldn’t copy · Try again")
        }
    }

    /// Says what went wrong on the glass, under the finger, and out loud.
    private func fail(_ message: String, for duration: TimeInterval = 4) {
        example?.cancel()
        if recorder == nil { hud.show(message, for: duration) }
        // An earlier paste can fail while the next hold is already recording.
        // Its error sound would mute part of the new utterance.
        cues.play(.failure, sound: recorder == nil && tail == nil)
    }

    /// Keeps other feedback out of an open microphone.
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
        if !isBusy, let id = pendingNotice {
            pendingNotice = nil
            if let entry = history[id], entry.needsPaste {
                if id == lastDictation?.id {
                    offerInsertion(id)
                } else {
                    let time = entry.date.formatted(date: .omitted, time: .standard)
                    offerInsertion(id, message: "Earlier dictation from \(time)")
                }
            }
        }
        parkWhenIdle()
    }

    /// Starts the wait after which an unused model gives its memory back.
    private func parkWhenIdle() {
        parking?.cancel()
        guard let engine, !isBusy else { return }
        if shortOnMemory {
            worker.async { engine.park() }
            Self.log.notice("idle model parked under memory pressure")
            return
        }
        let idleLimit = sessions.usage.idleLimit(hour: Calendar.current.component(.hour, from: Date()))
        let park = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.isBusy, self.engine === engine else { return }
                self.worker.async { engine.park() }
                Self.log.notice("model parked after \(Int(idleLimit)) s unused")
            }
        }
        parking = park
        DispatchQueue.main.asyncAfter(deadline: .now() + idleLimit, execute: park)
    }
}

/// Where one hold's text lands. It starts with only the app, and gains the
/// text on screen once that has been read.
private final class Landing: @unchecked Sendable {
    let appOnly: Surroundings
    private var around: Surroundings
    private let lock = NSLock()

    let learn: Bool
    let reviewer: LocalReview?
    let focus: Task<PasteDestination?, Never>
    @MainActor var allowsCaptions = false
    @MainActor var cancelled = false

    @MainActor init(front: NSRunningApplication?, review: Bool, learn: Bool) {
        self.learn = learn
        reviewer = review ? LocalReview() : nil
        appOnly = Surroundings(app: front?.bundleIdentifier)
        around = appOnly
        let pid = front?.processIdentifier
        focus = Task.detached(priority: .userInitiated) {
            pid.flatMap { ScreenReader.destination(pid: $0) }
        }
    }

    func update(_ around: Surroundings) {
        lock.withLock { self.around = around }
    }

    /// Context is optional. The destination check before pasting is separate.
    var surroundings: Surroundings {
        lock.withLock { around }
    }
}
