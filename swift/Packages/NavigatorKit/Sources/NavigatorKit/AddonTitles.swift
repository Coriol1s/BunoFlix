import Foundation

/// Reads what Stremio addons send about titles into the app's own shapes.
public enum AddonTitles {
    /// The movies and shows in a catalog's answer, in order. Other types,
    /// such as channels, are left out.
    public static func catalog(_ data: Data) -> [CatalogTitle] {
        guard let rows = (try? ProviderJSON.decode(data))?["metas"]?.array else { return [] }
        return unique(rows.compactMap(title), by: { "\($0.kind.rawValue):\($0.id)" })
    }

    /// A title's details: the object under `meta`.
    public static func meta(_ data: Data) -> CatalogTitle? { (try? ProviderJSON.decode(data)).flatMap(title) }

    private static func title(_ row: ProviderJSON) -> CatalogTitle? {
        CinemetaClient.parseTitle(row, kind: .movie, open: true) ?? CinemetaClient.parseTitle(row, kind: .series, open: true)
    }

    public static func isIMDb(_ id: String) -> Bool { id.isIMDbID }
}
