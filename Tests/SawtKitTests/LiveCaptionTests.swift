import AppKit
import Testing
@testable import SawtKit

@Suite struct LiveCaptionTests {
    @Test func continuousSpeechGetsCaptionsAndOneFinalPreviewPerPause() {
        var schedule = PreviewSchedule()
        var voice = VoiceTrail()
        func update(_ samples: Int, speaking: Bool) -> PreviewSchedule.Kind? {
            voice.add(samples, level: speaking ? 1 : 0)
            return schedule.next(voice, rate: 1000, captions: true)
        }
        #expect(update(1000, speaking: false) == nil)
        #expect(update(300, speaking: true) == .live)
        #expect(update(400, speaking: true) == nil)
        #expect(update(200, speaking: true) == .live)
        #expect(update(199, speaking: false) == nil)
        #expect(update(1, speaking: false) == .pause)
        #expect(update(1000, speaking: false) == nil)
        #expect(update(500, speaking: true) == .live)
    }

    @Test func aPauseThatIsNotSettledYetIsLookedAtAgainButNotForever() {
        var schedule = PreviewSchedule()
        var voice = VoiceTrail()
        func quiet(_ samples: Int) -> PreviewSchedule.Kind? {
            voice.add(samples, level: 0.04)
            return schedule.next(voice, rate: 1000, captions: true)
        }
        voice.add(2000, level: 1)
        #expect(schedule.next(voice, rate: 1000, captions: true) == .live)
        #expect(quiet(200) == .pause)
        schedule.unsettled()
        #expect(quiet(100) == .pause)
        // This one settled, and the pause is done with.
        #expect(quiet(100) == nil)

        voice.add(1000, level: 1)
        #expect(schedule.next(voice, rate: 1000, captions: true) == .live)
        #expect(quiet(200) == .pause)
        for _ in 0..<5 {
            schedule.unsettled()
            #expect(quiet(100) == .pause)
        }
        schedule.unsettled()
        #expect(quiet(100) == .live)
        #expect(quiet(100) == nil)
    }

    @Test func lettingGoLooksAgainAtAPauseThatWasNotSettled() {
        var schedule = PreviewSchedule()
        var voice = VoiceTrail()
        voice.add(2000, level: 1)
        voice.add(200, level: 0)
        #expect(schedule.next(voice, rate: 1000, captions: false) == .pause)
        #expect(schedule.next(voice, rate: 1000, captions: false, releasing: true) == nil)
        schedule.unsettled()
        #expect(schedule.next(voice, rate: 1000, captions: false, releasing: true) == .pause)
    }

    @Test func captionsOffStillPreparesTheFinalResultOnPauses() {
        var schedule = PreviewSchedule()
        var voice = VoiceTrail()
        voice.add(3000, level: 1)
        #expect(schedule.next(voice, rate: 1000, captions: false) == nil)
        voice.add(300, level: 0)
        #expect(schedule.next(voice, rate: 1000, captions: false) == .pause)
    }

    @Test func aQuietVoiceCanReachTheModelWithoutMovingTheReleaseThreshold() {
        var schedule = PreviewSchedule()
        var voice = VoiceTrail()
        voice.add(600, level: 0.04)
        #expect(voice.voiced == 0)
        #expect(schedule.next(voice, rate: 1000, captions: false) == nil)
        #expect(schedule.next(voice, rate: 1000, captions: true) == .live)
        voice.add(700, level: 0)
        #expect(schedule.next(voice, rate: 1000, captions: true) == nil)
        voice.add(100, level: 0.04)
        #expect(schedule.next(voice, rate: 1000, captions: true, releasing: true) == nil)
        #expect(schedule.next(voice, rate: 1000, captions: true) == .live)
    }

    @Test func aBufferBelowTheMeterFloorStillGetsAListenButDigitalSilenceDoesNot() {
        var schedule = PreviewSchedule()
        var voice = VoiceTrail()
        voice.add([Float](repeating: 0, count: 1000))
        #expect(schedule.next(voice, rate: 1000, captions: true) == nil)
        let level = voice.add((0..<600).map { Float(0.002) * sin(Float($0) * 0.2) })
        #expect(level == 0)
        #expect(voice.voiced == 0)
        #expect(schedule.next(voice, rate: 1000, captions: true) == .live)
    }

