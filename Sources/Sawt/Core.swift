import CSawt
import Foundation
import os
import SawtKit

struct CoreError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// Reads and frees an error the Rust core stored in `pointer`.
private func coreError(_ pointer: UnsafeMutablePointer<CChar>?) -> CoreError {
    guard let pointer else { return CoreError(message: "The speech engine failed.") }
    defer { sawt_string_free(pointer) }
    return CoreError(message: String(cString: pointer))
}

/// Takes ownership of a string the Rust core returned.
private func takeString(_ pointer: UnsafeMutablePointer<CChar>) -> String {
    defer { sawt_string_free(pointer) }
    return String(cString: pointer)
}

/// Makes the edits spoken in the text, such as "no wait". See `core/src/edits.rs`.
func applyingEdits(in text: String) -> String {
    sawt_apply_edits(text, nil).map(takeString) ?? text
}

/// Turns a dictated list into list text. See `core/src/lists.rs`.
func formattingLists(in text: String) -> String {
    sawt_format_lists(text, nil).map(takeString) ?? text
}

/// Where a dictation lands. See `core/src/context.rs`.
struct Surroundings: Encodable, Sendable {
    var context = DictationContext()
    /// The bundle identifier of the app it lands in.
    var app: String?

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        var fields = ["screen": context.screen]
        fields["app"] = app
        try container.encode(fields)
    }

    fileprivate var json: String {
        String(decoding: (try? JSONEncoder().encode(self)) ?? Data("{}".utf8), as: UTF8.self)
    }
}

/// Terms a model should expect where the text lands: learned ones, then those on screen.
func contextTerms(_ around: Surroundings) -> [String] {
    guard let json = sawt_context_terms(around.json, nil).map(takeString),
          let terms = try? JSONDecoder().decode([String].self, from: Data(json.utf8)) else { return [] }
    return around.context.vocabulary(terms, commands: .installed)
}

/// Applies learned rules, then puts terms on screen in place of words that sound like them.
func fittingContext(in text: String, _ around: Surroundings) -> String {
    sawt_fit_context(text, around.json, nil).map(takeString) ?? text
}

/// The same path for a hold and for a file replay. Spoken edits must happen
/// before review so a correction can't bring a discarded sentence back.
struct DictationDraft: Sendable {
    let raw: String
    let speech: String
    let draft: String
    let around: Surroundings

    init(raw: String, around: Surroundings, appliesEdits: Bool) {
        self.raw = raw
        self.around = around
        speech = appliesEdits ? applyingEdits(in: DictationContext.separateSentences(raw)) : raw
        draft = fittingContext(in: speech, around)
    }

    func finish(reviewer: LocalReview?, language: String?, formatsLists: Bool) async -> FinishedDictation {
        var text = draft
        let status: String
        if let reviewer, !draft.isEmpty {
            switch await reviewer.review(
                speech: speech, draft: draft, language: language, app: around.app, context: around.context
            ) {
            case let .suggestions(json):
                if let reviewed = sawt_review(draft, speech, around.context.screen, json).map(takeString) {
                    text = reviewed
                    status = text == draft ? "Review kept the draft" : "Review corrected the draft"
                } else {
                    status = "Invalid review · kept draft"
                }
            case .unavailable: status = "Review unavailable · kept draft"
            case .timedOut: status = "Review timed out · kept draft"
            case .failed: status = "Review failed · kept draft"
            case .skipped: status = "Outside review limits · kept draft"
            }
        } else {
            status = "Review skipped"
        }
        return FinishedDictation(raw: raw, text: formatsLists ? formattingLists(in: text) : text, review: status)
    }
}

struct FinishedDictation: Sendable {
    let raw: String
    let text: String
    let review: String
}

/// A fix learned from the user's corrections. See `core/src/learn.rs`.
struct LearnedRule: Decodable, Sendable, Equatable {
    let heard: String
    let meant: String
    let seen: Int
    let app: String?
    let realWord: Bool
    /// Seen often enough to apply.
    let active: Bool

    enum CodingKeys: String, CodingKey {
        case heard, meant, seen, app, active
        case realWord = "real_word"
    }
}

enum LearnedRules {
    /// Fixes between what was pasted and what the field holds now that look like a mishearing put right.
    static func corrections(pasted: String, edited: String) -> [(heard: String, meant: String)] {
        struct Fix: Decodable { let heard: String; let meant: String }
        guard let json = sawt_corrections(pasted, edited, nil).map(takeString),
              let fixes = try? JSONDecoder().decode([Fix].self, from: Data(json.utf8))
        else { return [] }
        return fixes.map { ($0.heard, $0.meant) }
    }

    static func record(heard: String, meant: String, app: String?, realWord: Bool) throws {
        var error: UnsafeMutablePointer<CChar>?
        if !sawt_rule_record(heard, meant, app, realWord, &error) { throw coreError(error) }
    }

    static func all() throws -> [LearnedRule] {
        var error: UnsafeMutablePointer<CChar>?
        guard let json = sawt_rules_json(&error) else { throw coreError(error) }
        return try JSONDecoder().decode([LearnedRule].self, from: Data(takeString(json).utf8))
    }

    static func remove(heard: String, meant: String) throws {
        var error: UnsafeMutablePointer<CChar>?
        if !sawt_rule_remove(heard, meant, &error) { throw coreError(error) }
    }
}

enum InstallPhase: Sendable {
    case downloading
    case verifying
}

/// Catalog and download operations. Everything here blocks except `catalog`.
enum ModelStore {
    static func catalog() throws -> CatalogListing {
        var error: UnsafeMutablePointer<CChar>?
        guard let json = sawt_catalog_json(&error) else { throw coreError(error) }
        return try CatalogListing(json: Data(takeString(json).utf8))
    }

