import Foundation
import Testing
@testable import SawtKit

@Suite struct EditedRegionTests {
    @Test func anUntouchedPasteComesBackAsPasted() {
        let found = EditedRegion.find(
            before: "Hello  there",
            selection: NSRange(location: 6, length: 0),
            pasted: "salt",
            now: "Hello salt there"
        )
        #expect(found == "salt")
    }

    @Test func aFixedWordComesBackFixed() {
        let found = EditedRegion.find(
            before: "Notes: ",
            selection: NSRange(location: 7, length: 0),
            pasted: "I use salt daily.",
            now: "Notes: I use sawt daily."
        )
        #expect(found == "I use sawt daily.")
    }

    @Test func typingOutsideThePasteGivesNothing() {
        let found = EditedRegion.find(
            before: "Notes: ",
            selection: NSRange(location: 7, length: 0),
            pasted: "I use salt daily.",
            now: "Todo: I use sawt daily."
        )
        #expect(found == nil)
    }

    @Test func typingAtTheEndOfTheFieldJoinsThePaste() {
        // Nothing follows the paste to mark where it ends.
        let found = EditedRegion.find(
            before: "Hi ",
            selection: NSRange(location: 3, length: 0),
            pasted: "Sam",
            now: "Hi Sam and"
        )
        #expect(found == "Sam and")
    }

    @Test func typingAfterThePasteGivesNothing() {
        let changedSuffix = EditedRegion.find(
            before: "Hi , bye",
            selection: NSRange(location: 3, length: 0),
            pasted: "Sam",
            now: "Hi Sam; bye"
        )
        #expect(changedSuffix == nil)
    }

    @Test func aPasteIntoAnEmptyFieldIsAllOfIt() {
        let found = EditedRegion.find(
            before: "",
            selection: NSRange(location: 0, length: 0),
            pasted: "use state",
            now: "useState"
        )
        #expect(found == "useState")
    }

    @Test func aPasteOverASelectionTakesItsPlace() {
        let found = EditedRegion.find(
            before: "Call OLD today",
            selection: NSRange(location: 5, length: 3),
            pasted: "Sarah",
            now: "Call Sara today"
        )
        #expect(found == "Sara")
    }

    @Test func offsetsCountUTF16Units() {
        // 👋 is two UTF-16 units, so the paste went in at 3.
        let emoji = EditedRegion.find(
            before: "👋 !",
            selection: NSRange(location: 3, length: 0),
            pasted: "salt",
            now: "👋 sawt!"
        )
        #expect(emoji == "sawt")
        let arabic = EditedRegion.find(
            before: "مرحبا  يا",
            selection: NSRange(location: 6, length: 0),
            pasted: "سالت",
            now: "مرحبا صوت يا"
        )
        #expect(arabic == "صوت")
    }

    @Test func aSelectionOutsideTheFieldGivesNothing() {
        #expect(EditedRegion.find(
            before: "short",
            selection: NSRange(location: 3, length: 5),
            pasted: "x",
            now: "shoxt"
        ) == nil)
        #expect(EditedRegion.find(
            before: "short",
            selection: NSRange(location: NSNotFound, length: 0),
            pasted: "x",
            now: "shortx"
        ) == nil)
    }

    @Test func aPrefixAndSuffixThatWouldOverlapGiveNothing() {
        // The text around the paste is all that's left, sharing its middle "a".
        let found = EditedRegion.find(
            before: "aa",
            selection: NSRange(location: 1, length: 0),
            pasted: "b",
            now: "a"
        )
        #expect(found == nil)
    }
}
