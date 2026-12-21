import Foundation
import NavigatorKit
import Security

// MARK: - HTTP

/// Small HTTP helpers. Requests run in parallel off the main actor and hand
/// back plain `Data`, which the main actor then reads.
enum BunoHTTP {
    static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 40
        config.httpMaximumConnectionsPerHost = 8
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: config)
    }()

    struct Response: Sendable {
        let status: Int
        let data: Data
    }

    static func send(_ request: URLRequest) async -> Response? {
        do {
            let (data, response) = try await session.data(for: request)
            return Response(status: (response as? HTTPURLResponse)?.statusCode ?? 0, data: data)
        } catch {
            return nil
        }
    }

    static func request(_ url: URL, method: String = "GET", headers: [String: String] = [:],
                        json: Any? = nil, form: [String: String]? = nil, timeout: TimeInterval = 15) -> URLRequest {
        var r = URLRequest(url: url, timeoutInterval: timeout)
        r.httpMethod = method
        for (k, v) in headers { r.setValue(v, forHTTPHeaderField: k) }
        if let json, let body = try? JSONSerialization.data(withJSONObject: json) {
            r.httpBody = body
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        } else if let form {
            var c = URLComponents()
            c.queryItems = form.map { URLQueryItem(name: $0.key, value: $0.value) }
            r.httpBody = (c.percentEncodedQuery ?? "").data(using: .utf8)
            r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        }
        return r
    }

    /// Runs every request at once (at most `width` in flight) and returns the
    /// answers in the same order.
    static func all(_ requests: [URLRequest], width: Int = 10) async -> [Response?] {
        var out = [Response?](repeating: nil, count: requests.count)
        var start = 0
        while start < requests.count {
            let end = min(start + width, requests.count)
            let batch = await withTaskGroup(of: (Int, Response?).self) { group in
                for i in start..<end {
                    let r = requests[i]
                    group.addTask { (i, await send(r)) }
                }
                var got: [(Int, Response?)] = []
                for await x in group { got.append(x) }
                return got
            }
            for (i, r) in batch { out[i] = r }
            start = end
        }
        return out
    }

    static func url(_ base: String, _ path: String, _ query: [String: String] = [:]) -> URL? {
        guard var c = URLComponents(string: base.trimmingCharacters(in: .whitespaces) + path) else { return nil }
        if !query.isEmpty {
            c.queryItems = (c.queryItems ?? []) + query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        }
        return c.url
    }
}

// MARK: - JSON

typealias JSONObject = [String: Any]

enum BunoJSON {
    static func parse(_ data: Data?) -> Any? {
        guard let data, !data.isEmpty else { return nil }
        return try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
    }

    static func object(_ data: Data?) -> JSONObject? { parse(data) as? JSONObject }
    static func array(_ data: Data?) -> [Any]? { parse(data) as? [Any] }

    static func string(_ any: Any?) -> String? {
        switch any {
        case let s as String: return s.isEmpty ? nil : s
        case let n as NSNumber: return n.stringValue
        default: return nil
        }
    }

    static func double(_ any: Any?) -> Double? {
        switch any {
        case let n as NSNumber: return n.doubleValue
        case let s as String: return Double(s)
        default: return nil
        }
    }

    static func int(_ any: Any?) -> Int? {
        switch any {
        case let n as NSNumber: return n.intValue
        case let s as String: return Int(s)
        default: return nil
        }
    }

    static func bool(_ any: Any?) -> Bool? {
        switch any {
        case let b as Bool: return b
        case let n as NSNumber: return n.boolValue
        default: return nil
        }
    }

    static func encode(_ any: Any) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: any, options: [.sortedKeys]) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }
}

extension Dictionary where Key == String, Value == Any {
    subscript(obj key: String) -> JSONObject? { self[key] as? JSONObject }
    subscript(arr key: String) -> [Any] { self[key] as? [Any] ?? [] }
    func str(_ key: String) -> String? { BunoJSON.string(self[key]) }
    func num(_ key: String) -> Double? { BunoJSON.double(self[key]) }
    func int(_ key: String) -> Int? { BunoJSON.int(self[key]) }
}

// MARK: - Keychain

/// Secrets for BunoFlix, mirrored across three stores (Keychain, UserDefaults,
/// and `Application Support/buno_vault.json`) so LiveContainer re-signing never
/// wipes tokens or credentials.
enum BunoKeychain {
    private static let service = "com.coriolis.bunoflix.secrets"

    private static var vaultURL: URL? {
        guard let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("buno_vault.json")
    }

    private static func readVault() -> [String: String] {
        guard let url = vaultURL,
              let data = try? Data(contentsOf: url),
              let dict = try? JSONDecoder().decode([String: String].self, from: data) else { return [:] }
        return dict
    }

