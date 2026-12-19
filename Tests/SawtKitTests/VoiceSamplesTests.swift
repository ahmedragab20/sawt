import Foundation
import Testing
@testable import SawtKit

@Suite struct VoiceSamplesTests {
    @Test func usageTracksLocalHoursButOnlyKeepsThreeShortTakes() {
        var usage = SessionUsage()
        for index in 0..<4 {
            usage.add(VoiceSample(samples: [0.5], text: "take \(index)"), hour: 23)
        }
        #expect(usage.recent.map(\.text) == ["take 3", "take 2", "take 1"])
        #expect(usage.peak == 23)
        #expect(usage.idleLimit(hour: 23) == 600)
        #expect(usage.idleLimit(hour: 0) == 300)
        let id = usage.recent[1].id
        usage.forget(id)
        #expect(usage.recent.map(\.text) == ["take 3", "take 1"])
        usage.add(VoiceSample(samples: Array(repeating: 0, count: 320_001), text: "long"), hour: 0)
        #expect(usage.recent.count == 2)
        let restored = SessionUsage(hours: usage.hours)
        #expect(restored.hours[0] == 1)
        #expect(restored.hours[23] == 4)
        #expect(restored.recent.isEmpty)
        #expect(restored.idleLimit(hour: 23) == 300)
        #expect(SessionUsage(hours: [2]).hours.count == 24)
        #expect(SessionUsage(hours: Array(repeating: 3, count: 24)).peak == nil)
    }

    @Test func savingIsExplicitAndPairsAudioWithCorrectedWords() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = VoiceArchive(home: root)
        #expect(try archive.entries().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: root.path))
        let clip = VoiceSample(samples: [-0.2, 0, 0.35], text: "review my div", app: "local.editor")
        let entry = try archive.save(clip, reference: "  review my diff ")
        let reopened = VoiceArchive(home: root)
        let loaded = try reopened.load(entry.id)
        #expect(loaded.samples == clip.samples)
        #expect(loaded.app == clip.app)
        #expect(loaded.text == "review my diff")
        #expect(try reopened.entries().map(\.reference) == [loaded.text])
        let directory = root.appending(path: "VoiceSamples")
        let attributes = try FileManager.default.attributesOfItem(atPath: directory.path)
        #expect(attributes[.posixPermissions] as? Int == 0o700)
        #expect(try directory.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        try reopened.delete(entry.id)
        #expect(try archive.entries().isEmpty)
        #expect(throws: (any Error).self) { try archive.load(entry.id) }
    }

    @Test func rejectsInvalidClipsAndAllowsRemovingDamagedFiles() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = VoiceArchive(home: root)
        let sample = VoiceSample(samples: [0.1], text: "heard")
        #expect(throws: VoiceArchive.Failure.invalid) { try archive.save(sample, reference: " ") }
        for samples: [Float] in [[], [.nan], Array(repeating: 0, count: 320_001)] {
            #expect(throws: VoiceArchive.Failure.invalid) {
                try archive.save(VoiceSample(samples: samples, text: ""), reference: "yes")
            }
        }
        let entry = try archive.save(sample, reference: "yes")
        try Data([0]).write(to: root.appending(path: "VoiceSamples/\(entry.id.uuidString).plist"))
        #expect(throws: (any Error).self) { try archive.load(entry.id) }
        #expect(try archive.entries().map(\.id) == [entry.id])
        try archive.delete(entry.id)
        #expect(try archive.entries().isEmpty)
    }
}
