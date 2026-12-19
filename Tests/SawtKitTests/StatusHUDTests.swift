import AppKit
import QuartzCore
import Testing
@testable import SawtKit

/// Steps a HUD's frames by hand, because tests don't run the main run loop.
@MainActor
private final class Frames {
    private var now = 0.0

    func run(_ hud: StatusHUD, seconds: Double) {
        run(hud, seconds: seconds) {}
    }

    func run(_ hud: StatusHUD, seconds: Double, after each: () throws -> Void) rethrows {
        for _ in 0..<Int(seconds * 60) {
            now = max(now, CACurrentMediaTime()) + 1.0 / 60
            hud.drawFrame(at: now)
            try each()
        }
    }
}

/// What can come next on the glass.
enum Next: Sendable {
    case listening, transcribing, message, hidden

    @MainActor func apply(to hud: StatusHUD) {
        switch self {
        case .listening: hud.listen { 0 }
        case .transcribing: hud.transcribing()
        case .message: hud.show("Choose a model first", for: 60)
        case .hidden: hud.hide()
        }
    }
}

/// The screen the panel opens on.
@MainActor
private func screenUnderMouse() -> NSScreen? {
    let mouse = NSEvent.mouseLocation
    return NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
}

private let needsAScreen = ConditionTrait.enabled("Needs a screen") {
    await MainActor.run { !NSScreen.screens.isEmpty }
}

/// Each surface, starting from each thing that can be on the glass.
private let startingPoints = [false, true].flatMap { plain in
    [Next.hidden, .transcribing, .listening].map { (plain: plain, first: $0) }
}

/// A microphone whose level a test can change.
@MainActor
private final class Meter {
    var level: Float = 1
}

@MainActor
@Suite struct StatusHUDTests {
    @Test(arguments: [false, true])
    func liveWordsLeaveTheListeningWaveAndReleaseUnchanged(plain: Bool) {
        let hud = StatusHUD(plain: plain)
        let original = StatusHUD(plain: plain)
        defer {
            hud.panel.orderOut(nil)
            original.panel.orderOut(nil)
        }
        let meter = Meter()
        hud.listen { meter.level }
        original.listen { meter.level }
        // Both timers limit their first step to 0.1 seconds.
        let start = CACurrentMediaTime() + 1
        for frame in 0..<150 {
            meter.level = frame % 29 < 10 ? 1 : 0
            switch frame {
            case 36: hud.caption("Please")
            case 54: hud.caption("Please send the meeting notes")
            case 92: hud.caption("Please send them")
            case 110:
                hud.transcribing()
                original.transcribing()
            default: break
            }
            let now = start + Double(frame) / 60
            hud.drawFrame(at: now)
            original.drawFrame(at: now)
            if frame == 90 {
                #expect(hud.surface.accessibilityLabel() == "Listening, Please send the meeting notes")
            }
            guard hud.water.blobs == original.water.blobs, hud.surface.holdsText == original.surface.holdsText else {
                Issue.record("Showing a word changed the water at frame \(frame)")
                return
            }
        }
        #expect(hud.surface.accessibilityLabel() == "Transcribing")
    }

    @Test(arguments: [false, true])
    func aCaptionBelongsToOneHoldOnly(plain: Bool) {
        let hud = StatusHUD(plain: plain)
        defer { hud.panel.orderOut(nil) }
        let frames = Frames()
        hud.listen { 0.5 }
        hud.caption("Send the notes")
        frames.run(hud, seconds: 0.5)
        #expect(hud.surface.accessibilityLabel() == "Listening, Send the notes")
        hud.transcribing()
        hud.caption("too late")
        #expect(hud.surface.accessibilityLabel() == "Transcribing, Send the notes")
        hud.listen { 0 }
        #expect(hud.surface.accessibilityLabel() == "Listening")
        hud.caption("different take")
        hud.stopListening(transcribing: true)
        #expect(hud.surface.accessibilityLabel() == "Transcribing")
        hud.show("No speech heard", for: 5)
        hud.caption("stale")
        #expect(hud.surface.accessibilityLabel() == "No speech heard")
    }

    /// What ending a hold does to each thing on the glass, while an earlier take
    /// is or isn't still being worked out. Nil means it stays as it was.
    @Test(arguments: [
        (Next.listening, true, .bead),
        (.listening, false, .running),
        (.transcribing, true, nil),
        (.transcribing, false, .running),
        (.message, true, nil),
        (.message, false, nil),
    ] as [(Next, Bool, WaterModel.Shape?)])
    func endingAHold(on glass: Next, transcribing: Bool, expected: WaterModel.Shape?) {
        let hud = StatusHUD(plain: true)
        defer { hud.panel.orderOut(nil) }
        glass.apply(to: hud)
        let shown = hud.water.shape
        hud.stopListening(transcribing: transcribing)
        #expect(hud.water.shape == expected ?? shown)
    }

