import Foundation

/// What the connect form sends.
public enum SeerrConnectInput: Sendable, Equatable {
    case account(server: String, username: String, password: String)
    case key(server: String, apiKey: String)
}

/// Seerr's API, called straight from the device with no proxy, from
/// `lib/server/seerr/api.ts` and `app/actions/seerr.ts`. The messages are the
/// web app's.
///
/// The session cookie is kept and sent by hand. The session turns cookie
/// handling off so a `connect.sid` never reaches another host.
public struct SeerrClient: Sendable {
    private static let cookieName = "connect.sid"
    private static let rejectedSession = "Seerr no longer accepts this sign-in. Connect it again in Settings."
    private static let unreachableServer = "Couldn’t reach this server. Check the address and that Seerr is running."

    public static let defaultSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 10
        return URLSession(configuration: configuration)
    }()

    private let session: URLSession

    public init(session: URLSession = SeerrClient.defaultSession) {
        self.session = session
    }

    // MARK: Connecting

    /// Checks the typed address and the credentials, and returns the session to save.
    public func connect(_ input: SeerrConnectInput) async throws -> SeerrSession {
        let address: String
        switch input {
        case let .account(server, _, _), let .key(server, _): address = server
        }
        guard !address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw SeerrError("Enter your Seerr server address")
        }
        // the credentials are checked before the server is asked, so a typo costs no request
        let credential: Credential
        switch input {
        case let .key(_, apiKey):
            let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
            // a key goes into a header, so only printable ASCII is valid
            guard !key.isEmpty, key.count <= 512, key.unicodeScalars.allSatisfy({ (0x21...0x7e).contains($0.value) }) else {
                throw SeerrError("Enter a valid Seerr API key")
            }
            credential = .key(key)
        case let .account(_, username, password):
            let name = username.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, name.count <= 256, password.count <= 4096 else { throw SeerrError("Enter your username or email") }
            credential = .account(name, password)
        }
        let server = try await confirmed(address)
        let user: ProviderJSON
        let secret: String
        let method: SeerrSession.Method
        do {
            switch credential {
            case let .key(key):
                guard let found = try await keyUser(server: server, key: key) else {
                    throw Rejected(message: "Seerr didn’t accept this API key. Copy it again from Seerr’s General settings.")
                }
                (user, secret, method) = (found, key, .key)
            case let .account(name, password):
                guard let found = try await signIn(server: server, username: name, password: password) else {
                    throw Rejected(message: "Couldn’t sign in. Check your username and password, and that Seerr lets this account sign in.")
                }
                (user, secret, method) = (found.user, found.cookie, .account)
            }
        } catch let rejected as Rejected {
            throw SeerrError(rejected.message)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw SeerrError(Self.unreachableServer)
        }
        guard let userId = user["id"]?.positiveInteger else { throw SeerrError("Seerr sent an unexpected sign-in response.") }
        return SeerrSession(server: server, method: method, secret: secret, userId: userId,
                            userName: Self.userName(user), permissions: user["permissions"]?.integer ?? 0)
    }

    private enum Credential {
        case key(String)
        case account(String, String)
    }

    /// The server answered and said no, which is not a connection failure.
    private struct Rejected: Error { let message: String }

    /// Confirms the address is a Seerr server before any credential goes to
    /// it. It may redirect, for example from http to https; the returned
    /// address is where it ends.
    public func confirmServer(_ address: String) async throws -> String {
        let server = try normalizeSeerrServer(address)
        // redirects are followed only here, before any credential is sent
        let (body, response) = try await send(server: server, path: "/status", followRedirects: true)
        guard body?["version"]?.text != nil else { throw SeerrError("This address is not a Seerr server.") }
        var final = server
        if let url = response.url, let host = url.host(), let original = URL(string: server)?.host() {
            // a password goes only to the host the user typed, never to another host it redirects to
            guard host.caseInsensitiveCompare(original) == .orderedSame else {
                throw SeerrError("This address redirects to a different server.")
            }
            final = url.absoluteString.replacing(/\/api\/v1\/status\/?$/.ignoresCase(), with: "")
            while final.hasSuffix("/") { final.removeLast() }
        }
        return final
    }

    /// Signs in with a username or email and password. Seerr accepts
    /// Jellyfin, Emby and Plex-linked accounts through `/auth/jellyfin` and
    /// its own local accounts through `/auth/local`. Returns nil when
    /// neither accepts the credentials.
    func signIn(server: String, username: String, password: String) async throws -> (user: ProviderJSON, cookie: String)? {
        var attempts: [(path: String, body: [String: String])] = [("/auth/jellyfin", ["username": username, "password": password])]
        // local accounts sign in with an email address
        if username.contains("@") { attempts.append(("/auth/local", ["email": username, "password": password])) }
        for attempt in attempts {
            do {
                let (body, response) = try await send(server: server, path: attempt.path, method: "POST", body: attempt.body)
                guard let cookie = Self.sessionCookie(in: response), let body else {
                    throw SeerrError("Seerr signed in but sent no session.")
                }
                return (body, cookie)
            } catch let error as SeerrError where [400, 401, 403, 500].contains(error.status) {
                // 401 and 403 are wrong credentials, 500 is how older Jellyseerr reports an unknown Jellyfin user
                continue
            }
        }
        return nil
    }

    /// Checks an API key. Seerr acts as the key's owner, usually the admin.
    func keyUser(server: String, key: String) async throws -> ProviderJSON? {
        let probe = SeerrSession(server: server, method: .key, secret: key, userId: 0, userName: "", permissions: 0)
        do {
            return try await send(server: server, path: "/auth/me", session: probe).body
        } catch let error as SeerrError where error.status == 401 || error.status == 403 {
            return nil
        }
    }

    /// Ends an account session on the server. API keys stay valid.
    public func signOut(_ saved: SeerrSession) async throws {
        guard saved.method == .account else { return }
        _ = try await send(server: saved.server, path: "/auth/logout", method: "POST", session: saved)
    }

    // MARK: Titles

    /// Availability and request state of one title on the connected server.
    public func titleStatus(_ saved: SeerrSession, type: SeerrMediaType, tmdbID: Int) async throws -> SeerrTitleStatus {
        let details: ProviderJSON?
        do {
            details = try await send(server: saved.server, path: "/\(type.rawValue)/\(tmdbID)", session: saved, timeout: 6).body
        } catch let error as SeerrError {
            if error.status == 404 { throw SeerrError("Seerr can’t find this title.", status: 404) }
            throw Self.sessionError(error)
        }
        let media = details?["mediaInfo"]
        // newest request first, so a fresh request decides the state
        let requests = (media?["requests"]?.rows ?? []).map { row in
            SeerrRequestInfo(id: row["id"]?.integer ?? 0, status: row["status"]?.integer, is4K: row["is4k"]?.boolean == true,
                             seasons: row["seasons"]?.array?.compactMap { season in season["seasonNumber"]?.integer })
        }
        .sorted { $0.id > $1.id }
        let state = seerrState(media?["status"]?.integer, requests: requests)
        // specials (season 0) stay out, like Seerr's own season picker
        let seasons = type == .tv ? (details?["seasons"]?.rows ?? []).compactMap { row -> SeerrSeason? in
            guard let number = row["seasonNumber"]?.integer, number > 0 else { return nil }
            let info = media?["seasons"]?.rows.first { $0["seasonNumber"]?.integer == number }
            let seasonState = state == .available ? .available : seerrState(info?["status"]?.integer, requests: requests, season: number)
            return SeerrSeason(seasonNumber: number, name: row["name"]?.text.map { String($0.prefix(120)) } ?? "Season \(number)",
                               episodeCount: row["episodeCount"]?.integer ?? 0,
                               state: seasonState == .partial || seasonState == .blocked ? .requestable : seasonState,
                               airDate: row["airDate"]?.text)
        } : nil
        var status = SeerrTitleStatus(state: state, canRequest: seerrCanRequest(permissions: saved.permissions, type: type),
                                seasons: seasons, url: "\(saved.server)/\(type.rawValue)/\(tmdbID)")
        status.tmdbID = tmdbID
        status.tvdbID = media?["tvdbId"]?.positiveInteger ?? details?["externalIds"]?["tvdbId"]?.positiveInteger
        status.releaseDate = (type == .movie ? details?["releaseDate"] : details?["firstAirDate"])?.text
        let downloads = media?["downloadStatus"]?.rows ?? []
        status.isDownloading = !downloads.isEmpty
        status.downloadingSeasons = Set(downloads.compactMap { $0["episode"]?["seasonNumber"]?.integer })
        return status
    }

    /// Sends a request. Shows need the season numbers to ask for.
    public func request(_ saved: SeerrSession, type: SeerrMediaType, tmdbID: Int, seasons: [Int] = [],
                        is4K: Bool = false, userID: Int? = nil, options: SeerrRequestOptions? = nil) async throws {
        let wanted = Array(Set(seasons.filter { $0 > 0 && $0 < 1000 })).sorted()
        if type == .tv, wanted.isEmpty { throw SeerrError("Choose at least one season") }
        var body: [String: Any] = type == .movie
            ? ["mediaType": "movie", "mediaId": tmdbID]
            : ["mediaType": "tv", "mediaId": tmdbID, "seasons": wanted]
        if is4K { body["is4k"] = true }
        // BunoFlix: an API key acts as the admin; name the real requester.
        if saved.method == .key, let userID, userID > 0 { body["userId"] = userID }
        // the server, quality profile and folder picked in the request sheet.
        if let options {
            if let server = options.serverID { body["serverId"] = server }
            if let profile = options.profileID { body["profileId"] = profile }
            if let root = options.rootFolder { body["rootFolder"] = root }
            if let language = options.languageProfileID { body["languageProfileId"] = language }
        }
        do {
            _ = try await send(server: saved.server, path: "/request", method: "POST", body: body, session: saved)
        } catch let error as SeerrError {
            switch error.status {
            case 409: throw SeerrError("This title is already requested.", status: 409)
            case 401: throw SeerrError(Self.rejectedSession, status: 401, isExpired: true)
            case 403:
                // seerr reports quota limits and missing permissions with 403 and a readable message
                throw SeerrError(error.message.range(of: "quota", options: .caseInsensitive) != nil
                                 ? "You’ve reached your request limit in Seerr." : "Your Seerr account can’t request this title.", status: 403)
            case 500...:
                throw SeerrError("Seerr couldn’t send the request to Radarr or Sonarr. Ask your server admin to check Seerr’s services.", status: error.status)
            default: throw SeerrError("Couldn’t reach Seerr. Try again in a moment.")
            }
        }
    }

    // MARK: HTTP

    /// One call to Seerr's API. Throws a `SeerrError` for a failure status, and
    /// one with status 0 when nothing answered.
    private func send(server: String, path: String, method: String = "GET", body: [String: Any]? = nil,
                      session saved: SeerrSession? = nil, followRedirects: Bool = false,
                      timeout: TimeInterval = 10) async throws -> (body: ProviderJSON?, response: HTTPURLResponse) {
        guard let url = URL(string: "\(server)/api/v1\(path)") else { throw SeerrError("Enter a valid server address, such as 192.168.1.20:5055.") }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = method
        request.httpShouldHandleCookies = false
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let saved {
            if saved.method == .key {
                request.setValue(saved.secret, forHTTPHeaderField: "X-Api-Key")
            } else {
                request.setValue("\(Self.cookieName)=\(saved.secret)", forHTTPHeaderField: "Cookie")
            }
        }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let data: Data
        let response: URLResponse
        do {
            // credentials stay on the server the user entered: an authenticated call never follows a redirect
            let delegate: (any URLSessionTaskDelegate)? = followRedirects && saved == nil ? nil : NoRedirects()
            (data, response) = try await session.data(for: request, delegate: delegate)
        } catch {
            try Task.checkCancellation()
            throw SeerrError(Self.transportMessage)
        }
        guard let http = response as? HTTPURLResponse else { throw SeerrError(Self.transportMessage) }
        let json = try? ProviderJSON.decode(data)
        guard (200..<300).contains(http.statusCode) else {
            throw SeerrError(json?["message"]?.text.map { String($0.prefix(300)) } ?? "Seerr rejected the request.", status: http.statusCode)
        }
        return (json, http)
    }

    private static let transportMessage = "Couldn’t reach Seerr."

    private static func isTransport(_ error: SeerrError) -> Bool { error.message == transportMessage }

    private func confirmed(_ address: String) async throws -> String {
        do {
            return try await confirmServer(address)
        } catch let error as SeerrError {
            // a server that is not Seerr, or redirects away, reads as the address to check
            if error.status == 0, error.message.hasPrefix("This address") { throw SeerrError("\(error.message) Check the address.") }
            if error.status == 0, error.message.hasPrefix("Enter") { throw error }
            throw SeerrError(Self.unreachableServer)
        }
    }

    private static func sessionError(_ error: SeerrError) -> SeerrError {
        // seerr answers 403 when its session cookie has expired, and 401 for a reset API key
        if error.status == 401 || error.status == 403 { return SeerrError(rejectedSession, status: error.status, isExpired: true) }
        return SeerrError(transportMessage, status: error.status)
    }

    /// The `connect.sid` value Seerr set, as sent.
    private static func sessionCookie(in response: HTTPURLResponse) -> String? {
        guard let header = response.value(forHTTPHeaderField: "Set-Cookie") else { return nil }
        // several cookies arrive joined with commas, and expiry dates hold one too
        return header.firstMatch(of: /(?:^|,\s*)connect\.sid=([^;]+)/).map { String($0.output.1) }
    }

    static func userName(_ user: ProviderJSON) -> String {
        for key in ["displayName", "jellyfinUsername", "username", "email"] {
            if let name = user[key]?.text { return String(name.prefix(256)) }
        }
        return "Seerr user"
    }

    /// Refuses redirects, so a credential never follows one to another host.
    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
}


