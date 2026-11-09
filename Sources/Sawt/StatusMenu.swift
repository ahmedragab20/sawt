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

    private func openPrivacyPane(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }
}
