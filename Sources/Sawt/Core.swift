import CSawt
import Foundation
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
    /// Text on screen around where it lands; empty if unknown.
    var screen = ""
    /// The bundle identifier of the app it lands in.
    var app: String?

    fileprivate var json: String {
        String(decoding: (try? JSONEncoder().encode(self)) ?? Data("{}".utf8), as: UTF8.self)
    }
}

/// Terms a model should expect where the text lands: learned ones, then those on screen.
func contextTerms(_ around: Surroundings) -> [String] {
    guard let json = sawt_context_terms(around.json, nil).map(takeString) else { return [] }
    return (try? JSONDecoder().decode([String].self, from: Data(json.utf8))) ?? []
}

/// Applies learned rules, then puts terms on screen in place of words that sound like them.
func fittingContext(in text: String, _ around: Surroundings) -> String {
    sawt_fit_context(text, around.json, nil).map(takeString) ?? text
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
    let modelID: String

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
        lock.withLock { handle = fresh }
        return fresh
    }

    func transcribe(_ samples: [Float], language: String?) throws -> String {
        let handle = try loaded()
        var error: UnsafeMutablePointer<CChar>?
        let text = samples.withUnsafeBufferPointer { buffer in
            sawt_engine_transcribe(handle, buffer.baseAddress, buffer.count, language, &error)
        }
        guard let text else { throw coreError(error) }
        return takeString(text)
    }

    /// Terms for a model that takes a vocabulary (Whisper, Qwen3-ASR); others
    /// ignore them. Same queue as `transcribe`.
    func setVocabulary(_ terms: [String]) {
        guard let handle = try? loaded() else { return }
        let json = String(decoding: (try? JSONEncoder().encode(terms)) ?? Data("[]".utf8), as: UTF8.self)
        sawt_engine_set_vocabulary(handle, json)
    }

    /// Transcribes ahead of time what is settled in a recording still being
    /// made, so `transcribe` has less left to do. `samples` is all of it so far.
    /// The text comes out the same with or without this.
    func preview(_ samples: [Float], language: String?) {
        guard let handle = try? loaded() else { return }
        samples.withUnsafeBufferPointer { buffer in
            sawt_engine_preview(handle, buffer.baseAddress, buffer.count, language)
        }
    }

    /// Ends the preview that is running and skips the ones waiting, until the
    /// next `transcribe`. Safe from any thread.
    func stopPreviews() {
        lock.withLock {
            if let handle { sawt_engine_stop_previews(handle) }
        }
    }
}