    /// Downloads and verifies a model. `progress` returns false to cancel.
    static func install(_ id: String, progress: @escaping (InstallPhase, Double) -> Bool) throws {
        final class Box {
            let progress: (InstallPhase, Double) -> Bool
            init(_ progress: @escaping (InstallPhase, Double) -> Bool) { self.progress = progress }
        }
        let box = Box(progress)
        var error: UnsafeMutablePointer<CChar>?
        let installed = withExtendedLifetime(box) {
            sawt_model_install(id, { phase, done, total, context in
                guard let context else { return false }
                let box = Unmanaged<Box>.fromOpaque(context).takeUnretainedValue()
                let fraction = total == 0 ? 0 : Double(done) / Double(total)
                return box.progress(phase == 0 ? .downloading : .verifying, fraction)
            }, Unmanaged.passUnretained(box).toOpaque(), &error)
        }
        if !installed { throw coreError(error) }
    }

    static func remove(_ id: String) throws {
        var error: UnsafeMutablePointer<CChar>?
        if !sawt_model_remove(id, &error) { throw coreError(error) }
    }
}

/// A model, loaded or parked. Use from one queue at a time, except `stopPreviews`.
final class SpeechEngine: @unchecked Sendable {
    /// Nil while parked. Set only on the queue that uses the engine, and under
    /// `lock`, which lets `stopPreviews` read it from any thread.
    private var handle: OpaquePointer?
    private let lock = NSLock()
    /// The terms last set, for a model that has to load again.
    private var vocabulary: String?
    let modelID: String
    private static let log = Logger(subsystem: "dev.sawt.app", category: "engine")

    /// Loads and prewarms; this blocks, so stay off the main thread.
    init(modelID: String) throws {
        self.modelID = modelID
        handle = try Self.load(modelID)
    }

    deinit {
        if let handle { sawt_engine_free(handle) }
    }

    private static func load(_ modelID: String) throws -> OpaquePointer {
        var error: UnsafeMutablePointer<CChar>?
        guard let handle = sawt_engine_load(modelID, &error) else { throw coreError(error) }
        return handle
    }

    /// Gives the model's memory back. The next use loads it again.
    func park() {
        let parked = lock.withLock {
            defer { handle = nil }
            return handle
        }
        guard let parked else { return }
        sawt_engine_free(parked)
        // Freed memory otherwise stays with the app for reuse.
        malloc_zone_pressure_relief(nil, 0)
    }

    /// Loads the model again if it was parked; this blocks.
    func wake() throws {
        _ = try loaded()
    }

    private func loaded() throws -> OpaquePointer {
        if let handle { return handle }
        let fresh = try Self.load(modelID)
        if let vocabulary { sawt_engine_set_vocabulary(fresh, vocabulary) }
        lock.withLock { handle = fresh }
        return fresh
    }

    /// Tries again with a fresh model if this one fails: after one failed GPU
    /// command it refuses everything that follows, and the words are already said.
    func transcribe(_ samples: [Float], language: String?, clean: Bool) throws -> String {
        do {
            return try run(samples, language: language, clean: clean)
        } catch {
            Self.log.error("loading the model again after: \(error.localizedDescription, privacy: .public)")
            park()
            return try run(samples, language: language, clean: clean)
        }
    }

    private func run(_ samples: [Float], language: String?, clean: Bool) throws -> String {
        let handle = try loaded()
        sawt_engine_set_clean(handle, clean)
        var error: UnsafeMutablePointer<CChar>?
        let text = samples.withUnsafeBufferPointer { buffer in
            sawt_engine_transcribe(handle, buffer.baseAddress, buffer.count, language, &error)
        }
        guard let text else { throw coreError(error) }
        return takeString(text)
    }

    /// Terms for a model that takes a vocabulary (Whisper, Qwen3-ASR,
    /// Parakeet); others ignore them. Same queue as `transcribe`.
    func setVocabulary(_ terms: @autoclosure () -> [String]) {
        guard let handle = try? loaded(), sawt_engine_takes_vocabulary(handle) else { return }
        let json = String(decoding: (try? JSONEncoder().encode(terms())) ?? Data("[]".utf8), as: UTF8.self)
        vocabulary = json
        sawt_engine_set_vocabulary(handle, json)
    }

    /// Transcribes ahead of time what is settled in a recording still being
    /// made, so `transcribe` has less left to do. `samples` is all of it so far.
    /// The text comes out the same with or without this. True if nothing is left
    /// to do unless more is said.
    @discardableResult
    func preview(_ samples: [Float], language: String?, clean: Bool, checkpoint: Bool = false) -> Bool {
        guard let handle = try? loaded() else { return false }
        sawt_engine_set_clean(handle, clean)
        return samples.withUnsafeBufferPointer { buffer in
            guard checkpoint else {
                return sawt_engine_preview(handle, buffer.baseAddress, buffer.count, language)
            }
            sawt_engine_checkpoint(handle, buffer.baseAddress, buffer.count, language)
            return false
        }
    }

    /// Words to show. During a pause, nil means that the last one may not be over yet.
    func caption(_ samples: [Float], language: String?, clean: Bool, paused: Bool) -> String? {
        guard let handle = try? loaded() else { return nil }
        sawt_engine_set_clean(handle, clean)
        return samples.withUnsafeBufferPointer { buffer in
            sawt_engine_caption(handle, buffer.baseAddress, buffer.count, language, paused).map(takeString)
        }
    }

    func discardPreviews() {
        if let handle { sawt_engine_discard_previews(handle) }
    }

    /// Ends the preview that is running and skips the ones waiting, until the
    /// next `transcribe`. Safe from any thread.
    func stopPreviews() {
        lock.withLock {
            if let handle { sawt_engine_stop_previews(handle) }
        }
    }
}
