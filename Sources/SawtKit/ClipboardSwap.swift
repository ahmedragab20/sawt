import AppKit

/// Puts text on the clipboard for a moment, then puts back what was there.
@MainActor
public final class ClipboardSwap {
    /// Tells clipboard managers to skip this entry (nspasteboard.org).
    private static let transientType = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")

    private let pasteboard: NSPasteboard
    /// What to put back, and the clipboard state that shows the text is ours.
    private var held: (items: [NSPasteboardItem], change: Int)?

    public init(pasteboard: NSPasteboard) {
        self.pasteboard = pasteboard
    }

    /// Puts `text` on the clipboard. Pass the result to `restore` afterwards.
    public func put(_ text: String) -> Int {
        // While an earlier swap is waiting to restore, the clipboard holds that
        // swap's text and `held` holds what the user had.
        let waiting = held.flatMap { $0.change == pasteboard.changeCount ? $0.items : nil }
        let saved = waiting ?? snapshot()

        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        pasteboard.setData(Data(), forType: Self.transientType)
        held = (saved, pasteboard.changeCount)
        return pasteboard.changeCount
    }

    /// Puts the old clipboard back, unless a newer `put` now owns the restore
    /// or something else has been copied since.
    public func restore(_ ticket: Int) {
        guard let held, held.change == ticket else { return }
        self.held = nil
        guard pasteboard.changeCount == ticket else { return }
        pasteboard.clearContents()
        if !held.items.isEmpty {
            pasteboard.writeObjects(held.items)
        }
    }

    private func snapshot() -> [NSPasteboardItem] {
        (pasteboard.pasteboardItems ?? []).map { item in
            let copy = NSPasteboardItem()
            for type in item.types {
                if let data = item.data(forType: type) {
                    copy.setData(data, forType: type)
                }
            }
            return copy
        }
    }
}
