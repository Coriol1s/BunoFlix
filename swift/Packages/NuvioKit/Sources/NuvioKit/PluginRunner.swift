import CQuickJS
import Foundation
import SwiftSoup
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// A plugin repository's manifest and one scraper in it.
public struct PluginManifest: Hashable, Codable, Sendable {
    public struct Scraper: Hashable, Codable, Sendable {
        public var id: String
        public var name: String
        public var description: String
        public var version: String
        public var filename: String
        public var types: [String]
        public var enabled: Bool
        public var logo: URL?
        public var runsHere: Bool
    }

    public var name: String
    public var version: String
    public var scrapers: [Scraper]

    public init?(_ j: JSONValue) {
        guard let name = j["name"]?.text, let version = j["version"]?.text else { return nil }
        self.name = name
        self.version = version
        scrapers = (j["scrapers"]?.array ?? []).compactMap { row in
            guard let id = row["id"]?.text, let name = row["name"]?.text, let file = row["filename"]?.text else { return nil }
            let supported = (row["supportedPlatforms"]?.texts ?? []).map { $0.lowercased() }
            let disabled = (row["disabledPlatforms"]?.texts ?? []).map { $0.lowercased() }
            return Scraper(id: id, name: name, description: row["description"]?.text ?? "", version: row["version"]?.text ?? "",
                           filename: file, types: row["supportedTypes"]?.texts ?? ["movie", "tv"], enabled: row["enabled"]?.bool ?? true,
                           logo: row["logo"]?.text.flatMap(URL.init(string:)),
                           runsHere: (supported.isEmpty || supported.contains("ios")) && !disabled.contains("ios"))
        }
        guard !scrapers.isEmpty else { return nil }
    }

    public func codeURL(for scraper: Scraper, repository: AddonAddress) -> URL? {
        if scraper.filename.hasPrefix("https://") || scraper.filename.hasPrefix("http://") { return URL(string: scraper.filename) }
        return URL(string: repository.base + "/" + scraper.filename.drop { $0 == "/" })
    }
}

public struct PluginRequest: Sendable {
    public var tmdbID: String
    public var isMovie: Bool
    public var season: Int?
    public var episode: Int?
    /// The TMDB key plugins read titles with. The app's own key is never passed.
    public var tmdbKey: String

    public init(tmdbID: String, isMovie: Bool, season: Int?, episode: Int?, tmdbKey: String = "") {
        self.tmdbID = tmdbID
        self.isMovie = isMovie
        self.season = season
        self.episode = episode
        self.tmdbKey = tmdbKey
    }
}

/// Runs one plugin once, in its own engine. The script reaches the internet
/// through `PluginNet` and nothing else: no files, no app data, no sign-ins,
/// and no addresses on the home network.
public final class PluginRunner: @unchecked Sendable {
    // `@unchecked`: `run` is one sequential async function, and every engine
    // call happens inside it, so two threads never touch this at once.
    public enum Failure: LocalizedError, Equatable {
        case script(String)
        case timedOut

        public var errorDescription: String? {
            switch self {
            case let .script(text): text
            case .timedOut: "It took longer than 60 seconds."
            }
        }
    }

    private let request: PluginRequest
    private let scraperID: String
    private let net: PluginNet
    private let deadline: Date
    private var engine: OpaquePointer?
    private var result: String?
    private var tasks: [Task<Void, Never>] = []
    private var documents: [String: Document] = [:]
    private var documentOrder: [String] = []
    private var elements: [String: Element] = [:]
    private var counter = 0
    private let done: AsyncStream<(Int, String)>
    private let finish: AsyncStream<(Int, String)>.Continuation
    public private(set) var log: [String] = []

    init(scraperID: String, request: PluginRequest, net: PluginNet, seconds: Double) {
        self.scraperID = scraperID
        self.request = request
        self.net = net
        deadline = Date().addingTimeInterval(seconds)
        (done, finish) = AsyncStream.makeStream()
    }

    public static func streams(code: String, scraperID: String, name: String, request: PluginRequest, net: PluginNet = .shared,
                               seconds: Double = 60) async throws -> [AddonStream] {
        let runner = PluginRunner(scraperID: scraperID, request: request, net: net, seconds: seconds)
        let text = try await runner.run(code)
        let rows = JSONValue(text: text)?.array ?? []
        return rows.enumerated().compactMap { AddonStream(plugin: $1, name: name, position: $0) }
    }

