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
