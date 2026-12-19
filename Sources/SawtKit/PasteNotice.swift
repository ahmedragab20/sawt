import AppKit

/// The controls must accept a click without taking focus from the chosen field.
/// Keep the listening HUD itself click-through.
@MainActor
public final class PasteNotice: NSObject {
    let panel = NSPanel(
        contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true
    )
    private let detail = NSTextField(labelWithString: "")
    private var insert: (() -> Void)?
    private var copyText: (() -> Void)?
    private var timeout: DispatchWorkItem?

    public override init() {
        super.init()
        panel.isFloatingPanel = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.hidesOnDeactivate = false
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true

        let glass = NSVisualEffectView()
        glass.material = .hudWindow
        glass.state = .active
        glass.wantsLayer = true
        glass.layer?.cornerRadius = 22
        glass.layer?.masksToBounds = true
        panel.contentView = glass

        let title = NSTextField(labelWithString: "Dictation ready")
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        detail.font = .systemFont(ofSize: 12)
        detail.textColor = .labelColor
        detail.alphaValue = 0.85
        let labels = NSStackView(views: [title, detail])
        labels.orientation = .vertical
        labels.alignment = .leading
        labels.spacing = 2

        let paste = NSButton(title: "Insert", target: self, action: #selector(insertClicked))
        paste.bezelColor = .controlAccentColor
        let copy = NSButton(title: "Copy", target: self, action: #selector(copyClicked))
        let close = NSButton(title: "", target: self, action: #selector(dismiss))
        close.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "Dismiss")
        close.contentTintColor = .labelColor
        close.alphaValue = 0.75
        close.isBordered = false
        close.toolTip = "Dismiss · Available in the sawt menu for five minutes"
        for button in [paste, copy, close] { button.refusesFirstResponder = true }

        let row = NSStackView(views: [labels, paste, copy, close])
        row.spacing = 10
        row.setCustomSpacing(18, after: labels)
        row.translatesAutoresizingMaskIntoConstraints = false
        glass.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: glass.leadingAnchor, constant: 20),
            row.trailingAnchor.constraint(equalTo: glass.trailingAnchor, constant: -14),
            row.topAnchor.constraint(equalTo: glass.topAnchor, constant: 12),
            row.bottomAnchor.constraint(equalTo: glass.bottomAnchor, constant: -12),
        ])
    }

    public func show(_ message: String, insert: @escaping () -> Void, copy: @escaping () -> Void) {
        dismiss()
        self.insert = insert
        copyText = copy
        detail.stringValue = message
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        if let area = screen?.visibleFrame, let size = panel.contentView?.fittingSize {
            let origin = NSPoint(x: area.midX - size.width / 2, y: area.minY + 72 - size.height / 2)
            panel.setFrame(NSRect(origin: origin, size: size).integral, display: true)
        }
        panel.orderFrontRegardless()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.dismiss() }
        }
        timeout = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 30, execute: work)
    }

    @objc public func dismiss() {
        timeout?.cancel()
        timeout = nil
        panel.orderOut(nil)
        insert = nil
        copyText = nil
    }

    @objc private func insertClicked() {
        let action = insert
        dismiss()
        action?()
    }

    @objc private func copyClicked() {
        let action = copyText
        dismiss()
        action?()
    }
}
