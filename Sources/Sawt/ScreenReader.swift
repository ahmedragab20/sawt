import AppKit
import ApplicationServices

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
    /// The focused text field in the frontmost app, or nil if there is none,
    /// it can't be read, or it is a password field. Blocks briefly.
    static func focusedField() -> FieldState? {
        fatalError("t4")
    }

    /// What `element` holds now, or nil if it can no longer be read.
    static func value(of element: AXUIElement) -> String? {
        fatalError("t4")
    }

    /// The text where a dictation lands. Recognizes the focused window's text
    /// only if `allowOCR`, Accessibility gave none, and Screen Recording is allowed.
    static func snapshot(allowOCR: Bool) async -> ScreenSnapshot {
        fatalError("t4")
    }

    /// True if Screen Recording is allowed for sawt.
    static var canCaptureScreen: Bool {
        fatalError("t4")
    }

    /// Asks for Screen Recording; true if already allowed.
    @discardableResult
    static func requestCapture() -> Bool {
        fatalError("t4")
    }
}
