import Foundation

/// Pauses and occasional checkpoints prepare the final transcription, even
/// when captions are off. Live previews alone only cover recent speech.
public struct PreviewSchedule: Sendable {
    public enum Kind: Sendable { case live, pause, checkpoint }

    private var lastLive = 0
    private var lastPause = 0
    private var lastFull = 0

    public init() {}

    public mutating func next(_ trail: VoiceTrail, rate: Double, captions: Bool, releasing: Bool = false) -> Kind? {
        let newSpeech = trail.voiced > lastPause
        let quiet = trail.quiet(at: rate)
        // At key-up the microphone can still be delivering its last buffer.
        // Start a missed pause preview while that buffer is on its way.
        if newSpeech, quiet >= (releasing ? ReleaseTail.quietBefore : 0.3) {
            lastPause = trail.voiced
            lastFull = trail.samples
            if captions && !releasing { lastLive = trail.signal }
            return .pause
        }
        guard !releasing, !newSpeech || quiet < 0.1 else { return nil }
        // The engine splits at pauses within a 25-second window. Once
        // speech can span two chunks, look for finished chunks during a
        // continuous hold too. Never run a full pass on every live update.
        if newSpeech, Double(trail.voiced) >= 26 * rate, Double(trail.voiced - lastFull) >= 6 * rate {
            lastFull = trail.samples
            return .checkpoint
        }
        // A pause while the password check was pending didn't show words.
        // Let the first permitted live window cover that phrase as well.
        guard captions, trail.signal > lastLive, Double(trail.samples - lastLive) >= 0.55 * rate else { return nil }
        lastLive = trail.samples
        return .live
    }
}

/// Each recognition replaces an overlapping window of speech. Revise words
/// already on screen in place, then reveal only the new ending, one word at
/// a time. Never let slow inference build up a backlog of older sentences.
struct CaptionLine {
    private var words: [String] = []
    private var shown = 0
    private var elapsed = 0.0
    private var tentative = false
    private static let step = 0.145

    var text: String { words.prefix(shown).joined(separator: " ") }

    mutating func receive(_ speech: String, immediately: Bool, settled: Bool = true) {
        let incoming = speech.split(whereSeparator: \.isWhitespace).suffix(20).map(String.init)
        guard !incoming.isEmpty else { return }
        if incoming == words {
            tentative = false
            return
        }
        let overlap = sharedEnd(in: incoming)
        words = incoming
        // A live window often cuts through its final word. When there is
        // already something to read, give the next update a chance to finish
        // that word. A short hold or a slow model still gets a bounded wait.
        tentative = !settled && !immediately && words.count > 1
        let ready = tentative ? words.count - 1 : words.count
        shown = immediately ? words.count : min(ready, max(overlap + 1, words.count - 3))
        elapsed = 0
    }

    /// Locate the latest shared phrase. The first word may have slipped off
    /// the audio window, and the last may have been a partial word.
    private func sharedEnd(in incoming: [String]) -> Int {
        func key(_ word: String) -> String {
            word.trimmingCharacters(in: .punctuationCharacters).lowercased()
        }
        let old = words.prefix(shown).map(key)
        let new = incoming.map(key)
        var best = 0
        var end = 0
        for i in old.indices.suffix(3).reversed() {
            for j in new.indices where new[j] == old[i] {
                var count = 1
                while count <= min(i, j), old[i - count] == new[j - count] { count += 1 }
                if count > best {
                    best = count
                    end = j + 1
                }
            }
        }
        return end
    }

    @discardableResult
    mutating func advance(by seconds: TimeInterval) -> Bool {
        guard shown < words.count else { return false }
        elapsed += seconds
        let delay = tentative && shown == words.count - 1 ? 0.65 : Self.step
        guard elapsed >= delay else { return false }
        elapsed -= delay
        shown += 1
        return true
    }
}
