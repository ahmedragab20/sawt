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

/// The model that finishes the text, which the app carries. See `scripts/bundle.sh`.
private let thinkerPath = Bundle.main.path(forResource: "thinker", ofType: "gguf")

/// Where a dictation lands, and what the user wants done to it. See `core/src/editor.rs`.
struct Surroundings: Encodable, Sendable {
    var context = DictationContext()
    /// The bundle identifier of the app it lands in.
    var app: String?
    /// Slips go, and corrections and line breaks that were spoken are made.
    var edits = true
    var lists = true
    /// Whether what was learned counts.
    var personal = true
    /// Whether names on screen that were put right may be remembered.
    var learns = false

    private enum Field: CodingKey {
        case screen, app, edits, lists, personal, learns
    }

    func encode(to encoder: Encoder) throws {
        var place = encoder.container(keyedBy: Field.self)
        try place.encode(context.screen, forKey: .screen)
        try place.encodeIfPresent(app, forKey: .app)
        try place.encode(edits, forKey: .edits)
        try place.encode(lists, forKey: .lists)
        try place.encode(personal, forKey: .personal)
        try place.encode(learns, forKey: .learns)
    }

    fileprivate var json: String {
        String(decoding: (try? JSONEncoder().encode(self)) ?? Data("{}".utf8), as: UTF8.self)
    }
}

/// What was heard, and what of it is pasted.
struct FinishedDictation: Sendable {
    let raw: String
    let text: String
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
        guard let json = sawt_corrections(pasted, edited, thinkerPath, nil).map(takeString),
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

/// Names on screen that were put right. See `SaidNames` in `core/src/learn.rs`.
enum RememberedNames {
    static func all() throws -> [String] {
        var error: UnsafeMutablePointer<CChar>?
        guard let json = sawt_names_json(&error) else { throw coreError(error) }
        return try JSONDecoder().decode([String].self, from: Data(takeString(json).utf8))
    }

    /// Forgets one name, or all of them if it is nil.
    static func forget(_ name: String?) throws {
        var error: UnsafeMutablePointer<CChar>?
        if !sawt_name_forget(name, &error) { throw coreError(error) }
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
    /// See `editingFailure`; under `lock` as well.
    private var failure: String?
    private static let log = Logger(subsystem: "dev.sawt.app", category: "engine")

    /// Loads and prewarms; this blocks, so stay off the main thread.
    init(modelID: String) throws {
        self.modelID = modelID
        (handle, failure) = try Self.load(modelID)
    }

    /// Why text is pasted as it was heard, if the model that finishes it didn't
    /// load the last time. Safe from any thread.
    var editingFailure: String? {
        lock.withLock { failure }
    }

    deinit {
        if let handle { sawt_engine_free(handle) }
    }

    private static func load(_ modelID: String) throws -> (OpaquePointer, editingFailure: String?) {
        var error: UnsafeMutablePointer<CChar>?
        guard let handle = sawt_engine_load(modelID, thinkerPath, &error) else { throw coreError(error) }
        var failure: String?
        if thinkerPath == nil {
            failure = "The model that finishes the text is missing from the app."
        } else if error != nil {
            failure = coreError(error).message
        }
        if let failure { log.error("pasting what was heard: \(failure, privacy: .public)") }
        return (handle, failure)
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
        let (fresh, failure) = try Self.load(modelID)
        if let vocabulary { sawt_engine_set_vocabulary(fresh, vocabulary) }
        lock.withLock {
            handle = fresh
            self.failure = failure
        }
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

    /// Turns what was heard into what is pasted. If that fails, it comes back as
    /// heard: the words are already said. Same queue as `transcribe`, after it.
    func edit(_ heard: String, for around: Surroundings) -> String {
        var error: UnsafeMutablePointer<CChar>?
        guard !heard.isEmpty, let handle = try? loaded() else { return heard }
        let text = sawt_engine_edit(handle, heard, around.json, &error).map(takeString)
        if error != nil {
            Self.log.error("pasting what was heard after: \(coreError(error).message, privacy: .public)")
        }
        return text ?? heard
    }

    /// Tells a model that takes a vocabulary (Whisper, Qwen3-ASR, Parakeet) which
    /// names to expect where the text lands. Same queue as `transcribe`.
    func expect(namesFrom around: Surroundings) {
        guard let handle = try? loaded(), sawt_engine_takes_vocabulary(handle) else { return }
        let found = sawt_engine_terms(handle, around.json, nil).map { Data(takeString($0).utf8) }
        let names = found.flatMap { try? JSONDecoder().decode([String].self, from: $0) } ?? []
        let terms = around.context.vocabulary(names, commands: .installed)
        let json = String(decoding: (try? JSONEncoder().encode(terms)) ?? Data("[]".utf8), as: UTF8.self)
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