    @Test func aShortPhraseIsStillVisibleWhenTheFieldCheckFinishesDuringAPause() {
        var schedule = PreviewSchedule()
        var voice = VoiceTrail()
        voice.add(450, level: 1)
        voice.add(350, level: 0)
        #expect(schedule.next(voice, rate: 1000, captions: false) == .pause)
        #expect(schedule.next(voice, rate: 1000, captions: true) == .live)
        voice.add(800, level: 0)
        #expect(schedule.next(voice, rate: 1000, captions: true) == nil)
    }

    @Test(arguments: [true, false])
    func uninterruptedSpeechPreparesFinishedChunksWithoutCrowdingOutWords(captions: Bool) {
        var schedule = PreviewSchedule()
        var voice = VoiceTrail()
        var checkpoints = [Int]()
        var live = 0
        for tick in 1...700 {
            voice.add(100, level: 1)
            switch schedule.next(voice, rate: 1000, captions: captions) {
            case .checkpoint: checkpoints.append(tick)
            case .live: live += 1
            case .pause: Issue.record("No pause in continuous speech")
            case nil: break
            }
        }
        #expect(checkpoints.first.map { (250...270).contains($0) } == true)
        #expect((3...9).contains(checkpoints.count))
        #expect(zip(checkpoints, checkpoints.dropFirst()).allSatisfy { $1 - $0 >= 50 })
        #expect(captions ? live > 100 : live == 0)
    }

    @Test func aPauseAlreadyCoversTheCheckpointAndQuietDoesNotStartWork() {
        var schedule = PreviewSchedule()
        var voice = VoiceTrail()
        voice.add(26_000, level: 0)
        #expect(schedule.next(voice, rate: 1000, captions: false) == nil)
        voice.add(1000, level: 1)
        voice.add(400, level: 0)
        #expect(schedule.next(voice, rate: 1000, captions: false) == .pause)
        voice.add(1000, level: 1)
        #expect(schedule.next(voice, rate: 1000, captions: false) == nil)
        voice.add(12_000, level: 0)
        #expect(schedule.next(voice, rate: 1000, captions: false) == .pause)
        #expect(schedule.next(voice, rate: 1000, captions: false) == nil)
    }

    @Test func aComingPauseOnlyDecodesOnceAndAShortHesitationRecovers() {
        var schedule = PreviewSchedule()
        var voice = VoiceTrail()
        voice.add(520, level: 1)
        voice.add(150, level: 0)
        #expect(schedule.next(voice, rate: 1000, captions: true) == nil)
        voice.add(150, level: 0)
        #expect(schedule.next(voice, rate: 1000, captions: true) == .pause)
        voice.add(500, level: 1)
        voice.add(120, level: 0)
        #expect(schedule.next(voice, rate: 1000, captions: true) == nil)
        voice.add(100, level: 1)
        #expect(schedule.next(voice, rate: 1000, captions: true) == .live)
    }

    @Test func releaseOverlapsOnlyAnUnpreparedPauseWithTheLastMicrophoneBuffer() {
        var schedule = PreviewSchedule()
        var trail = VoiceTrail()
        func release() -> PreviewSchedule.Kind? {
            schedule.next(trail, rate: 1000, captions: true, releasing: true)
        }
        trail.add(1000, level: 0)
        #expect(release() == nil)
        trail.add(30_000, level: 1)
        #expect(release() == nil)
        trail.add(199, level: 0)
        #expect(release() == nil)
        trail.add(1, level: 0)
        #expect(release() == .pause)
        #expect(release() == nil)
        trail.add(1000, level: 1)
        trail.add(400, level: 0)
        #expect(schedule.next(trail, rate: 1000, captions: false) == .pause)
        #expect(release() == nil)
    }

    @Test func revisionsReplaceThePartialWordAndOnlyNewWordsAreRevealed() {
        var line = CaptionLine()
        line.receive("Send the", immediately: false)
        #expect(line.text == "Send")
        line.advance(by: 0.10)
        #expect(line.text == "Send")
        line.advance(by: 0.05)
        #expect(line.text == "Send the")
        line.receive("Send the rep", immediately: false)
        #expect(line.text == "Send the rep")
        line.receive("Send the report to Sarah.", immediately: false)
        #expect(line.text == "Send the report")
        line.advance(by: 0.15)
        #expect(line.text == "Send the report to")
        line.advance(by: 0.15)
        #expect(line.text == "Send the report to Sarah.")
        line.receive("report to Sarah and David", immediately: false)
        #expect(line.text == "report to Sarah and")
        line.advance(by: 0.15)
        #expect(line.text == "report to Sarah and David")
    }

