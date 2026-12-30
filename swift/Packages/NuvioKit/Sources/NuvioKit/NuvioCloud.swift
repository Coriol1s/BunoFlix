import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Where a Nuvio account lives: Nuvio's own cloud or a self-hosted server.
public struct NuvioServer: Hashable, Codable, Sendable {
    public var url: String
    /// The publishable key, public client configuration and not a secret.
    public var key: String
    public var isCustom: Bool

    public init(url: String, key: String, isCustom: Bool) {
        self.url = url
        self.key = key
        self.isCustom = isCustom
    }

    /// From NuvioMedia/self-host's `.env.example`, where Nuvio publishes both.
    public static let official = NuvioServer(url: "https://api.nuvio.tv", key: "sb_publishable_1Clq8rlTVACkdcZuqr6_AD__xUUC_EN", isCustom: false)

    var linkPage: String { isCustom ? url + "/link" : "https://nuvio.tv/link" }
}

public struct NuvioSession: Hashable, Codable, Sendable {
    public var access: String
    public var refresh: String
    public var expires: Date
}

public struct NuvioProfile: Identifiable, Hashable, Codable, Sendable {
    public var id: Int { index }
    public var index: Int
    public var name: String
    public var colorHex: String
    public var usesPrimaryAddons: Bool
    public var usesPrimaryPlugins: Bool
    public var hasPIN: Bool

    init?(_ j: JSONValue) {
        guard let index = j["profile_index"]?.int else { return nil }
        self.index = index
        name = j["name"]?.text ?? "Profile \(index)"
        colorHex = j["avatar_color_hex"]?.text ?? "#1E88E5"
        usesPrimaryAddons = j["uses_primary_addons"]?.bool ?? false
        usesPrimaryPlugins = j["uses_primary_plugins"]?.bool ?? false
        hasPIN = j["pin_enabled"]?.bool ?? false
    }

    static let first = NuvioProfile(["profile_index": 1, "name": "Profile 1"])!
}

/// How far into a movie or episode someone got. Times are in milliseconds.
public struct NuvioProgress: Identifiable, Hashable, Codable, Sendable {
    public var id: String { key }
    public var contentID: String
    public var type: String
    public var videoID: String
    public var season: Int?
    public var episode: Int?
    public var position: Int
    public var duration: Int
    public var lastWatched: Int

    public init(contentID: String, type: String, videoID: String, season: Int?, episode: Int?, position: Int, duration: Int, lastWatched: Int) {
        self.contentID = contentID
        self.type = type
        self.videoID = videoID
        self.season = season
        self.episode = episode
        self.position = position
        self.duration = duration
        self.lastWatched = lastWatched
    }

    init?(_ j: JSONValue) {
        guard let content = j["content_id"]?.text, let type = j["content_type"]?.text else { return nil }
        self.init(contentID: content, type: type, videoID: j["video_id"]?.text ?? content, season: j["season"]?.int, episode: j["episode"]?.int,
                  position: j["position"]?.int ?? 0, duration: j["duration"]?.int ?? 0, lastWatched: j["last_watched"]?.int ?? 0)
    }

    public var key: String { Self.key(contentID, season, episode) }
    public static func key(_ content: String, _ season: Int?, _ episode: Int?) -> String {
        if let season, let episode { "\(content)_s\(season)e\(episode)" } else { content }
    }
    public var fraction: Double { duration > 0 ? min(1, Double(position) / Double(duration)) : 0 }
    public var isFinished: Bool { fraction >= 0.9 }

    var json: JSONValue {
        ["content_id": .string(contentID), "content_type": .string(type), "video_id": .string(videoID), "season": .optional(season),
         "episode": .optional(episode), "position": .int(position), "duration": .int(duration), "last_watched": .int(lastWatched),
         "progress_key": .string(key)]
    }
}

public struct NuvioWatched: Hashable, Codable, Sendable {
    public var contentID: String
    public var type: String
    public var title: String
    public var season: Int?
    public var episode: Int?
    public var watchedAt: Int

    public init(contentID: String, type: String, title: String, season: Int?, episode: Int?, watchedAt: Int) {
        self.contentID = contentID
        self.type = type
        self.title = title
        self.season = season
        self.episode = episode
        self.watchedAt = watchedAt
    }

