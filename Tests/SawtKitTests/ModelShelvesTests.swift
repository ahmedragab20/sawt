import Foundation
import Testing
@testable import SawtKit

@Suite struct ModelShelvesTests {
    private func catalog(installed: Set<String>) throws -> [CatalogModel] {
        let entries = ["a", "b", "c", "d"].map { id in
            """
            {"id": "\(id)", "name": "\(id)", "summary": "s", "languages": [], "language_mode": "none",
             "accuracy": [], "installed": \(installed.contains(id)), "partial_bytes": 0,
             "artifact": {"size_bytes": 10, "license": "MIT"}}
            """
        }
        let json = #"{"default_model": "b", "models": [\#(entries.joined(separator: ","))]}"#
        return try CatalogListing(json: Data(json.utf8)).models
    }

    private func ids(_ models: [CatalogModel]) -> [String] {
        models.map(\.id)
    }

    @Test func theModelInUseGoesUpFrontAndTheRestKeepTheirOrder() throws {
        let shelves = try ModelShelves(models: catalog(installed: ["a", "c", "d"]), selected: "c", defaultModel: "b")
        #expect(shelves.featured?.id == "c")
        #expect(ids(shelves.onThisMac) == ["a", "d"])
        #expect(ids(shelves.available) == ["b"])
    }

    /// Nothing in use yet: the window offers the one to start with.
    @Test func withNoneInUseTheDefaultGoesUpFront() throws {
        let shelves = try ModelShelves(models: catalog(installed: []), selected: nil, defaultModel: "b")
        #expect(shelves.featured?.id == "b")
        #expect(shelves.onThisMac.isEmpty)
        #expect(ids(shelves.available) == ["a", "c", "d"])
    }

    /// Its file went away, so it can't be what's in use.
    @Test func aModelThatIsNoLongerInstalledGivesWayToTheDefault() throws {
        let shelves = try ModelShelves(models: catalog(installed: ["a"]), selected: "c", defaultModel: "b")
        #expect(shelves.featured?.id == "b")
        #expect(ids(shelves.onThisMac) == ["a"])
        #expect(ids(shelves.available) == ["c", "d"])
    }

    @Test func aDefaultMissingFromTheCatalogFallsBackToTheFirstModel() throws {
        let shelves = try ModelShelves(models: catalog(installed: []), selected: nil, defaultModel: "gone")
        #expect(shelves.featured?.id == "a")
    }

    @Test func anEmptyCatalogShowsNothing() {
        let shelves = ModelShelves(models: [], selected: "a", defaultModel: "a")
        #expect(shelves.featured == nil)
        #expect(shelves.onThisMac.isEmpty && shelves.available.isEmpty)
    }
}
