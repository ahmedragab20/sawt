import Foundation

/// Turns presses of the dictation key into recording decisions.
///
/// Recording begins only once the key has stayed down, alone, for
/// `minimumHold`. A quick tap or a shortcut using the key, such as ⌥←, never
/// turns the microphone on, so the key keeps its normal uses. Speech before
/// then isn't recorded; the pill shows when listening starts.
public struct HoldGesture: Sendable {
    public enum Input: Equatable, Sendable {
        /// The key went down; `alone` is false when another modifier was held.
        case keyDown(at: TimeInterval, alone: Bool)
        /// `minimumHold` has passed since the press at `pressedAt`.
        case held(pressedAt: TimeInterval)
        case keyUp
        /// Another key, modifier, or click happened during the hold.
        case interrupted
    }

    public enum Action: Equatable, Sendable {
        case begin
        case finish
        case cancel
    }

    /// Leave room for an Option shortcut. Opening the audio device itself
    /// takes another 120–220 ms before the first word can be recorded.
    public static let minimumHold: TimeInterval = 0.16

    private enum State: Equatable, Sendable {
        case idle
        /// Down, but not yet for long enough to count.
        case pressed(at: TimeInterval)
        case holding
        /// Part of a shortcut; nothing happens until the key is released.
        case ignoring
    }

    private var state = State.idle

    public init() {}

    public mutating func handle(_ input: Input) -> Action? {
        switch (state, input) {
        case let (.idle, .keyDown(time, alone)):
            state = alone ? .pressed(at: time) : .ignoring
            return nil
        // An earlier press's turn can come after a later press; it must not count.
        case let (.pressed(time), .held(pressedAt)) where time == pressedAt:
            state = .holding
            return .begin
        case (.pressed, .keyUp):
            state = .idle
            return nil
        case (.pressed, .interrupted):
            state = .ignoring
            return nil
        case (.holding, .keyUp):
            state = .idle
            return .finish
        case (.holding, .interrupted):
            state = .ignoring
            return .cancel
        case (.ignoring, .keyUp):
            state = .idle
            return nil
        default:
            return nil
        }
    }
}
