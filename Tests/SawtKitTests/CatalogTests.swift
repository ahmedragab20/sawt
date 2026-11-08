import Foundation
import Testing
@testable import SawtKit

@Suite struct CatalogTests {
    private func model(
        mode: String,
        languages: String,
        accuracy: String = "[]",
        partialBytes: Int64 = 0
    ) throws -> CatalogModel {
        let json = """
        {"default_model": "a", "models": [{
          "id": "a", "name": "A", "summary": "s", "languages": \(languages), "language_mode": "\(mode)",
          "accuracy": \(accuracy), "installed": true, "partial_bytes": \(partialBytes), "ignored_field": 1,
          "artifact": {"size_bytes": 740363168, "license": "MIT", "sha256": "x"}
        }]}
        """
        let listing = try CatalogListing(json: Data(json.utf8))
        #expect(listing.defaultModel == "a")
        return try #require(listing.models.first)
    }

    @Test func decodesWhatTheCoreSends() throws {
        let entry = try model(mode: "required", languages: #"["ar", "en"]"#)
        #expect(entry.languageMode == .required)
        #expect(entry.artifact.sizeBytes == 740_363_168)
        #expect(entry.installed)
    }

    /// A tiny partial still counts as kept, and a finished download waiting to be
    /// verified is all kept.
    @Test(arguments: [
        (Int64(0), nil, 0),
        (1, "1% kept", 0),
        (303_548_899, "41% kept", 0.41),
        (740_363_168, "100% kept", 1),
    ] as [(Int64, String?, Double)])
    func keptBytesBecomeAShareOfTheDownload(bytes: Int64, label: String?, fraction: Double) throws {
        let entry = try model(mode: "none", languages: "[]", partialBytes: bytes)
        #expect(entry.partialBytes == bytes)
        #expect(entry.keptLabel == label)
        #expect(abs(entry.keptFraction - fraction) < 0.001)
    }

    @Test func accuracyLabelSkipsFiguresWithoutADataset() throws {
        let accuracy = """
        [{"metric": "WER", "percent": 2.01, "language": "en", "dataset": null},
         {"metric": "WER", "percent": 11.06, "language": "ar", "dataset": "FLEURS test"}]
        """
        let entry = try model(mode: "optional", languages: #"["*"]"#, accuracy: accuracy)
        #expect(entry.accuracyLabel == "11.06% WER, FLEURS test (ar)")
    }

    @Test func noSourcedFigureMeansNoLabel() throws {
        let accuracy = #"[{"metric": "WER", "percent": 2.01, "language": "en", "dataset": null}]"#
        #expect(try model(mode: "optional", languages: #"["en"]"#, accuracy: accuracy).accuracyLabel == nil)
    }

    @Test(arguments: [
        (#"{"metric": "WER", "percent": 1.8, "language": "en", "dataset": "LibriSpeech"}"#, "1.8% word errors in English"),
        (#"{"metric": "WER", "percent": 11.06, "language": "ar", "dataset": "FLEURS"}"#, "11.06% word errors in Arabic"),
        (#"{"metric": "CER", "percent": 3.0, "language": "en", "dataset": "FLEURS"}"#, "3.00% CER, FLEURS (en)"),
    ])
    func theErrorRateIsInPlainWords(figure: String, label: String) throws {
        let unsourced = #"{"metric": "WER", "percent": 2.01, "language": "fr", "dataset": null}"#
        let entry = try model(mode: "optional", languages: #"["*"]"#, accuracy: "[\(unsourced), \(figure)]")
        #expect(entry.errorRateLabel == label)
    }

    @Test func noSourcedFigureMeansNoErrorRate() throws {
        let accuracy = #"[{"metric": "WER", "percent": 2.01, "language": "en", "dataset": null}]"#
        #expect(try model(mode: "optional", languages: #"["en"]"#, accuracy: accuracy).errorRateLabel == nil)
    }

    @Test func hintlessModelsOfferNoLanguages() throws {
        let entry = try model(mode: "none", languages: #"["en", "fr"]"#)
        #expect(entry.languageChoices.isEmpty)
        #expect(entry.effectiveLanguage(saved: "fr") == nil)
    }

    @Test func allLanguageModelsOfferCommonOnes() throws {
        let choices = try model(mode: "optional", languages: #"["*"]"#).languageChoices
        #expect(choices.contains("ar"))
        #expect(choices.contains("en"))
    }

    @Test func requiredModelsFallBackToTheirFirstLanguage() throws {
        let entry = try model(mode: "required", languages: #"["ar", "en"]"#)
        #expect(entry.effectiveLanguage(saved: nil) == "ar")
        #expect(entry.effectiveLanguage(saved: "en") == "en")
        #expect(entry.effectiveLanguage(saved: "fr") == "ar")
    }

    @Test func optionalModelsDetectWhenTheSavedLanguageDoesNotApply() throws {
        let entry = try model(mode: "optional", languages: #"["en", "ar"]"#)
        #expect(entry.effectiveLanguage(saved: "ar") == "ar")
        #expect(entry.effectiveLanguage(saved: "fr") == nil)
        #expect(entry.effectiveLanguage(saved: nil) == nil)
    }
}