    private static func writeVault(_ dict: [String: String]) {
        guard let url = vaultURL, let data = try? JSONEncoder().encode(dict) else { return }
        try? data.write(to: url, options: .atomic)
    }

    static func read(_ key: String) -> String {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var out: AnyObject?
        if SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess,
           let data = out as? Data, let s = String(data: data, encoding: .utf8), !s.isEmpty {
            return s
        }
        if let ud = UserDefaults.standard.string(forKey: "buno.sec.\(key)"), !ud.isEmpty {
            return ud
        }
        return readVault()[key] ?? ""
    }

    static func write(_ key: String, _ value: String) {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
        ]
        SecItemDelete(base as CFDictionary)
        var vault = readVault()
        if value.isEmpty {
            UserDefaults.standard.removeObject(forKey: "buno.sec.\(key)")
            vault.removeValue(forKey: key)
            writeVault(vault)
            return
        }
        var add = base
        add[kSecValueData as String] = Data(value.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(add as CFDictionary, nil)
        UserDefaults.standard.set(value, forKey: "buno.sec.\(key)")
        vault[key] = value
        writeVault(vault)
    }
}

// MARK: - Jellyfin

/// The few Jellyfin calls BunoFlix makes itself, with the signed-in session.
struct BunoJellyfin: Sendable {
    let session: StoredSession

    var base: String { session.server.absoluteString.replacingOccurrences(of: #"/+$"#, with: "", options: .regularExpression) }

    var headers: [String: String] {
        [
            "Authorization": "MediaBrowser Client=\"BunoFlix\", Device=\"iOS\", DeviceId=\"\(session.deviceID)\", Version=\"1.0\", Token=\"\(session.accessToken)\"",
            "X-Emby-Token": session.accessToken,
            "Accept": "application/json",
        ]
    }

    func request(_ path: String, _ query: [String: String] = [:], method: String = "GET", json: Any? = nil,
                 timeout: TimeInterval = 15) -> URLRequest? {
        guard let url = BunoHTTP.url(base, path, query) else { return nil }
        return BunoHTTP.request(url, method: method, headers: headers, json: json, timeout: timeout)
    }

    func get(_ path: String, _ query: [String: String] = [:]) async -> Data? {
        guard let r = request(path, query) else { return nil }
        guard let res = await BunoHTTP.send(r), (200..<300).contains(res.status) else { return nil }
        return res.data
    }

    @discardableResult
    func post(_ path: String, _ query: [String: String] = [:], json: Any? = nil) async -> BunoHTTP.Response? {
        guard let r = request(path, query, method: "POST", json: json) else { return nil }
        return await BunoHTTP.send(r)
    }

    // Display preferences: where BunoFlix keeps its settings and taste log
    // on the server, shared with the Flutter app.

    func displayPreferences(_ id: String, client: String = "bunoflix") async -> JSONObject? {
        BunoJSON.object(await get("/DisplayPreferences/\(id)", ["userId": session.userID, "client": client]))
    }

    func customPref(_ id: String, key: String, client: String = "bunoflix") async -> String? {
        let dp = await displayPreferences(id, client: client)
        return (dp?[obj: "CustomPrefs"])?.str(key)
    }

    @discardableResult
    func saveCustomPref(_ id: String, key: String, value: String, client: String = "bunoflix") async -> Bool {
        var dp = await displayPreferences(id, client: client) ?? ["Id": id, "SortBy": "SortName", "SortOrder": "Ascending"]
        var prefs = dp[obj: "CustomPrefs"] ?? [:]
        prefs[key] = value
        dp["CustomPrefs"] = prefs
        if dp["Client"] == nil { dp["Client"] = client }
        let res = await post("/DisplayPreferences/\(id)", ["userId": session.userID, "client": client], json: dp)
        return (res?.status ?? 500) < 300
    }

    /// Played movies and shows, newest first, as (kind, tmdbID).
    func playedTMDB(limit: Int = 60) async -> [(String, String)] {
        let data = await get("/Users/\(session.userID)/Items", [
            "SortBy": "DatePlayed", "SortOrder": "Descending", "Filters": "IsPlayed",
            "IncludeItemTypes": "Movie,Series", "Recursive": "true", "Limit": "\(limit)", "Fields": "ProviderIds",
        ])
        var out: [(String, String)] = []
        for case let item as JSONObject in (BunoJSON.object(data)?[arr: "Items"] ?? []) {
            let ids = item[obj: "ProviderIds"] ?? [:]
            guard let tmdb = ids.str("Tmdb") ?? ids.str("tmdb") else { continue }
            out.append((item.str("Type") == "Series" ? "tv" : "movie", tmdb))
        }
        return out
    }
}

extension AppModel {
    var buno: BunoJellyfin? { service.map { BunoJellyfin(session: $0.session) } }
}
