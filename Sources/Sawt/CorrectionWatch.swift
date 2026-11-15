import AppKit
import os
import SawtKit

/// Watches the field sawt last pasted into, and learns from the words the
/// user fixes there. See `core/src/learn.rs`. Only the word pairs are kept.
@MainActor
final class CorrectionWatch {
    /// A paste left this long unchecked is too old to say what was fixed.
    private static let maxAge: TimeInterval = 600
    private static let log = Logger(subsystem: "dev.sawt.app", category: "learning")

    private struct Watch {
        let field: FieldState
        let pasted: String
        let app: String?
        let at: Date
    }

    private let settings: AppSettings
    /// Accessibility reads can wait on a slow app; they never hold up a dictation.
    private let reader = DispatchQueue(label: "sawt.learn", qos: .utility)
    private var watch: Watch?
    private var appSwitch: NSObjectProtocol?

    init(settings: AppSettings) {
        self.settings = settings
        // Leaving the app is when a fix is done, if one was made.
        appSwitch = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }
    }

    /// Pastes `text`, and watches the field it lands in if learning is on.
    func paste(_ text: String) {
        // Read before this paste changes the field.
        check(readingNow: true)
        guard settings.learnsCorrections, let field = ScreenReader.focusedField() else {
            Paster.paste(text)
            return
        }
        let app = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        Paster.paste(text)
        watch = Watch(field: field, pasted: text, app: app, at: Date())
    }

    /// Learns from what became of the last paste, then stops watching it.
    /// The field is read off the main thread unless `readingNow`.
    func check(readingNow: Bool = false) {
        guard let watch else { return }
        self.watch = nil
        guard settings.learnsCorrections, Date().timeIntervalSince(watch.at) < Self.maxAge else { return }
        if readingNow {
            learn(from: watch, now: ScreenReader.value(of: watch.field.element))
            return
        }
        reader.async {
            let now = ScreenReader.value(of: watch.field.element)
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self.learn(from: watch, now: now) }
            }
        }
    }

    private func learn(from watch: Watch, now: String?) {
        guard let now,
              let edited = EditedRegion.find(
                  before: watch.field.value, selection: watch.field.selection, pasted: watch.pasted, now: now
              ),
              edited != watch.pasted
        else { return }
        for fix in LearnedRules.corrections(pasted: watch.pasted, edited: edited) {
            do {
                try LearnedRules.record(
                    heard: fix.heard, meant: fix.meant, app: watch.app, realWord: Self.isRealWord(fix.heard)
                )
            } catch {
                Self.log.error("a learned word wasn't saved: \(error.localizedDescription)")
            }
        }
    }

    /// True if every word in `text` is spelled right, so a rule for it would
    /// also catch the word where it was meant.
    private static func isRealWord(_ text: String) -> Bool {
        let words = text.split(whereSeparator: \.isWhitespace)
        let checker = NSSpellChecker.shared
        return !words.isEmpty && words.allSatisfy {
            checker.checkSpelling(of: String($0), startingAt: 0).location == NSNotFound
        }
    }
}
