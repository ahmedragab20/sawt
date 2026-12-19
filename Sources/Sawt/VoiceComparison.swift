import AppKit
import AVFoundation
import CSawt
import SawtKit
import SwiftUI

/// One independent, warmed run. Never supply the reference as a vocabulary
/// hint or read the screen where the user might have typed the answer.
struct VoiceTrial: Sendable, Identifiable {
    let model: CatalogModel
    let text: String
    let milliseconds: Int
    let failure: String?
    var id: String { model.id }

    static func run(_ samples: [Float], model: CatalogModel, language: String?, edits: Bool, lists: Bool) -> VoiceTrial {
        do {
            let engine = try SpeechEngine(modelID: model.id)
            let start = Recorder.now
            let raw = try engine.transcribe(samples, language: language, clean: edits)
            let speech = edits ? applyingEdits(in: raw) : raw
            let text = lists ? formattingLists(in: speech) : speech
            return VoiceTrial(
                model: model, text: text, milliseconds: Int((Recorder.now - start) * 1000), failure: nil
            )
        } catch {
            return VoiceTrial(model: model, text: "", milliseconds: 0, failure: error.localizedDescription)
        }
    }
}

/// An explicit test recording only. Normal holds never provide audio here.
@MainActor
final class VoiceComparison: NSObject, ObservableObject, NSWindowDelegate {
    private let dictation: Dictation
    private let library: ModelLibrary
    private let settings: AppSettings
    private var window: NSWindow?
    private var timeout: Task<Void, Never>?
    private var comparison: Task<Void, Never>?
    @Published private var recorder: Recorder?
    @Published private(set) var trials: [VoiceTrial] = []
    @Published private(set) var running: String?
    @Published private(set) var message: String?

    var isRecording: Bool { recorder != nil }
    private(set) var started = Date()
    var level: Double { Double(recorder?.level ?? 0) }

    init(dictation: Dictation, library: ModelLibrary, settings: AppSettings) {
        self.dictation = dictation
        self.library = library
        self.settings = settings
    }

    func show() {
        if window == nil {
            let view = ComparisonView(test: self, library: library)
            let window = NSWindow(contentViewController: NSHostingController(rootView: view))
            window.styleForSawt(title: "Compare My Voice", size: NSSize(width: 640, height: 616))
            window.isRestorable = false
            window.delegate = self
            self.window = window
        }
        library.refresh()
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }

    func record() {
        guard !isRecording, comparison == nil, window?.isKeyWindow == true else { return }
        guard dictation.status == .ready else {
            message = "Wait for dictation to be ready, then try again."
            return
        }
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
            message = "Allow microphone access for Sawt in System Settings."
            return
        }
        do {
            let mic = Recorder()
            try mic.start()
            started = Date()
            recorder = mic
            message = nil
            trials = []
            timeout = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(20)) } catch { return }
                self?.finish()
            }
        } catch {
            message = error.localizedDescription
        }
    }

    private func stop() -> [Float]? {
        timeout?.cancel()
        timeout = nil
        defer { recorder = nil }
        return recorder?.stop()
    }

    func finish() {
        guard let samples = stop() else { return }
        compare(samples)
    }

    func compare(_ samples: [Float]) {
        guard comparison == nil, !isRecording else { return }
        guard !samples.isEmpty else {
            message = "No audio captured. Try recording again."
            return
        }
        library.refresh()
        let models = library.models.filter(\.installed).map { ($0, library.language(for: $0)) }
        guard !models.isEmpty else {
            message = "Download a speech model in Manage Models first."
            return
        }
        let edits = settings.appliesEdits
        let lists = settings.formatsLists
        message = nil
        trials = []
        comparison = Task {
            for (model, language) in models {
                guard !Task.isCancelled else { return }
                running = model.name
                // Load one comparison model at a time and release it off the UI thread.
                let trial = await Task.detached(priority: .userInitiated) {
                    VoiceTrial.run(samples, model: model, language: language, edits: edits, lists: lists)
                }.value
                guard !Task.isCancelled else { return }
                trials.append(trial)
            }
            running = nil
            comparison = nil
        }
    }

    func windowDidResignKey(_ notification: Notification) {
        if isRecording {
            _ = stop()
            message = "Recording discarded when you left the window."
        }
    }

    func windowWillClose(_ notification: Notification) {
        _ = stop()
        comparison?.cancel()
        comparison = nil
        running = nil
        trials = []
        message = nil
        window = nil
    }
}