    init?(_ j: JSONValue) {
        guard let content = j["content_id"]?.text else { return nil }
        self.init(contentID: content, type: j["content_type"]?.text ?? "movie", title: j["title"]?.text ?? "", season: j["season"]?.int,
                  episode: j["episode"]?.int, watchedAt: j["watched_at"]?.int ?? 0)
    }

    public var key: String { NuvioProgress.key(contentID, season, episode) }

    var json: JSONValue {
        ["content_id": .string(contentID), "content_type": .string(type), "title": .string(title), "season": .optional(season),
         "episode": .optional(episode), "watched_at": .int(watchedAt)]
    }
}

/// A saved title. `raw` keeps the fields this app doesn't use, so saving a
/// title again never drops what Nuvio's own apps wrote.
public struct NuvioSaved: Identifiable, Hashable, Codable, Sendable {
    public var id: String { "\(type):\(contentID)" }
    public var contentID: String
    public var type: String
    public var name: String
    public var poster: String?
    public var background: String?
    public var logo: String?
    public var releaseInfo: String?
    public var addedAt: Int
    public var raw: JSONValue

    public init(contentID: String, type: String, name: String, poster: String?, background: String?, logo: String?, releaseInfo: String?, addedAt: Int) {
        self.contentID = contentID
        self.type = type
        self.name = name
        self.poster = poster
        self.background = background
        self.logo = logo
        self.releaseInfo = releaseInfo
        self.addedAt = addedAt
        raw = ["poster_shape": "POSTER", "genres": []]
    }

    init?(_ j: JSONValue) {
        guard let content = j["content_id"]?.text, let type = j["content_type"]?.text else { return nil }
        self.init(contentID: content, type: type, name: j["name"]?.text ?? "", poster: j["poster"]?.text, background: j["background"]?.text,
                  logo: j["logo"]?.text, releaseInfo: j["release_info"]?.text, addedAt: j["added_at"]?.int ?? 0)
        raw = j
    }

    var json: JSONValue {
        var o: [String: JSONValue] = [:]
        for name in ["poster_shape", "description", "imdb_rating", "genres", "addon_base_url", "status", "status_updated_at"] {
            if let value = raw[name] { o[name] = value }
        }
        o["content_id"] = .string(contentID)
        o["content_type"] = .string(type)
        o["name"] = .string(name)
        o["poster"] = .optional(poster)
        o["background"] = .optional(background)
        o["logo"] = .optional(logo)
        o["release_info"] = .optional(releaseInfo)
        o["added_at"] = .int(addedAt)
        return .object(o)
    }
}

/// An addon or plugin repository as the account stores it.
public struct NuvioLink: Hashable, Codable, Sendable {
    public var url: String
    public var name: String?
    public var enabled: Bool

    public init(url: String, name: String?, enabled: Bool) {
        self.url = url
        self.name = name
        self.enabled = enabled
    }

    init?(_ j: JSONValue) {
        guard let url = j["url"]?.text else { return nil }
        self.init(url: url, name: j["name"]?.text, enabled: j["enabled"]?.bool ?? true)
    }
}

public enum NuvioError: LocalizedError, Equatable {
    case signedOut
    case unreachable
    case expired
    case notANuvioServer
    case server(Int, String)

    public var errorDescription: String? {
        switch self {
        case .signedOut: "Your Nuvio sign-in ended. Sign in again."
        case .unreachable: "Nuvio didn't answer. Check your connection."
        case .expired: "The code ran out. Start again for a new one."
        case .notANuvioServer: "There's no Nuvio server at that address."
        case let .server(code, text): text.isEmpty ? "Nuvio answered with an error (\(code))." : text
        }
    }
}

