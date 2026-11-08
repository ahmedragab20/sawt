import Foundation

/// The water of the status pill: blobs that touch, so they read as one pool.
/// The pool's outline runs as a wave with the voice, gathers into a bead while
/// the text is worked out, spreads into a puddle behind a message, and runs down
/// the glass when it's done. Points are relative to the pill's centre, y up.
///
/// Follows `Pool` in the design boards. Plain numbers, so it's testable without
/// a window.
struct WaterModel: Sendable {
    struct Blob: Equatable, Sendable {
        var x: Double
        var y: Double
        var halfWidth: Double
        var halfHeight: Double
    }

    enum Shape: Equatable, Sendable {
        case dry
        case pool
        case bead
        case puddle(halfWidth: Double)
        case running
    }

    static let blobCount = 13
    /// The blob that becomes the bead and carries a message.
    static let mainIndex = blobCount / 2

    /// Steps are fixed, so a 120 Hz display gets the same wave as a 60 Hz one.
    private static let step = 1.0 / 60
    private static let poolHalfWidth = 120.0
    /// The wave reaches the ends of the pool this many steps after the middle.
    private static let waveSteps = 72.0
    private static let memory = 90
    /// The level the water holds under reduced motion, as in the design boards.
    private static let calmLevel = 0.3
    /// How close a puddle comes to its full half width before its message shows.
    private static let textRoom = 5.0
    /// Seconds a message takes to fade in.
    private static let textFade = 0.12

    private struct Spring: Sendable {
        var value = 0.0
        var velocity = 0.0

        /// Returns false once it has come to rest on `target`.
        mutating func move(to target: Double, stiffness: Double, damping: Double, over seconds: Double) -> Bool {
            velocity += ((target - value) * stiffness - velocity * damping) * seconds
            value += velocity * seconds
            return abs(target - value) > 0.2 || abs(velocity) > 1
        }
    }

    private struct Part: Sendable {
        let along: Double
        let seed: Double
        let stiffness: Double
        var x = Spring()
        var y = Spring()
        var width = Spring()
        var height = Spring()

        var isMain: Bool { along == 0 }
    }

    private var parts: [Part]
    private var heard = [Double](repeating: 0, count: memory)
    private var newest = 0
    private var time = 0.0
    private var backlog = 0.0

    private(set) var shape = Shape.dry
    /// True when nothing will move until the shape changes. A pool settles only
    /// when calm, because it follows the voice.
    private(set) var isSettled = true
    /// How much of a message to show: none until the puddle has room for it.
    private(set) var textOpacity = 0.0
    /// Reduced motion: the water holds still, and changes shape without flowing.
    var calm: Bool

    init(calm: Bool = false) {
        self.calm = calm
        parts = (0..<Self.blobCount).map { index in
            let along = Double(index) / Double(Self.blobCount - 1) * 2 - 1
            let spread = (Double(index) * 0.618).truncatingRemainder(dividingBy: 1)
            return Part(along: along, seed: Double(index) * 2.4, stiffness: 90 + 40 * spread)
        }
    }

    var blobs: [Blob] {
        parts.map { part in
            Blob(
                x: part.x.value,
                y: part.y.value,
                halfWidth: max(part.width.value, 0),
                halfHeight: max(part.height.value, 0)
            )
        }
    }

    mutating func become(_ next: Shape) {
        guard next != shape else { return }
        if next == .pool {
            time = 0
            heard = [Double](repeating: 0, count: Self.memory)
        }
        if next == .dry {
            for index in parts.indices {
                parts[index].x = Spring()
                parts[index].y = Spring()
                parts[index].width = Spring()
                parts[index].height = Spring()
            }
        }
        shape = next
        isSettled = next == .dry
        textOpacity = 0
    }

    mutating func advance(by seconds: Double, level: Double) {
        backlog += seconds
        while backlog >= Self.step {
            backlog -= Self.step
            tick(level: level)
        }
    }

    private mutating func tick(level: Double) {
        time += Self.step
        newest = (newest + 1) % Self.memory
        heard[newest] = level
        let (damping, sameForAll): (Double, Double?) = switch shape {
        case .pool: (8, nil)
        case .bead: (11, 70)
        default: (14, 120)
        }
        var moving = false
        for index in parts.indices {
            let goal = goal(for: parts[index], level: level)
            if calm {
                parts[index].x = Spring(value: goal.x)
                parts[index].y = Spring(value: goal.y)
                parts[index].width = Spring(value: goal.halfWidth)
                parts[index].height = Spring(value: goal.halfHeight)
                continue
            }
            let stiffness = sameForAll ?? parts[index].stiffness
            let x = parts[index].x.move(to: goal.x, stiffness: stiffness, damping: damping, over: Self.step)
            let y = parts[index].y.move(to: goal.y, stiffness: stiffness, damping: damping, over: Self.step)
            let width = parts[index].width.move(to: goal.halfWidth, stiffness: stiffness, damping: damping, over: Self.step)
            let height = parts[index].height.move(to: goal.halfHeight, stiffness: stiffness, damping: damping, over: Self.step)
            moving = moving || x || y || width || height
        }
        if case let .puddle(halfWidth) = shape {
            if parts[Self.mainIndex].width.value >= halfWidth - Self.textRoom {
                textOpacity = calm ? 1 : min(textOpacity + Self.step / Self.textFade, 1)
            }
            moving = moving || textOpacity < 1
        }
        isSettled = !moving && (calm || shape != .pool)
    }

    private func goal(for part: Part, level: Double) -> Blob {
        switch shape {
        case .dry:
            Blob(x: 0, y: 0, halfWidth: 0, halfHeight: 0)
        case .pool:
            poolGoal(for: part, level: level)
        case .bead:
            part.isMain
                ? Blob(x: 0, y: 0, halfWidth: 25, halfHeight: 28)
                : Blob(x: 0, y: 0, halfWidth: 3, halfHeight: 3)
        case let .puddle(halfWidth):
            part.isMain
                ? Blob(x: 0, y: 0, halfWidth: halfWidth, halfHeight: 23)
                : Blob(x: part.along * halfWidth * 0.7, y: 0, halfWidth: 3, halfHeight: 3)
        case .running:
            part.isMain
                ? Blob(x: 0, y: calm ? 0 : -44, halfWidth: 12, halfHeight: 16)
                : Blob(x: 0, y: 0, halfWidth: 0, halfHeight: 0)
        }
    }

    /// What was said reaches the middle first and runs out to the ends.
    private func poolGoal(for part: Part, level: Double) -> Blob {
        let distance = abs(part.along)
        let lag = Int((distance * Self.waveSteps).rounded())
        let wave = calm ? Self.calmLevel : heard[(newest - lag + Self.memory) % Self.memory]
        let body = pow(max(0, 1 - distance * distance), 0.6)
        let drift = calm ? 0 : sin(time * 1.4 + part.seed) * 2 * body
        let swell = calm ? 0 : sin(part.along * 5.2 - time * 3.1) * body * (2.5 + 7 * level)
        let settle = calm ? 1 : min(1, time * 2.4)
        let radius = (13 + 12 * body + 17 * body * wave + drift * 0.5) * settle + 2
        let reach = part.along * Self.poolHalfWidth * (1 - 0.1 * distance) * (0.9 + 0.1 * wave) * settle
        return Blob(x: reach, y: -(wave * body * 4 + drift + swell), halfWidth: radius, halfHeight: radius)
    }
}
