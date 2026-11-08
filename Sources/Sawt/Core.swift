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

/// A loaded model. Use from one queue at a time.
final class SpeechEngine: @unchecked Sendable {
    private let handle: OpaquePointer
    let modelID: String

    /// Loads and prewarms; this blocks, so stay off the main thread.
    init(modelID: String) throws {
        var error: UnsafeMutablePointer<CChar>?
        guard let handle = sawt_engine_load(modelID, &error) else { throw coreError(error) }
        self.handle = handle
        self.modelID = modelID
    }

    deinit {
        sawt_engine_free(handle)
    }

    func transcribe(_ samples: [Float], language: String?) throws -> String {
        var error: UnsafeMutablePointer<CChar>?
        let text = samples.withUnsafeBufferPointer { buffer in
            sawt_engine_transcribe(handle, buffer.baseAddress, buffer.count, language, &error)
        }
        guard let text else { throw coreError(error) }
        return takeString(text)
    }
}
