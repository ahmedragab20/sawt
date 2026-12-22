import CoreGraphics
import Foundation
import Testing
@testable import SawtKit

@Suite(.timeLimit(.minutes(1))) struct HoldKeyMonitorTests {
    struct Key: Sendable {
        var code: CGKeyCode
        var flags: CGEventFlags
        var type = CGEventType.flagsChanged
        /// Seconds since the event before.
        var after: TimeInterval = 0
    }

    private typealias Seen = (action: HoldGesture.Action, onMain: Bool)

    /// Comfortably past `minimumHold`.
    private static let held = HoldGesture.minimumHold + 0.3

    private static let press = Key(code: 58, flags: .maskAlternate)
    private static let release = Key(code: 58, flags: [])
    /// ⌥←, a word jump.
    private static let arrow = Key(code: 123, flags: .maskAlternate, type: .keyDown)
    private static let shift = Key(code: 56, flags: [.maskAlternate, .maskShift])

    /// Calls the tap's callback as macOS does, from C on a thread of its own, and
    /// gathers every action until a last press has had time to become a hold. A
    /// real tap would need an Accessibility grant.
    private func seen(after keys: [Key]) async -> [Seen] {
        let (stream, sink) = AsyncStream.makeStream(of: Seen.self)
        let monitor = HoldKeyMonitor { action in
            sink.yield((action, Thread.isMainThread))
        }
        Thread.detachNewThread {
            let context = Unmanaged.passUnretained(monitor).toOpaque()
            withExtendedLifetime(monitor) {
                for key in keys {
                    Thread.sleep(forTimeInterval: key.after)
                    let event = CGEvent(keyboardEventSource: nil, virtualKey: key.code, keyDown: true)!
                    event.type = key.type
                    event.flags = key.flags
                    _ = HoldKeyMonitor.callback(OpaquePointer(bitPattern: 1)!, key.type, event, context)
                }
                Thread.sleep(forTimeInterval: Self.held)
            }
            // Actions reach the main thread in order, so ending there loses none.
            DispatchQueue.main.async { sink.finish() }
        }
        var result: [Seen] = []
        for await item in stream {
            result.append(item)
        }
        return result
    }

    @Test(arguments: [58, 61] as [CGKeyCode])
    func holdingEitherOptionKeyBeginsOnTheMainThread(key: CGKeyCode) async {
        let result = await seen(after: [Key(code: key, flags: .maskAlternate)])
        #expect(result.map(\.action) == [.prepare, .begin])
        #expect(result.map(\.onMain) == [true, true])
    }

    /// The microphone stays off: there is nothing to begin or cancel.
    @Test func aTapOnlyPrepares() async {
        #expect(await seen(after: [Self.press, Self.release]).map(\.action) == [.prepare])
    }

    @Test(arguments: [arrow, shift])
    func aShortcutOnlyPrepares(key: Key) async {
        #expect(await seen(after: [Self.press, key, Self.release]).map(\.action) == [.prepare])
    }

    @Test func aKeyPressedDuringAHoldCancelsIt() async {
        var arrow = Self.arrow
        arrow.after = Self.held
        #expect(await seen(after: [Self.press, arrow]).map(\.action) == [.prepare, .begin, .cancel])
    }

    @Test func aReleaseEndsTheHoldSoTheKeyWorksAgain() async {
        var release = Self.release
        release.after = Self.held
        let actions = await seen(after: [Self.press, release, Self.press]).map(\.action)
        #expect(actions == [.prepare, .begin, .finish, .prepare, .begin])
    }
}