    /// Reduced motion holds the pool at one level, whatever the meter says.
    @Test(.enabled(if: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion))
    func thePoolFollowsTheMeter() {
        func height(_ level: Float) -> Double {
            let hud = StatusHUD(plain: true)
            defer { hud.panel.orderOut(nil) }
            hud.listen { level }
            Frames().run(hud, seconds: 2)
            return hud.water.blobs[WaterModel.mainIndex].halfHeight
        }
        #expect(height(1) > height(0) + 12)
    }

    @Test func aPeakFadesOverSeveralFrames() {
        let hud = StatusHUD(plain: true)
        defer { hud.panel.orderOut(nil) }
        let frames = Frames()
        let meter = Meter()
        hud.listen { meter.level }
        frames.run(hud, seconds: 1)
        meter.level = 0
        frames.run(hud, seconds: 0.05)
        #expect(hud.follower.value > 0.5)
    }

    @Test func eachHoldStartsFromSilence() {
        let hud = StatusHUD(plain: true)
        defer { hud.panel.orderOut(nil) }
        hud.listen { 1 }
        Frames().run(hud, seconds: 1)
        hud.hide()
        hud.listen { 0 }
        #expect(hud.follower.value == 0)
    }

    /// The meter holds the recorder, and with it the whole take.
    @Test(arguments: [Next.transcribing, .message, .hidden])
    func aHoldLetsGoOfItsMeter(next: Next) {
        final class Take {}
        let hud = StatusHUD(plain: true)
        defer { hud.panel.orderOut(nil) }
        weak var held: Take?
        do {
            let take = Take()
            held = take
            hud.listen { [take] in
                _ = take
                return 0
            }
        }
        #expect(held != nil)
        next.apply(to: hud)
        #expect(held == nil)
    }

