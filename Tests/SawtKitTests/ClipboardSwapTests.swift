import AppKit
import Foundation
import Testing
@testable import SawtKit

/// Each test uses its own named pasteboard, so the real clipboard is untouched.
@MainActor
@Suite struct ClipboardSwapTests {
    private let pasteboard = NSPasteboard(name: .init("sawt-tests-\(UUID().uuidString)"))

    private func copy(_ text: String) {
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    private var contents: String? {
        pasteboard.string(forType: .string)
    }

    @Test func putsTheTextThenRestores() {
        copy("mine")
        let swap = ClipboardSwap(pasteboard: pasteboard)
        let ticket = swap.put("dictated")
        #expect(contents == "dictated")
        swap.restore(ticket)
        #expect(contents == "mine")
    }

    @Test func anImageOnTheClipboardSurvives() {
        let image = Data([0x89, 0x50, 0x4E, 0x47])
        let item = NSPasteboardItem()
        item.setData(image, forType: .png)
        item.setString("mine", forType: .string)
        pasteboard.clearContents()
        pasteboard.writeObjects([item])

        let swap = ClipboardSwap(pasteboard: pasteboard)
        swap.restore(swap.put("dictated"))
        #expect(pasteboard.data(forType: .png) == image)
        #expect(contents == "mine")
    }

    @Test func clipboardManagersAreToldToSkipOnlyTheDictatedText() {
        let transient = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")
        copy("mine")
        let swap = ClipboardSwap(pasteboard: pasteboard)
        let ticket = swap.put("dictated")
        #expect(pasteboard.data(forType: transient) != nil)
        swap.restore(ticket)
        #expect(pasteboard.data(forType: transient) == nil)
    }

    @Test func quickSuccessivePastesStillRestoreTheOriginal() {
        copy("mine")
        let swap = ClipboardSwap(pasteboard: pasteboard)
        let first = swap.put("one")
        let second = swap.put("two")
        swap.restore(first)
        #expect(contents == "two")
        swap.restore(second)
        #expect(contents == "mine")
    }

    @Test func threeOverlappingPastesStillRestoreTheOriginal() {
        copy("mine")
        let swap = ClipboardSwap(pasteboard: pasteboard)
        let first = swap.put("one")
        let second = swap.put("two")
        swap.restore(first)
        let third = swap.put("three")
        swap.restore(second)
        swap.restore(third)
        #expect(contents == "mine")
    }

    @Test func anEmptyClipboardIsLeftEmpty() {
        pasteboard.clearContents()
        let swap = ClipboardSwap(pasteboard: pasteboard)
        swap.restore(swap.put("dictated"))
        #expect(contents == nil)
    }

    @Test func somethingCopiedBeforeTheRestoreIsKept() {
        copy("mine")
        let swap = ClipboardSwap(pasteboard: pasteboard)
        let ticket = swap.put("dictated")
        copy("newer")
        swap.restore(ticket)
        #expect(contents == "newer")
    }

    @Test func somethingCopiedBetweenPastesIsWhatGetsRestored() {
        copy("mine")
        let swap = ClipboardSwap(pasteboard: pasteboard)
        let first = swap.put("one")
        copy("newer")
        let second = swap.put("two")
        swap.restore(first)
        swap.restore(second)
        #expect(contents == "newer")
    }
}
