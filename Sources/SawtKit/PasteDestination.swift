import ApplicationServices
import Foundation

/// Identity only. Even with context disabled we can refuse a late paste
/// without reading the contents of the focused field.
public struct PasteDestination: @unchecked Sendable {
    public let pid: pid_t
    public let window: AXUIElement?
    public let element: AXUIElement?
    public let secure: Bool
    public let selection: NSRange?
    public let terminalBuffer: Bool

    public init(
        pid: pid_t, window: AXUIElement?, element: AXUIElement?, secure: Bool, selection: NSRange?,
        terminalBuffer: Bool = false
    ) {
        self.pid = pid
        self.window = window
        self.element = element
        self.secure = secure
        self.selection = selection
        self.terminalBuffer = terminalBuffer
    }

    public func permits(_ current: PasteDestination, previousInsertion: Int? = nil) -> Bool {
        mismatch(with: current, previousInsertion: previousInsertion) == nil
    }

    public enum Mismatch: String, Sendable { case secure, application, window, field, selection }

    public func mismatch(with current: PasteDestination, previousInsertion: Int? = nil) -> Mismatch? {
        guard !secure, !current.secure else { return .secure }
        guard pid == current.pid else { return .application }
        guard window == current.window else { return .window }
        guard element == current.element else { return .field }
        if selection == current.selection { return nil }
        guard let selection, let next = current.selection,
              selection.location != NSNotFound, next.location != NSNotFound,
              selection.length == 0, next.length == 0
        else { return .selection }
        // A terminal's read-only scrollback changes as output arrives. Its
        // offset isn't an editable caret. Still require the very same pane.
        if terminalBuffer, current.terminalBuffer, window != nil, element != nil { return nil }
        // A second hold can start before the first paste moves the caret.
        // Only accept the exact advance accounted for by that paste.
        guard let previousInsertion, next.location >= selection.location,
              next.location - selection.location == previousInsertion else { return .selection }
        return nil
    }
}

/// A terminal exposes scrollback, not the prompt. Remember only whether
/// Sawt left a prose boundary in this pane. Never retain the pasted words.
public struct TerminalContinuation: Sendable {
    private let destination: PasteDestination
    private let time: ContinuousClock.Instant
    private let input: UInt64

    public init?(_ text: String, at destination: PasteDestination, input: UInt64, now: ContinuousClock.Instant = .now) {
        guard destination.terminalBuffer, !destination.secure,
              destination.window != nil, destination.element != nil,
              (destination.selection?.length ?? 0) == 0,
              DictationContext.endsProse(text) else { return nil }
        self.destination = destination
        self.input = input
        self.time = now
    }

    public func insertion(_ text: String, at current: PasteDestination, input: UInt64,
                          now: ContinuousClock.Instant = .now) -> String {
        guard current.terminalBuffer, destination.permits(current), input == self.input,
              now - time < .seconds(60), DictationContext.startsProse(text) else { return text }
        return " " + text
    }
}
