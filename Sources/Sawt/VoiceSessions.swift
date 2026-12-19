import Foundation
import SawtKit

@MainActor
final class VoiceSessions: ObservableObject {
    private let defaults: UserDefaults
    @Published private(set) var usage: SessionUsage
    @Published var enabled: Bool {
        didSet {
            defaults.set(enabled, forKey: "learnFromSessions")
            if !enabled {
                usage = SessionUsage()
                defaults.removeObject(forKey: "dictationHours")
            }
        }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        enabled = defaults.object(forKey: "learnFromSessions") as? Bool ?? true
        usage = SessionUsage(hours: defaults.array(forKey: "dictationHours") as? [Int] ?? [])
    }

    func pasted(_ sample: VoiceSample) {
        guard enabled else { return }
        usage.add(sample, hour: Calendar.current.component(.hour, from: Date()))
        defaults.set(usage.hours, forKey: "dictationHours")
        let id = sample.id
        DispatchQueue.main.asyncAfter(deadline: .now() + 300) { [weak self] in
            self?.forget(id)
        }
    }

    func forget(_ id: UUID) {
        usage.forget(id)
    }
}
