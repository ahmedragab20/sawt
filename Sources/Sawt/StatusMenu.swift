import AppKit
import AVFoundation
import SawtKit
import SwiftUI

/// The menu bar item: current state, model switching, settings, and permissions.
@MainActor
final class StatusMenu: NSObject, NSMenuDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let dictation: Dictation
    private let library: ModelLibrary
    private let settings: AppSettings
    private let cues: CuePlayer
    private let comparison: VoiceComparison
    private let showModels: () -> Void

    init(
        dictation: Dictation,
        library: ModelLibrary,
        settings: AppSettings,
        cues: CuePlayer,
        comparison: VoiceComparison,
        showModels: @escaping () -> Void
    ) {
        self.dictation = dictation
        self.library = library
        self.settings = settings
        self.cues = cues
        self.comparison = comparison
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
        case .ready where dictation.lastDictation?.needsPaste == true:
            ("Dictation ready", "Place your cursor, then choose Insert")
        case .ready where dictation.pastesAsHeard:
            ("Ready, but text stays as heard", "Reinstall sawt to finish text again")
        case .ready: ("Ready", "Hold Option to speak")
        case .listening: ("Listening", "Release Option to paste")
        case .transcribing: ("Transcribing", "The text lands where you're typing")
        case let .failed(message): ("Model didn't load", message)
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.addItem(header())
        if let last = dictation.lastDictation {
            addRecoveryActions(for: last, to: menu, latest: true)
            let earlier = dictation.history.entries.dropFirst()
            if !earlier.isEmpty {
                let pending = group("Earlier Unpasted Dictations", symbol: "clock.arrow.circlepath", in: menu)
                for entry in earlier {
                    let time = entry.date.formatted(date: .omitted, time: .standard)
                    let actions = group(time, symbol: "waveform", in: pending)
                    addRecoveryActions(for: entry, to: actions, latest: false)
                }
            }
        }

        let installed = (try? ModelStore.catalog())?.models.filter(\.installed) ?? []
        let selected = settings.selectedModel
        menu.addItem(.separator())
        if !installed.isEmpty {
            let current = installed.first { $0.id == selected }
            let choices = group(current?.name ?? "Choose Model", symbol: "cpu", in: menu)
            for model in installed {
                let entry = NSMenuItem(title: model.name, action: #selector(chooseModel(_:)), keyEquivalent: "")
                entry.target = self
                entry.representedObject = model.id
                entry.state = model.id == selected ? .on : .off
                choices.addItem(entry)
            }
        }

        menu.addItem(action("Manage Models…", #selector(openModels), symbol: "square.stack.3d.up", key: ","))
        menu.addItem(action("Compare My Voice…", #selector(compareVoice), symbol: "waveform.badge.magnifyingglass"))
        menu.addItem(.separator())
        let words = action("Live Words", #selector(toggleLiveWords), symbol: "captions.bubble")
        words.state = settings.showsLiveWords ? .on : .off
        words.toolTip = "Show provisional words in the water while you hold Option"
        menu.addItem(words)
        menu.addItem(action("Preview Live Words", #selector(previewLiveWords), symbol: "play.circle"))
        menu.addItem(.separator())
        let writing = group("Writing", symbol: "pencil.line", in: menu)
        let edits = action("Apply Spoken Edits", #selector(toggleEdits), symbol: "pencil.line")
        edits.state = settings.appliesEdits ? .on : .off
        edits.toolTip = "Leaves out hesitations, repeats and false starts, makes the corrections you say, and breaks lines when you ask. It goes by meaning, so there are no commands to learn."
        writing.addItem(edits)
        let lists = action("Format Spoken Lists", #selector(toggleLists), symbol: "list.bullet")
        lists.state = settings.formatsLists ? .on : .off
        writing.addItem(lists)
        let privacy = group("Context & Learning", symbol: "text.viewfinder", in: menu)
        let context = action("Use Screen Context", #selector(toggleScreenContext), symbol: "text.viewfinder")
        context.state = settings.usesScreenContext ? .on : .off
        context.toolTip =
            "Checks names, spellings and spacing using the field and nearby text"
        privacy.addItem(context)
        let screenText = action("Read Screen Text", #selector(toggleScreenText), symbol: "macwindow")
        screenText.state = settings.readsScreenText ? .on : .off
        screenText.toolTip =
            "When an app shares little text, reads its window with on-device text recognition. Needs Screen Recording"
        privacy.addItem(screenText)
        let learning = action("Learn From Corrections", #selector(toggleLearning), symbol: "graduationcap")
        learning.state = settings.learnsCorrections ? .on : .off
        learning.toolTip = "Fix a word sawt misheard, and it learns to write it your way. Names it puts right from your screen are remembered too"
        privacy.addItem(learning)
        let sessions = action("Learn From Sessions", #selector(toggleSessions), symbol: "clock")
        sessions.state = dictation.sessions.enabled ? .on : .off
        sessions.toolTip = "Count uses by hour and keep up to three short pastes in memory for five minutes. Turn off to clear both. Saved samples stay until deleted."
        privacy.addItem(sessions)
        if let learned = learnedWords() {
            privacy.addItem(learned)
        }
        let feedback = group("Feedback", symbol: "waveform", in: menu)
        let feel = action("Haptic Feedback", #selector(toggleHaptics), symbol: "hand.tap")
        feel.state = settings.playsHaptics ? .on : .off
        feel.toolTip = "Taps on the trackpad as dictation starts, finishes, or fails"
        feedback.addItem(feel)
        let sounds = action("Sound Effects", #selector(toggleSounds), symbol: "speaker.wave.2")
        sounds.state = settings.playsSounds ? .on : .off
        sounds.toolTip = "Drops of water as dictation starts, finishes, or fails"
        feedback.addItem(sounds)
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

    private func addRecoveryActions(for entry: DictationHistory.Entry, to menu: NSMenu, latest: Bool) {
        // The menu can stay open while the next transcription finishes.
        func add(_ title: String, _ selector: Selector, _ symbol: String) {
            let item = action(title, selector, symbol: symbol)
            item.tag = entry.id
            menu.addItem(item)
        }
        add(latest ? "Insert Last Dictation" : "Insert", #selector(insert(_:)), "text.insert")
        add(latest ? "Copy Last Dictation" : "Copy", #selector(copyDictation(_:)), "doc.on.doc")
        if entry.raw != entry.text {
            add("Copy Original Transcript", #selector(copyOriginal(_:)), "waveform")
        }
    }

    private func header() -> NSMenuItem {
        let (title, detail) = headline
        let header = MenuStatus(title: title, detail: detail, icon: stateImage,
                                showKey: dictation.status == .ready || dictation.status == .listening)
        let view = NSHostingView(rootView: header)
        view.frame.size = view.fittingSize
        view.autoresizingMask = [.width]
        let item = NSMenuItem(title: "\(title). \(detail)", action: nil, keyEquivalent: "")
        item.view = view
        item.isEnabled = false
        return item
    }

    /// The words and names learned so far, each one forgotten when chosen; nil
    /// if they can't be read.
    private func learnedWords() -> NSMenuItem? {
        guard let rules = try? LearnedRules.all() else { return nil }
        let names = (try? RememberedNames.all()) ?? []
        let submenu = NSMenu()
        if rules.isEmpty, names.isEmpty {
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
        if !names.isEmpty {
            submenu.addItem(.sectionHeader(title: "Names Put Right"))
            for name in names.suffix(20).reversed() {
                let entry = NSMenuItem(title: name, action: #selector(forgetName(_:)), keyEquivalent: "")
                entry.target = self
                entry.representedObject = name
                entry.toolTip = "Choose to forget it"
                submenu.addItem(entry)
            }
            submenu.addItem(.separator())
            submenu.addItem(action("Forget All \(names.count) Names", #selector(forgetNames), symbol: "trash"))
        }
        let item = NSMenuItem(title: "Learned Words", action: nil, keyEquivalent: "")
        item.image = NSImage(systemSymbolName: "book", accessibilityDescription: nil)
        item.toolTip = "Words learned from your fixes, and names put right from your screen. Nothing else is saved"
        item.submenu = submenu
        return item
    }

    private func group(_ title: String, symbol: String, in menu: NSMenu) -> NSMenu {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        let submenu = NSMenu(title: title)
        item.submenu = submenu
        menu.addItem(item)
        return submenu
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

    @objc private func compareVoice() {
        comparison.show()
    }

    @objc private func insert(_ sender: NSMenuItem) {
        dictation.insert(sender.tag)
    }

    @objc private func copyDictation(_ sender: NSMenuItem) {
        dictation.copy(sender.tag)
    }

    @objc private func copyOriginal(_ sender: NSMenuItem) {
        dictation.copy(sender.tag, original: true)
    }

    @objc private func toggleLiveWords() {
        settings.showsLiveWords.toggle()
    }

    @objc private func previewLiveWords() {
        dictation.previewLiveWords()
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

    @objc private func toggleSessions() {
        dictation.sessions.enabled.toggle()
    }

    @objc private func toggleLearning() {
        settings.learnsCorrections.toggle()
    }

    @objc private func forgetRule(_ sender: NSMenuItem) {
        guard let pair = sender.representedObject as? [String], pair.count == 2 else { return }
        try? LearnedRules.remove(heard: pair[0], meant: pair[1])
    }

    @objc private func forgetName(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String else { return }
        try? RememberedNames.forget(name)
    }

    @objc private func forgetNames() {
        try? RememberedNames.forget(nil)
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
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(insert(_:)):
            !comparison.isRecording && !dictation.isBusy && dictation.history[item.tag] != nil
        case #selector(copyDictation(_:)), #selector(copyOriginal(_:)):
            dictation.history[item.tag] != nil
        case #selector(toggleScreenText): settings.usesScreenContext
        case #selector(previewLiveWords): !comparison.isRecording && !dictation.isBusy
        default: true
        }
    }
}

/// A non-interactive heading. Keep the actions below it as standard menu
/// items, including their checkmarks, keyboard navigation and submenus.
struct MenuStatus: View {
    let title: String
    let detail: String
    let icon: NSImage?
    let showKey: Bool

    var body: some View {
        HStack(spacing: 11) {
            if let icon {
                Image(nsImage: icon)
                    .resizable().scaledToFit().frame(width: 22, height: 22)
                    .foregroundStyle(ink)
                    .frame(width: 36, height: 36)
                    .background(ClearFace(shape: Circle()))
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 13, weight: .semibold))
                Text(detail).font(.system(size: 11.5)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 3)
            if showKey {
                Image(systemName: "option").font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 26, height: 21)
            }
        }
        .padding(.horizontal, 15)
        .padding(.vertical, 9)
        .frame(minWidth: 247, idealWidth: 252, maxWidth: 305)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title). \(detail)")
    }
}
