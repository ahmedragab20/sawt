import AppKit
import QuartzCore

/// Water on the glass near the bottom of the screen. The menu bar icon alone is
/// easy to miss, and can sit behind the notch.
@MainActor
public final class StatusHUD {
    /// Roomy enough for the widest pool and for the bead running down, because
    /// a window can't grow as fast as water. It lets clicks through regardless.
    private static let size = NSSize(width: 460, height: 140)
    /// Height of the water's centre above the bottom of the usable screen.
    private static let lift: CGFloat = 72
    private static let fadeOut = 0.25
    /// A timer and not a display link, which gets no frames while the display
    /// sleeps and would leave the water on the glass for good.
    private static let frameInterval = 1.0 / 60

    let panel: NSPanel
    let surface: any WaterSurface
    private(set) var water = WaterModel()
    private(set) var follower = LevelFollower()
    private var meter: (@MainActor () -> Float)?
    private(set) var timer: Timer?
    private var lastFrame: CFTimeInterval = 0
    private var isLeaving = false
    private var hideWork: DispatchWorkItem?
    private let words = CaptionText()
    private var line = CaptionLine()

    /// `plain` asks for the frost used on systems without the water's layers.
    /// Reduce Transparency gets frost too, which follows that setting.
    public init(plain: Bool = false) {
        panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: Self.size),
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: true
        )
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.ignoresMouseEvents = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        // A window shadow would trace the water's outline, a frame behind it.
        panel.hasShadow = false

        if !plain, !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency, let glass = GlassSurface() {
            surface = glass
        } else {
            surface = FrostSurface()
        }
        panel.contentView = surface
        words.clear()
        words.wantsLayer = true
        words.frame = surface.bounds
        words.autoresizingMask = [.width, .height]
        words.setAccessibilityElement(false)
        surface.addSubview(words)
        surface.setAccessibilityElement(true)
        surface.setAccessibilityRole(.staticText)
    }

    /// Water that moves with `level`, from 0 to 1, for as long as the user speaks.
    public func listen(to level: @escaping @MainActor () -> Float) {
        hideWork?.cancel()
        meter = level
        follower = LevelFollower()
        clearWords()
        surface.holdsText = false
        water.become(.pool)
        present("Listening", width: Self.size.width)
    }

    public func caption(_ speech: String, settled: Bool = true) {
        guard water.shape == .pool else { return }
        line.receive(speech, immediately: water.calm, settled: settled)
        placeWords()
        // The calm pool goes to sleep between updates.
        run()
    }

    private func placeWords() {
        let text = line.text
        guard !text.isEmpty else { return }
        surface.setAccessibilityLabel("Listening, " + text)
        words.set(text, calm: water.calm)
    }

    private func clearWords() {
        words.clear()
        line = CaptionLine()
    }

    /// The water pulls together into one bead while the text is worked out.
    public func transcribing() {
        hideWork?.cancel()
        meter = nil
        // Fade the words already visible. A provisional ending should never
        // flash up just because the user let go.
        surface.holdsText = false
        water.become(.bead)
        present(line.text.isEmpty ? "Transcribing" : "Transcribing, " + line.text, width: Self.size.width)
    }

    /// Shows `text` in a puddle, for `duration` seconds or until replaced or hidden.
    public func show(_ text: String, for duration: TimeInterval) {
        hideWork?.cancel()
        meter = nil
        clearWords()
        surface.label.stringValue = text
        surface.holdsText = true
        let room = (area?.width ?? Self.size.width) - puddleClearance
        let halfWidth = surface.puddleHalfWidth(within: room)
        water.become(.puddle(halfWidth: halfWidth))
        present(text, width: max(halfWidth * 2 + puddleClearance, Self.size.width))
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.hide() }
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
    }

    /// Ends a hold that won't be transcribed. The pool goes back to the bead if
    /// an earlier take is still being worked out. Otherwise it leaves, and so does
    /// the bead of a take that landed during the hold. A message stays.
    public func stopListening(transcribing isTranscribing: Bool) {
        switch (water.shape, isTranscribing) {
        case (.pool, true):
            clearWords()
            transcribing()
        case (.pool, false), (.bead, false):
            hide()
        default:
            break
        }
    }

    /// The water lets go and runs down the glass.
    public func hide() {
        hideWork?.cancel()
        meter = nil
        line = CaptionLine()
        surface.setAccessibilityLabel(nil)
        guard panel.isVisible else { return }
        isLeaving = true
        surface.holdsText = false
        water.become(.running)
        run()
    }

    private func present(_ spoken: String, width: CGFloat) {
        isLeaving = false
        water.calm = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        surface.setAccessibilityLabel(spoken)
        if let area {
            panel.setFrame(
                NSRect(
                    x: area.midX - width / 2,
                    y: area.minY + Self.lift - Self.size.height / 2,
                    width: width,
                    height: Self.size.height
                ),
                display: false
            )
        }
        // A reused panel still shows the last water until this is drawn.
        draw()
        panel.alphaValue = 1
        panel.orderFrontRegardless()
        run()
    }

    /// The usable part of the screen under the mouse.
    private var area: NSRect? {
        let mouse = NSEvent.mouseLocation
        return (NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main)?.visibleFrame
    }

    private func run() {
        guard timer == nil else { return }
        lastFrame = CACurrentMediaTime()
        let timer = Timer(timeInterval: Self.frameInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.drawFrame() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func draw() {
        surface.render(water.blobs)
        surface.label.alphaValue = water.textOpacity
    }

    func drawFrame(at now: CFTimeInterval = CACurrentMediaTime()) {
        let elapsed = min(now - lastFrame, 0.1)
        lastFrame = now

        let heard = meter.map { Double($0()) } ?? 0
        if water.shape == .pool, line.advance(by: elapsed) { placeWords() }
        water.advance(by: elapsed, level: follower.follow(heard, over: elapsed))
        words.advance(by: elapsed, matching: surface.label, water: water)
        if words.hasCollapsed, !line.text.isEmpty {
            line = CaptionLine()
            surface.setAccessibilityLabel("Transcribing")
        }
        draw()

        if isLeaving {
            panel.alphaValue = max(panel.alphaValue - elapsed / Self.fadeOut, 0)
            if panel.alphaValue == 0 {
                panel.orderOut(nil)
                isLeaving = false
                water.become(.dry)
                clearWords()
                stop()
            }
        } else if water.isSettled {
            stop()
        }
    }
}