struct ComparisonView: View {
    @ObservedObject var test: VoiceComparison
    @ObservedObject var library: ModelLibrary
    @State private var reference = ""
    @State private var pool = CGRect.zero
    @FocusState private var editing: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Compare My Voice")
                .font(.system(size: 24, weight: .semibold)).tracking(-0.35)
                .padding(.leading, 7)
                .accessibilityAddTraits(.isHeader)
            controls
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(glassSpace)) } action: { pool = $0 }
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let message = test.message {
                        Label(message, systemImage: "exclamationmark.circle").foregroundStyle(softText)
                    }
                    Label("Nothing is saved or pasted. Leaving this window stops and discards a recording.", systemImage: "lock")
                        .font(.system(size: 12)).foregroundStyle(softText)
                        .fixedSize(horizontal: false, vertical: true)
                    if test.trials.isEmpty, test.running == nil {
                        example
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 6) {
                            Text("Intended wording").font(.headline)
                            Text("Optional").font(.callout).foregroundStyle(faintText)
                        }
                        TextField("Enter what you meant to compare word errors", text: $reference, axis: .vertical)
                            .lineLimit(1...3)
                            .textFieldStyle(.plain)
                            .focused($editing)
                            .padding(14)
                            .tint(ink)
                            .background(ClearFace(shape: rowShape, raised: editing))
                            .onChange(of: reference) { _, value in
                                if value.count > 2000 { reference = String(value.prefix(2000)) }
                            }
                    }
                    if !test.trials.isEmpty {
                        Text("Results").font(.headline)
                        ForEach(test.trials) { trial in result(trial) }
                    }
                    Text("Scores ignore case and punctuation. Times exclude loading and paste. Sawt uses your language and editing settings with screen context, learned words and extra AI review off.")
                        .font(.system(size: 12)).foregroundStyle(faintText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 5)
                .padding(.bottom, 20)
            }
        }
        .padding(.top, 38)
        .padding(.horizontal, 20)
        .frame(minWidth: 578, minHeight: 430, alignment: .topLeading)
        .foregroundStyle(ink)
        .coordinateSpace(.named(glassSpace))
        .background(GlassBackground(pool: pool))
        .ignoresSafeArea(.container, edges: .top)
    }

    private var modelCount: Int { library.models.filter(\.installed).count }

    @ViewBuilder private var controls: some View {
        if test.isRecording {
            TimelineView(.periodic(from: test.started, by: reduceMotion ? 1 : 1.0 / 24)) { time in
                let left = max(0, 20 - Int(time.date.timeIntervalSince(test.started)))
                recorder(title: "Listening", detail: "Stops in \(left)s", level: reduceMotion ? 0.66 : test.level)
            }
        } else if let name = test.running {
            recorder(title: "Comparing \(test.trials.count + 1) of \(modelCount)", detail: name)
        } else {
            let title = modelCount == 1 ? "One installed model" : "One sample, \(modelCount) models"
            recorder(title: title, detail: "Up to 20 seconds")
        }
    }

    private func recorder(title: String, detail: String, level: Double = 0.66) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.system(size: 19, weight: .semibold)).tracking(-0.25)
            Text(detail).monospacedDigit().foregroundStyle(softText)
            HStack(spacing: 12) {
                if test.running != nil {
                    ProgressView().controlSize(.small)
                } else {
                    Button {
                        if test.isRecording { test.finish() } else { test.record() }
                    } label: {
                        let start = test.trials.isEmpty ? "Record a sample" : "Record again"
                        Label(test.isRecording ? "Stop and compare" : start,
                              systemImage: test.isRecording ? "stop.fill" : "mic.fill")
                    }
                    .buttonStyle(GlassButtonStyle(weight: .prominent))
                }
            }
            .frame(height: 32)
            .padding(.top, 9)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(20)
        .background(PoolLight(level: level))
    }

    private var example: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("Try saying").font(.headline)
            Text("“Please change the… um, change the default branch to main.”")
                .font(.system(size: 17, weight: .regular, design: .serif))
                .fixedSize(horizontal: false, vertical: true)
            Button("Score this example") {
                reference = "Please change the default branch to main."
            }
            .buttonStyle(GlassButtonStyle())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 12)
    }

    private func result(_ trial: VoiceTrial) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text(trial.model.name).fontWeight(.semibold)
                Spacer()
                if trial.failure == nil {
                    let count = sawt_word_errors(reference, trial.text)
                    if count >= 0 {
                        Text(count == 1 ? "1 word error" : "\(count) word errors")
                            .foregroundStyle(count == 0 ? ink : softText)
                            .font(.callout.weight(.medium))
                    }
                    Text("\(trial.milliseconds) ms").monospacedDigit().foregroundStyle(softText)
                    if library.selected == trial.id {
                        Label("In use", systemImage: "checkmark.circle.fill").foregroundStyle(ink)
                    } else {
                        Button("Use") { library.use(trial.id) }
                            .buttonStyle(GlassButtonStyle())
                            .disabled(test.running != nil || library.loading != nil)
                    }
                }
            }
            Text(trial.failure ?? (trial.text.isEmpty ? "No speech detected" : trial.text))
                .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 10)
    }
}
