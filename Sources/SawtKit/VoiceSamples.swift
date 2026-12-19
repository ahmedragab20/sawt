import Foundation

/// A short recording, never the surrounding document or screen.
public struct VoiceSample: Identifiable, Sendable {
    public let id = UUID()
    public let samples: [Float]
    public let text: String
    public let app: String?
    public let terminal: Bool

    public init(samples: [Float], text: String, app: String? = nil, terminal: Bool = false) {
        self.samples = samples
        self.text = text
        self.app = app
        self.terminal = terminal
    }
}

/// Only successful pastes reach this queue. Keep total audio below 4 MB.
public struct SessionUsage: Sendable {
    public private(set) var recent: [VoiceSample] = []
    public private(set) var hours: [Int]
    public var peak: Int? {
        guard let high = hours.max(), high >= 3, hours.filter({ $0 == high }).count == 1 else { return nil }
        return hours.firstIndex(of: high)
    }

    /// Keep an already loaded model warm through short breaks during a
    /// burst in the busiest hour. Never wake a parked model on a schedule.
    public func idleLimit(hour: Int) -> TimeInterval {
        peak == hour && recent.count == 3 ? 600 : 300
    }

    public init(hours: [Int] = []) {
        self.hours = hours.count == 24 && hours.allSatisfy { (0...1_000_000_000).contains($0) }
            ? hours : Array(repeating: 0, count: 24)
    }

    public mutating func add(_ sample: VoiceSample, hour: Int) {
        guard hours.indices.contains(hour), !sample.samples.isEmpty, !sample.text.isEmpty else { return }
        hours[hour] = min(hours[hour] + 1, 1_000_000_000)
        guard sample.samples.count <= 20 * 16_000 else { return }
        recent.insert(sample, at: 0)
        if recent.count > 3 { recent.removeLast() }
    }

    public mutating func forget(_ id: UUID) {
        recent.removeAll { $0.id == id }
    }
}

/// Lossless 16 kHz mono Float32 on supported Macs. Each atomic file holds
/// one confirmed pair so a partial write can't mislabel another recording.
public struct VoiceArchive: Sendable {
    public struct Entry: Identifiable, Sendable {
        public let id: UUID
        public let reference: String
    }

    private struct Clip: Codable {
        let reference: String
        let app: String?
        let pcm: Data
    }

    public enum Failure: LocalizedError {
        case invalid, full
        public var errorDescription: String? {
            switch self {
            case .invalid: "Use a recording up to 20 seconds and enter the intended words."
            case .full: "You have 50 saved samples. Delete a sample to make room."
            }
        }
    }

    private let directory: URL
    public init(home: URL) {
        directory = home.appending(path: "VoiceSamples", directoryHint: .isDirectory)
    }

    private func url(_ id: UUID) -> URL { directory.appending(path: id.uuidString + ".plist") }

    private func ids() throws -> [UUID] {
        guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(atPath: directory.path).compactMap {
            guard $0.hasSuffix(".plist") else { return nil }
            return UUID(uuidString: String($0.dropLast(6)))
        }
    }

    public func entries() throws -> [Entry] {
        try ids().map { id in
            // A damaged sample must still be removable.
            Entry(id: id, reference: (try? clip(id).reference) ?? "Unreadable sample")
        }.sorted { $0.reference < $1.reference }
    }

    public func save(_ sample: VoiceSample, reference: String) throws -> Entry {
        let reference = reference.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sample.samples.isEmpty, sample.samples.count <= 320_000, sample.samples.allSatisfy(\.isFinite),
              !reference.isEmpty, reference.count <= 2000, !reference.contains("\0") else { throw Failure.invalid }
        guard try ids().count < 50 else { throw Failure.full }
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var folder = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        let clip = Clip(reference: reference, app: sample.app, pcm: sample.samples.withUnsafeBytes { Data($0) })
        let data = try PropertyListEncoder().encode(clip)
        try data.write(to: url(sample.id), options: .atomic)
        return Entry(id: sample.id, reference: reference)
    }

    private func clip(_ id: UUID) throws -> Clip {
        let file = url(id)
        let info = try file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
        guard info.isRegularFile == true, info.isSymbolicLink != true, (info.fileSize ?? 0) <= 1_500_000
        else { throw Failure.invalid }
        let clip = try PropertyListDecoder().decode(Clip.self, from: Data(contentsOf: file))
        guard !clip.pcm.isEmpty, clip.pcm.count <= 1_280_000, clip.pcm.count.isMultiple(of: 4),
              !clip.reference.isEmpty, clip.reference.count <= 2000 else { throw Failure.invalid }
        return clip
    }

    public func load(_ id: UUID) throws -> VoiceSample {
        let clip = try clip(id)
        var samples = [Float](repeating: 0, count: clip.pcm.count / 4)
        _ = samples.withUnsafeMutableBytes { clip.pcm.copyBytes(to: $0) }
        guard samples.allSatisfy(\.isFinite) else { throw Failure.invalid }
        return VoiceSample(samples: samples, text: clip.reference, app: clip.app)
    }

    public func delete(_ id: UUID) throws {
        try FileManager.default.removeItem(at: url(id))
    }
}