    @Test func aMessageLeavesWhenItsTimeIsUp() async throws {
        let hud = StatusHUD(plain: true)
        defer { hud.panel.orderOut(nil) }
        hud.show("No speech heard", for: 0.01)
        for _ in 0..<200 where hud.water.shape != .running {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(hud.water.shape == .running)
    }

    @Test(arguments: [Next.listening, .transcribing, .message])
    func aReplacedMessageTakesItsTimerWithIt(next: Next) async throws {
        let hud = StatusHUD(plain: true)
        defer { hud.panel.orderOut(nil) }
        hud.show("No speech heard", for: 0.01)
        next.apply(to: hud)
        let shape = hud.water.shape
        try await Task.sleep(for: .milliseconds(60))
        #expect(hud.water.shape == shape)
    }

    @Test(arguments: [false, true])
    func bareWaterGoesBackToClearGlass(listening: Bool) {
        let hud = StatusHUD(plain: true)
        defer { hud.panel.orderOut(nil) }
        hud.show("No speech heard", for: 4)
        #expect(hud.surface.holdsText)
        if listening { hud.listen { 0 } } else { hud.transcribing() }
        #expect(!hud.surface.holdsText)
    }

    /// The text has gone by then, and a small bead that's blurred reads as grey.
    @Test func aMessageLeavingGoesBackToClearWater() {
        let hud = StatusHUD(plain: true)
        defer { hud.panel.orderOut(nil) }
        hud.show("No speech heard", for: 60)
        hud.hide()
        #expect(!hud.surface.holdsText)
    }

    @Test func aMessageLeavesWithItsWater() {
        let hud = StatusHUD(plain: true)
        defer { hud.panel.orderOut(nil) }
        let frames = Frames()
        hud.show("No speech heard", for: 60)
        frames.run(hud, seconds: 1.5)
        #expect(hud.surface.label.alphaValue == 1)
        hud.hide()
        frames.run(hud, seconds: 0.05)
        #expect(hud.surface.label.alphaValue == 0)
    }

    @Test func theWaterSaysWhatItShows() {
        let hud = StatusHUD(plain: true)
        defer { hud.panel.orderOut(nil) }
        hud.listen { 0 }
        #expect(hud.surface.accessibilityLabel() == "Listening")
        hud.transcribing()
        #expect(hud.surface.accessibilityLabel() == "Transcribing")
        hud.show("No speech heard", for: 60)
        #expect(hud.surface.accessibilityLabel() == "No speech heard")
    }

    @Test(needsAScreen)
    func theWaterSitsLowAndCentredOnTheScreenUnderTheMouse() throws {
        let screen = try #require(screenUnderMouse())
        let hud = StatusHUD(plain: true)
        defer { hud.panel.orderOut(nil) }
        hud.listen { 0 }
        #expect(hud.panel.frame.midX == screen.visibleFrame.midX)
        #expect(hud.panel.frame.midY == screen.visibleFrame.minY + 72)
        hud.show(String(repeating: "connection lost, run again to resume ", count: 80), for: 60)
        #expect(hud.panel.frame.midX == screen.visibleFrame.midX)
    }

    @Test func hidingNothingStartsNothing() {
        let hud = StatusHUD(plain: true)
        hud.hide()
        #expect(hud.timer == nil)
        #expect(hud.water.shape == .dry)
    }

    @Test func aStateChangeKeepsItsOneFrameTimer() throws {
        let hud = StatusHUD(plain: true)
        defer { hud.panel.orderOut(nil) }
        hud.listen { 0 }
        let timer = try #require(hud.timer)
        hud.transcribing()
        #expect(hud.timer === timer)
    }

    @Test func aStalledFrameCountsAsAShortOne() {
        let hud = StatusHUD(plain: true)
        defer { hud.panel.orderOut(nil) }
        hud.listen { 0 }
        hud.hide()
        hud.drawFrame(at: CACurrentMediaTime() + 5)
        #expect(hud.panel.alphaValue > 0.5)
    }

    @Test func waterThatRanOffIsGoneAndStopsDrawing() {
        let hud = StatusHUD(plain: true)
        hud.listen { 0.5 }
        #expect(hud.panel.isVisible)
        hud.hide()
        Frames().run(hud, seconds: 0.5)
        #expect(!hud.panel.isVisible)
        #expect(hud.panel.alphaValue == 0)
        #expect(hud.water.shape == .dry)
        #expect(hud.timer == nil)
    }

    @Test func listeningAgainCatchesAFadingPill() {
        let hud = StatusHUD(plain: true)
        defer { hud.panel.orderOut(nil) }
        let frames = Frames()
        hud.listen { 0.5 }
        hud.hide()
        frames.run(hud, seconds: 0.1)
        hud.listen { 0.5 }
        frames.run(hud, seconds: 0.5)
        #expect(hud.panel.isVisible)
        #expect(hud.panel.alphaValue == 1)
        #expect(hud.water.shape == .pool)
    }

    @Test func aSettledBeadStaysAndStopsDrawing() throws {
        let hud = StatusHUD(plain: true)
        defer { hud.panel.orderOut(nil) }
        hud.transcribing()
        let timer = try #require(hud.timer)
        Frames().run(hud, seconds: 3)
        #expect(hud.timer == nil)
        #expect(!timer.isValid)
        #expect(hud.panel.isVisible)
    }

    @Test func aSettledBeadStartsDrawingAgainToLeave() {
        let hud = StatusHUD(plain: true)
        defer { hud.panel.orderOut(nil) }
        hud.transcribing()
        Frames().run(hud, seconds: 3)
        #expect(hud.timer == nil)
        hud.hide()
        #expect(hud.timer != nil)
    }

    @Test(needsAScreen)
    func aLongMessageStaysOnScreenAndThePanelComesBack() throws {
        let screen = try #require(screenUnderMouse())
        let hud = StatusHUD(plain: true)
        defer { hud.panel.orderOut(nil) }
        hud.show("Hi", for: 4)
        #expect(hud.panel.frame.width == 460)
        hud.show(String(repeating: "connection lost, run again to resume ", count: 80), for: 4)
        #expect(hud.panel.frame.width <= screen.visibleFrame.width)
        hud.listen { 0.5 }
        #expect(hud.panel.frame.width == 460)
    }

    @Test func aReusedPanelDrawsAtItsNewWidth() throws {
        let hud = StatusHUD(plain: true)
        defer { hud.panel.orderOut(nil) }
        hud.show(String(repeating: "connection lost, run again to resume ", count: 80), for: 4)
        hud.listen { 0.5 }
        let mask = try #require((hud.surface as? FrostSurface)?.maskImage)
        #expect(mask.size.width == hud.panel.frame.width)
    }

    /// Narrower than the smallest puddle, ordinary, and wider than the panel's
    /// usual room.
    @Test(needsAScreen, arguments: [
        "Hi",
        "No speech heard",
        "This microphone's audio format isn't supported.",
        "connection lost, run again to resume, because the network went away part way through the model",
    ], startingPoints)
    func aMessageIsNeverCutOffWhileItShows(message: String, from start: (plain: Bool, first: Next)) throws {
        let hud = StatusHUD(plain: start.plain)
        defer { hud.panel.orderOut(nil) }
        let frames = Frames()
        start.first.apply(to: hud)
        frames.run(hud, seconds: 0.5)
        hud.show(message, for: 4)

        let label = hud.surface.label
        #expect(label.stringValue == message)
        #expect(label.alphaValue == 0)
        var shown = false
        try frames.run(hud, seconds: 1) {
            hud.panel.layoutIfNeeded()
            guard label.alphaValue > 0 else { return }
            shown = true
            let cell = try #require(label.cell)
            #expect(cell.expansionFrame(withFrame: label.bounds, in: label).isEmpty)
        }
        #expect(shown)
        #expect(label.alphaValue == 1)
    }
}
