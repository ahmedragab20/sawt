import Testing
@testable import SawtKit

@Suite struct HoldGestureTests {
    private func run(_ inputs: [HoldGesture.Input]) -> [HoldGesture.Action?] {
        var gesture = HoldGesture()
        return inputs.map { gesture.handle($0) }
    }

    @Test func aHoldRecordsThenFinishes() {
        #expect(run([.keyDown(at: 1, alone: true), .held(pressedAt: 1), .keyUp]) == [.prepare, .begin, .finish])
    }

    /// Nothing begins, so the microphone never turns on and nothing needs cancelling.
    @Test func aTapOnlyPrepares() {
        #expect(run([.keyDown(at: 1, alone: true), .keyUp, .held(pressedAt: 1)]) == [.prepare, nil, nil])
    }

    @Test func aShortcutOnlyPrepares() {
        let actions = run([.keyDown(at: 1, alone: true), .interrupted, .held(pressedAt: 1), .keyUp])
        #expect(actions == [.prepare, nil, nil, nil])
    }

    @Test func aKeyDuringAHoldCancelsItAndItsReleaseDoesNothing() {
        let actions = run([.keyDown(at: 1, alone: true), .held(pressedAt: 1), .interrupted, .keyUp])
        #expect(actions == [.prepare, .begin, .cancel, nil])
    }

    @Test func pressingWithAnotherModifierNeverRecords() {
        #expect(run([.keyDown(at: 1, alone: false), .held(pressedAt: 1), .keyUp]) == [nil, nil, nil])
    }

    /// A tap's turn comes during the next press, and must not cut that one short.
    @Test func aLaterPressWaitsForItsOwnTurn() {
        let actions = run([
            .keyDown(at: 1, alone: true), .keyUp,
            .keyDown(at: 1.2, alone: true), .held(pressedAt: 1), .held(pressedAt: 1.2), .keyUp,
        ])
        #expect(actions == [.prepare, nil, .prepare, nil, .begin, .finish])
    }

    @Test func anotherHoldWorksAfterAnIgnoredOne() {
        let actions = run([
            .keyDown(at: 1, alone: false), .keyUp,
            .keyDown(at: 3, alone: true), .held(pressedAt: 3), .keyUp,
        ])
        #expect(actions == [nil, nil, .prepare, .begin, .finish])
    }

    @Test func theSecondOptionKeyDoesNotRestartARecording() {
        let actions = run([
            .keyDown(at: 1, alone: true), .held(pressedAt: 1),
            .keyDown(at: 1.5, alone: true), .held(pressedAt: 1.5), .keyUp,
        ])
        #expect(actions == [.prepare, .begin, nil, nil, .finish])
    }

    @Test func typingWhileIdleDoesNothing() {
        #expect(run([.interrupted, .keyDown(at: 1, alone: true), .held(pressedAt: 1)]) == [nil, .prepare, .begin])
    }
}
