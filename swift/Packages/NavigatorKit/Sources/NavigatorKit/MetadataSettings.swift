import Foundation
import Observation
import Security

public enum MetadataProvider: String, CaseIterable, Codable, Sendable {
    /// The signed-in library's own details and artwork. Titles outside the
    /// library, and every title while signed out, use Cinemeta.
    case jellyfin
    case tmdb
    case cinemeta
}

public struct MetadataPreferences: Codable, Equatable, Sendable {
    public var provider: MetadataProvider
    public var tmdbToken: String?
    public var mdbListKey: String?

    public init(provider: MetadataProvider = .jellyfin, tmdbToken: String? = nil, mdbListKey: String? = nil) {
        self.tmdbToken = tmdbToken?.nonBlank
        self.mdbListKey = mdbListKey?.nonBlank
        self.provider = provider == .tmdb && self.tmdbToken == nil ? .cinemeta : provider
    }

    /// Each title page and card reads one source. Library titles use the
    /// server's details and artwork, never a mix of server and provider.
    public var usesLibraryMetadata: Bool { provider == .jellyfin }
}

@MainActor
@Observable
public final class MetadataSettings {
    public enum Status: Equatable, Sendable { case loading, ready, unavailable }

    public private(set) var status: Status = .loading
    public private(set) var preferences = MetadataPreferences()
    public private(set) var titleRevision = 0
    public private(set) var tmdbRevision = 0
    public private(set) var ratingsRevision = 0
    public private(set) var isSaving = false
    /// Called after a save changes which titles the provider returns, so
    /// screens that cache titles can load them again.
    @ObservationIgnored public var onTitleRevisionChange: (@MainActor () -> Void)?

    private let service: String
    private let session: URLSession

    public init(service: String = "app.navigator.apple.metadata", session: URLSession? = nil) {
        self.service = service
        self.session = session ?? CatalogHTTP.providerSession
    }

    public var client: MetadataClient {
        MetadataClient(preferences: preferences, session: session, cache: .shared, titleRevision: titleRevision,
                       tmdbRevision: tmdbRevision)
    }

    public func restore() {
        guard !isSaving else { return }
        var query = keychainQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var raw: CFTypeRef?
        let result = SecItemCopyMatching(query as CFDictionary, &raw)
        if result == errSecItemNotFound {
            apply(.init(version: Record.currentVersion, preferences: .init(), titleRevision: 0, tmdbRevision: 0, ratingsRevision: 0))
        } else if result == errSecSuccess, let data = raw as? Data,
                  let saved = try? JSONDecoder().decode(Record.self, from: data) {
            apply(saved)
        } else {
            status = .unavailable
        }
    }

    public func save(_ updated: MetadataPreferences) async throws {
        guard status == .ready, !isSaving else { throw SettingsError.busy }
        isSaving = true
        defer { isSaving = false }

        let next = MetadataPreferences(provider: updated.provider, tmdbToken: updated.tmdbToken, mdbListKey: updated.mdbListKey)
        let validation = MetadataClient(preferences: next, session: session)
        async let tmdb: Void = next.tmdbToken != preferences.tmdbToken
            ? CredentialError.naming(.tmdb) { try await validation.validateTMDBToken() } : ()
        async let ratings: Void = next.mdbListKey != preferences.mdbListKey
            ? CredentialError.naming(.mdbList) { try await validation.validateMDBListKey() } : ()
        _ = try await (tmdb, ratings)
        try Task.checkCancellation()

        let saved = Record(
            version: Record.currentVersion,
            preferences: next,
            titleRevision: titleRevision + (next.provider != preferences.provider ||
                (next.provider == .tmdb && next.tmdbToken != preferences.tmdbToken) ? 1 : 0),
            tmdbRevision: tmdbRevision + (next.tmdbToken != preferences.tmdbToken ? 1 : 0),
            ratingsRevision: ratingsRevision + (next.mdbListKey != preferences.mdbListKey ? 1 : 0)
        )
        let titlesChanged = saved.titleRevision != titleRevision
        try write(saved)
        apply(saved)
        if titlesChanged { onTitleRevisionChange?() }
    }

    /// A failed credential check in mobile's words (`mobile/lib/metadata-api.ts`),
    /// naming the provider.
    public struct CredentialError: LocalizedError, Equatable {
        public enum Provider: String, Sendable {
            case tmdb = "TMDB"
            case mdbList = "MDBList"
        }

        public let errorDescription: String?

        init(_ provider: Provider, _ error: any Error) {
            let name = provider.rawValue
            errorDescription = switch error {
            case CatalogError.invalidCredential:
                provider == .tmdb ? "Enter your TMDB read access token." : "Enter your MDBList API key."
            case CatalogError.rejectedCredential:
                provider == .tmdb ? "TMDB did not accept this read access token." : "MDBList did not accept this API key."
            case let error as URLError where error.code == .timedOut:
                "\(name) request timed out. Try again."
            case is URLError:
                "Could not reach \(name). Check your connection and try again."
            default:
                "\(name) could not complete this request. Try again."
            }
        }

        static func naming(_ provider: Provider, _ check: () async throws -> Void) async throws {
            do {
                try await check()
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw CredentialError(provider, error)
            }
        }
    }

    public enum SettingsError: LocalizedError {
        case busy
        case secureStorage

        public var errorDescription: String? {
            switch self {
            case .busy: "Metadata settings are busy. Try again."
            case .secureStorage: "Could not save metadata settings securely."
            }
        }
    }

    private struct Record: Codable {
        /// 2 added the Jellyfin source. Older records chose Cinemeta only
        /// because it was the default, so they move to Jellyfin.
        static let currentVersion = 2
        var version: Int?
        let preferences: MetadataPreferences
        let titleRevision: Int
        let tmdbRevision: Int
        let ratingsRevision: Int
    }

    private var keychainQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: "providers",
        ]
    }

    private func apply(_ record: Record) {
        let migrates = (record.version ?? 1) < 2 && record.preferences.provider == .cinemeta
        preferences = MetadataPreferences(provider: migrates ? .jellyfin : record.preferences.provider,
                                          tmdbToken: record.preferences.tmdbToken, mdbListKey: record.preferences.mdbListKey)
        // A moved source must not reuse caches saved for the old one.
        titleRevision = max(0, record.titleRevision) + (migrates ? 1 : 0)
        tmdbRevision = max(0, record.tmdbRevision)
        ratingsRevision = max(0, record.ratingsRevision)
        status = .ready
    }

    private func write(_ record: Record) throws {
        let data = try JSONEncoder().encode(record)
        let values: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        ]
        let status = SecItemUpdate(keychainQuery as CFDictionary, values as CFDictionary)
        if status == errSecItemNotFound {
            let attributes = keychainQuery.merging(values) { _, new in new }
            guard SecItemAdd(attributes as CFDictionary, nil) == errSecSuccess else { throw SettingsError.secureStorage }
        } else if status != errSecSuccess {
            throw SettingsError.secureStorage
        }
    }
}
