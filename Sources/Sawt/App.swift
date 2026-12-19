import AppKit
import AVFoundation
import CSawt
import QuartzCore
import SawtKit

@main
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private static var retained: AppDelegate?

    private let settings = AppSettings()
    private let hud = StatusHUD()
    private lazy var cues = CuePlayer(
        haptics: { [settings] in settings.playsHaptics },
        sounds: { [settings] in settings.playsSounds }
    )
    private var dictation: Dictation!
    private var library: ModelLibrary!
    private var modelsWindow: ModelsWindowController!
    private var statusMenu: StatusMenu!
    private var keys: HoldKeyMonitor!
    private var accessWatcher: Timer?

    static func main() {
        // ggml keeps a model's GPU memory resident with a thread that wakes every
        // 5 ms for the rest of the app's life, about 160 times a second at idle.
        // Dictation measured no slower without it. Set before any other thread starts.
        setenv("GGML_METAL_NO_RESIDENCY", "1", 1)
        sawt_disable_engine_logs()
        if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--transcribe-file" {
            SmokeTest.run(wav: CommandLine.arguments[2])
        }
        if CommandLine.arguments.dropFirst() == ["--review"] {
            let extraReview = AppSettings().reviewsDictation
            Task.detached { await SmokeTest.review(extraReview: extraReview) }
            dispatchMain()
        }
        if CommandLine.arguments.count >= 2, CommandLine.arguments[1] == "--water-demo" {
            WaterDemo.run(plain: CommandLine.arguments.contains("plain"), wordsOnly: CommandLine.arguments.contains("words"))
        }
        let app = NSApplication.shared
        let delegate = AppDelegate()
        retained = delegate
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        dictation = Dictation(hud: hud, cues: cues, settings: settings)
        library = ModelLibrary(settings: settings, dictation: dictation, cues: cues)
        let comparison = VoiceComparison(dictation: dictation, library: library, settings: settings)
        modelsWindow = ModelsWindowController(library: library) { comparison.show() }
        statusMenu = StatusMenu(
            dictation: dictation, library: library, settings: settings, cues: cues, comparison: comparison
        ) { [weak self] in
            self?.modelsWindow.show()
        }
        dictation.onStatusChange = { [weak self] in
            self?.statusMenu.update()
        }
        keys = HoldKeyMonitor { [weak self] action in
            guard !comparison.isRecording else { return }
            self?.dictation.handle(action)
        }

        requestAccess()
        loadSavedModel()
    }

    /// Skips C++ static destructors: ggml's aborts while a model is loaded, and
    /// a transcription may still be running. Nothing here needs flushing, and
    /// an unfinished download resumes from its partial file.
    func applicationWillTerminate(_ notification: Notification) {
        _exit(0)
    }

    private func loadSavedModel() {
        let installed = library.models.filter(\.installed)
        let saved = settings.selectedModel.flatMap { id in installed.first { $0.id == id } }
        let preferred = installed.first { $0.id == library.defaultModel }
        if let model = saved ?? preferred ?? installed.first {
            // Nobody asked for this one, so it loads without a sound or a tap.
            library.use(model.id, announce: false)
        } else {
            settings.selectedModel = nil
            modelsWindow.show()
        }
    }

    /// Asks for both permissions, and starts the key monitor as soon as
    /// Accessibility is granted, without needing a restart.
    private func requestAccess() {
        if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
            AVCaptureDevice.requestAccess(for: .audio) { _ in }
        }
        if keys.start() { return }
        let prompt = "AXTrustedCheckOptionPrompt" as CFString
        AXIsProcessTrustedWithOptions([prompt: true] as CFDictionary)
        accessWatcher = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.keys.start() else { return }
                self.accessWatcher?.invalidate()
                self.accessWatcher = nil
            }
        }
    }
}

