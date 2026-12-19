import AppKit
import Testing
@testable import SawtKit

@Suite struct DictationHistoryTests {
    private let now = Date(timeIntervalSince1970: 1000)

    @Test func aNewHoldCannotOverwriteAnUnpastedTakeOrRetargetItsMenuAction() {
        var history = DictationHistory()
        let first = history.remember(text: "First.", raw: "first", review: "kept", pasted: false, at: now)
        let second = history.remember(text: "Next", raw: "Next", review: "", pasted: true, at: now)
        let latest = history.remember(text: "Third", raw: "Third", review: "", pasted: false, at: now)
        #expect(history.entries.map(\.id) == [latest, first])
        #expect(history[first]?.text == "First.")
        #expect(history[first]?.raw == "first")
        #expect(history[second] == nil)
        history.pasted(first)
        #expect(history[first] == nil)
        #expect(history[latest]?.needsPaste == true)
        history.pasted(latest)
        #expect(history[latest]?.needsPaste == false)
        #expect(history[latest]?.text == "Third")
    }

    @Test func recoveryIsBoundedAndEachExpiryOnlyClearsItsOwnRecording() {
        var history = DictationHistory()
        let ids = (0..<6).map { index in
            history.remember(text: "same", raw: "same", review: "", pasted: false,
                             at: now.addingTimeInterval(Double(index)))
        }
        #expect(history.entries.map(\.id) == Array(ids.dropFirst().reversed()))
        history.forget(ids[0])
        history.forget(ids[1])
        #expect(history.entries.map(\.id) == Array(ids.dropFirst(2).reversed()))
    }

    @MainActor @Test func recoveryControlsDoNotTakeFocusOrRunAnOlderAction() throws {
        let notice = PasteNotice()
        defer { notice.dismiss() }
        let panel = notice.panel
        var actions = [String]()
        func show(_ take: String) {
            notice.show("Place your cursor, then click Insert", insert: { actions.append("insert " + take) },
                        copy: { actions.append("copy " + take) })
            panel.layoutIfNeeded()
        }
        show("old")
        show("new")
        #expect(panel.isVisible)
        #expect(panel.styleMask.contains(.nonactivatingPanel))
        #expect(!panel.canBecomeKey)
        #expect(!panel.ignoresMouseEvents)
        let row = try #require(panel.contentView?.subviews.compactMap { $0 as? NSStackView }.first)
        let buttons = row.arrangedSubviews.compactMap { $0 as? NSButton }
        let insert = try #require(buttons.first { $0.title == "Insert" })
        let copy = try #require(buttons.first { $0.title == "Copy" })
        #expect(!insert.frame.isEmpty && row.bounds.contains(insert.frame))
        #expect(!copy.frame.isEmpty && row.bounds.contains(copy.frame))
        insert.performClick(nil)
        #expect(!panel.isVisible)
        #expect(actions == ["insert new"])
        show("next")
        copy.performClick(nil)
        #expect(!panel.isVisible)
        #expect(actions == ["insert new", "copy next"])
        show("dismissed")
        notice.dismiss()
        insert.performClick(nil)
        #expect(actions == ["insert new", "copy next"])
    }
}
