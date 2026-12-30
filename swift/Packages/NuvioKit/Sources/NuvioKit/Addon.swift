import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public enum AddonError: LocalizedError, Equatable {
    case badAddress
    case unreachable
    case status(Int)
    case notAnAddon
    case needsSetup

    public var errorDescription: String? {
        switch self {
        case .badAddress: "That doesn't look like an addon link."
        case .unreachable: "The addon didn't answer."
        case let .status(code): "The addon answered with an error (\(code))."
        case .notAnAddon: "There's no addon at that link."
        case .needsSetup: "Set this addon up on its own page first, then paste the link it gives you."
        }
    }
}

/// A Stremio addon's manifest: what it offers, and for which titles.
public struct AddonManifest: Hashable, Codable, Sendable {
    public struct Resource: Hashable, Codable, Sendable {
        public var name: String
        public var types: [String]
        public var idPrefixes: [String]
    }

    public struct Catalog: Hashable, Codable, Sendable {
        public var type: String
        public var id: String
        public var name: String
        public var supportsSearch: Bool
        public var supportsSkip: Bool
        /// Needs an extra other than search, such as a genre, so it can't
        /// make a plain row.
        public var required: [String]
        /// The first option of each required extra that lists its options.
        public var defaults: [String: String]
        public var showInHome: Bool?
    }

    public var id: String
    public var name: String
    public var version: String
    public var description: String
    public var logo: URL?
    public var types: [String]
    public var resources: [Resource]
    public var catalogs: [Catalog]
    public var configurable: Bool
    public var configurationRequired: Bool

    public init?(_ j: JSONValue) {
        guard let id = j["id"]?.text, let name = j["name"]?.text, let rows = j["resources"]?.array else { return nil }
        self.id = id
        self.name = name
        version = j["version"]?.text ?? ""
        description = j["description"]?.text ?? ""
        logo = j["logo"]?.text.flatMap(URL.init(string:))
        let types = j["types"]?.texts ?? []
        let prefixes = j["idPrefixes"]?.texts ?? []
        self.types = types
        resources = rows.compactMap { row in
            if let name = row.text { return Resource(name: name, types: types, idPrefixes: prefixes) }
            guard let name = row["name"]?.text else { return nil }
            return Resource(name: name, types: row["types"].map(\.texts) ?? types, idPrefixes: row["idPrefixes"].map(\.texts) ?? prefixes)
        }
        catalogs = (j["catalogs"]?.array ?? []).compactMap { row in
            guard let type = row["type"]?.text, let id = row["id"]?.text else { return nil }
            let extras = row["extra"]?.array ?? []
            let names = Set(extras.compactMap { $0["name"]?.text } + (row["extraSupported"]?.texts ?? []))
            let required = Set(extras.filter { $0["isRequired"]?.bool == true }.compactMap { $0["name"]?.text }
                + (row["extraRequired"]?.texts ?? []))
            var defaults: [String: String] = [:]
            for extra in extras {
                guard let name = extra["name"]?.text, required.contains(name) else { continue }
                defaults[name] = extra["default"]?.text ?? extra["options"]?.texts.first
            }
            return Catalog(type: type, id: id, name: row["name"]?.text ?? name, supportsSearch: names.contains("search"),
                           supportsSkip: names.contains("skip"), required: required.sorted(), defaults: defaults,
                           showInHome: row["showInHome"]?.bool)
        }
        configurable = j["behaviorHints"]?["configurable"]?.bool ?? false
        configurationRequired = j["behaviorHints"]?["configurationRequired"]?.bool ?? false
    }

    public func supports(_ resource: String, type: String, id: String) -> Bool {
        resources.contains { row in
            row.name == resource && row.types.contains(type)
                && (row.idPrefixes.isEmpty || row.idPrefixes.contains { id.hasPrefix($0) })
        }
    }

    public var offersStreams: Bool { resources.contains { $0.name == "stream" } }
    public var offersSubtitles: Bool { resources.contains { $0.name == "subtitles" } }

    /// The catalogs that can fill a row on Home without asking for anything.
    public var homeCatalogs: [Catalog] {
        catalogs.filter { catalog in
            catalog.showInHome != false && catalog.required.allSatisfy { catalog.defaults[$0] != nil }
        }
    }
    public var searchCatalogs: [Catalog] {
        catalogs.filter { $0.supportsSearch && $0.required.allSatisfy { $0 == "search" } }
    }
}

