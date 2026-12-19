import AppKit
import SawtKit
import SwiftUI

/// State behind the model window.
@MainActor
final class ModelLibrary: ObservableObject {
    struct Download: Equatable {
        var phase = InstallPhase.downloading
        var fraction = 0.0
    }

    @Published private(set) var models: [CatalogModel] = []
    @Published private(set) var downloads: [String: Download] = [:]
    @Published var message: String?
    @Published private(set) var selected: String?
    /// The model being loaded. A newer request replaces it, and only the newest
    /// one completes.
    @Published private(set) var loading: String?
    private(set) var defaultModel: String?

    private let settings: AppSettings
    private let dictation: Dictation
    private let cues: CuePlayer
    private let queue = DispatchQueue(label: "sawt.models", qos: .userInitiated, attributes: .concurrent)
    private let cancelled = CancelledDownloads()

    init(settings: AppSettings, dictation: Dictation, cues: CuePlayer) {
        self.settings = settings
        self.dictation = dictation
        self.cues = cues
        refresh()
    }

    func refresh() {
        do {
            let listing = try ModelStore.catalog()
            models = listing.models
            defaultModel = listing.defaultModel
            selected = settings.selectedModel
        } catch {
            message = error.localizedDescription
        }
    }

    /// Starts a download, or resumes one from the bytes it kept.
    func download(_ model: CatalogModel) {
        let id = model.id
        downloads[id] = Download(fraction: model.keptFraction)
        cancelled.clear(id)
        let cancelled = cancelled
        // The library lives as long as the app, so this capture costs nothing.
        queue.async { [self] in
            var last = Download(fraction: -1)
            let result = Result {
                try ModelStore.install(id) { phase, fraction in
                    if phase != last.phase || fraction - last.fraction >= 0.005 {
                        last = Download(phase: phase, fraction: fraction)
                        self.publish(last, for: id)
                    }
                    return !cancelled.contains(id)
                }
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.finishDownload(id, result)
                }
            }
        }
    }

    private nonisolated func publish(_ download: Download, for id: String) {
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                if download.phase == .verifying, self.downloads[id]?.phase == .downloading {
                    self.cues.play(.step)
                }
                self.downloads[id] = download
            }
        }
    }

    private func finishDownload(_ id: String, _ result: Result<Void, Error>) {
        downloads[id] = nil
        let wasCancelled = cancelled.contains(id)
        switch result {
        case .success:
            cues.play(.success)
        case _ where wasCancelled:
            cues.play(.notice)
        case let .failure(error):
            message = error.localizedDescription
            cues.play(.failure)
        }
        refresh()
        // The first model downloaded should just work.
        if settings.selectedModel == nil, case .success = result {
            use(id)
        }
    }

    func cancel(_ model: CatalogModel) {
        cancelled.insert(model.id)
    }

    /// Switches to `id` once it has loaded, so a model that fails to load
    /// doesn't replace the one that works. `announce` marks success with a cue.
    func use(_ id: String, announce: Bool = true) {
        loading = id
        dictation.load(id, announce: announce) { [weak self] error in
            guard let self else { return }
            loading = nil
            if let error {
                message = error.localizedDescription
                return
            }
            settings.selectedModel = id
            selected = id
        }
    }

    func delete(_ model: CatalogModel) {
        let id = model.id
        queue.async { [self] in
            let result = Result { try ModelStore.remove(id) }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    switch result {
                    case .success:
                        self.cues.play(.notice)
                    case let .failure(error):
                        self.message = error.localizedDescription
                        self.cues.play(.failure)
                    }
                    self.refresh()
                }
            }
        }
    }

    func language(for model: CatalogModel) -> String? {
        model.effectiveLanguage(saved: settings.savedLanguage(for: model.id))
    }

    func setLanguage(_ language: String?, for model: CatalogModel) {
        settings.setLanguage(language, for: model.id)
        objectWillChange.send()
    }
}

/// Model ids to stop downloading, read from the download threads.
private final class CancelledDownloads: @unchecked Sendable {
    private let lock = NSLock()
    private var ids: Set<String> = []

    func insert(_ id: String) {
        lock.withLock { _ = ids.insert(id) }
    }

    func clear(_ id: String) {
        lock.withLock { _ = ids.remove(id) }
    }

    func contains(_ id: String) -> Bool {
        lock.withLock { ids.contains(id) }
    }
}

struct ModelsView: View {
    @ObservedObject var library: ModelLibrary
    let compare: () -> Void
    @State private var pool = CGRect.zero
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var shelves: ModelShelves {
        ModelShelves(models: library.models, selected: library.selected, defaultModel: library.defaultModel)
    }

