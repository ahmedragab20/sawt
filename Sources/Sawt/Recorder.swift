@preconcurrency import AVFoundation
import SawtKit

/// Captures the microphone as 16 kHz mono floats, the format models take.
///
/// Each recording gets its own engine, so a microphone plugged in or unplugged
/// since the last one just works. One that changes during a recording stops the
/// engine, and the recording carries on with a new one.
final class Recorder: @unchecked Sendable {
    enum Failure: LocalizedError {
        case noInput
        case unsupportedFormat

        var errorDescription: String? {
            switch self {
            case .noInput: "No microphone is available."
            case .unsupportedFormat: "This microphone's audio format isn't supported."
            }
        }
    }

    static let sampleRate = 16_000.0
    private static let settling: TimeInterval = 0.2

    /// Set up on any thread, under `setup`. Everything else is on the main one.
    private var engine = AVAudioEngine()
    private let setup = NSLock()
    private var prepared = false
    /// Watches for a change of microphone while recording.
    private var changes: NSObjectProtocol?

    private let lock = NSLock()
    private var samples: [Float] = []
    private var latestLevel: Float = 0
    private var voice = VoiceTrail()
    /// The moment, on the audio clock, up to which the microphone's sound is in `samples`.
    private var latestHeardUntil: TimeInterval = 0
    private var quiet = QuietSpans()

    /// How loud the microphone is right now, from 0 to 1.
    var level: Float {
        lock.lock()
        defer { lock.unlock() }
        return latestLevel
    }

    /// Where the voice last was in what has been recorded, and the moment on
    /// the audio clock up to which the microphone's sound has arrived.
    var heard: (trail: VoiceTrail, until: TimeInterval) {
        lock.lock()
        defer { lock.unlock() }
        return (voice, latestHeardUntil)
    }

    /// Copy on the speech worker. Sharing the array with a full preview
    /// would make the next microphone callback copy the entire take.
    func snapshot() -> [Float] {
        lock.lock()
        defer { lock.unlock() }
        return samples.withUnsafeBufferPointer { Array($0) }
    }

    /// Most of the time it takes to open the microphone goes into this, and it
    /// leaves the microphone off. `start` does it if nobody has, and waits for
    /// it if it's still going on. Safe from any thread.
    func prepare() throws {
        setup.lock()
        defer { setup.unlock() }
        guard !prepared else { return }
        let input = engine.inputNode
        let source = input.outputFormat(forBus: 0)
        guard source.sampleRate > 0, source.channelCount > 0 else { throw Failure.noInput }
        guard
            let target = AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: Self.sampleRate,
                channels: 1,
                interleaved: false
            ),
            let converter = AVAudioConverter(from: source, to: target)
        else { throw Failure.unsupportedFormat }
        converter.downmix = true

        input.installTap(onBus: 0, bufferSize: 4096, format: source) { [weak self] buffer, time in
            self?.append(buffer, heardAt: time, converter: converter, target: target)
        }
        engine.prepare()
        prepared = true
    }

    func start() throws {
        try prepare()
        // The engine posts this from a thread of its own, where releasing it would hang.
        let changes = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self] _ in
            self?.reconnect()
        }
        do {
            try engine.start()
        } catch {
            NotificationCenter.default.removeObserver(changes)
            engine.inputNode.removeTap(onBus: 0)
            prepared = false
            throw error
        }
        self.changes = changes
    }

    /// Carries on after headphones or another microphone came or went, which
    /// stops the engine. What was recorded so far stays.
    private func reconnect() {
        guard let changes, !engine.isRunning else { return }
        NotificationCenter.default.removeObserver(changes)
        engine.inputNode.removeTap(onBus: 0)
        engine = AVAudioEngine()
        prepared = false
        do {
            try start()
        } catch {
            // macOS can take a moment to settle on the next microphone.
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.settling) { [weak self] in self?.reconnect() }
        }
    }

    /// Records silence for the next `seconds`, from the moment this is called.
    func mute(for seconds: TimeInterval) {
        let now = Self.now
        lock.lock()
        quiet.add(from: now, to: now + seconds)
        lock.unlock()
    }

    /// The audio clock, in seconds.
    static var now: TimeInterval {
        AVAudioTime.seconds(forHostTime: mach_absolute_time())
    }

    /// Stops capturing and returns everything recorded.
    func stop() -> [Float] {
        if let changes { NotificationCenter.default.removeObserver(changes) }
        changes = nil
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        lock.lock()
        defer { lock.unlock() }
        return samples
    }

    private func append(
        _ buffer: AVAudioPCMBuffer,
        heardAt time: AVAudioTime,
        converter: AVAudioConverter,
        target: AVAudioFormat
    ) {
        // When the buffer's first sample reached the microphone, or failing that, a buffer's length ago.
        let heardAt = time.isHostTimeValid
            ? AVAudioTime.seconds(forHostTime: time.hostTime)
            : Self.now - Double(buffer.frameLength) / buffer.format.sampleRate
        let ratio = Self.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 512
        guard let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return }

        nonisolated(unsafe) var supplied = false
        var failure: NSError?
        let status = converter.convert(to: output, error: &failure) { _, inputStatus in
            if supplied {
                inputStatus.pointee = .noDataNow
                return nil
            }
            supplied = true
            inputStatus.pointee = .haveData
            return buffer
        }
        guard status != .error, let channel = output.floatChannelData?[0] else { return }
        let converted = UnsafeMutableBufferPointer(start: channel, count: Int(output.frameLength))
        lock.lock()
        // Before the level, so the water doesn't move to sawt's own sounds either.
        quiet.silence(converted, heardAt: heardAt, rate: Self.sampleRate)
        samples.append(contentsOf: converted)
        latestLevel = voice.add(converted)
        latestHeardUntil = heardAt + Double(buffer.frameLength) / buffer.format.sampleRate
        lock.unlock()
    }
}