    @Test func quietUpdatesDoNotEraseTheLineAndReducedMotionSkipsTheReveal() {
        var line = CaptionLine()
        line.receive("  صباح الخير\nيا أحمد ", immediately: true)
        #expect(line.text == "صباح الخير يا أحمد")
        line.receive(" ", immediately: false)
        line.advance(by: 1)
        #expect(line.text == "صباح الخير يا أحمد")
    }

    @Test func slowResultsCatchUpInThreeSteps() {
        var line = CaptionLine()
        line.receive((1...60).map(String.init).joined(separator: " "), immediately: false)
        #expect(line.text.hasSuffix("56 57"))
        for _ in 0..<3 { line.advance(by: 0.15) }
        #expect(line.text.hasSuffix("58 59 60"))
    }

    @Test func aGuessAtTheCutCanBeReplacedBeforeItAppears() {
        var line = CaptionLine()
        line.receive("Please send them", immediately: false, settled: false)
        line.advance(by: 0.16)
        line.advance(by: 0.4)
        #expect(line.text == "Please send")
        line.receive("Please send the notes", immediately: false, settled: false)
        #expect(line.text == "Please send the")
        line.receive("Please send the notes", immediately: false, settled: true)
        line.advance(by: 0.16)
        #expect(line.text == "Please send the notes")
        line.receive("Please send the notes today", immediately: false, settled: false)
        line.advance(by: 0.7)
        #expect(line.text == "Please send the notes today")
    }

    @Test @MainActor func overflowKeepsTheLatestWholeWordsInReadingOrder() {
        #expect(CaptionText.suffix(of: "one two three four five six", fitting: 800) == "two three four five six")
        for phrase in ["on Friday", "يوم الخميس"] {
            let full = "longerword " + phrase
            let font = NSFont.systemFont(ofSize: 14, weight: .medium)
            let width = (phrase as NSString).size(withAttributes: [.font: font]).width + 8
            #expect(CaptionText.suffix(of: full, fitting: width) == phrase)
            #expect(CaptionText.suffix(of: full, fitting: 800) == full)
        }
        let tail = CaptionText.suffix(of: "a verylongtoken", fitting: 60)
        #expect(!tail.isEmpty && tail.count < "verylongtoken".count)
        #expect("verylongtoken".hasSuffix(tail))
    }

    @Test @MainActor func wordsEnterFromTheReadingEndOfThePhrase() {
        let words = CaptionText()
        words.set("Meet me on Friday", calm: false)
        #expect(!words.rightToLeft)
        words.set("نتقابل يوم الجمعة", calm: false)
        #expect(words.rightToLeft)
        words.set("نتقابل الساعة 10", calm: true)
        #expect(words.rightToLeft)
        words.set("Meet me at 10", calm: true)
        #expect(!words.rightToLeft)
    }

    @MainActor private func render(_ view: CaptionText) throws -> [UInt8] {
        let w = Int(view.bounds.width), h = Int(view.bounds.height)
        let context = try #require(CGContext(
            data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        view.draw(view.bounds)
        let rgba = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        return Array(UnsafeBufferPointer(start: rgba, count: w * h * 4))
    }

