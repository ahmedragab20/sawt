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
            let speech = edits ? applyingEdits(in: DictationContext.separateSentences(raw)) : raw
            let text = lists ? formattingLists(in: speech) : speech
            return VoiceTrial(
                model: model, text: text, milliseconds: Int((Recorder.now - start) * 1000), failure: nil
            )
        } catch {
            return VoiceTrial(model: model, text: "", milliseconds: 0, failure: error.localizedDescription)
        }
    }
}

/// Single takes and explicitly confirmed samples share one comparison window.
@MainActor
final class VoiceComparison: NSObject, ObservableObject, NSWindowDelegate {
    private let dictation: Dictation
    private let library: ModelLibrary
    private let settings: AppSettings
    private var window: NSWindow?
    private var timeout: Task<Void, Never>?
    private var comparison: Task<Void, Never>?
    private let archive = VoiceArchive(home: ProcessInfo.processInfo.environment["SAWT_HOME"]
        .map { URL(fileURLWithPath: $0) }
        ?? URL.applicationSupportDirectory.appending(path: "sawt"))
    @Published private(set) var loadingSamples = false
    @Published private(set) var saved: [VoiceArchive.Entry] = []
    @Published private(set) var scores: [VoiceBenchmark] = []
    @Published private(set) var recording: VoiceSample?
    @Published var reference = ""
    @Published private(set) var selectedRecent: UUID?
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
            let view = ComparisonView(test: self, library: library, sessions: dictation.sessions)
            let window = NSWindow(contentViewController: NSHostingController(rootView: view))
            window.styleForSawt(title: "Compare My Voice", size: NSSize(width: 680, height: 740))
            window.isRestorable = false
            window.delegate = self
            self.window = window
            refreshSamples()
        }
        library.refresh()
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }

    private func refreshSamples() {
        let archive = archive
        loadingSamples = true
        let current = window
        Task {
            let result = await Task.detached { Result { try archive.entries() } }.value
            guard self.window === current else { return }
            loadingSamples = false
            do { saved = try result.get() } catch { message = error.localizedDescription }
        }
    }

    var candidate: VoiceSample? {
        if let selectedRecent { return dictation.sessions.usage.recent.first { $0.id == selectedRecent } }
        return recording
    }

    func select(_ sample: VoiceSample) {
        guard comparison == nil, !isRecording else { return }
        recording = nil
        selectedRecent = sample.id
        reference = sample.text
        trials = []
        scores = []
        message = nil
    }

    func discardSelection() {
        selectedRecent = nil
        reference = ""
        recording = nil
    }

    func save() {
        guard !loadingSamples, comparison == nil, let sample = candidate, sawt_word_errors(reference, "") > 0 else { return }
        do {
            let entry = try archive.save(sample, reference: reference)
            saved.append(entry)
            if selectedRecent != nil {
                dictation.confirm(sample, reference: entry.reference)
                dictation.sessions.forget(sample.id)
            }
            discardSelection()
            scores = []
            message = nil
        } catch { message = error.localizedDescription }
    }

    func remove(_ entry: VoiceArchive.Entry) {
        guard comparison == nil else { return }
        do {
            try archive.delete(entry.id)
            saved.removeAll { $0.id == entry.id }
            scores = []
            message = nil
        } catch { message = error.localizedDescription }
    }

    func replay() {
        guard comparison == nil, !saved.isEmpty, !isRecording else { return }
        library.refresh()
        let models = library.models.filter(\.installed).map { ($0, library.language(for: $0)) }
        guard !models.isEmpty else { message = "Install a speech model first."; return }
        let entries = saved, archive = archive, edits = settings.appliesEdits, lists = settings.formatsLists
        scores = []
        trials = []
        message = nil
        comparison = Task {
            for (model, language) in models {
                guard !Task.isCancelled else { return }
                running = model.name
                let work = Task.detached(priority: .utility) {
                    try VoiceBenchmark.run(entries, archive: archive, model: model,
                                           language: language, edits: edits, lists: lists)
                }
                let result = await withTaskCancellationHandler {
                    await work.result
                } onCancel: { work.cancel() }
                guard !Task.isCancelled else { return }
                switch result {
                case .success(let score): scores.append(score)
                case .failure(let error): message = "\(model.name) · \(error.localizedDescription)"
                }
            }
            running = nil
            comparison = nil
        }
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
            if selectedRecent != nil || recording != nil { discardSelection() }
            scores = []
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
        compare(Array(samples.prefix(320_000)))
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
        recording = VoiceSample(samples: samples, text: "")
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
        discardSelection()
        scores = []
        saved = []
        window = nil
    }
}