    func run(_ code: String) async throws -> String {
        let me = Unmanaged.passUnretained(self).toOpaque()
        engine = bq_new(me, { opaque, name, args in
            guard let opaque, let name, let args else { return nil }
            let runner = Unmanaged<PluginRunner>.fromOpaque(opaque).takeUnretainedValue()
            guard let out = runner.host(String(cString: name), String(cString: args)) else { return nil }
            return strdup(out)
        }, { opaque in
            guard let opaque else { return 1 }
            let runner = Unmanaged<PluginRunner>.fromOpaque(opaque).takeUnretainedValue()
            return Date() > runner.deadline ? 1 : 0
        }, 128 << 20, 256 << 10)
        guard engine != nil else { throw Failure.script("The plugin engine didn't start.") }
        let timer = Task { [finish, deadline] in
            try? await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow)))
            finish.finish()
        }
        defer {
            timer.cancel()
            finish.finish()
            for task in tasks { task.cancel() }
            bq_free(engine)
            engine = nil
        }
        try eval(PluginScript.bridge, "bridge.js")
        try eval(PluginScript.library, "library.js")
        try eval(PluginScript.moduleHead + code + PluginScript.moduleTail, "plugin.js")
        try eval(PluginScript.run, "run.js")
        if result == nil {
            for await (id, text) in done {
                try Task.checkCancellation()
                try check(text.withCString { bq_call(engine, "__settle", Int32(id), $0, strlen($0)) })
                if result != nil { break }
            }
        }
        try Task.checkCancellation()
        guard let result else { throw Failure.timedOut }
        return result
    }

    private func eval(_ source: String, _ name: String) throws {
        try check(source.withCString { bq_eval(engine, $0, strlen($0), name) })
    }

    private func check(_ error: UnsafeMutablePointer<CChar>?) throws {
        guard let error else { return }
        defer { free(error) }
        throw Date() > deadline ? Failure.timedOut : Failure.script(String(cString: error))
    }

    // MARK: Host functions

    /// The answer as JSON text, or nil for undefined.
    private func host(_ name: String, _ argsText: String) -> String? {
        let args = JSONValue(text: argsText)?.array ?? []
        func text(_ i: Int) -> String {
            guard args.indices.contains(i) else { return "" }
            if case let .string(s) = args[i] { return s }
            return args[i].text ?? ""
        }
        func number(_ i: Int) -> Int? { args.indices.contains(i) ? args[i].int : nil }
        func hex(_ make: () throws -> [UInt8]) -> String { (try? make()).map { PluginCrypto.hex($0) } ?? "" }
        var out: String?
        switch name {
        case "fetch":
            let id = number(0) ?? 0
            let call = PluginNet.Call(url: text(1), method: text(2), headers: text(3), bodyKind: text(4), body: text(5),
                                      follows: args.indices.contains(6) ? args[6].bool ?? true : true)
            tasks.append(Task { [net, finish] in finish.yield((id, await net.send(call))) })
            return nil
        case "sleep":
            let id = number(0) ?? 0, ms = min(60_000, max(0, number(1) ?? 0))
            tasks.append(Task { [finish] in
                try? await Task.sleep(for: .milliseconds(ms))
                if !Task.isCancelled { finish.yield((id, "")) }
            })
            return nil
        case "log":
            if log.count < 200 { log.append("\(text(0)): \(text(1))") }
            return nil
        case "__capture_result":
            if result == nil { result = text(0) }
            return nil
        case "__get_scraper_id": out = scraperID
        case "__get_scraper_settings": out = "{}"
        case "__get_tmdb_api_key": out = request.tmdbKey
        case "__get_call_args":
            out = JSONValue.object(["tmdbId": .string(request.tmdbID), "mediaType": .string(request.isMovie ? "movie" : "tv"),
                                    "season": .optional(request.season), "episode": .optional(request.episode)]).json
        case "__parse_url": out = Self.parse(text(0))
        case "__crypto_get_random_values_hex":
            out = hex { (0..<min(65_536, max(0, number(0) ?? 0))).map { _ in UInt8.random(in: 0...255) } }
        case "__crypto_digest_hex_raw": out = hex { try PluginCrypto.digest(text(0), PluginCrypto.bytes(text(1))) }
        case "__crypto_digest_hex": out = hex { try PluginCrypto.digest(text(0), Array(text(1).utf8)) }
        case "__crypto_hmac_hex_raw": out = hex { try PluginCrypto.hmac(text(0), key: PluginCrypto.bytes(text(1)), PluginCrypto.bytes(text(2))) }
        case "__crypto_hmac_hex": out = hex { try PluginCrypto.hmac(text(0), key: Array(text(1).utf8), Array(text(2).utf8)) }
        case "__crypto_pbkdf2_hex":
            out = hex { try PluginCrypto.pbkdf2(password: PluginCrypto.bytes(text(0)), salt: PluginCrypto.bytes(text(1)),
                                               iterations: number(2) ?? 1000, bits: number(3) ?? 256, text(4)) }
        case "__crypto_aes_encrypt_hex", "__crypto_aes_decrypt_hex":
            out = hex { try PluginCrypto.aes(text(0), key: PluginCrypto.bytes(text(1)), iv: PluginCrypto.bytes(text(2)),
                                            PluginCrypto.bytes(text(3)), encrypt: name.contains("encrypt")) }
        case "__crypto_base64_encode": out = Data(text(0).utf8).base64EncodedString()
        case "__crypto_base64_decode":
            out = Data(base64Encoded: text(0), options: .ignoreUnknownCharacters).map { String(decoding: $0, as: UTF8.self) } ?? ""
        case "__crypto_utf8_to_hex": out = PluginCrypto.hex(Array(text(0).utf8))
        case "__crypto_hex_to_utf8": out = (try? PluginCrypto.bytes(text(0))).map { String(decoding: $0, as: UTF8.self) } ?? ""
        default: out = dom(name, text)
        }
        return out.map { JSONValue.string($0).json }
    }

    private static func parse(_ text: String) -> String {
        guard let c = URLComponents(string: text) ?? text.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed)
            .flatMap(URLComponents.init(string:)), let scheme = c.scheme?.lowercased(), let host = c.host else {
            return JSONValue.object(["protocol": "", "host": "", "hostname": "", "port": "", "pathname": "/", "search": "", "hash": ""]).json
        }
        let port = c.port.flatMap { (scheme == "https" && $0 == 443) || (scheme == "http" && $0 == 80) ? nil : String($0) }
        return JSONValue.object([
            "protocol": .string(scheme + ":"), "host": .string(host + (port.map { ":" + $0 } ?? "")), "hostname": .string(host),
            "port": .string(port ?? ""), "pathname": .string(c.percentEncodedPath.isEmpty ? "/" : c.percentEncodedPath),
            "search": .string(c.percentEncodedQuery.map { "?" + $0 } ?? ""), "hash": .string(c.percentEncodedFragment.map { "#" + $0 } ?? ""),
        ]).json
    }

    // MARK: HTML

    private func dom(_ name: String, _ text: (Int) -> String) -> String? {
        switch name {
        case "__cheerio_load":
            counter += 1
            let id = "doc\(counter)"
            documents[id] = (try? SwiftSoup.parse(text(0))) ?? Document("")
            documentOrder.append(id)
            while documentOrder.count > 8 {
                let old = documentOrder.removeFirst()
                documents[old] = nil
                elements = elements.filter { !$0.key.hasPrefix(old + ":") }
            }
            return id
        case "__cheerio_select":
            guard !text(1).isEmpty, let found = try? documents[text(0)]?.select(Self.selector(text(1))) else { return "[]" }
            return keep(found.array(), text(0))
        case "__cheerio_find":
            guard let element = elements[text(1)], let found = try? element.select(Self.selector(text(2))) else { return "[]" }
            return keep(found.array().filter { $0 !== element }, text(0))
        case "__cheerio_text":
            return text(1).split(separator: ",").compactMap { try? elements[String($0)]?.text() }.joined(separator: " ")
        case "__cheerio_html":
            return (text(1).isEmpty ? try? documents[text(0)]?.html() : try? elements[text(1)]?.html()) ?? ""
        case "__cheerio_inner_html": return (try? elements[text(1)]?.html()) ?? ""
        case "__cheerio_attr":
            let value = (try? elements[text(1)]?.attr(text(2))) ?? ""
            return value.isEmpty ? "__UNDEFINED__" : value
        case "__cheerio_next": return sibling(try? elements[text(1)]?.nextElementSibling(), text(0))
        case "__cheerio_prev": return sibling(try? elements[text(1)]?.previousElementSibling(), text(0))
        default: return nil
        }
    }

    private func keep(_ found: [Element], _ document: String) -> String {
        JSONValue.array(found.prefix(5_000).map { .string(remember($0, document)) }).json
    }

    private func remember(_ element: Element, _ document: String) -> String {
        counter += 1
        let id = "\(document):\(counter)"
        elements[id] = element
        return id
    }

    private func sibling(_ element: Element??, _ document: String) -> String {
        guard let element = element ?? nil else { return "__NONE__" }
        return remember(element, document)
    }

    /// `:contains("x")` to `:contains(x)`, as the parser wants it.
    private static func selector(_ text: String) -> String {
        text.replacingOccurrences(of: #":contains\(["']([^"']+)["']\)"#, with: ":contains($1)", options: .regularExpression)
    }
}

