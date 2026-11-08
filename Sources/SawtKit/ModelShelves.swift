/// How the Models window lays out the catalog: one model up front, then what's on
/// this Mac, then what isn't. Each keeps the catalog's order.
public struct ModelShelves: Equatable, Sendable {
    public let featured: CatalogModel?
    public let onThisMac: [CatalogModel]
    public let available: [CatalogModel]

    /// Up front goes the model in use, or the one to start with when there's none.
    public init(models: [CatalogModel], selected: String?, defaultModel: String?) {
        let front = models.first { $0.id == selected && $0.installed }
            ?? models.first { $0.id == defaultModel }
            ?? models.first
        featured = front
        let rest = models.filter { $0.id != front?.id }
        onThisMac = rest.filter(\.installed)
        available = rest.filter { !$0.installed }
    }
}