    @MainActor @Test(arguments: ["Send the meeting notes", "ممكن تبعت التقرير"])
    func captionsDrawOnlyTheTypeAndStayStillOverTheWave(phrase: String) throws {
        let view = CaptionText(frame: NSRect(x: 0, y: 0, width: 460, height: 140))
        let label = NSTextField(labelWithString: "")
        label.textColor = .white
        var water = WaterModel()
        water.become(.pool)
        water.advance(by: 1, level: 0)
        view.set(phrase, calm: false)
        view.advance(by: 0.25, matching: label, water: water)
        let pixels = try render(view)
        let ink = stride(from: 0, to: pixels.count, by: 4).filter { pixels[$0 + 3] > 0 }
        #expect(ink.count > 100)
        #expect(ink.allSatisfy { i in
            let x = i / 4 % 460, y = i / 4 / 460
            return abs(x - 230) < 87 && abs(y - 70) < 15
        })
        #expect(ink.allSatisfy { pixels[$0] == pixels[$0 + 1] && pixels[$0 + 1] == pixels[$0 + 2] })
        let brightest = try #require(ink.map { pixels[$0] }.max())
        #expect((195...215).contains(brightest))

        view.needsDisplay = false
        water.advance(by: 0.3, level: 1)
        view.advance(by: 0.3, matching: label, water: water)
        #expect(!view.needsDisplay)
        let moving = try render(view)
        #expect(moving == pixels)

        label.textColor = .black
        view.advance(by: 0.02, matching: label, water: water)
        let dark = try render(view)
        #expect(ink.contains {
            pixels[$0] >= 195 && pixels[$0 + 3] > 230 && (25...55).contains(dark[$0]) && dark[$0 + 3] > 230
        })

        water.become(.bead)
        view.advance(by: 0.1, matching: label, water: water)
        #expect(view.hasCollapsed)
        #expect(try render(view).allSatisfy { $0 == 0 })
    }

    @MainActor @Test func newWordsAndCorrectionsContinueFromTheVisibleFrame() throws {
        let view = CaptionText(frame: NSRect(x: 0, y: 0, width: 460, height: 140))
        let label = NSTextField(labelWithString: "")
        var water = WaterModel()
        water.become(.pool)
        water.advance(by: 1, level: 0)
        view.set("Send the", calm: false)
        view.advance(by: 0.25, matching: label, water: water)
        let updates = [("Send the rep", 0.095), ("Send the report", 0.033),
                       ("Send the report to", 0.095), ("Send the report to Sarah", 0.095)]
        for (phrase, elapsed) in updates {
            let before = try render(view)
            view.set(phrase, calm: false)
            let start = try render(view)
            let continuous = start == before
            #expect(continuous, "No jump when receiving \(phrase)")
            view.advance(by: elapsed, matching: label, water: water)
            let midway = try render(view)
            #expect(!midway.elementsEqual(start))
        }
        view.advance(by: 0.25, matching: label, water: water)
        let settled = try render(view)
        view.clear()
        view.set("Send the report to Sarah", calm: true)
        view.advance(by: 0, matching: label, water: water)
        #expect(try render(view).elementsEqual(settled))
    }

    @MainActor @Test func theFirstWordEasesInWithoutFlashing() throws {
        let view = CaptionText(frame: NSRect(x: 0, y: 0, width: 460, height: 140))
        let label = NSTextField(labelWithString: "")
        label.textColor = .white
        var water = WaterModel()
        water.become(.pool)
        water.advance(by: 1, level: 0)
        view.set("Friday", calm: false)
        func brightness(after elapsed: Double) throws -> Double {
            view.advance(by: elapsed, matching: label, water: water)
            let pixels = try render(view)
            return stride(from: 0, to: pixels.count, by: 4).reduce(0) { $0 + Double(pixels[$1]) }
        }
        let early = try brightness(after: 0.05)
        let middle = try brightness(after: 0.05)
        let late = try brightness(after: 0.05)
        let settled = try brightness(after: 0.1)
        #expect((0.05...0.3).contains(early / settled))
        #expect((0.35...0.65).contains(middle / settled))
        #expect((0.7...0.95).contains(late / settled))
    }

    @MainActor @Test func aDepartingWordFadesBeforeItCanBeCutInHalf() throws {
        let view = CaptionText(frame: NSRect(x: 0, y: 0, width: 460, height: 140))
        let label = NSTextField(labelWithString: "")
        var water = WaterModel()
        water.become(.pool)
        water.advance(by: 1, level: 0)
        view.set("Please send the meeting", calm: false)
        view.advance(by: 0.25, matching: label, water: water)
        view.set("Please send the meeting notes", calm: false)
        // Mid-slide, the old "Please" would straddle the left edge.
        view.advance(by: 0.04, matching: label, water: water)
        let pixels = try render(view)
        let visible = stride(from: 3, to: pixels.count, by: 4).filter { pixels[$0] > 8 }
        #expect(!visible.isEmpty)
        #expect(visible.allSatisfy { $0 / 4 % 460 >= 149 })
    }

    @MainActor @Test func reducedMotionShowsEachRevisionImmediatelyAndClearsBetweenHolds() throws {
        let view = CaptionText(frame: NSRect(x: 0, y: 0, width: 460, height: 140))
        let label = NSTextField(labelWithString: "")
        var water = WaterModel(calm: true)
        water.become(.pool)
        water.advance(by: 0.1, level: 0)
        view.set("Send the meeting notes tomorrow", calm: true)
        view.advance(by: 0, matching: label, water: water)
        let first = try render(view)
        #expect(first.contains { $0 > 200 })
        view.set("Send them", calm: true)
        view.advance(by: 0, matching: label, water: water)
        let next = try render(view)
        #expect(next.contains { $0 > 200 })
        #expect(first != next)
        view.clear()
        #expect(try render(view).allSatisfy { $0 == 0 })
    }
}
