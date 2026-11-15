import AppKit
import AVFoundation
import SawtKit

/// The menu bar item: current state, model switching, settings, and permissions.
@MainActor
final class StatusMenu: NSObject, NSMenuDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let dictation: Dictation
    private let library: ModelLibrary
    private let settings: AppSettings
    private let cues: CuePlayer
    private let showModels: () -> Void

    init(
        dictation: Dictation,
        library: ModelLibrary,
        settings: AppSettings,
        cues: CuePlayer,
        showModels: @escaping () -> Void
    ) {
        self.dictation = dictation
        self.library = library
        self.settings = settings
        self.cues = cues
        self.showModels = showModels
        super.init()
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        update()
    }

    /// Reflects the dictation status in the icon.
    func update() {
        item.button?.image = stateImage
        item.button?.toolTip = "sawt: \(headline.title)"
    }

    /// The mark with water in its loop, as in the menu bar; failures keep the warning triangle.
    private var stateImage: NSImage? {
        let image: NSImage? = switch dictation.status {
        case .ready: SadMarkMenuBar.image(.empty)
        case .listening: SadMarkMenuBar.image(.full)
        case .transcribing, .loading: SadMarkMenuBar.image(.half)
        case .failed, .needsModel:
            NSImage(systemSymbolName: "exclamationmark.triangle", accessibilityDescription: "sawt")
        }
        image?.isTemplate = true
        return image
    }

    /// What sawt is doing, and what to do about it.
    private var headline: (title: String, detail: String) {
        switch dictation.status {
        case .needsModel: ("No model yet", "Choose one in Manage Models…")
        case .loading: ("Loading model", "Dictation starts once it's ready")
        case .ready: ("Ready", "Hold ⌥ Option and speak")
        case .listening: ("Listening", "Let go of ⌥ Option to paste")
        case .transcribing: ("Transcribing", "The text lands where you're typing")
        case let .failed(message): ("Model didn't load", message)
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.addItem(header())

        let installed = (try? ModelStore.catalog())?.models.filter(\.installed) ?? []
        let selected = settings.selectedModel
        if !installed.isEmpty {
            menu.addItem(.separator())
            menu.addItem(.sectionHeader(title: "Model"))
            for model in installed {
                let entry = NSMenuItem(title: model.name, action: #selector(chooseModel(_:)), keyEquivalent: "")
                entry.target = self
                entry.representedObject = model.id
                entry.state = model.id == selected ? .on : .off
                menu.addItem(entry)
            }
        }

        menu.addItem(.separator())
        menu.addItem(action("Manage Models…", #selector(openModels), symbol: "square.stack.3d.up", key: ","))
        let edits = action("Apply Spoken Edits", #selector(toggleEdits), symbol: "pencil.line")
        edits.state = settings.appliesEdits ? .on : .off
        edits.toolTip = "Acts on “no wait”, “scratch that”, and “new line”, and drops “um” and “uh”"
        menu.addItem(edits)
        let lists = action("Format Spoken Lists", #selector(toggleLists), symbol: "list.bullet")
        lists.state = settings.formatsLists ? .on : .off
        menu.addItem(lists)
        let context = action("Use Screen Context", #selector(toggleScreenContext), symbol: "text.viewfinder")
        context.state = settings.usesScreenContext ? .on : .off
        context.toolTip =
            "Reads the text field you're dictating into, so names on screen come out right. Nothing is saved"
        menu.addItem(context)
        let screenText = action("Read Screen Text", #selector(toggleScreenText), symbol: "macwindow")
        screenText.state = settings.readsScreenText ? .on : .off
        screenText.toolTip =
            "When an app shares no text, reads its window with on-device text recognition. Needs Screen Recording"
        menu.addItem(screenText)
        let learning = action("Learn From Corrections", #selector(toggleLearning), symbol: "graduationcap")
        learning.state = settings.learnsCorrections ? .on : .off
        learning.toolTip = "Fix a word sawt misheard, and once it has seen the same fix twice, it writes it your way"
        menu.addItem(learning)
        if let learned = learnedWords() {
            menu.addItem(learned)
        }
        let feel = action("Haptic Feedback", #selector(toggleHaptics), symbol: "hand.tap")
        feel.state = settings.playsHaptics ? .on : .off
        feel.toolTip = "Taps on the trackpad as dictation starts, finishes, or fails"
        menu.addItem(feel)
        let sounds = action("Sound Effects", #selector(toggleSounds), symbol: "speaker.wave.2")
        sounds.state = settings.playsSounds ? .on : .off
        sounds.toolTip = "Drops of water as dictation starts, finishes, or fails"
        menu.addItem(sounds)
        if AVCaptureDevice.authorizationStatus(for: .audio) != .authorized {
            menu.addItem(action("Allow Microphone…", #selector(openMicrophoneSettings), symbol: "mic"))
        }
        if !AXIsProcessTrusted() {
            menu.addItem(action("Allow Accessibility…", #selector(openAccessibilitySettings), symbol: "accessibility"))
        }
        if settings.usesScreenContext, settings.readsScreenText, !ScreenReader.canCaptureScreen {
            let symbol = "rectangle.dashed"
            menu.addItem(action("Allow Screen Recording…", #selector(openScreenRecordingSettings), symbol: symbol))
        }
        menu.addItem(.separator())
        menu.addItem(action("About sawt", #selector(showAbout), symbol: "info.circle"))
        menu.addItem(action("Quit sawt", #selector(quit), symbol: "power", key: "q"))
    }

    /// The state on two lines, beside the mark as it looks in the menu bar.
    /// Disabled so it can't be chosen; the explicit colours keep it from greying.
    private func header() -> NSMenuItem {
        let (title, detail) = headline
        let spacing = NSMutableParagraphStyle()
        spacing.lineSpacing = 1
        let text = NSMutableAttributedString(string: title, attributes: [
            .font: NSFont.systemFont(ofSize: NSFont.systemFontSize, weight: .semibold),
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: spacing,
        ])
        text.append(NSAttributedString(string: "\n" + detail, attributes: [
            .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
            .foregroundColor: NSColor.secondaryLabelColor,
            .paragraphStyle: spacing,
        ]))
        let item = NSMenuItem(title: "\(title). \(detail)", action: nil, keyEquivalent: "")
        item.attributedTitle = text
        item.image = stateImage
        item.isEnabled = false
        return item
    }

    /// The words learned so far, each one forgotten when chosen; nil if they
    /// can't be read.
    private func learnedWords() -> NSMenuItem? {
        guard let rules = try? LearnedRules.all() else { return nil }
        let submenu = NSMenu()
        if rules.isEmpty {
            submenu.addItem(NSMenuItem(title: "None yet", action: nil, keyEquivalent: ""))
        }
        for rule in rules {
            let title = "\(rule.heard) → \(rule.meant)"
            let entry = NSMenuItem(title: title, action: #selector(forgetRule(_:)), keyEquivalent: "")
            entry.target = self
            entry.representedObject = [rule.heard, rule.meant]
            entry.toolTip = "Choose to forget it"
            // Seen once is not yet applied, so it reads as secondary.
            if !rule.active {
                let text = NSMutableAttributedString(string: title, attributes: [
                    .font: NSFont.menuFont(ofSize: 0),
                    .foregroundColor: NSColor.secondaryLabelColor,
                ])
                text.append(NSAttributedString(string: "  (seen once)", attributes: [
                    .font: NSFont.menuFont(ofSize: NSFont.smallSystemFontSize),
                    .foregroundColor: NSColor.tertiaryLabelColor,
                ]))
                entry.attributedTitle = text
            }
            submenu.addItem(entry)
        }
        let item = NSMenuItem(title: "Learned Words", action: nil, keyEquivalent: "")
        item.image = NSImage(systemSymbolName: "book", accessibilityDescription: nil)
        item.toolTip = "Words learned from your fixes. Only these pairs are saved"
        item.submenu = submenu
        return item
    }

    private func action(_ title: String, _ selector: Selector, symbol: String, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: selector, keyEquivalent: key)
        item.target = self
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        return item
    }

    @objc private func chooseModel(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? String {
            library.use(id)
        }
    }

    @objc private func openModels() {
        showModels()
    }

    @objc private func toggleEdits() {
        settings.appliesEdits.toggle()
    }

    @objc private func toggleLists() {
        settings.formatsLists.toggle()
    }

    @objc private func toggleScreenContext() {
        settings.usesScreenContext.toggle()
    }

    /// Turning it on asks for Screen Recording, which it can't work without.
    @objc private func toggleScreenText() {
        settings.readsScreenText.toggle()
        if settings.readsScreenText { ScreenReader.requestCapture() }
    }

    @objc private func toggleLearning() {
        settings.learnsCorrections.toggle()
    }

    @objc private func forgetRule(_ sender: NSMenuItem) {
        guard let pair = sender.representedObject as? [String], pair.count == 2 else { return }
        try? LearnedRules.remove(heard: pair[0], meant: pair[1])
    }

    /// Turning it on plays the click that starts a dictation, so it's felt right away.
    @objc private func toggleHaptics() {
        settings.playsHaptics.toggle()
        cues.play(.start, sound: false)
    }

    /// Turning it on plays the sound that starts a dictation, so it's heard right away.
    @objc private func toggleSounds() {
        settings.playsSounds.toggle()
        cues.play(.start, haptic: false)
    }

    @objc private func showAbout() {
        let centered = NSMutableParagraphStyle()
        centered.alignment = .center
        centered.paragraphSpacing = 2
        let credits = NSAttributedString(
            string: "Your voice, written.\nصوتك، مكتوب.\n\nLocal dictation. Speech stays on this Mac.",
            attributes: [
                .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
                .foregroundColor: NSColor.secondaryLabelColor,
                .paragraphStyle: centered,
            ]
        )
        NSApp.activate()
        NSApp.orderFrontStandardAboutPanel(options: [
            .credits: credits,
            // The bundle's build number matches its version, so it would only repeat it.
            .version: "",
        ])
    }

    @objc private func openMicrophoneSettings() {
        openPrivacyPane("Privacy_Microphone")
    }

    @objc private func openAccessibilitySettings() {
        openPrivacyPane("Privacy_Accessibility")
    }

    @objc private func openScreenRecordingSettings() {
        openPrivacyPane("Privacy_ScreenCapture")
    }

    private func openPrivacyPane(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }
}

extension StatusMenu: NSMenuItemValidation {
    /// Screen text is read only as part of screen context.
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        item.action != #selector(toggleScreenText) || settings.usesScreenContext
    }
}