/// The only way out for a plugin: plain web requests to public addresses,
/// with no cookies or saved sign-ins.
public final class PluginNet: Sendable {
    struct Call: Sendable {
        var url: String
        var method: String
        var headers: String
        var bodyKind: String
        var body: String
        var follows: Bool
    }

    private static let maxBytes = 12 << 20
    public static let shared = PluginNet(allowsPrivate: false)
    private let following: URLSession
    private let manual: URLSession
    /// Tests reach a local server.
    private let allowsPrivate: Bool

    init(allowsPrivate: Bool) {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 55
        following = URLSession(configuration: config, delegate: Redirects(follows: true, allowsPrivate: allowsPrivate), delegateQueue: nil)
        manual = URLSession(configuration: config, delegate: Redirects(follows: false, allowsPrivate: allowsPrivate), delegateQueue: nil)
        self.allowsPrivate = allowsPrivate
    }

    func send(_ call: Call) async -> String {
        func failure(_ text: String) -> String {
            JSONValue.object(["ok": false, "status": 0, "statusText": .string(text), "url": .string(call.url), "body": "",
                              "bodyBase64": "", "headers": [:]]).json
        }
        guard let url = URL(string: call.url) ?? call.url.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed)
            .flatMap(URL.init(string:)), allows(url) else { return failure("This address isn't allowed.") }
        var request = URLRequest(url: url)
        request.httpMethod = call.method.isEmpty ? "GET" : call.method
        for (name, value) in JSONValue(text: call.headers)?.object ?? [:] {
            if let value = value.text { request.setValue(value, forHTTPHeaderField: name) }
        }
        if request.value(forHTTPHeaderField: "User-Agent") == nil {
            request.setValue("Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 \(AddonClient.userAgent)", forHTTPHeaderField: "User-Agent")
        }
        switch call.bodyKind {
        case "text": request.httpBody = Data(call.body.utf8)
        case "base64": request.httpBody = Data(base64Encoded: call.body)
        default: break
        }
        do {
            let (data, response) = try await (call.follows ? following : manual).data(for: request)
            guard let http = response as? HTTPURLResponse else { return failure("No answer") }
            guard data.count <= Self.maxBytes else { return failure("The answer is too large.") }
            var headers: [String: JSONValue] = [:]
            for (name, value) in http.allHeaderFields { headers["\(name)".lowercased()] = .string(String("\(value)".prefix(8192))) }
            return JSONValue.object([
                "ok": .bool((200..<300).contains(http.statusCode)), "status": .int(http.statusCode), "statusText": "",
                "url": .string(http.url?.absoluteString ?? call.url), "body": .string(String(decoding: data, as: UTF8.self)),
                "bodyBase64": .string(data.base64EncodedString()), "headers": .object(headers),
            ]).json
        } catch {
            return failure("Fetch failed")
        }
    }

    /// Checks every hop, so a public address can't lead into the home network.
    private final class Redirects: NSObject, URLSessionTaskDelegate {
        let follows: Bool
        let allowsPrivate: Bool

        init(follows: Bool, allowsPrivate: Bool) {
            self.follows = follows
            self.allowsPrivate = allowsPrivate
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            let allowed = follows && request.url.map { allowsPrivate || PluginNet.isPublic($0) } == true
            completionHandler(allowed ? request : nil)
        }
    }

    private func allows(_ url: URL) -> Bool { allowsPrivate || Self.isPublic(url) }

    /// False for this device, the home network and Tailscale, so a plugin
    /// can't reach Jellyfin, the router or anything beside them.
    static func isPublic(_ url: URL) -> Bool {
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? ""), var host = url.host?.lowercased(), !host.isEmpty else { return false }
        host = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        while host.hasSuffix(".") { host.removeLast() }
        if host.contains(":") {
            return !(host == "::" || host == "::1" || host.hasPrefix("fe8") || host.hasPrefix("fe9") || host.hasPrefix("fea") || host.hasPrefix("feb")
                || host.hasPrefix("fc") || host.hasPrefix("fd") || host.hasPrefix("::ffff:"))
        }
        // a bare name is a device on the local network.
        guard host.contains("."), !host.hasSuffix(".local"), !host.hasSuffix(".lan"), !host.hasSuffix(".home"), !host.hasSuffix(".internal"),
              !host.hasSuffix(".home.arpa"), !host.hasSuffix(".ts.net"), !host.hasSuffix(".localhost") else { return false }
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        // numbers only, in any form the system would read as an address.
        guard parts.allSatisfy({ Int($0) != nil || $0.hasPrefix("0x") }) else { return true }
        let n = parts.compactMap { Int($0) }
        guard parts.count == 4, n.count == 4, parts.allSatisfy({ $0 == "0" || !$0.hasPrefix("0") }) else { return false }
        return !(n[0] == 0 || n[0] == 10 || n[0] == 127 || n[0] >= 224 || (n[0] == 100 && (64...127).contains(n[1]))
            || (n[0] == 169 && n[1] == 254) || (n[0] == 172 && (16...31).contains(n[1])) || (n[0] == 192 && n[1] == 168))
    }
}
