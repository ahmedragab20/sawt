import Foundation

/// Local evidence for one hold. Keep the two sides of the caret distinct
/// from text that will be replaced and from text in the rest of the window.
public struct DictationContext: Sendable, Equatable {
    public var title = ""
    public var terminalBuffer = false
    public var visible = ""
    public var before = ""
    public var selection = ""
    public var after = ""

    public init() {}

    public init(field: String, range: NSRange) {
        // Accessibility ranges count UTF-16 units and can be stale.
        guard range.location >= 0, range.length >= 0,
              range.location <= field.utf16.count, range.length <= field.utf16.count - range.location,
              let selected = Range(range, in: field),
              selected.lowerBound.samePosition(in: field) != nil,
              selected.upperBound.samePosition(in: field) != nil
        else { return }
        before = String(field[..<selected.lowerBound].suffix(4000))
        selection = String(field[selected].prefix(500))
        after = String(field[selected.upperBound...].prefix(1000))
    }

    private var titleParts: [String] {
        title.split(whereSeparator: { "•·—|".contains($0) })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    /// Package names help the decoder only. Keep them out of the screen
    /// text used by subsequent spelling corrections and review.
    public func vocabulary(_ terms: [String], commands: @autoclosure () -> CommandVocabulary) -> [String] {
        guard terminalBuffer else { return terms }
        let tools = commands()
        if let name = titleParts.lazy.compactMap({ tools.packages[$0] }).first {
            guard !terms.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) else { return terms }
            return [name] + terms
        }
        // Only supplement sparse context. A longer list of nearby names
        // provides better evidence than unrelated installed packages.
        guard terms.count < 6 else { return terms }
        let known = Set(terms.map { $0.lowercased() })
        return terms + tools.abbreviations.filter { !known.contains($0.lowercased()) }
    }

    /// The vocabulary has a cap and breaks ties by first occurrence. Feed
    /// it nearby lines first. The model prompt keeps the original order.
    public var screen: String {
        func latestFirst(_ text: String) -> String {
            text.split(whereSeparator: \.isNewline).reversed().joined(separator: "\n")
        }
        return [titleParts.joined(separator: "\n"), latestFirst(before), selection, after, latestFirst(visible)]
            .filter { !$0.isEmpty }.joined(separator: "\n")
    }

    /// A short draft rarely contains the names in the discussion above it.
    public var needsWindowText: Bool {
        before.count + after.count + selection.count < 160
    }

    /// Keep the part nearest the insertion point. Encode as data so quoted
    /// conversation and dictated instructions cannot change the prompt format.
    public func prompt(speech: String, draft: String, app: String?) throws -> String {
        var fields: [String: String] = [
            "application": app ?? "",
            "windowTitle": String(title.prefix(160)),
            "visibleText": String(visible.suffix(900)),
            "beforeCursor": String(before.suffix(650)),
            "replacing": String(selection.prefix(180)),
            "afterCursor": String(after.prefix(250)),
        ]
        fields = fields.filter { !$0.value.isEmpty }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        func quoted(_ text: String) throws -> String {
            String(decoding: try encoder.encode(text), as: UTF8.self)
        }
        let context = String(decoding: try encoder.encode(fields), as: UTF8.self)
        return "Context: \(context)\nSpeech: \(try quoted(speech))\nDRAFT: \(try quoted(draft))"
    }

    /// A recognizer can omit a space even within one hold. Limit repair
    /// to plain words so URL queries, member access and operators survive.
    public static func separateSentences(_ text: String) -> String {
        guard text.contains("?") || text.contains("!") else { return text }
        return text.replacingOccurrences(
            of: #"(?<!\S)([A-Za-z]+[?!])(?=[A-Z][a-z]*[,.!?]?(?:\s|$))"#,
            with: "$1 ", options: .regularExpression
        )
    }

    static func endsProse(_ text: String) -> Bool {
        guard let last = text.last else { return false }
        if "”’»\"".contains(last) {
            return text.dropLast().last.map { ".?!؟…".contains($0) } ?? false
        }
        return last.isLetter || last.isNumber || ".,;:?!؟،؛…".contains(last)
    }

    static func startsProse(_ text: String) -> Bool {
        guard let first = text.first else { return false }
        return first.isLetter || first.isNumber || "“‘«\"".contains(first)
    }

    /// Join prose at the actual caret. Leave code, line breaks and punctuation
    /// in the surrounding field intact. Never copy any of that text into a paste.
    public func insertion(_ text: String) -> String {
        guard !text.isEmpty, !text.contains("\n") else { return text }
        // An insertion inside a word or after a member access may be a
        // partial identifier. There is no reliable word boundary to add.
        if let left = before.last, let right = after.first,
           left.isLetter || left.isNumber, right.isLetter || right.isNumber,
           !text.contains(where: \.isWhitespace) {
            return text
        }
        if before.last == ".", text.first?.isLowercase == true { return text }
        var result = text
        if let next = after.first, ".,;:?!".contains(next), result.last == ".",
           result.count > 1, !result.hasSuffix("..") {
            result.removeLast()
        }
        if Self.endsProse(before), Self.startsProse(result) {
            result = " " + result
        }
        if let next = after.first, next.isLetter || next.isNumber,
           Self.endsProse(result) {
            result += " "
        }
        return result
    }
}