// MARK: BunoFlix: the Requests tab

/// A movie or show as Seerr's discover lists and request rows show it.
public struct SeerrMediaItem: Identifiable, Sendable, Hashable {
    public let tmdbID: Int
    public let type: SeerrMediaType
    public let title: String
    public let year: Int?
    public let poster: URL?
    public let backdrop: URL?
    public let state: SeerrState
    public var overview: String?
    public var imdbID: String?
    public var tvdbID: Int?
    /// "2026-12-22", when announced.
    public var releaseDate: String?
    public var seasonDates: [Int: String] = [:]
    /// Seerr's own, slightly late, view of the download queue.
    public var isDownloading = false
    public var id: String { "\(type.rawValue)-\(tmdbID)" }

    public init(tmdbID: Int, type: SeerrMediaType, title: String, year: Int?, poster: URL?, backdrop: URL?, state: SeerrState) {
        self.tmdbID = tmdbID
        self.type = type
        self.title = title
        self.year = year
        self.poster = poster
        self.backdrop = backdrop
        self.state = state
    }
}

/// One request, as the Requests tab lists it.
public struct SeerrRequestRow: Identifiable, Sendable, Hashable {
    public let id: Int
    public let type: SeerrMediaType
    public let tmdbID: Int
    public let state: SeerrState
    public let requestStatus: Int?
    public let is4K: Bool
    public let seasons: [Int]
    public let requestedBy: String
    public let tvdbID: Int?
    public let isDownloading: Bool
    public let createdAt: Date?
}

