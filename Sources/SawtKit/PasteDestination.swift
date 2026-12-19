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

    public init(pid: pid_t, window: AXUIElement?, element: AXUIElement?, secure: Bool, selection: NSRange?) {
        self.pid = pid
        self.window = window
        self.element = element
        self.secure = secure
        self.selection = selection
    }

    public func permits(_ current: PasteDestination, previousInsertion: Int? = nil) -> Bool {
        guard !secure, !current.secure, pid == current.pid,
              window == current.window, element == current.element
        else { return false }
        if selection == current.selection { return true }
        // A second hold can start before the first paste moves the caret.
        // Only accept the exact advance accounted for by that paste.
        guard let selection, let next = current.selection, let previousInsertion,
              selection.location != NSNotFound, next.location != NSNotFound,
              selection.length == 0, next.length == 0, next.location >= selection.location
        else { return false }
        return next.location - selection.location == previousInsertion
    }
}