/// `Sawt --transcribe-file clip.wav`: proves the app binary can load the
/// selected model and transcribe, with no microphone or permissions involved.
enum SmokeTest {
    /// Replay one JSON object per line through the real post-processing path
    /// without recording, reading any windows, or touching the clipboard.
    static func review(extraReview: Bool) async -> Never {
        struct Example: Decodable {
            let text: String
            let screen: String?
            let app: String?
            let language: String?
            let extraReview: Bool?
        }
        struct Output: Encodable {
            let draft: String
            let text: String
            let review: String
            let milliseconds: Int
        }
        do {
            while let line = readLine() {
                let example = try JSONDecoder().decode(Example.self, from: Data(line.utf8))
                let start = Date()
                let reviewer = (example.extraReview ?? extraReview) ? LocalReview() : nil
                var around = Surroundings(app: example.app)
                around.context.visible = String((example.screen ?? "").suffix(8000))
                let draft = DictationDraft(raw: example.text, around: around, appliesEdits: true)
                let result = await draft.finish(reviewer: reviewer, language: example.language, formatsLists: true)
                let output = Output(
                    draft: draft.draft, text: result.text, review: result.review,
                    milliseconds: Int(Date().timeIntervalSince(start) * 1000)
                )
                FileHandle.standardOutput.write(try JSONEncoder().encode(output) + Data([10]))
            }
            exit(0)
        } catch {
            FileHandle.standardError.write(Data("error: \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }

    @MainActor static func run(wav path: String) -> Never {
        do {
            print(try transcribe(path))
            exit(0)
        } catch {
            FileHandle.standardError.write(Data("error: \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }

    /// Separate so the engine is freed before `exit`, which ggml requires.
    @MainActor private static func transcribe(_ path: String) throws -> String {
        let listing = try ModelStore.catalog()
        let saved = UserDefaults.standard.string(forKey: "selectedModel")
        let installed = listing.models.filter(\.installed)
        guard let model = installed.first(where: { $0.id == saved }) ?? installed.first else {
            throw CoreError(message: "no model is downloaded")
        }
        let file = try AVAudioFile(forReading: URL(fileURLWithPath: path))
        let format = file.processingFormat
        guard format.sampleRate == 16_000, format.channelCount == 1,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(file.length))
        else { throw CoreError(message: "need a 16 kHz mono file") }
        try file.read(into: buffer)
        let samples = Array(UnsafeBufferPointer(start: buffer.floatChannelData?[0], count: Int(buffer.frameLength)))
        let engine = try SpeechEngine(modelID: model.id)
        let settings = AppSettings()
        let language = settings.language(for: model.id)
        let clean = settings.appliesEdits
        let heard = try engine.transcribe(samples, language: language, clean: clean)
        // What dictation also relies on: a parked model wakes by itself, and a
        // preview of the recording changes nothing that is heard.
        engine.park()
        engine.preview(samples, language: language, clean: clean)
        guard try engine.transcribe(samples, language: language, clean: clean) == heard else {
            throw CoreError(message: "a parked model or a preview changed what was heard")
        }
        let text = clean ? applyingEdits(in: heard) : heard
        return settings.formatsLists ? formattingLists(in: text) : text
    }
}

/// `Sawt --water-demo [plain]`: plays the pill's states over whatever is on
/// screen, with their sounds and haptics, with no microphone or model. `plain`
/// shows the frost used on systems without the water's layers.
@MainActor
enum WaterDemo {
    /// A silent preview from the menu, or the same sequence with cues from the CLI.
    /// A real hold can interrupt the example at any point.
    static func example(on hud: StatusHUD, cues: CuePlayer? = nil) -> Task<Void, Never> {
        // A syllable at a time, including the little pause before Friday.
        let beats = [(0.32, 0.64), (0.70, 0.88), (1.11, 0.42), (1.38, 0.3),
                     (1.65, 0.91), (1.93, 0.54), (2.5, 0.57), (2.91, 1.0), (3.23, 0.7)]
        let started = CACurrentMediaTime()
        hud.listen {
            let time = CACurrentMediaTime() - started
            let voice = beats.reduce(0.0) { peak, beat in
                max(peak, beat.1 * max(0, 1 - abs(time - beat.0) / 0.18))
            }
            return Float(voice)
        }
        cues?.play(.start)
        return Task {
            do {
                var phrase = ""
                for (word, delay) in [("Let’s", 570), ("meet", 390), ("by", 380), ("the", 250),
                                      ("water", 530), ("on", 600), ("Friday.", 690)] {
                    try await Task.sleep(for: .milliseconds(delay))
                    phrase = phrase.isEmpty ? word : phrase + " " + word
                    hud.caption(phrase)
                }
                try await Task.sleep(for: .milliseconds(900))
                hud.transcribing()
                cues?.play(.step)
                try await Task.sleep(for: .milliseconds(780))
                hud.hide()
                cues?.play(.success)
            } catch { return }
        }
    }

    static func run(plain: Bool, wordsOnly: Bool) -> Never {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let hud = StatusHUD(plain: plain)
        let cues = CuePlayer()
        Task {
            await example(on: hud, cues: wordsOnly ? nil : cues).value
            try await Task.sleep(for: .milliseconds(800))
            if wordsOnly { exit(0) }
            hud.show("No speech heard", for: 2.5)
            cues.play(.notice)
            try await Task.sleep(for: .seconds(3.5))
            hud.show("Allow microphone access for sawt", for: 2.5)
            cues.play(.failure)
            try await Task.sleep(for: .seconds(3.3))
            exit(0)
        }
        app.run()
        exit(0)
    }
}