public enum SeerrDiscoverFeed: String, Sendable, CaseIterable {
    case trending = "/discover/trending"
    case popularMovies = "/discover/movies"
    case popularShows = "/discover/tv"
    case upcomingMovies = "/discover/movies/upcoming"
    case upcomingShows = "/discover/tv/upcoming"

    public var title: String {
        switch self {
        case .trending: "Trending"
        case .popularMovies: "Popular movies"
        case .popularShows: "Popular shows"
        case .upcomingMovies: "Coming soon to cinemas"
        case .upcomingShows: "New shows coming"
        }
    }
}

extension SeerrClient {
    static func image(_ path: String?, size: String) -> URL? {
        guard let path, path.hasPrefix("/") else { return nil }
        return URL(string: "https://image.tmdb.org/t/p/\(size)\(path)")
    }

    static func mediaItem(_ row: ProviderJSON, fallbackType: SeerrMediaType? = nil) -> SeerrMediaItem? {
        guard let tmdbID = row["id"]?.integer else { return nil }
        let raw = row["mediaType"]?.text
        let type: SeerrMediaType
        if raw == "movie" { type = .movie } else if raw == "tv" { type = .tv } else if let fallbackType { type = fallbackType } else { return nil }
        let title = row["title"]?.text ?? row["name"]?.text ?? row["originalTitle"]?.text ?? row["originalName"]?.text
        guard let title else { return nil }
        let date = row["releaseDate"]?.text ?? row["firstAirDate"]?.text
        let year = date.flatMap { Int($0.prefix(4)) }
        let media = row["mediaInfo"]
        let requests = (media?["requests"]?.rows ?? []).map { request in
            SeerrRequestInfo(id: request["id"]?.integer ?? 0, status: request["status"]?.integer, is4K: request["is4k"]?.boolean == true)
        }.sorted { $0.id > $1.id }
        var item = SeerrMediaItem(tmdbID: tmdbID, type: type, title: String(title.prefix(200)), year: year,
                                  poster: image(row["posterPath"]?.text, size: "w342"),
                                  backdrop: image(row["backdropPath"]?.text, size: "w780"),
                                  state: seerrState(media?["status"]?.integer, requests: requests))
        item.overview = row["overview"]?.text.map { String($0.prefix(1200)) }
        item.imdbID = row["imdbId"]?.text ?? row["externalIds"]?["imdbId"]?.text
        item.tvdbID = row["externalIds"]?["tvdbId"]?.integer ?? media?["tvdbId"]?.integer
        item.releaseDate = date
        item.isDownloading = !(media?["downloadStatus"]?.rows ?? []).isEmpty
        for season in row["seasons"]?.rows ?? [] {
            if let number = season["seasonNumber"]?.integer, let day = season["airDate"]?.text { item.seasonDates[number] = day }
        }
        return item
    }

