import AppKit
import ApplicationServices
import os
import ScreenCaptureKit
import Vision

/// The focused text field: what it held, and where the cursor was.
struct FieldState: @unchecked Sendable {
    let element: AXUIElement
    let value: String
    /// The selection in `value`, in UTF-16 units, as Accessibility reports it.
    let selection: NSRange
}

/// What is on screen where a dictation lands.
struct ScreenSnapshot: Sendable {
    /// Bundle identifier of the frontmost app.
    var app: String?
    /// Text around the cursor, with the window title; empty if none could be read.
    var text = ""
}

/// Reads the text where a dictation lands: the focused field through
/// Accessibility, or, if the user allowed it, the focused window's pixels with
/// on-device text recognition. Nothing read here is stored.
enum ScreenReader {
    /// How long one Accessibility call may wait on the target app, so a hung app
    /// can't stall a dictation. Set on the system-wide element, it is also the
    /// default for every element sawt reads.
    private static let axTimeout: Float = 0.25
    /// Text kept before and after the cursor. Terminals expose their whole
    /// scrollback; the part near the cursor is what is on screen.
    private static let textBefore = 4000
    private static let textAfter = 1000
    /// Recognized text kept, from the bottom of the window, where a prompt usually is.
    private static let recognizedLimit = 8000
    /// The long side of the captured window, in pixels. More costs time, not accuracy.
    private static let captureLimit: CGFloat = 2500
    /// Read with `log show --last 10m --predicate 'subsystem == "dev.sawt.app"'`.
    private static let log = Logger(subsystem: "dev.sawt.app", category: "timing")