/// An addon's address and the web addresses made from it.
public struct AddonAddress: Hashable, Codable, Sendable {
    /// `https://host/config/manifest.json?query`
    public let manifest: String

    /// Reads what people paste: `stremio://` links, a bare host, or a link
    /// with or without `/manifest.json`.
    public init?(_ input: String) {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if let range = text.range(of: "stremio://", options: [.caseInsensitive, .anchored]) { text.replaceSubrange(range, with: "https://") }
        guard !text.isEmpty, !text.contains(where: \.isWhitespace) else { return nil }
        if !text.contains("://") { text = "https://" + text }
        if let hash = text.firstIndex(of: "#") { text = String(text[..<hash]) }
        let parts = text.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        var path = String(parts[0])
        while path.hasSuffix("/") { path.removeLast() }
        if path.hasSuffix("/configure") { path.removeLast("/configure".count) }
        if !path.hasSuffix("/manifest.json") { path += "/manifest.json" }
        let query = parts.count > 1 && !parts[1].isEmpty ? "?" + parts[1] : ""
        guard let url = URL(string: path + query), let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = url.host, !host.isEmpty else { return nil }
        manifest = path + query
    }

    private var query: String {
        manifest.firstIndex(of: "?").map { String(manifest[$0...]) } ?? ""
    }
    public var base: String {
        String(manifest.split(separator: "?", maxSplits: 1)[0].dropLast("/manifest.json".count))
    }
    public var configure: URL? { URL(string: base + "/configure") }

    public func resource(_ name: String, type: String, id: String, extra: [(String, String)] = []) -> URL? {
        var path = "\(base)/\(name)/\(Self.encode(type))/\(Self.encode(id))"
        if !extra.isEmpty { path += "/" + extra.map { "\($0.0)=\(Self.encode($0.1))" }.joined(separator: "&") }
        return URL(string: path + ".json" + query)
    }

    private static let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.~")
    static func encode(_ text: String) -> String { text.addingPercentEncoding(withAllowedCharacters: unreserved) ?? text }
}

/// Reads addons over the web.
public struct AddonClient: Sendable {
    public static let userAgent = "BunoFlix/1.0"
    private let session: URLSession

    public init(session: URLSession? = nil) {
        if let session { self.session = session } else {
            let config = URLSessionConfiguration.ephemeral
            config.httpMaximumConnectionsPerHost = 6
            self.session = URLSession(configuration: config)
        }
    }

    public func json(_ url: URL, timeout: TimeInterval) async throws -> JSONValue {
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        let data: Data, response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            try Task.checkCancellation()
            throw AddonError.unreachable
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else { throw AddonError.status(status) }
        guard let value = JSONValue(data: data) else { throw AddonError.notAnAddon }
        return value
    }

    public func manifest(_ address: AddonAddress) async throws -> AddonManifest {
        guard let url = URL(string: address.manifest) else { throw AddonError.badAddress }
        guard let manifest = AddonManifest(try await json(url, timeout: 15)) else { throw AddonError.notAnAddon }
        return manifest
    }

    /// The `metas` of a catalog, as the addon sent them.
    public func catalog(_ address: AddonAddress, _ catalog: AddonManifest.Catalog, search: String? = nil) async throws -> JSONValue {
        var extra = search == nil ? catalog.required.compactMap { name in catalog.defaults[name].map { (name, $0) } } : []
        if let search { extra.append(("search", search)) }
        guard let url = address.resource("catalog", type: catalog.type, id: catalog.id, extra: extra) else { throw AddonError.badAddress }
        return try await json(url, timeout: 15)
    }

    public func meta(_ address: AddonAddress, type: String, id: String) async throws -> JSONValue {
        guard let url = address.resource("meta", type: type, id: id) else { throw AddonError.badAddress }
        return try await json(url, timeout: 15)
    }

    public func streams(_ address: AddonAddress, addon: String, type: String, videoID: String) async throws -> [AddonStream] {
        guard let url = address.resource("stream", type: type, id: videoID) else { throw AddonError.badAddress }
        let rows = try await json(url, timeout: 45)["streams"]?.array ?? []
        return rows.enumerated().compactMap { AddonStream($1, addon: addon, position: $0) }
    }

    public func subtitles(_ address: AddonAddress, type: String, videoID: String) async throws -> [AddonSubtitle] {
        guard let url = address.resource("subtitles", type: type, id: videoID) else { throw AddonError.badAddress }
        return (try await json(url, timeout: 15)["subtitles"]?.array ?? []).compactMap(AddonSubtitle.init)
    }
}
