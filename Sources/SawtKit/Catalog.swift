import Foundation

/// The catalog as the Rust core reports it.
public struct CatalogListing: Decodable, Equatable, Sendable {
    public let defaultModel: String
    public let models: [CatalogModel]

    enum CodingKeys: String, CodingKey {
        case defaultModel = "default_model"
        case models
    }

    public init(json: Data) throws {
        self = try JSONDecoder().decode(Self.self, from: json)
    }
}

public struct CatalogModel: Decodable, Equatable, Identifiable, Sendable {
    public enum LanguageMode: String, Decodable, Sendable {
        case none
        case optional
        case required
    }

    public struct Accuracy: Decodable, Equatable, Sendable {
        public let metric: String
        public let percent: Double
        public let language: String
        public let dataset: String?
    }

    public struct Artifact: Decodable, Equatable, Sendable {
        public let sizeBytes: Int64
        public let license: String

        enum CodingKeys: String, CodingKey {
            case sizeBytes = "size_bytes"
            case license
        }
    }

    public let id: String
    public let name: String
    public let summary: String
    public let languages: [String]
    public let languageMode: LanguageMode
    public let accuracy: [Accuracy]
    public let artifact: Artifact
    public let installed: Bool
    /// Bytes an unfinished download left on disk.
    public let partialBytes: Int64

    enum CodingKeys: String, CodingKey {
        case id, name, summary, languages, accuracy, artifact, installed
        case languageMode = "language_mode"
        case partialBytes = "partial_bytes"
    }

    /// How much of the download is done, from 0 to 1.
    public var keptFraction: Double {
        Double(partialBytes) / Double(artifact.sizeBytes)
    }

    /// What Resume would pick up from, or nil when there's nothing to resume.
    public var keptLabel: String? {
        guard partialBytes > 0 else { return nil }
        return "\(max(Int((keptFraction * 100).rounded()), 1))% kept"
    }

    /// Only figures with a known dataset count, because an unsourced number
    /// can't be compared with anything.
    private var sourcedFigure: Accuracy? {
        accuracy.first { $0.dataset != nil }
    }

    /// The whole figure and where it comes from.
    public var accuracyLabel: String? {
        guard let figure = sourcedFigure, let dataset = figure.dataset else { return nil }
        return String(format: "%.2f%% %@, %@ (%@)", figure.percent, figure.metric, dataset, figure.language)
    }

    /// The same figure in plain words, for the model list.
    public var errorRateLabel: String? {
        guard let figure = sourcedFigure else { return nil }
        guard figure.metric == "WER" else { return accuracyLabel }
        let english = Locale(identifier: "en")
        let percent = figure.percent.formatted(.number.locale(english))
        let language = english.localizedString(forLanguageCode: figure.language) ?? figure.language
        return "\(percent)% word errors in \(language)"
    }

    /// Languages to offer in a picker, as ISO codes. Empty when the model takes
    /// no hint. A model that knows every language offers the common ones.
    public var languageChoices: [String] {
        guard languageMode != .none else { return [] }
        return languages == ["*"] ? Self.commonLanguages : languages
    }

    /// The language to use, given a saved choice that may no longer apply.
    /// `nil` means let the model detect it, or that it takes no hint.
    public func effectiveLanguage(saved: String?) -> String? {
        let choices = languageChoices
        if let saved, choices.contains(saved) {
            return saved
        }
        return languageMode == .required ? choices.first : nil
    }

    private static let commonLanguages = [
        "en", "ar", "fr", "de", "es", "it", "pt", "nl", "tr", "ru", "uk", "pl", "hi", "ur", "fa", "he", "zh", "ja", "ko",
    ]
}