    var body: some View {
        let shelves = shelves
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Speech Models")
                    .font(.system(size: 24, weight: .semibold))
                    .tracking(-0.35)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                if library.models.filter(\.installed).count > 1 {
                    Button(action: compare) {
                        Label("Compare My Voice", systemImage: "waveform.badge.magnifyingglass")
                    }
                    .buttonStyle(GlassButtonStyle())
                }
            }
            .padding(EdgeInsets(top: 38, leading: 27, bottom: 17, trailing: 24))
            if let message = library.message {
                banner(message)
            }
            if let featured = shelves.featured {
                ModelRow(model: featured, library: library, isFeatured: true)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(glassSpace)) } action: { pool = $0 }
                    .padding(.horizontal, 18)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    shelf("On this Mac", shelves.onThisMac)
                    shelf("Available to download", shelves.available)
                    Text("Speech stays on this Mac. Models come from Hugging Face and are checked against a pinned SHA-256.")
                        .font(.system(size: 11))
                        .foregroundStyle(faintText)
                        .padding(.horizontal, 12)
                }
                .padding(EdgeInsets(top: 18, leading: 14, bottom: 14, trailing: 14))
            }
            .mask(
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0),
                        .init(color: .black, location: 0.03),
                        .init(color: .black, location: 0.97),
                        .init(color: .clear, location: 1),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
        }
        .foregroundStyle(ink)
        .animation(reduceMotion ? nil : .smooth(duration: 0.3), value: shelves)
        .frame(minWidth: 620, minHeight: 460)
        .coordinateSpace(.named(glassSpace))
        .background(GlassBackground(pool: shelves.featured == nil ? .zero : pool))
        .ignoresSafeArea(.container, edges: .top)
    }

    private func banner(_ message: String) -> some View {
        HStack(spacing: 12) {
            Text(message).font(.system(size: 13)).textSelection(.enabled)
            Spacer(minLength: 0)
            Button("Dismiss") { library.message = nil }.buttonStyle(GlassButtonStyle(weight: .quiet))
        }
        .padding(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 6))
        .background(ClearFace(shape: rowShape))
        .padding(EdgeInsets(top: 0, leading: 14, bottom: 12, trailing: 14))
    }

    @ViewBuilder private func shelf(_ title: String, _ models: [CatalogModel]) -> some View {
        if !models.isEmpty {
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Text(title).font(.system(size: 13, weight: .semibold))
                    Text(models.count, format: .number)
                        .font(.system(size: 12, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(faintText)
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 5)
                ForEach(models) { model in
                    ModelRow(model: model, library: library)
                }
            }
        }
    }
}

private struct ModelRow: View {
    let model: CatalogModel
    @ObservedObject var library: ModelLibrary
    /// The model up front, in the water.
    var isFeatured = false
    @State private var isHovered = false

    @State private var confirmingDelete = false

    private var isSelected: Bool { library.selected == model.id }

    private var size: String {
        ByteCountFormatter.string(fromByteCount: model.artifact.sizeBytes, countStyle: .file)
    }

    /// How far a download has come in, for as long as it isn't finished.
    private var film: Double {
        if let download = library.downloads[model.id] {
            return download.phase == .downloading ? download.fraction : 1
        }
        return model.installed ? 0 : model.keptFraction
    }

    private var shape: RoundedRectangle {
        isFeatured ? RoundedRectangle(cornerRadius: GlassPane.poolCornerRadius, style: .continuous) : rowShape
    }