    /// The focused text field in the frontmost app, or nil if there is none,
    /// it can't be read, or it is a password field. Blocks briefly.
    static func focusedField() -> FieldState? {
        guard AXIsProcessTrusted() else { return nil }
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, axTimeout)
        guard let element = element(kAXFocusedUIElementAttribute, of: system) else { return nil }
        AXUIElementSetMessagingTimeout(element, axTimeout)
        guard !isSecure(element), let value = value(of: element) else { return nil }
        let selection = selectedRange(of: element) ?? NSRange(location: value.utf16.count, length: 0)
        return FieldState(element: element, value: value, selection: selection)
    }

    /// What `element` holds now, or nil if it can no longer be read.
    static func value(of element: AXUIElement) -> String? {
        attribute(kAXValueAttribute, of: element) as? String
    }

    /// The text where a dictation lands. Recognizes the focused window's text
    /// only if `allowOCR`, Accessibility gave none, and Screen Recording is allowed.
    static func snapshot(allowOCR: Bool) async -> ScreenSnapshot {
        // Accessibility and recognition both block; keep them off the caller's actor.
        await Task.detached(priority: .userInitiated) {
            await read(allowOCR: allowOCR)
        }.value
    }

    /// True if Screen Recording is allowed for sawt.
    static var canCaptureScreen: Bool {
        CGPreflightScreenCaptureAccess()
    }

    /// Asks for Screen Recording; true if already allowed.
    @discardableResult
    static func requestCapture() -> Bool {
        CGRequestScreenCaptureAccess()
    }

    // MARK: - Snapshot

    private static func read(allowOCR: Bool) async -> ScreenSnapshot {
        let start = Date()
        let front = NSWorkspace.shared.frontmostApplication
        let pid = front?.processIdentifier
        var snapshot = ScreenSnapshot(app: front?.bundleIdentifier)

        let title = pid.flatMap(windowTitle(pid:))
        var body = focusedField().map(textAroundCursor) ?? ""
        var source = "accessibility"
        // Terminals and many Electron apps expose nothing; their pixels still show the text.
        if body.isEmpty, allowOCR, let pid, canCaptureScreen {
            body = await recognizeWindowText(pid: pid)
            source = "recognition"
        }

        snapshot.text = [title ?? "", body].filter { !$0.isEmpty }.joined(separator: "\n")
        let ms = Int(Date().timeIntervalSince(start) * 1000)
        log.debug("screen \(source, privacy: .public): \(snapshot.text.utf16.count) units in \(ms) ms")
        return snapshot
    }

    /// The field's text near the cursor, cut at whole characters.
    private static func textAroundCursor(_ field: FieldState) -> String {
        let text = field.value as NSString
        let cursor = min(max(field.selection.location, 0), text.length)
        let lower = max(cursor - textBefore, 0)
        let upper = min(cursor + textAfter, text.length)
        let range = text.rangeOfComposedCharacterSequences(for: NSRange(location: lower, length: upper - lower))
        return text.substring(with: range)
    }

    /// Title of the app's focused window, or nil if it has none or can't be read.
    private static func windowTitle(pid: pid_t) -> String? {
        guard AXIsProcessTrusted() else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, axTimeout)
        guard let window = element(kAXFocusedWindowAttribute, of: app) else { return nil }
        AXUIElementSetMessagingTimeout(window, axTimeout)
        guard let title = attribute(kAXTitleAttribute, of: window) as? String else { return nil }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    // MARK: - Accessibility

    private static func attribute(_ name: String, of element: AXUIElement) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value
    }

    private static func element(_ name: String, of element: AXUIElement) -> AXUIElement? {
        guard let value = attribute(name, of: element), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    /// Password fields report themselves by role or subrole; some only say so
    /// in their role description.
    private static func isSecure(_ element: AXUIElement) -> Bool {
        let secure = kAXSecureTextFieldSubrole
        if attribute(kAXRoleAttribute, of: element) as? String == secure { return true }
        if attribute(kAXSubroleAttribute, of: element) as? String == secure { return true }
        let description = attribute(kAXRoleDescriptionAttribute, of: element) as? String
        return description?.localizedCaseInsensitiveContains("secure") == true
    }

    private static func selectedRange(of element: AXUIElement) -> NSRange? {
        guard let value = attribute(kAXSelectedTextRangeAttribute, of: element),
              CFGetTypeID(value) == AXValueGetTypeID()
        else { return nil }
        let axValue = value as! AXValue
        var range = CFRange()
        guard AXValueGetType(axValue) == .cfRange, AXValueGetValue(axValue, .cfRange, &range) else { return nil }
        return NSRange(location: range.location, length: range.length)
    }

    // MARK: - Recognition

    /// Text in the app's frontmost window, read from its pixels, or "" on any
    /// failure. The image lives only inside this call.
    private static func recognizeWindowText(pid: pid_t) async -> String {
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            // Windows come front to back; layer 0 skips menus, panels and overlays.
            guard let window = content.windows.first(where: {
                $0.owningApplication?.processID == pid && $0.windowLayer == 0 && $0.isOnScreen
            }) else { return "" }

            let filter = SCContentFilter(desktopIndependentWindow: window)
            let size = window.frame.size
            guard size.width > 0, size.height > 0 else { return "" }
            let scale = min(CGFloat(filter.pointPixelScale), captureLimit / max(size.width, size.height))
            let configuration = SCStreamConfiguration()
            configuration.width = max(Int(size.width * scale), 1)
            configuration.height = max(Int(size.height * scale), 1)
            configuration.showsCursor = false

            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
            return try recognizeText(in: image)
        } catch {
            return ""
        }
    }

    /// Lines of text in `image`, top to bottom and left to right within a line,
    /// keeping the bottom if there is too much.
    private static func recognizeText(in image: CGImage) throws -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        // Code, paths and names are what context is for; correction would "fix" them.
        request.usesLanguageCorrection = false
        request.recognitionLanguages = ["en-US"] + request.recognitionLanguages.filter { $0 != "en-US" }
        try VNImageRequestHandler(cgImage: image).perform([request])

        let lines = readingOrder(request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
        let text = lines.joined(separator: "\n")
        guard text.count > recognizedLimit else { return text }
        // Start the kept part on a whole line.
        let tail = text.suffix(recognizedLimit)
        if text[text.index(before: tail.startIndex)] == "\n" { return String(tail) }
        guard let newline = tail.firstIndex(of: "\n") else { return String(tail) }
        return String(tail[tail.index(after: newline)...])
    }

    /// Sorts observations top to bottom; ones sharing a line go left to right.
    /// Vision's boxes are normalized with the origin at the bottom left.
    private static func readingOrder(_ observations: [VNRecognizedTextObservation]) -> [VNRecognizedTextObservation] {
        let byTop = observations.sorted { $0.boundingBox.maxY > $1.boundingBox.maxY }
        var rows: [[VNRecognizedTextObservation]] = []
        for observation in byTop {
            let box = observation.boundingBox
            if let first = rows.last?.first?.boundingBox, abs(box.midY - first.midY) < first.height / 2 {
                rows[rows.count - 1].append(observation)
            } else {
                rows.append([observation])
            }
        }
        return rows.flatMap { $0.sorted { $0.boundingBox.minX < $1.boundingBox.minX } }
    }
}
