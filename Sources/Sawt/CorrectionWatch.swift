import AppKit
import os
import SawtKit

/// Watches the field sawt last pasted into, and learns from the words the
/// user fixes there. See `core/src/learn.rs`. Only the word pairs are kept.
@MainActor
final class CorrectionWatch {
    /// A paste left this long unchecked is too old to say what was fixed.
    private static let maxAge: TimeInterval = 600
    private nonisolated static let log = Logger(subsystem: "dev.sawt.app", category: "learning")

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
    /// Only the length and location, even when correction learning is off.
    private var lastPaste: (element: AXUIElement?, selection: NSRange?, count: Int)?
    private var continuation: TerminalContinuation?
    private var appSwitch: NSObjectProtocol?

    init(settings: AppSettings) {
        self.settings = settings
        // Leaving the app is when a fix is done, if one was made.
        appSwitch = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.continuation = nil
                self?.check()
            }
        }
    }

    /// Pastes `text`, and watches the field it lands in if learning is on.
    func paste(_ text: String, into destination: PasteDestination) async -> Bool {
        let learn = settings.learnsCorrections
        let joinProse = settings.usesScreenContext
        let advance = lastPaste.flatMap { last in
            last.element == destination.element && last.selection == destination.selection ? last.count : nil
        }
        let (current, field) = await Task.detached(priority: .userInitiated) { () -> (PasteDestination?, FieldState?) in
            guard let current = ScreenReader.destination(pid: destination.pid) else {
                Self.log.notice("Paste paused: destination unavailable")
                return (nil, nil)
            }
            if let mismatch = destination.mismatch(with: current, previousInsertion: advance) {
                Self.log.notice("Paste paused: \(mismatch.rawValue, privacy: .public) changed")
                return (nil, nil)
            }
            // Scrollback isn't the text being edited. Never infer spaces
            // or learn corrections from terminal output.
            return (current, !current.terminalBuffer && (learn || joinProse) ? ScreenReader.field(at: current) : nil)
        }.value
        let previous = continuation
        continuation = nil
        guard let current else { return false }
        // A previous hold may have pasted while this one was recording.
        // Use the field we just read, before this paste changes it.
        if let field {
            check(using: field)
        } else {
            // A later read could mistake Sawt's next insertion for a user edit.
            watch = nil
            lastPaste = nil
        }
        let input = HoldKeyMonitor.inputGeneration
        var insertion = text
        if joinProse, let field, let selection = current.selection {
            insertion = DictationContext(field: field.value, range: selection).insertion(text)
        } else if joinProse, current.terminalBuffer, let previous {
            insertion = previous.insertion(text, at: current, input: input)
        }
        guard let front = NSWorkspace.shared.frontmostApplication,
              front.processIdentifier == destination.pid,
              Paster.paste(insertion, pid: destination.pid)
        else {
            Self.log.notice("Paste paused: focus or clipboard changed, or shortcut unavailable")
            return false
        }
        if joinProse {
            continuation = TerminalContinuation(insertion, at: current, input: input)
        }
        lastPaste = (current.element, current.selection, insertion.utf16.count)
        if settings.learnsCorrections, let field {
            watch = Watch(field: field, pasted: insertion, app: front.bundleIdentifier, at: Date())
        }
        return true
    }

    /// Learns from what became of the last paste, then stops watching it.
    func check(using field: FieldState? = nil) {
        lastPaste = nil
        guard let watch else { return }
        self.watch = nil
        guard settings.learnsCorrections, Date().timeIntervalSince(watch.at) < Self.maxAge else { return }
        reader.async {
            let now = field?.element == watch.field.element ? field?.value : ScreenReader.value(of: watch.field.element)
            guard let now, let edited = EditedRegion.find(
                before: watch.field.value, selection: watch.field.selection, pasted: watch.pasted, now: now
            ), edited != watch.pasted else { return }
            let fixes = LearnedRules.corrections(pasted: watch.pasted, edited: edited)
            guard !fixes.isEmpty else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self.learn(fixes, app: watch.app) }
            }
        }
    }

    func learn(_ fixes: [(heard: String, meant: String)], app: String?) {
        guard settings.learnsCorrections else { return }
        for fix in fixes {
            do {
                try LearnedRules.record(
                    heard: fix.heard, meant: fix.meant, app: app, realWord: Self.isRealWord(fix.heard)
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