    /// One page of a discover list. People and collections are left out.
    public func discover(_ saved: SeerrSession, feed: SeerrDiscoverFeed, page: Int = 1) async throws -> [SeerrMediaItem] {
        let fallback: SeerrMediaType? = switch feed {
        case .popularMovies, .upcomingMovies: .movie
        case .popularShows, .upcomingShows: .tv
        case .trending: nil
        }
        do {
            let body = try await send(server: saved.server, path: "\(feed.rawValue)?page=\(max(1, page))", session: saved).body
            return (body?["results"]?.rows ?? []).compactMap { Self.mediaItem($0, fallbackType: fallback) }
        } catch let error as SeerrError {
            throw Self.sessionError(error)
        }
    }

    /// Search across Seerr (TMDB), for titles not in the library.
    public func search(_ saved: SeerrSession, query: String) async throws -> [SeerrMediaItem] {
        let term = query.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        guard !term.isEmpty else { return [] }
        do {
            let body = try await send(server: saved.server, path: "/search?query=\(term)&page=1", session: saved).body
            return (body?["results"]?.rows ?? []).compactMap { Self.mediaItem($0) }
        } catch let error as SeerrError {
            throw Self.sessionError(error)
        }
    }

    /// The newest requests: one user's, or everyone's with nil (admins).
    public func requests(_ saved: SeerrSession, requestedBy: Int?, take: Int = 50) async throws -> [SeerrRequestRow] {
        var path = "/request?take=\(take)&skip=0&sort=added&filter=all"
        if let requestedBy, requestedBy > 0 { path += "&requestedBy=\(requestedBy)" }
        do {
            let body = try await send(server: saved.server, path: path, session: saved).body
            let iso = ISO8601DateFormatter()
            iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            return (body?["results"]?.rows ?? []).compactMap { row in
                guard let id = row["id"]?.integer, let media = row["media"],
                      let tmdbID = media["tmdbId"]?.integer else { return nil }
                let type: SeerrMediaType = (row["type"]?.text ?? media["mediaType"]?.text) == "tv" ? .tv : .movie
                let is4K = row["is4k"]?.boolean == true
                let seasons = row["seasons"]?.rows.compactMap { $0["seasonNumber"]?.integer } ?? []
                let info = SeerrRequestInfo(id: id, status: row["status"]?.integer, is4K: false, seasons: seasons.isEmpty ? nil : seasons)
                let mediaStatus = is4K ? media["status4k"]?.integer : media["status"]?.integer
                let user = row["requestedBy"].map(Self.userName) ?? "Someone"
                return SeerrRequestRow(id: id, type: type, tmdbID: tmdbID,
                                       state: seerrState(mediaStatus, requests: [info]),
                                       requestStatus: row["status"]?.integer, is4K: is4K, seasons: seasons.sorted(),
                                       requestedBy: user, tvdbID: media["tvdbId"]?.positiveInteger,
                                       isDownloading: !(media[is4K ? "downloadStatus4k" : "downloadStatus"]?.rows ?? []).isEmpty,
                                       createdAt: row["createdAt"]?.text.flatMap(iso.date(from:)))
            }
        } catch let error as SeerrError {
            throw Self.sessionError(error)
        }
    }

