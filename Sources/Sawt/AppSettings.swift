import Foundation

/// Choices that survive a restart.
@MainActor
final class AppSettings {
    private let defaults = UserDefaults.standard

    /// Show provisional words in the water while Option is held.
    var showsLiveWords: Bool {
        get { defaults.object(forKey: "showsLiveWords") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "showsLiveWords") }
    }

    var selectedModel: String? {
        get { defaults.string(forKey: "selectedModel") }
        set { defaults.set(newValue, forKey: "selectedModel") }
    }

    /// On unless turned off in the menu.
    var appliesEdits: Bool {
        get { defaults.object(forKey: "appliesEdits") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "appliesEdits") }
    }

    /// Extra model inference adds a noticeable pause after release. The fast
    /// spelling and context checks run without it.
    var reviewsDictation: Bool {
        get { defaults.bool(forKey: "reviewsDictation") }
        set { defaults.set(newValue, forKey: "reviewsDictation") }
    }

    /// On unless turned off in the menu.
    var formatsLists: Bool {
        get { defaults.object(forKey: "formatsLists") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "formatsLists") }
    }

    /// On unless turned off in the menu.
    var playsHaptics: Bool {
        get { defaults.object(forKey: "playsHaptics") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "playsHaptics") }
    }

    /// On unless turned off in the menu.
    var playsSounds: Bool {
        get { defaults.object(forKey: "playsSounds") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "playsSounds") }
    }

    /// Reads the focused text field through Accessibility to fit the text to
    /// it. On unless turned off in the menu.
    var usesScreenContext: Bool {
        get { defaults.object(forKey: "usesScreenContext") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "usesScreenContext") }
    }

    /// Reads the focused window's text from a capture (needs Screen Recording)
    /// when Accessibility gives little context. Off unless turned on in the menu.
    var readsScreenText: Bool {
        get { defaults.object(forKey: "readsScreenText") as? Bool ?? false }
        set { defaults.set(newValue, forKey: "readsScreenText") }
    }

    /// Learns from fixes made to pasted text. On unless turned off in the menu.
    var learnsCorrections: Bool {
        get { defaults.object(forKey: "learnsCorrections") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "learnsCorrections") }
    }

    /// Each model remembers its own language.
    func savedLanguage(for model: String) -> String? {
        defaults.string(forKey: "language.\(model)")
    }

    func setLanguage(_ language: String?, for model: String) {
        defaults.set(language, forKey: "language.\(model)")
    }

    /// The hint to pass the engine; nil lets the model decide.
    func language(for model: String) -> String? {
        let entry = (try? ModelStore.catalog())?.models.first { $0.id == model }
        return entry?.effectiveLanguage(saved: savedLanguage(for: model))
    }
}