struct ComparisonView: View {
    @ObservedObject var test: VoiceComparison
    @ObservedObject var library: ModelLibrary
    @ObservedObject var sessions: VoiceSessions
    @State private var deleting: VoiceArchive.Entry?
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
                    Label("Save a sample to keep its audio, intended words and app ID on this Mac. Leaving during recording discards that take.", systemImage: "lock")
                        .font(.system(size: 12)).foregroundStyle(softText)
                        .fixedSize(horizontal: false, vertical: true)
                    sessionControls
                    if test.trials.isEmpty, test.running == nil, test.candidate == nil, test.scores.isEmpty {
                        example
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 6) {
                            Text("Intended wording").font(.headline)
                            Text(test.candidate == nil ? "Optional" : "Required to save").font(.callout).foregroundStyle(faintText)
                        }
                        TextField("Enter what you meant to compare word errors", text: $test.reference, axis: .vertical)
                            .lineLimit(1...3)
                            .textFieldStyle(.plain)
                            .focused($editing)
                            .padding(14)
                            .tint(ink)
                            .background(ClearFace(shape: rowShape, raised: editing))
                            .onChange(of: test.reference) { _, value in
                                if value.count > 2000 { test.reference = String(value.prefix(2000)) }
                            }
                    }
                    if test.candidate?.terminal == true {
                        Text("With Learn From Corrections on, saving also teaches Sawt repeated word fixes in this terminal.")
                            .font(.callout).foregroundStyle(softText)
                    }
                    if test.candidate != nil {
                        Button("Save sample on this Mac") { test.save() }
                            .buttonStyle(GlassButtonStyle(weight: .prominent))
                            .disabled(sawt_word_errors(test.reference, "") <= 0 || test.running != nil || test.loadingSamples)
                    }
                    archiveControls
                    if !test.trials.isEmpty {
                        Text("Results").font(.headline)
                        ForEach(test.trials) { trial in result(trial) }
                    }
                    Text("Scores ignore case and punctuation. Times exclude loading and paste. Single takes skip app and spelling corrections. Replay includes the saved app and your spelling rules. Both exclude screen text and extra AI review.")
                        .font(.system(size: 12)).foregroundStyle(faintText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 5)
                .padding(.bottom, 20)
            }
        }
        .onChange(of: sessions.usage.recent.map(\.id)) { _, ids in
            if let id = test.selectedRecent, !ids.contains(id) { test.discardSelection() }
        }
        .alert("Delete this saved recording and wording?", isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }
        ), presenting: deleting) { entry in
            Button("Delete", role: .destructive) { test.remove(entry) }
            Button("Cancel", role: .cancel) {}
        }
        .padding(.top, 38)
        .padding(.horizontal, 20)
        .frame(minWidth: 578, minHeight: 430, alignment: .topLeading)
        .foregroundStyle(ink)
        .coordinateSpace(.named(glassSpace))
        .background(GlassBackground(pool: pool))
        .ignoresSafeArea(.container, edges: .top)
    }

    @ViewBuilder private var sessionControls: some View {
        if sessions.enabled {
            let usage = sessions.usage
            HStack {
                Text("Recent dictations").font(.headline)
                Spacer()
                Text("\(usage.hours.reduce(0, +)) pastes")
                if let peak = usage.peak {
                    Text(String(format: "Busiest hour %02d:00", peak))
                }
            }
            Text("Up to three short clips stay in memory for five minutes. Choose one, then correct its wording below.")
                .font(.callout).foregroundStyle(softText)
            ForEach(usage.recent) { sample in
                HStack {
                    Button {
                        test.select(sample)
                    } label: {
                        Label(sample.text, systemImage: test.selectedRecent == sample.id ? "checkmark.circle.fill" : "waveform")
                            .lineLimit(1)
                    }
                    .buttonStyle(.plain)
                    .disabled(test.running != nil || test.isRecording)
                    Spacer()
                    Button { sessions.forget(sample.id) } label: { Image(systemName: "xmark.circle") }
                        .buttonStyle(.plain).help("Discard this clip")
                }
            }
        }
    }

    @ViewBuilder private var archiveControls: some View {
        if !test.saved.isEmpty {
            HStack {
                DisclosureGroup("Saved samples (\(test.saved.count)/50)") {
                    ForEach(test.saved) { entry in
                        HStack {
                            Text(entry.reference).lineLimit(2)
                            Spacer()
                            Button { deleting = entry } label: { Image(systemName: "trash") }
                                .buttonStyle(.plain).help("Delete sample")
                        }
                        .padding(.vertical, 4)
                    }
                }
                Spacer()
                Button("Replay all") { test.replay() }.buttonStyle(GlassButtonStyle())
            }
            .disabled(test.running != nil || test.isRecording)
            if !test.scores.isEmpty {
                Text("Before and after local corrections").font(.headline)
            }
            ForEach(test.scores) { score in
                VStack(alignment: .leading, spacing: 6) {
                    Text(score.model.name).font(.headline)
                    Text("\(score.baselineErrors) → \(score.errors) word errors over \(score.words) words · \(score.median) ms median")
                        .monospacedDigit()
                    if !score.differences.isEmpty {
                        DisclosureGroup("Review differences") {
                            ForEach(score.differences) { difference in
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("Intended · \(difference.expected)")
                                    Text("Before · \(difference.baseline)").foregroundStyle(softText)
                                    Text("After · \(difference.personalized)").foregroundStyle(softText)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.vertical, 6)
                            }
                        }
                    }
                }
            }
        }
    }

    private var modelCount: Int { library.models.filter(\.installed).count }

    @ViewBuilder private var controls: some View {
        if test.isRecording {
            TimelineView(.periodic(from: test.started, by: reduceMotion ? 1 : 1.0 / 24)) { time in
                let left = max(0, 20 - Int(time.date.timeIntervalSince(test.started)))
                recorder(title: "Listening", detail: "Stops in \(left)s", level: reduceMotion ? 0.66 : test.level)
            }
        } else if let name = test.running {
            recorder(title: "Comparing \(test.trials.count + test.scores.count + 1) of \(modelCount)", detail: name)
        } else {
            let title = modelCount == 1 ? "One installed model" : "\(modelCount) installed models"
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
                test.reference = "Please change the default branch to main."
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
                    let count = sawt_word_errors(test.reference, trial.text)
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
