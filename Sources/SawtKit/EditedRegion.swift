import Foundation

/// Finds what became of pasted text once the user has edited the field.
public enum EditedRegion {
    /// The part of `now` standing where `pasted` went, or nil if the text
    /// around it changed too, so the edit can't be told apart from other typing.
    /// `before` is the field's text before the paste, and `selection` what the
    /// paste replaced, in UTF-16 units as Accessibility reports them.
    public static func find(before: String, selection: NSRange, pasted: String, now: String) -> String? {
        let field = before as NSString
        guard selection.location != NSNotFound, selection.location >= 0, selection.length >= 0,
              selection.upperBound <= field.length
        else { return nil }
        // Compared unit by unit, as Accessibility counts them.
        let prefix = Array(field.substring(to: selection.location).utf16)
        let suffix = Array(field.substring(from: selection.upperBound).utf16)
        let current = Array(now.utf16)
        guard current.count >= prefix.count + suffix.count,
              current.starts(with: prefix), current.reversed().starts(with: suffix.reversed())
        else { return nil }
        let middle = current[prefix.count ..< current.count - suffix.count]
        return String(decoding: middle, as: UTF16.self)
    }
}