    var body: some View {
        Group {
            if isFeatured {
                VStack(alignment: .leading, spacing: 6) {
                    Label(isSelected ? "In use" : "Recommended",
                          systemImage: isSelected ? "checkmark.circle.fill" : "sparkles")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(ink)
                    Text(model.name)
                        .font(.system(size: 21, weight: .semibold)).tracking(-0.35)
                    summary.padding(.trailing, 125)
                    HStack(spacing: 12) {
                        metadata
                        Spacer(minLength: 0)
                        controls
                    }
                    .frame(minHeight: 32)
                    .padding(.top, 4)
                }
                .padding(EdgeInsets(top: 19, leading: 21, bottom: 14, trailing: 18))
            } else {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(model.name).font(.system(size: 14, weight: .semibold))
                            if model.id == library.defaultModel {
                                Text("Recommended").font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(softText)
                            }
                        }
                        summary
                        metadata
                    }
                    Spacer(minLength: 0)
                    controls
                }
                .padding(EdgeInsets(top: 12, leading: 12, bottom: 12, trailing: 12))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            ZStack {
                if isFeatured {
                    PoolLight()
                } else if isHovered {
                    ClearFace(shape: rowShape).opacity(0.65)
                }
                if film > 0 {
                    WaterFilm(fraction: film).fill(LinearGradient(
                        colors: [ink.opacity(0.025), ink.opacity(0.13)],
                        startPoint: .leading, endPoint: .trailing
                    ))
                }
            }
            .clipShape(shape)
            .animation(.easeOut(duration: 0.15), value: isHovered)
        }
        .contentShape(shape)
        .onHover { isHovered = $0 }
        .confirmationDialog("Remove \(model.name)?", isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button(model.installed ? "Delete" : "Discard", role: .destructive) { library.delete(model) }
        }
    }

    private var summary: some View {
        Text(model.summary)
            .font(.system(size: 13))
            .foregroundStyle(softText)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var metadata: some View {
        Text([size, model.errorRateLabel, model.artifact.license].compactMap { $0 }.joined(separator: "  ·  "))
            .font(.system(size: 11.5))
            .monospacedDigit()
            .foregroundStyle(faintText)
            .fixedSize(horizontal: false, vertical: true)
            .help(model.accuracyLabel ?? "")
    }

    private var languageName: String {
        library.language(for: model).map(displayName) ?? "Auto-detect"
    }

    private func displayName(_ code: String) -> String {
        Locale.current.localizedString(forLanguageCode: code) ?? code
    }

    private var languageMenu: some View {
        Menu {
            Picker("Language", selection: Binding(
                get: { library.language(for: model) ?? "" },
                set: { library.setLanguage($0.isEmpty ? nil : $0, for: model) }
            )) {
                if model.languageMode == .optional {
                    Text("Detect automatically").tag("")
                }
                ForEach(model.languageChoices, id: \.self) { code in
                    Text(displayName(code)).tag(code)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            Text(languageName)
        }
        .menuStyle(.borderlessButton)
        .font(.system(size: 12, weight: .medium))
        .fixedSize()
        .padding(.horizontal, 6)
        .frame(height: 28)
        .foregroundStyle(softText)
        .accessibilityLabel("Language for \(model.name)")
    }

    @ViewBuilder private var controls: some View {
        HStack(spacing: 6) {
            if let download = library.downloads[model.id] {
                Text(progress(of: download))
                    .font(.system(size: 13, weight: .semibold))
                    .monospacedDigit()
                    .fixedSize()
                    .padding(.trailing, 4)
                Button("Cancel") { library.cancel(model) }.buttonStyle(GlassButtonStyle())
            } else if let kept = model.keptLabel {
                Text(kept)
                    .font(.system(size: 13, weight: .medium))
                    .monospacedDigit()
                    .fixedSize()
                    .padding(.trailing, 2)
                Button("Discard") { confirmingDelete = true }.buttonStyle(GlassButtonStyle(weight: .quiet))
                Button("Resume") { library.download(model) }.buttonStyle(GlassButtonStyle(weight: .prominent))
            } else if !model.installed {
                Button { library.download(model) } label: {
                    Label("Download", systemImage: "arrow.down.circle")
                }
                .buttonStyle(GlassButtonStyle(weight: isFeatured ? .prominent : .regular))
            } else if library.loading == model.id {
                Text("Loading").font(.system(size: 13, weight: .semibold)).foregroundStyle(softText)
            } else {
                if !model.languageChoices.isEmpty {
                    languageMenu
                }
                if !isSelected {
                    Button(role: .destructive) { confirmingDelete = true } label: {
                        Image(systemName: "trash")
                    }
                    .buttonStyle(GlassButtonStyle(weight: .quiet))
                    .accessibilityLabel("Delete \(model.name)")
                    .help("Delete \(model.name)")
                    Button("Use") { library.use(model.id) }
                        .buttonStyle(GlassButtonStyle(weight: isFeatured ? .prominent : .regular))
                }
            }
        }
    }
}

private func progress(of download: ModelLibrary.Download) -> String {
    guard download.phase == .downloading else { return "Verifying" }
    return "\(Int((download.fraction * 100).rounded()))%"
}

@MainActor
final class ModelsWindowController {
    private let library: ModelLibrary
    private var window: NSWindow?

    private let compare: () -> Void

    init(library: ModelLibrary, compare: @escaping () -> Void) {
        self.library = library
        self.compare = compare
    }

    func show() {
        library.refresh()
        let window = window ?? makeWindow()
        self.window = window
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    private func makeWindow() -> NSWindow {
        let window = NSWindow(contentViewController: NSHostingController(rootView: ModelsView(library: library, compare: compare)))
        window.styleForSawt(title: "sawt Models", size: NSSize(width: 710, height: 640))
        return window
    }
}