/// Talks to a Nuvio account: sign-in by code, then profiles, addons, the
/// library and what was watched, in the shapes Nuvio's own apps use.
public actor NuvioCloud {
    public struct DeviceCode: Sendable, Hashable {
        /// `ABC-123`, to type on the page.
        public let code: String
        public let page: URL
        let device: String
        let nonce: String
        let interval: Double
    }

    public nonisolated let server: NuvioServer
    private let web: URLSession
    private var session: NuvioSession?
    private var refreshing: Task<NuvioSession, any Error>?
    private let onSession: @Sendable (NuvioSession?) -> Void
    /// Marks this device's own changes, so other devices know who made them.
    private let clientID: String

    public init(server: NuvioServer, session: NuvioSession?, clientID: String, web: URLSession = .shared,
                onSession: @escaping @Sendable (NuvioSession?) -> Void) {
        self.server = server
        self.session = session
        self.clientID = clientID
        self.web = web
        self.onSession = onSession
    }

    /// Finds a self-hosted server's key from its address.
    public static func discover(_ address: String, web: URLSession = .shared) async throws -> NuvioServer {
        var text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        while text.hasSuffix("/") { text.removeLast() }
        if !text.contains("://") { text = "https://" + text }
        guard let url = URL(string: text + "/.well-known/nuvio"), url.host != nil else { throw NuvioError.notANuvioServer }
        guard let (data, response) = try? await web.data(for: URLRequest(url: url, timeoutInterval: 12)) else { throw NuvioError.unreachable }
        guard (response as? HTTPURLResponse)?.statusCode == 200, let j = JSONValue(data: data), j["service"]?.text?.lowercased() == "nuvio",
              var backend = j["backend_url"]?.text, let key = j["publishable_key"]?.text else { throw NuvioError.notANuvioServer }
        while backend.hasSuffix("/") { backend.removeLast() }
        return NuvioServer(url: backend, key: key, isCustom: true)
    }

    // MARK: Requests

    private func send(_ path: String, method: String = "POST", body: JSONValue? = nil, bearer: String) async throws -> JSONValue {
        guard let url = URL(string: server.url + path) else { throw NuvioError.notANuvioServer }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.httpMethod = method
        request.setValue(server.key, forHTTPHeaderField: "apikey")
        request.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(AddonClient.userAgent, forHTTPHeaderField: "User-Agent")
        if let body {
            request.httpBody = body.data
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let data: Data, response: URLResponse
        do { (data, response) = try await web.data(for: request) } catch {
            try Task.checkCancellation()
            throw NuvioError.unreachable
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let value = data.isEmpty ? JSONValue.null : JSONValue(data: data) ?? .null
        guard (200..<300).contains(status) else {
            throw NuvioError.server(status, value["message"]?.text ?? value["msg"]?.text ?? value["error_description"]?.text ?? value["error"]?.text ?? "")
        }
        return value
    }

    /// A call as the signed-in person, refreshing the sign-in when it ran out.
    private func call(_ path: String, method: String = "POST", body: JSONValue? = nil) async throws -> JSONValue {
        let token = try await currentToken()
        do { return try await send(path, method: method, body: body, bearer: token) } catch NuvioError.server(401, _) {
            return try await send(path, method: method, body: body, bearer: try await currentToken(replacing: token))
        }
    }

    private func rpc(_ name: String, _ arguments: [String: JSONValue] = [:]) async throws -> JSONValue {
        try await call("/rest/v1/rpc/\(name)", body: .object(arguments))
    }

    private func currentToken(replacing old: String? = nil) async throws -> String {
        guard let session else { throw NuvioError.signedOut }
        if session.access != old, session.expires.timeIntervalSinceNow > 60 { return session.access }
        // one refresh at a time: a refresh token works once.
        if let refreshing { return try await refreshing.value.access }
        let task = Task { try await refresh(session.refresh) }
        refreshing = task
        defer { refreshing = nil }
        return try await task.value.access
    }

    private func refresh(_ token: String) async throws -> NuvioSession {
        do {
            let j = try await send("/auth/v1/token?grant_type=refresh_token", body: ["refresh_token": .string(token)], bearer: server.key)
            guard let fresh = Self.session(j) else { throw NuvioError.signedOut }
            keep(fresh)
            return fresh
        } catch let NuvioError.server(status, _) where status == 400 || status == 401 || status == 403 {
            keep(nil)
            throw NuvioError.signedOut
        }
    }

    private func keep(_ new: NuvioSession?) {
        session = new
        onSession(new)
    }

    private static func session(_ j: JSONValue) -> NuvioSession? {
        guard let access = j["access_token"]?.text, let refresh = j["refresh_token"]?.text else { return nil }
        return NuvioSession(access: access, refresh: refresh, expires: Date().addingTimeInterval(j["expires_in"]?.double ?? 3600))
    }

    // MARK: Sign-in

    public func startSignIn(device name: String) async throws -> DeviceCode {
        let nonce = UUID().uuidString.lowercased()
        let answer = try await send("/rest/v1/rpc/start_device_login_session", body: [
            "p_device_nonce": .string(nonce), "p_redirect_base_url": .string(server.linkPage),
            "p_device_name": .string(name), "p_device_type": "mobile",
        ], bearer: server.key)
        guard let row = answer.array?.first ?? (answer.object == nil ? nil : answer), let device = row["device_code"]?.text,
              let user = row["user_code"]?.text, let page = row["verification_uri_complete"]?.text.flatMap(URL.init(string:)) else {
            throw NuvioError.server(200, "Nuvio sent an answer this app doesn't understand.")
        }
        let letters = user.uppercased().filter { $0.isLetter || $0.isNumber }
        let shown = letters.count == 6 ? "\(letters.prefix(3))-\(letters.suffix(3))" : user
        return DeviceCode(code: shown, page: page, device: device, nonce: nonce, interval: min(10, max(2, row["poll_interval_seconds"]?.double ?? 3)))
    }

    /// Waits for the code to be approved, then signs in.
    public func finishSignIn(_ code: DeviceCode) async throws {
        var misses = 0
        for _ in 0..<120 {
            try await Task.sleep(for: .seconds(code.interval))
            let answer: JSONValue
            do {
                answer = try await send("/rest/v1/rpc/poll_tv_login_session",
                                        body: ["p_code": .string(code.device), "p_device_nonce": .string(code.nonce)], bearer: server.key)
                misses = 0
            } catch let error as NuvioError {
                misses += 1
                if misses >= 4 { throw error }
                continue
            }
            switch (answer.array?.first ?? answer)["status"]?.text?.lowercased() {
            case "pending"?: continue
            case "approved"?:
                let j = try await send("/functions/v1/tv-logins-exchange",
                                       body: ["code": .string(code.device), "device_nonce": .string(code.nonce)], bearer: server.key)
                guard let fresh = Self.session(j) else { throw NuvioError.server(200, "Nuvio approved the code but sent no sign-in.") }
                keep(fresh)
                return
            default: throw NuvioError.expired
            }
        }
        throw NuvioError.expired
    }

    /// Ends this device's sign-in only.
    public func signOut() async {
        if let session { _ = try? await send("/auth/v1/logout?scope=local", bearer: session.access) }
        keep(nil)
    }

    // MARK: Profiles

    public func profiles() async throws -> [NuvioProfile] {
        let found = (try await rpc("sync_pull_profiles").array ?? []).compactMap(NuvioProfile.init).sorted { $0.index < $1.index }
        return found.isEmpty ? [.first] : found
    }

    /// True when the PIN is right. Throws with the wait when there were too many tries.
    public func verifyPIN(_ pin: String, profile: Int) async throws -> Bool {
        let answer = try await rpc("verify_profile_pin", ["p_profile_id": .int(profile), "p_pin": .string(pin)])
        let row = answer.array?.first ?? answer
        if row["unlocked"]?.bool == true { return true }
        if let wait = row["retry_after_seconds"]?.int, wait > 0 { throw NuvioError.server(429, "Too many tries. Wait \(wait) seconds.") }
        return false
    }

    // MARK: Addons and plugins

    private func links(_ table: String, profile: Int) async throws -> [NuvioLink] {
        // throws on failure, so nobody mistakes a failed read for an empty list.
        guard let rows = try await call("/rest/v1/\(table)?select=*&profile_id=eq.\(profile)&order=sort_order.asc", method: "GET").array else {
            throw NuvioError.server(200, "Nuvio sent an answer this app doesn't understand.")
        }
        return rows.compactMap(NuvioLink.init)
    }

    public func addons(profile: Int) async throws -> [NuvioLink] { try await links("addons", profile: profile) }
    public func plugins(profile: Int) async throws -> [NuvioLink] { try await links("plugins", profile: profile) }

    private func rows(_ links: [NuvioLink]) -> JSONValue {
        .array(links.enumerated().map { index, link in
            ["url": .string(link.url), "name": .optional(link.name), "enabled": .bool(link.enabled), "sort_order": .int(index)]
        })
    }

    /// Replaces the profile's whole list, so callers pass one they just read.
    public func save(addons links: [NuvioLink], profile: Int) async throws {
        _ = try await rpc("sync_push_addons", ["p_profile_id": .int(profile), "p_addons": rows(links), "p_origin_client_id": .string(clientID)])
    }

    public func save(plugins links: [NuvioLink], profile: Int) async throws {
        _ = try await rpc("sync_push_plugins", ["p_profile_id": .int(profile), "p_plugins": rows(links)])
    }

    // MARK: Watching

    public func progress(profile: Int) async throws -> [NuvioProgress] {
        (try await rpc("sync_pull_watch_progress", ["p_profile_id": .int(profile)]).array ?? []).compactMap(NuvioProgress.init)
    }

    public func push(progress entries: [NuvioProgress], profile: Int) async throws {
        guard !entries.isEmpty else { return }
        _ = try await rpc("sync_push_watch_progress", ["p_profile_id": .int(profile), "p_entries": .array(entries.map(\.json)),
                                                        "p_origin_client_id": .string(clientID)])
    }

    public func delete(progress keys: [String], profile: Int) async throws {
        guard !keys.isEmpty else { return }
        _ = try await rpc("sync_delete_watch_progress", ["p_profile_id": .int(profile), "p_keys": .array(keys.map(JSONValue.string)),
                                                          "p_origin_client_id": .string(clientID)])
    }

    public func watched(profile: Int) async throws -> [NuvioWatched] {
        var all: [NuvioWatched] = []
        for page in 1...40 {
            let rows = try await rpc("sync_pull_watched_items", ["p_profile_id": .int(profile), "p_page": .int(page), "p_page_size": 900]).array ?? []
            all += rows.compactMap(NuvioWatched.init)
            if rows.count < 900 { break }
        }
        return all
    }

    public func push(watched items: [NuvioWatched], profile: Int) async throws {
        guard !items.isEmpty else { return }
        _ = try await rpc("sync_push_watched_items", ["p_profile_id": .int(profile), "p_items": .array(items.map(\.json)),
                                                       "p_origin_client_id": .string(clientID)])
    }

    public func delete(watched items: [NuvioWatched], profile: Int) async throws {
        guard !items.isEmpty else { return }
        let keys: [JSONValue] = items.map { ["content_id": .string($0.contentID), "season": .optional($0.season), "episode": .optional($0.episode)] }
        _ = try await rpc("sync_delete_watched_items", ["p_profile_id": .int(profile), "p_keys": .array(keys), "p_origin_client_id": .string(clientID)])
    }

    // MARK: Library

    public func library(profile: Int) async throws -> [NuvioSaved] {
        var all: [NuvioSaved] = []
        for page in 0..<40 {
            let rows = try await rpc("sync_pull_library", ["p_profile_id": .int(profile), "p_limit": 500, "p_offset": .int(page * 500)]).array ?? []
            all += rows.compactMap(NuvioSaved.init)
            if rows.count < 500 { break }
        }
        return all
    }

    public func push(library items: [NuvioSaved], profile: Int) async throws {
        guard !items.isEmpty else { return }
        _ = try await rpc("sync_push_library_items", ["p_profile_id": .int(profile), "p_items": .array(items.map(\.json)),
                                                       "p_origin_client_id": .string(clientID)])
    }

    public func delete(library items: [NuvioSaved], profile: Int) async throws {
        guard !items.isEmpty else { return }
        let keys: [JSONValue] = items.map { ["content_id": .string($0.contentID), "content_type": .string($0.type)] }
        _ = try await rpc("sync_delete_library_items", ["p_profile_id": .int(profile), "p_keys": .array(keys), "p_origin_client_id": .string(clientID)])
    }
}
