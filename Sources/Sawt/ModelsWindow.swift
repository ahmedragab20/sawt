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

private func isDark(_ appearance: NSAppearance) -> Bool {
    appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
}

/// Text and controls on the glass. See `GlassVeil`.
private let ink = Color(nsColor: NSColor(name: nil) { isDark($0) ? .white : .black })
private let softText = ink.opacity(GlassVeil.softText)
private let faintText = ink.opacity(GlassVeil.faintText)
private let invertedInk = Color(nsColor: NSColor(name: nil) { isDark($0) ? .black : .white })

private let rowShape = RoundedRectangle(cornerRadius: 16, style: .continuous)
private let glassSpace = "glass"

/// The glass behind the whole window. Reduce Transparency leaves the window's
/// solid background, and a system without the layers gets the plain blur.
private struct GlassBackground: NSViewRepresentable {
    var pool: CGRect

    func makeNSView(context: Context) -> NSView {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency else { return NSView() }
        if let glass = GlassPane() { return glass }
        let frost = NSVisualEffectView()
        frost.material = .underWindowBackground
        frost.blendingMode = .behindWindow
        frost.state = .active
        return frost
    }

    func updateNSView(_ view: NSView, context: Context) {
        (view as? GlassPane)?.pool = pool
    }
}

private struct GlassButtonStyle: ButtonStyle {
    enum Weight {
        /// For the action a row is there for.
        case prominent
        case regular
        /// For what shouldn't draw the eye, like Delete.
        case quiet
    }

    var weight = Weight.regular

    func makeBody(configuration: Configuration) -> some View {
        GlassButton(configuration: configuration, weight: weight)
    }
}

private struct GlassButton: View {
    let configuration: ButtonStyleConfiguration
    let weight: GlassButtonStyle.Weight
    @State private var isHovered = false

    private var fill: Color {
        switch weight {
        case .prominent: ink
        case .regular: ink.opacity(isHovered ? 0.2 : 0.13)
        case .quiet: ink.opacity(isHovered ? 0.1 : 0)
        }
    }

    private var text: Color {
        switch weight {
        case .prominent: invertedInk
        case .regular: ink
        case .quiet: isHovered ? ink : softText
        }
    }

    var body: some View {
        configuration.label
            .font(.system(size: 13, weight: weight == .quiet ? .medium : .semibold))
            .foregroundStyle(text)
            .padding(.horizontal, weight == .quiet ? 11 : 15)
            .frame(height: 28)
            .background(Capsule().fill(fill))
            .contentShape(Capsule())
            .opacity(configuration.isPressed ? 0.7 : 1)
            .onHover { isHovered = $0 }
    }
}

struct ModelsView: View {
    @ObservedObject var library: ModelLibrary
    @State private var pool = CGRect.zero
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var shelves: ModelShelves {
        ModelShelves(models: library.models, selected: library.selected, defaultModel: library.defaultModel)
    }

    var body: some View {
        let shelves = shelves
        VStack(alignment: .leading, spacing: 0) {
            Text("Models")
                .font(.system(size: 28, weight: .bold))
                .tracking(-0.5)
                .padding(EdgeInsets(top: 44, leading: 26, bottom: 14, trailing: 26))
            if let message = library.message {
                banner(message)
            }
            if let featured = shelves.featured {
                ModelRow(model: featured, library: library, isFeatured: true)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(glassSpace)) } action: { pool = $0 }
                    .padding(.horizontal, 14)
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
        .background(rowShape.fill(ink.opacity(0.12)))
        .padding(EdgeInsets(top: 0, leading: 14, bottom: 12, trailing: 14))
    }

    @ViewBuilder private func shelf(_ title: String, _ models: [CatalogModel]) -> some View {
        if !models.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(softText)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 4)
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
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: isFeatured ? 3 : 2) {
                if isFeatured, isSelected {
                    Text("In use").font(.system(size: 12, weight: .semibold)).foregroundStyle(softText)
                }
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(model.name)
                        .font(.system(size: isFeatured ? 22 : 14, weight: isFeatured ? .bold : .semibold))
                        .tracking(isFeatured ? -0.3 : 0)
                    if model.id == library.defaultModel {
                        Text("Recommended").font(.system(size: 12, weight: .medium)).foregroundStyle(softText)
                    }
                }
                Text(model.summary)
                    .font(.system(size: 13))
                    .foregroundStyle(softText)
                    .fixedSize(horizontal: false, vertical: true)
                Text(details)
                    .font(.system(size: 12))
                    .monospacedDigit()
                    .foregroundStyle(faintText)
                    .help(model.accuracyLabel ?? "")
            }
            Spacer(minLength: 8)
            controls
        }
        .padding(isFeatured ? EdgeInsets(top: 16, leading: 20, bottom: 16, trailing: 18) : EdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 12))
        .frame(maxWidth: .infinity)
        .background {
            ZStack {
                if isHovered, !isFeatured {
                    Rectangle().fill(ink.opacity(0.05))
                }
                if film > 0 {
                    WaterFilm(fraction: film).fill(ink.opacity(0.12))
                }
            }
            .clipShape(shape)
        }
        .overlay {
            if isFeatured {
                shape.strokeBorder(ink.opacity(0.1), lineWidth: 0.5)
            }
        }
        .contentShape(shape)
        .onHover { isHovered = $0 }
    }

    private var details: String {
        [size, model.errorRateLabel, model.artifact.license].compactMap { $0 }.joined(separator: " · ")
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
        .font(.system(size: 12, weight: .semibold))
        .fixedSize()
        .padding(.horizontal, 10)
        .frame(height: 28)
        .background(Capsule().fill(ink.opacity(0.1)))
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
                Button("Discard") { library.delete(model) }.buttonStyle(GlassButtonStyle(weight: .quiet))
                Button("Resume") { library.download(model) }.buttonStyle(GlassButtonStyle(weight: .prominent))
            } else if !model.installed {
                Button("Download") { library.download(model) }
                    .buttonStyle(GlassButtonStyle(weight: isFeatured ? .prominent : .regular))
            } else if library.loading == model.id {
                Text("Loading").font(.system(size: 13, weight: .semibold)).foregroundStyle(softText)
            } else {
                if !model.languageChoices.isEmpty {
                    languageMenu
                }
                if !isSelected {
                    Button("Delete", role: .destructive) { library.delete(model) }
                        .buttonStyle(GlassButtonStyle(weight: .quiet))
                    Button("Use") { library.use(model.id) }.buttonStyle(GlassButtonStyle(weight: .prominent))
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

    init(library: ModelLibrary) {
        self.library = library
    }

    func show() {
        library.refresh()
        let window = window ?? makeWindow()
        self.window = window
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    private func makeWindow() -> NSWindow {
        let window = NSWindow(contentViewController: NSHostingController(rootView: ModelsView(library: library)))
        window.title = "sawt Models"
        window.styleMask = [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView]
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = true
        // The glass is part of the view, so the desktop shows through the window.
        let isSolid = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        window.isOpaque = isSolid
        window.backgroundColor = isSolid ? .windowBackgroundColor : .clear
        window.setContentSize(NSSize(width: 680, height: 640))
        window.isReleasedWhenClosed = false
        window.center()
        return window
    }
}