    /// A title's name and art for a request row.
    public func media(_ saved: SeerrSession, type: SeerrMediaType, tmdbID: Int) async throws -> SeerrMediaItem? {
        do {
            let body = try await send(server: saved.server, path: "/\(type.rawValue)/\(tmdbID)", session: saved, timeout: 8).body
            return body.flatMap { Self.mediaItem($0, fallbackType: type) }
        } catch let error as SeerrError {
            throw Self.sessionError(error)
        }
    }

    public func deleteRequest(_ saved: SeerrSession, id: Int) async throws {
        do {
            _ = try await send(server: saved.server, path: "/request/\(id)", method: "DELETE", session: saved)
        } catch let error as SeerrError {
            throw error.status == 403 ? SeerrError("Seerr only lets you remove your own pending requests.", status: 403) : Self.sessionError(error)
        }
    }

    /// Asks Seerr to retry a failed request.
    public func retryRequest(_ saved: SeerrSession, id: Int) async throws {
        do {
            _ = try await send(server: saved.server, path: "/request/\(id)/retry", method: "POST", session: saved)
        } catch let error as SeerrError {
            throw Self.sessionError(error)
        }
    }
}

/// The advanced choices of a request: which Radarr or Sonarr, profile and folder.
public struct SeerrRequestOptions: Sendable, Equatable {
    public var serverID: Int?
    public var profileID: Int?
    public var rootFolder: String?
    public var languageProfileID: Int?
    public init(serverID: Int? = nil, profileID: Int? = nil, rootFolder: String? = nil, languageProfileID: Int? = nil) {
        self.serverID = serverID
        self.profileID = profileID
        self.rootFolder = rootFolder
        self.languageProfileID = languageProfileID
    }
}

