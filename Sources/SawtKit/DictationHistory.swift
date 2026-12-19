import Foundation

/// Keep the latest result and a few earlier ones that couldn't be pasted.
/// Only text lives here. Menu items and expiry timers hold IDs, never text.
public struct DictationHistory {
    public struct Entry: Identifiable {
        public let id: Int
        public let date: Date
        public let text: String
        public let raw: String
        public let review: String
        public fileprivate(set) var needsPaste: Bool
    }

    private var nextID = 0
    public private(set) var entries: [Entry] = []

    public init() {}

    public subscript(id: Int) -> Entry? {
        entries.first { $0.id == id }
    }

    public mutating func remember(
        text: String, raw: String, review: String, pasted: Bool, at date: Date
    ) -> Int {
        entries.removeAll { !$0.needsPaste }
        if entries.count == 5 { entries.removeLast() }
        nextID += 1
        entries.insert(Entry(id: nextID, date: date, text: text, raw: raw, review: review, needsPaste: !pasted), at: 0)
        return nextID
    }

    public mutating func pasted(_ id: Int) {
        if entries.first?.id == id {
            entries[0].needsPaste = false
        } else {
            forget(id)
        }
    }

    public mutating func forget(_ id: Int) {
        entries.removeAll { $0.id == id }
    }
}
