import ApplicationServices
import Foundation
import Testing
@testable import SawtKit

@Suite struct DictationContextTests {
    @Test func theSelectionIsNotPartOfEitherSideOfTheCursor() {
        let field = "👋 Ask Jason about the PR."
        let range = (field as NSString).range(of: "Jason")
        let context = DictationContext(field: field, range: range)
        #expect(context.before == "👋 Ask ")
        #expect(context.selection == "Jason")
        #expect(context.after == " about the PR.")
        #expect(context.needsWindowText)
    }

    @Test func aBrokenRangeDoesNotReadAnotherPartOfTheField() {
        for range in [NSRange(location: 1, length: 1), NSRange(location: NSNotFound, length: 0),
                      NSRange(location: 4, length: .max)] {
            #expect(DictationContext(field: "👋 Hello", range: range).screen.isEmpty)
        }
    }

    @Test func nearbyTextIsBoundedAndTheMostRecentConversationSurvives() throws {
        let before = String(repeating: "b", count: 6000) + "NEAR"
        let after = "NEXT" + String(repeating: "a", count: 5000)
        var context = DictationContext(field: before + after, range: NSRange(location: before.utf16.count, length: 0))
        #expect(!context.needsWindowText)
        #expect(context.before.count == 4000)
        #expect(context.after.count == 1000)
        context.visible = "OLD" + String(repeating: "c", count: 4000) + "recent"
        let prompt = try context.prompt(speech: "Open it.", draft: "Open it.", app: "dev.sawt")
        #expect(prompt.contains("NEAR"))
        #expect(prompt.contains("NEXT"))
        #expect(prompt.contains("recent"))
        #expect(!prompt.contains("OLD"))
        #expect(prompt.count < 2200)
    }

    @Test func aLongWindowOffersTheNearestLinesFirstWithoutReorderingTheReview() throws {
        var context = DictationContext()
        context.before = "oldCode()\nnearCursor()"
        context.after = "nextLine()\nfarAway()"
        context.visible = "olderMessage()\nlatestMessage()"
        let lines = context.screen.components(separatedBy: "\n")
        #expect(lines == ["nearCursor()", "oldCode()", "nextLine()", "farAway()", "latestMessage()", "olderMessage()"])
        let prompt = try context.prompt(speech: "Open it.", draft: "Open it.", app: nil)
        #expect(prompt.contains("olderMessage()\\nlatestMessage()"))
        #expect(prompt.contains("oldCode()\\nnearCursor()"))
    }

    @Test func titleComponentsAreSeparateFromProseAndTheOriginalTitleSurvivesReview() throws {
        var context = DictationContext()
        context.title = "Datadog — project • docs"
        #expect(context.screen == "Datadog\nproject\ndocs")
        #expect(try context.prompt(speech: "", draft: "", app: nil).contains(context.title))
    }

