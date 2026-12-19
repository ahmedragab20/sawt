import AppKit
import ApplicationServices
import os
import SawtKit
import ScreenCaptureKit
import Vision

/// The focused text field: what it held, and where the cursor was.
struct FieldState: @unchecked Sendable {
    let element: AXUIElement
    let value: String
    /// The selection in `value`, in UTF-16 units, as Accessibility reports it.
    let selection: NSRange
}

/// Reads the text where a dictation lands: the focused field through
/// Accessibility, or, if the user allowed it, the focused window's pixels with
/// on-device text recognition. Nothing read here is stored.
enum ScreenReader {
    /// How long one Accessibility call may wait on the target app, so a hung app
    /// can't stall a dictation.
    private static let axTimeout: Float = 0.12
    /// Recognized text kept, from the bottom of the window, where a prompt usually is.
    private static let recognizedLimit = 8000
    /// The long side of the captured window, in pixels. More costs time, not accuracy.
    private static let captureLimit: CGFloat = 2500
    /// Read with `log show --last 10m --predicate 'subsystem == "dev.sawt.app"'`.
    private static let log = Logger(subsystem: "dev.sawt.app", category: "timing")

    /// Bind both the read and the eventual paste to the frontmost process at
    /// key down. Never substitute the app that happens to be frontmost later.
    static func destination(pid: pid_t) -> PasteDestination? {
        guard AXIsProcessTrusted(), let front = NSWorkspace.shared.frontmostApplication,
              front.processIdentifier == pid else {
            return nil
        }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, axTimeout)
        let window = element(kAXFocusedWindowAttribute, of: app)
        let field = element(kAXFocusedUIElementAttribute, of: app)
        if let field { AXUIElementSetMessagingTimeout(field, axTimeout) }
        let secure = field.map(isSecure) ?? false
        return PasteDestination(
            pid: pid, window: window, element: field, secure: secure,
            selection: secure ? nil : field.flatMap(selectedRange),
            terminalBuffer: !secure && front.bundleIdentifier == "com.superlogical.rex"
                && field.map(isTerminalBuffer) == true
        )
    }

    /// Rex also has ordinary editable controls, such as search fields.
    private static func isTerminalBuffer(_ element: AXUIElement) -> Bool {
        guard attribute(kAXRoleAttribute, of: element) as? String == kAXTextAreaRole else { return false }
        var writable = DarwinBoolean(false)
        return AXUIElementIsAttributeSettable(element, kAXValueAttribute as CFString, &writable) == .success
            && !writable.boolValue
    }

    static func field(at destination: PasteDestination) -> FieldState? {
        guard !destination.secure, let element = destination.element, let value = value(of: element) else { return nil }
        let selection = destination.selection ?? NSRange(location: value.utf16.count, length: 0)
        return FieldState(element: element, value: value, selection: selection)
    }

    /// Recheck security even for an element retained by the correction watcher.
    static func value(of element: AXUIElement) -> String? {
        guard !isSecure(element) else { return nil }
        return attribute(kAXValueAttribute, of: element) as? String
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

    /// Called off the main thread. A password field must not fall through
    /// to reading the rest of the window, including its pixels.
    static func snapshot(
        at target: PasteDestination, allowOCR: Bool, partial: @Sendable (DictationContext) -> Void
    ) async -> DictationContext {
        var context = DictationContext()
        guard !target.secure else { return context }
        let start = Date()
        let field = field(at: target)
        if let field {
            context = DictationContext(field: field.value, range: field.selection)
        }
        context.terminalBuffer = target.terminalBuffer
        if field != nil || target.terminalBuffer { partial(context) }
        if let window = target.window {
            AXUIElementSetMessagingTimeout(window, axTimeout)
            context.title = String((attribute(kAXTitleAttribute, of: window) as? String ?? "").prefix(300))
            if context.needsWindowText {
                partial(context)
                context.visible = visibleText(in: window, excluding: target.element)
            }
        }
        var source = "accessibility"
        if allowOCR, context.needsWindowText, context.visible.count < 160, canCaptureScreen,
           let current = destination(pid: target.pid), target.permits(current) {
            partial(context)
            let text = await recognizeWindowText(pid: target.pid, title: context.title)
            if !text.isEmpty {
                context.visible = text
                source = "recognition"
            }
        }
        let ms = Int(Date().timeIntervalSince(start) * 1000)
        log.debug("screen \(source, privacy: .public): \(context.screen.utf16.count) units in \(ms) ms")
        return context
    }

    /// A chat's composer is often empty. Look for nearby visible labels in
    /// the same window, without reading other inputs or walking a whole page.
    private static func visibleText(in window: AXUIElement, excluding field: AXUIElement?) -> String {
        guard let bounds = frame(of: window) else { return "" }
        let deadline = ContinuousClock.now + .milliseconds(100)
        var remaining = 100
        var lines: [(CGFloat, String)] = []
        func visit(_ node: AXUIElement, depth: Int) {
            guard remaining > 0, depth < 14, ContinuousClock.now < deadline, node != field else { return }
            remaining -= 1
            AXUIElementSetMessagingTimeout(node, axTimeout)
            let role = attribute(kAXRoleAttribute, of: node) as? String
            if role == kAXStaticTextRole {
                guard let rect = frame(of: node), rect.intersects(bounds),
                      let value = attribute(kAXValueAttribute, of: node) as? String,
                      !value.isEmpty
                else { return }
                lines.append((rect.minY, String(value.suffix(1000))))
                return
            }
            guard let role, [kAXWindowRole, kAXGroupRole, kAXScrollAreaRole, kAXListRole, kAXRowRole,
                             kAXTableRole, kAXSplitGroupRole, "AXWebArea", "AXSection"].contains(role)
            else { return }
            let children = attribute(kAXVisibleChildrenAttribute, of: node)
                ?? attribute(kAXChildrenAttribute, of: node)
            guard let children = children as? [AXUIElement] else { return }
            for child in children.suffix(remaining).reversed() {
                visit(child, depth: depth + 1)
                if remaining == 0 || ContinuousClock.now >= deadline { break }
            }
        }
        visit(window, depth: 0)
        let text = lines.sorted { $0.0 < $1.0 }.map(\.1).joined(separator: "\n")
        return String(text.suffix(2500))
    }

    private static func frame(of element: AXUIElement) -> CGRect? {
        guard let position = attribute(kAXPositionAttribute, of: element),
              let size = attribute(kAXSizeAttribute, of: element),
              CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID()
        else { return nil }
        var point = CGPoint.zero
        var dimensions = CGSize.zero
        guard AXValueGetValue(position as! AXValue, .cgPoint, &point),
              AXValueGetValue(size as! AXValue, .cgSize, &dimensions)
        else { return nil }
        return CGRect(origin: point, size: dimensions)
    }

    // MARK: - Accessibility

    private static func attribute(_ name: String, of element: AXUIElement, retryBusy: Bool = false) -> CFTypeRef? {
        var value: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(element, name as CFString, &value)
        // A busy app can miss one short AX deadline. Retry on the same
        // element only for a timeout, never for a different focus or value.
        if result == .cannotComplete, retryBusy { return attribute(name, of: element) }
        return result == .success ? value : nil
    }

    private static func element(_ name: String, of element: AXUIElement) -> AXUIElement? {
        guard let value = attribute(name, of: element, retryBusy: true),
              CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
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
        guard let value = attribute(kAXSelectedTextRangeAttribute, of: element, retryBusy: true),
              CFGetTypeID(value) == AXValueGetTypeID()
        else { return nil }
        let axValue = value as! AXValue
        var range = CFRange()
        guard AXValueGetType(axValue) == .cfRange, AXValueGetValue(axValue, .cfRange, &range) else { return nil }
        guard range.location >= 0, range.location != NSNotFound, range.length >= 0,
              range.length <= Int.max - range.location else { return nil }
        return NSRange(location: range.location, length: range.length)
    }

    // MARK: - Recognition

    /// Text in the app's frontmost window, read from its pixels, or "" on any
    /// failure. The image lives only inside this call.
    private static func recognizeWindowText(pid: pid_t, title: String) async -> String {
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            // Windows come front to back; layer 0 skips menus, panels and overlays.
            guard let window = content.windows.first(where: {
                $0.owningApplication?.processID == pid && $0.windowLayer == 0 && $0.isOnScreen
                    && (title.isEmpty || $0.title == title)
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