/// One Radarr or Sonarr server set up in Seerr.
public struct SeerrServiceServer: Identifiable, Sendable, Hashable {
    public let id: Int
    public let name: String
    public let is4K: Bool
    public let isDefault: Bool
    public let defaultProfileID: Int?
    public let defaultRootFolder: String?
    public let defaultLanguageProfileID: Int?
}

public struct SeerrNamedOption: Identifiable, Sendable, Hashable {
    public let id: Int
    public let name: String
}

public struct SeerrRootFolder: Identifiable, Sendable, Hashable {
    public let path: String
    public let freeSpace: Double?
    public var id: String { path }
}

/// The quality profiles and folders one server offers.
public struct SeerrServiceDetails: Sendable, Equatable {
    public let profiles: [SeerrNamedOption]
    public let rootFolders: [SeerrRootFolder]
    public let languageProfiles: [SeerrNamedOption]
}

extension SeerrClient {
    /// The Radarr (movies) or Sonarr (shows) servers Seerr sends requests to.
    public func services(_ saved: SeerrSession, type: SeerrMediaType) async throws -> [SeerrServiceServer] {
        let service = type == .movie ? "radarr" : "sonarr"
        do {
            let body = try await send(server: saved.server, path: "/service/\(service)", session: saved).body
            return (body?.rows ?? []).compactMap { row in
                guard let id = row["id"]?.integer else { return nil }
                return SeerrServiceServer(id: id, name: row["name"]?.text ?? service.capitalized,
                                          is4K: row["is4k"]?.boolean == true, isDefault: row["isDefault"]?.boolean == true,
                                          defaultProfileID: row["activeProfileId"]?.integer,
                                          defaultRootFolder: row["activeDirectory"]?.text,
                                          defaultLanguageProfileID: row["activeLanguageProfileId"]?.integer)
            }
        } catch let error as SeerrError {
            throw error.status == 403 ? SeerrError("Your Seerr account can't choose request options.", status: 403) : Self.sessionError(error)
        }
    }

    public func serviceDetails(_ saved: SeerrSession, type: SeerrMediaType, serverID: Int) async throws -> SeerrServiceDetails {
        let service = type == .movie ? "radarr" : "sonarr"
        do {
            let body = try await send(server: saved.server, path: "/service/\(service)/\(serverID)", session: saved).body
            let profiles = (body?["profiles"]?.rows ?? []).compactMap { row -> SeerrNamedOption? in
                guard let id = row["id"]?.integer else { return nil }
                return SeerrNamedOption(id: id, name: row["name"]?.text ?? "Profile \(id)")
            }
            let roots = (body?["rootFolders"]?.rows ?? []).compactMap { row -> SeerrRootFolder? in
                guard let path = row["path"]?.text else { return nil }
                return SeerrRootFolder(path: path, freeSpace: row["freeSpace"]?.number)
            }
            let languages = (body?["languageProfiles"]?.rows ?? []).compactMap { row -> SeerrNamedOption? in
                guard let id = row["id"]?.integer else { return nil }
                return SeerrNamedOption(id: id, name: row["name"]?.text ?? "Language \(id)")
            }
            return SeerrServiceDetails(profiles: profiles, rootFolders: roots, languageProfiles: languages)
        } catch let error as SeerrError {
            throw Self.sessionError(error)
        }
    }
}