    @Test func terminalHintsComeFromInstalledCommandsAndNeverBecomeScreenText() throws {
        let files = FileManager.default
        let bin = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: bin, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: bin) }
        for (command, target) in [
            ("rg", "../Cellar/ripgrep/15.1.0/bin/rg"),
            ("abc", "../Cellar/alphabet/1.0/bin/abc"),
            ("tr", "../Cellar/rust/1.0/bin/tr"),
            ("other", "../Cellar/unrelated/1.0/bin/different"),
            ("tool", "../../private/hidden/1.0/bin/tool"),
            ("demo", "../Cellar/demo/1.0/bin/demo"),
        ] {
            try files.createSymbolicLink(atPath: bin.appendingPathComponent(command).path, withDestinationPath: target)
        }
        var context = DictationContext()
        context.visible = "abc"
        let commands = CommandVocabulary(in: [bin])
        #expect(context.vocabulary(["Example"], commands: commands) == ["Example"])
        context.terminalBuffer = true
        #expect(context.vocabulary([], commands: commands) == ["Ripgrep"])
        context.title = "rg • rg"
        #expect(context.vocabulary([], commands: commands) == ["Ripgrep"])
        #expect(context.vocabulary(["RipGrep"], commands: commands) == ["RipGrep"])
        #expect(context.screen == "rg\nrg\nabc")
        context.title = "abc — project"
        #expect(context.vocabulary([], commands: commands) == ["Alphabet"])
        for title in ["other", "tool", "demo", "../abc", "open abc here", "absent"] {
            context.title = title
            #expect(context.vocabulary([], commands: commands) == ["Ripgrep"])
        }
        #expect(context.vocabulary(["A", "B", "C", "D", "E", "F"], commands: commands) == ["A", "B", "C", "D", "E", "F"])
        #expect(context.vocabulary([], commands: CommandVocabulary(in: [])) == [])
    }

    @Test func joinsProseWithoutDuplicatingAnExistingFullStop() {
        var context = DictationContext()
        context.before = "Please review"
        context.after = "tomorrow"
        #expect(context.insertion("this PR") == " this PR ")
        context.after = " tomorrow"
        #expect(context.insertion("this PR") == " this PR")
        context.before = "Please review "
        context.after = "tomorrow"
        #expect(context.insertion("this PR") == "this PR ")
        context.before = "Please review "
        context.after = "."
        #expect(context.insertion("this PR.") == "this PR")
        #expect(context.insertion("") == "")
        #expect(context.insertion("Wait...") == "Wait...")
        #expect(context.insertion("- One\n- Two") == "- One\n- Two")
    }

    @Test func questionsAndQuotedSentencesSeparateFromTheNextHold() {
        var context = DictationContext()
        for ending in ["Ready?", "Ready!”", "هل انتهيت؟", "Done…"] {
            context.before = ending
            #expect(context.insertion("If so, continue.") == " If so, continue.")
            #expect(context.insertion(" If so") == " If so")
        }
        context.before = "Ready?"
        #expect(context.insertion("“Yes.”") == " “Yes.”")
        #expect(context.insertion("!") == "!")
        context.before = "Ready? "
        #expect(context.insertion("If so") == "If so")
    }

    @Test func repairsJoinedQuestionsWithinOneRecordingWithoutSplittingCodeOrURLs() {
        let repair = DictationContext.separateSentences
        #expect(repair("New architecture?If so, continue!Then stop.") == "New architecture? If so, continue! Then stop.")
        for text in ["Ready? If so", "https://example.org/search?Query=Hi", "foo?.bar", "a?Yes:No", "foo!Bar()", "v1.2.3"] {
            #expect(repair(text) == text)
        }
    }

    @Test func noAutomaticSpacesInsideIdentifiers() {
        var context = DictationContext()
        context.before = "get"
        context.after = "ById"
        #expect(context.insertion("User") == "User")
        context.before = "model."
        context.after = ""
        #expect(context.insertion("load") == "load")
    }

    @Test func aDelayedPasteCannotFollowFocusOrReplaceANewSelection() {
        let field = AXUIElementCreateApplication(getpid())
        let window = AXUIElementCreateSystemWide()
        let target = PasteDestination(pid: 34, window: window, element: field, secure: false, selection: nil)
        #expect(target.permits(target))
        for changed in [
            PasteDestination(pid: 35, window: window, element: field, secure: false, selection: nil),
            PasteDestination(pid: 34, window: field, element: field, secure: false, selection: nil),
            PasteDestination(pid: 34, window: window, element: nil, secure: false, selection: nil),
            PasteDestination(pid: 34, window: window, element: field, secure: true, selection: nil),
            PasteDestination(pid: 34, window: window, element: field, secure: false, selection: NSRange(location: 2, length: 3)),
        ] {
            #expect(!target.permits(changed))
            #expect(!changed.permits(target))
        }
    }

    @Test func movingTheCursorCancelsPasteUnlessSawtMovedItByTheExpectedAmount() {
        func at(_ offset: Int) -> PasteDestination {
            PasteDestination(pid: 1, window: nil, element: nil, secure: false,
                             selection: NSRange(location: offset, length: 0))
        }
        #expect(!at(3).permits(at(8)))
        #expect(at(3).permits(at(8), previousInsertion: 5))
        #expect(!at(3).permits(at(9), previousInsertion: 5))
    }

    @Test func terminalOutputCanAdvanceTheBufferOffsetOnlyInTheSameUnselectedPane() {
        let pane = AXUIElementCreateApplication(getpid())
        let window = AXUIElementCreateSystemWide()
        func target(_ offset: Int, selection: Int = 0, terminal: Bool = true, secure: Bool = false) -> PasteDestination {
            PasteDestination(pid: 2, window: window, element: pane, secure: secure,
                             selection: NSRange(location: offset, length: selection), terminalBuffer: terminal)
        }
        let start = target(10)
        let time = ContinuousClock.now
        let previous = TerminalContinuation("Ready for the new architecture?", at: start, input: 1, now: time)
        let next = "If so, continue."
        #expect(previous?.insertion(next, at: target(250), input: 1, now: time) == " " + next)
        #expect(previous?.insertion(next, at: start, input: 2, now: time) == next)
        #expect(previous?.insertion(next, at: start, input: 1, now: time + .seconds(60)) == next)
        #expect(previous?.insertion(" If so", at: start, input: 1, now: time) == " If so")
        #expect(previous?.insertion(", please", at: start, input: 1, now: time) == ", please")
        #expect(TerminalContinuation("Ready? ", at: start, input: 1) == nil)
        #expect(TerminalContinuation("path/", at: start, input: 1) == nil)
        for other in [target(10, selection: 1), target(10, terminal: false), target(10, secure: true)] {
            #expect(previous?.insertion(next, at: other, input: 1, now: time) == next)
        }
        #expect(start.permits(target(250)))
        #expect(!start.permits(target(250, selection: 5)))
        #expect(!target(10, selection: 1).permits(target(250)))
        #expect(!start.permits(target(250, terminal: false)))
        #expect(!start.permits(target(250, secure: true)))
        for (win, field) in [(window, window), (pane, pane), (nil, pane), (window, nil)] {
            let changed = PasteDestination(pid: 2, window: win, element: field, secure: false,
                                           selection: NSRange(location: 250, length: 0), terminalBuffer: true)
            #expect(!start.permits(changed))
            #expect(previous?.insertion(next, at: changed, input: 1, now: time) == next)
        }
    }
}
