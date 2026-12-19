@preconcurrency import AVFoundation
import SawtKit

/// Captures the microphone as 16 kHz mono floats, the format models take.
///
/// Each recording gets its own engine, so a microphone plugged in or unplugged
/// since the last one just works.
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

    private let engine = AVAudioEngine()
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
    func snapshot(recentOnly: Bool) -> [Float] {
        lock.lock()
        defer { lock.unlock() }
        let count = recentOnly ? Int(6 * Self.sampleRate) : samples.count
        return samples.withUnsafeBufferPointer { Array($0.suffix(count)) }
    }

    func start() throws {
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
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            throw error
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
        let loudness = VoiceLevel.normalized(converted)
        samples.append(contentsOf: converted)
        voice.add(converted.count, level: loudness)
        latestHeardUntil = heardAt + Double(buffer.frameLength) / buffer.format.sampleRate
        latestLevel = loudness
        lock.unlock()
    }
}
