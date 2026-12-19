import AppKit
import CoreGraphics
import os

/// Watches the Option keys everywhere, without taking them from other apps.
///
/// Uses an active event tap that passes every event through unchanged, because
/// that needs only Accessibility access; a listen-only tap would also need
/// Input Monitoring. An active tap holds each event until its callback returns,
/// so it gets its own thread, which hands each event to `queue` and returns at
/// once. Only decisions reach the main thread: starting the microphone in the
/// callback would freeze typing system-wide.
public final class HoldKeyMonitor: @unchecked Sendable {
    /// Invalidate terminal continuity on edits, clicks and lost events.
    /// No key codes or typed text are retained.
    private static let interruptions = OSAllocatedUnfairLock(initialState: UInt64.zero)
    public static var inputGeneration: UInt64 { interruptions.withLock { $0 } }

    private static let optionKeys: Set<Int64> = [58, 61]

    /// Runs on the tap's thread. It lives here, not inline in `start()`: a
    /// closure written in a `@MainActor` function inherits that isolation, and
    /// Swift traps when C then calls it from any other thread.
    static let callback: CGEventTapCallBack = { _, type, event, context in
        if let context {
            Unmanaged<HoldKeyMonitor>.fromOpaque(context).takeUnretainedValue().handle(type, event)
        }
        return Unmanaged.passUnretained(event)
    }

    private let onAction: @MainActor @Sendable (HoldGesture.Action) -> Void
    /// Written once, before the tap's thread starts.
    private var tap: CFMachPort?
    /// Runs the gesture: the events, and each press's check that it became a hold.
    private let queue = DispatchQueue(label: "sawt.gesture", qos: .userInteractive)
    /// Used only on `queue`.
    private var gesture = HoldGesture()

    public init(onAction: @escaping @MainActor @Sendable (HoldGesture.Action) -> Void) {
        self.onAction = onAction
    }

    /// Returns false until Accessibility access is granted.
    @MainActor
    @discardableResult
    public func start() -> Bool {
        guard tap == nil else { return true }
        let events: [CGEventType] = [.flagsChanged, .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]
        let mask = events.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        guard
            let tap = CGEvent.tapCreate(
                tap: .cgSessionEventTap,
                place: .headInsertEventTap,
                options: .defaultTap,
                eventsOfInterest: mask,
                callback: Self.callback,
                userInfo: Unmanaged.passUnretained(self).toOpaque()
            )
        else { return false }
        self.tap = tap

        nonisolated(unsafe) let port = tap
        nonisolated(unsafe) let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        let thread = Thread {
            CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .commonModes)
            CGEvent.tapEnable(tap: port, enable: true)
            CFRunLoopRun()
        }
        thread.name = "sawt.keys"
        thread.qualityOfService = .userInteractive
        thread.start()
        return true
    }

    private func handle(_ type: CGEventType, _ event: CGEvent) {
        let input: HoldGesture.Input
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            // The release may have gone unseen, which would record forever.
            input = .interrupted
        case .flagsChanged:
            input = self.input(forFlagsChange: event)
        default:
            input = .interrupted
        }
        if input == .interrupted {
            Self.interruptions.withLock { $0 &+= 1 }
        }
        queue.async { [self] in
            apply(input)
            if case let .keyDown(time, true) = input {
                queue.asyncAfter(deadline: .now() + HoldGesture.minimumHold) { [self] in
                    apply(.held(pressedAt: time))
                }
            }
        }
    }

    /// Runs on `queue`.
    private func apply(_ input: HoldGesture.Input) {
        guard let action = gesture.handle(input) else { return }
        let onAction = onAction
        DispatchQueue.main.async {
            MainActor.assumeIsolated { onAction(action) }
        }
    }

    private func input(forFlagsChange event: CGEvent) -> HoldGesture.Input {
        let key = event.getIntegerValueField(.keyboardEventKeycode)
        guard Self.optionKeys.contains(key) else { return .interrupted }
        guard event.flags.contains(.maskAlternate) else { return .keyUp }
        let others: CGEventFlags = [.maskCommand, .maskControl, .maskShift]
        return .keyDown(at: ProcessInfo.processInfo.systemUptime, alone: event.flags.isDisjoint(with: others))
    }
}
