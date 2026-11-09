import Foundation

/// Choices that survive a restart.
@MainActor
final class AppSettings {
    private let defaults = UserDefaults.standard

    var selectedModel: String? {
        get { defaults.string(forKey: "selectedModel") }
        set { defaults.set(newValue, forKey: "selectedModel") }
    }

    /// On unless turned off in the menu.
    var appliesEdits: Bool {
        get { defaults.object(forKey: "appliesEdits") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "appliesEdits") }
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
