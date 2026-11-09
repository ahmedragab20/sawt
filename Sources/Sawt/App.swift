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
        if CommandLine.arguments.count >= 2, CommandLine.arguments[1] == "--water-demo" {
            WaterDemo.run(plain: CommandLine.arguments.contains("plain"))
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
        modelsWindow = ModelsWindowController(library: library)
        statusMenu = StatusMenu(dictation: dictation, library: library, settings: settings, cues: cues) { [weak self] in
            self?.modelsWindow.show()
        }
        dictation.onStatusChange = { [weak self] in
            self?.statusMenu.update()
        }
        keys = HoldKeyMonitor { [weak self] action in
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
    static func run(wav path: String) -> Never {
        do {
            print(try transcribe(path))
            exit(0)
        } catch {
            FileHandle.standardError.write(Data("error: \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }

    /// Separate so the engine is freed before `exit`, which ggml requires.
    private static func transcribe(_ path: String) throws -> String {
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
        let language = model.effectiveLanguage(saved: nil)
        let heard = try engine.transcribe(samples, language: language)
        // What dictation also relies on: a parked model wakes by itself, and a
        // preview of the recording changes nothing that is heard.
        engine.park()
        engine.preview(samples, language: language)
        guard try engine.transcribe(samples, language: language) == heard else {
            throw CoreError(message: "a parked model or a preview changed what was heard")
        }
        return formattingLists(in: applyingEdits(in: heard))
    }
}

/// `Sawt --water-demo [plain]`: plays the pill's states over whatever is on
/// screen, with their sounds and haptics, with no microphone or model. `plain`
/// shows the frost used on systems without the water's layers.
@MainActor
enum WaterDemo {
    static func run(plain: Bool) -> Never {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let hud = StatusHUD(plain: plain)
        let cues = CuePlayer()
        let started = CACurrentMediaTime()
        hud.listen {
            // Bursts and pauses, roughly the rhythm of speech.
            let time = CACurrentMediaTime() - started
            return Float(max(0, sin(time * 5) * sin(time * 1.3)))
        }
        cues.play(.start)
        let steps: [(TimeInterval, @MainActor () -> Void)] = [
            (6, { hud.transcribing(); cues.play(.step) }),
            (8.5, { hud.hide(); cues.play(.success) }),
            (9.5, { hud.show("No speech heard", for: 2.5); cues.play(.notice) }),
            (13, { hud.show("Allow microphone access for sawt", for: 2.5); cues.play(.failure) }),
            (16.5, { exit(0) }),
        ]
        for (delay, step) in steps {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                MainActor.assumeIsolated { step() }
            }
        }
        app.run()
        exit(0)
    }
}
