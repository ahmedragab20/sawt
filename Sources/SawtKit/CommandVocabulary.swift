import Foundation

/// Read the names on direct Homebrew command links once, on the speech
/// worker's first terminal request. Never run a tool or read shell history.
public struct CommandVocabulary: Sendable {
    public static let installed = CommandVocabulary(in: [
        URL(fileURLWithPath: "/opt/homebrew/bin", isDirectory: true),
        URL(fileURLWithPath: "/usr/local/bin", isDirectory: true),
    ])

    let packages: [String: String]
    let abbreviations: [String]

    public init(in directories: [URL]) {
        func simpleName(_ name: some StringProtocol) -> Bool {
            name.allSatisfy { $0.isASCII && $0.isLowercase }
        }
        let files = FileManager.default
        var names: [String: String] = [:]
        var abbreviated: Set<String> = []
        for bin in directories {
            guard let commands = try? files.contentsOfDirectory(atPath: bin.path) else { continue }
            for command in commands where (2...32).contains(command.count) && simpleName(command) {
                let path = bin.appendingPathComponent(command, isDirectory: false).path
                guard names[command] == nil, let link = try? files.destinationOfSymbolicLink(atPath: path) else { continue }
                let parts = link.split(separator: "/", omittingEmptySubsequences: false)
                guard parts.count == 6, parts[0] == "..", parts[1] == "Cellar", parts[3].first?.isNumber == true,
                      parts[4] == "bin", parts[5] == command else { continue }
                let package = parts[2]
                guard (3...48).contains(package.count), package != command, simpleName(package) else { continue }
                names[command] = package.capitalized
                // A tool suite can install many helpers. Only suggest its
                // name unprompted if the command abbreviates it in order.
                var remaining = package
                if command.allSatisfy({ letter in
                    guard let index = remaining.firstIndex(of: letter) else { return false }
                    remaining = remaining[remaining.index(after: index)...]
                    return true
                }) {
                    abbreviated.insert(package.capitalized)
                }
            }
        }
        packages = names
        abbreviations = Array(abbreviated.sorted().prefix(12))
    }
}
