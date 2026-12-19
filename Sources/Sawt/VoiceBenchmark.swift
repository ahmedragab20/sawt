import CSawt
import Foundation
import SawtKit

/// Score exactly the same clips with and without personalization. A failed
/// model gets no partial score. References never enter the recognition path.
struct VoiceBenchmark: Identifiable, Sendable {
    struct Difference: Identifiable, Sendable {
        let id: UUID
        let expected: String
        let baseline: String
        let personalized: String
    }

    let model: CatalogModel
    var id: String { model.id }
    private(set) var words = 0
    private(set) var baselineErrors = 0
    private(set) var errors = 0
    private(set) var differences: [Difference] = []
    private var durations: [Int] = []
    var median: Int {
        guard !durations.isEmpty else { return 0 }
        let sorted = durations.sorted()
        return (sorted[(sorted.count - 1) / 2] + sorted[sorted.count / 2]) / 2
    }

    static func run(_ entries: [VoiceArchive.Entry], archive: VoiceArchive, model: CatalogModel,
                    language: String?, edits: Bool, lists: Bool) throws -> Self {
        let engine = try SpeechEngine(modelID: model.id)
        var result = Self(model: model)
        for entry in entries {
            try Task.checkCancellation()
            let clip = try archive.load(entry.id)
            let start = Recorder.now
            let raw = try engine.transcribe(clip.samples, language: language, clean: edits)
            let draft = DictationDraft(raw: raw, around: Surroundings(app: clip.app), appliesEdits: edits)
            let personalized = lists ? formattingLists(in: draft.draft) : draft.draft
            result.durations.append(Int((Recorder.now - start) * 1000))
            let baseline = lists ? formattingLists(in: draft.speech) : draft.speech
            let count = sawt_word_errors(clip.text, "")
            guard count > 0 else { throw VoiceArchive.Failure.invalid }
            result.words += Int(count)
            let before = sawt_word_errors(clip.text, baseline)
            let after = sawt_word_errors(clip.text, personalized)
            guard before >= 0, after >= 0 else { throw VoiceArchive.Failure.invalid }
            result.baselineErrors += Int(before)
            result.errors += Int(after)
            if before > 0 || after > 0 || baseline != personalized {
                result.differences.append(Difference(id: entry.id, expected: clip.text,
                                                     baseline: baseline, personalized: personalized))
            }
        }
        return result
    }
}
