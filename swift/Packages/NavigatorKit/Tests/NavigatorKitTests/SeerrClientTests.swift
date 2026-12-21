import Foundation
@testable import NavigatorKit
import Testing

struct SeerrClientTests {
    private static let version = #"{"version":"2.7.0"}"#
    private static let user = #"{"id":7,"displayName":"Demo","permissions":32}"#
    private static let cookie = "connect.sid=s%3Aabc.def; Path=/; Expires=Fri, 01 Jan 2027 00:00:00 GMT; HttpOnly"

    @Test func signingInKeepsTheSessionCookie() async throws {
        let stub = SeerrStub { request in
            switch request.url?.path {
            case "/api/v1/status": (200, [:], Self.version)
            case "/api/v1/auth/jellyfin": (200, ["Set-Cookie": Self.cookie], Self.user)
            default: (200, [:], "{}")
            }
        }
        let client = SeerrClient(session: stub.session)
        let session = try await client.connect(.account(server: "\(stub.host)/", username: "demo", password: "demo"))
        // the cookie value stays as the server wrote it, without its attributes
        #expect(session.secret == "s%3Aabc.def")
        #expect(session.method == .account)
        #expect(session.server == "http://\(stub.host)")
        #expect(session.userId == 7)
        #expect(session.userName == "Demo")
        #expect(session.permissions == 32)

        try await client.request(session, type: .movie, tmdbID: 603)
        let sent = try #require(stub.requests.last)
        #expect(sent.url?.path == "/api/v1/request")
        #expect(sent.value(forHTTPHeaderField: "Cookie") == "connect.sid=s%3Aabc.def")
        #expect(sent.value(forHTTPHeaderField: "X-Api-Key") == nil)
        #expect(sent.httpMethod == "POST")
        #expect(try stub.body(of: sent) == ["mediaType": "movie", "mediaId": 603])
    }

    @Test func aRejectedJellyfinSignInFallsBackToLocalForEmails() async throws {
        let stub = SeerrStub { request in
            switch request.url?.path {
            case "/api/v1/status": (200, [:], Self.version)
            case "/api/v1/auth/local": (200, ["Set-Cookie": Self.cookie], Self.user)
            default: (401, [:], #"{"message":"Unauthorized"}"#)
            }
        }
        let client = SeerrClient(session: stub.session)
        let session = try await client.connect(.account(server: stub.host, username: "demo@example.com", password: "demo"))
        #expect(session.secret == "s%3Aabc.def")
        #expect(stub.requests.compactMap(\.url?.path) == ["/api/v1/status", "/api/v1/auth/jellyfin", "/api/v1/auth/local"])
        let local = try #require(stub.requests.last)
        #expect(try stub.body(of: local) == ["email": "demo@example.com", "password": "demo"])

        // a name with no "@" never tries the local sign-in
        stub.reset()
        await #expect(throws: SeerrError.self) {
            try await client.connect(.account(server: stub.host, username: "demo", password: "wrong"))
        }
        #expect(stub.requests.compactMap(\.url?.path) == ["/api/v1/status", "/api/v1/auth/jellyfin"])
    }

    @Test func apiKeyRequestsSendTheKeyHeader() async throws {
        let stub = SeerrStub { request in
            switch request.url?.path {
            case "/api/v1/status": (200, [:], Self.version)
            case "/api/v1/auth/me": (200, [:], #"{"id":1,"username":"admin","permissions":2}"#)
            default: (200, [:], "{}")
            }
        }
        let client = SeerrClient(session: stub.session)
        let session = try await client.connect(.key(server: stub.host, apiKey: " mock-api-key "))
        #expect(session.method == .key)
        #expect(session.secret == "mock-api-key")
        #expect(session.userName == "admin")
        for request in stub.requests where request.url?.path == "/api/v1/auth/me" {
            #expect(request.value(forHTTPHeaderField: "X-Api-Key") == "mock-api-key")
            #expect(request.value(forHTTPHeaderField: "Cookie") == nil)
        }
        #expect(stub.requests.contains { $0.url?.path == "/api/v1/auth/me" })
        // the key goes only to calls after the server is confirmed
        #expect(stub.requests.first?.value(forHTTPHeaderField: "X-Api-Key") == nil)
    }

    @Test func aDuplicateRequestReadsAsAlreadyRequested() async throws {
        let stub = SeerrStub { _ in (409, [:], #"{"message":"Request for this media already exists."}"#) }
        let client = SeerrClient(session: stub.session)
        let session = SeerrSession(server: "http://\(stub.host)", method: .key, secret: "key", userId: 1, userName: "admin", permissions: 2)
        await #expect(throws: SeerrError("This title is already requested.", status: 409)) {
            try await client.request(session, type: .tv, tmdbID: 1399, seasons: [3])
        }
        let sent = try #require(stub.requests.last)
        #expect(try stub.body(of: sent) == ["mediaType": "tv", "mediaId": 1399, "seasons": [3]])
        await #expect(throws: SeerrError("Choose at least one season")) {
            try await client.request(session, type: .tv, tmdbID: 1399, seasons: [0])
        }
    }

    @Test func aServerWithoutAVersionIsRejected() async throws {
        let stub = SeerrStub { _ in (200, [:], "{}") }
        let client = SeerrClient(session: stub.session)
        await #expect(throws: SeerrError("This address is not a Seerr server.")) {
            try await client.confirmServer(stub.host)
        }
        // the connect form adds what to do next, and sends no credential
        await #expect(throws: SeerrError("This address is not a Seerr server. Check the address.")) {
            try await client.connect(.account(server: stub.host, username: "demo", password: "demo"))
        }
        #expect(stub.requests.compactMap(\.url?.path) == ["/api/v1/status", "/api/v1/status"])
    }

    @Test func titleStatusSkipsSpecials() async throws {
        let details = """
        {"seasons":[{"seasonNumber":0,"name":"Specials","episodeCount":5},
                    {"seasonNumber":1,"name":"Season 1","episodeCount":10},
                    {"seasonNumber":2,"name":"Season 2","episodeCount":10}],
         "mediaInfo":{"status":4,
                      "requests":[{"id":3,"status":1,"is4k":false,"seasons":[{"seasonNumber":2}]}],
                      "seasons":[{"seasonNumber":1,"status":5},{"seasonNumber":2,"status":2}]}}
        """
        let stub = SeerrStub { _ in (200, [:], details) }
        let client = SeerrClient(session: stub.session)
        let session = SeerrSession(server: "http://\(stub.host)", method: .key, secret: "key", userId: 1, userName: "demo", permissions: SeerrPermission.requestMovie)
        let status = try await client.titleStatus(session, type: .tv, tmdbID: 1399)
        #expect(status.seasons?.map(\.seasonNumber) == [1, 2])
        #expect(status.seasons?.map(\.state) == [.available, .pending])
        #expect(status.state == .partial)
        // a movie-only requester cannot request a show
        #expect(!status.canRequest)
        #expect(status.url == "http://\(stub.host)/tv/1399")
        // every open season is already requested, so the title reads as requested
        #expect(status.displayState(for: .tv) == .pending)
        #expect(stub.requests.last?.url?.path == "/api/v1/tv/1399")
    }
}

/// Answers Seerr requests for one test. Each stub has its own host name, so tests
/// that run together never see each other's requests.
private final class SeerrStub: @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest) -> (Int, [String: String], String)

    private static let lock = NSLock()
    nonisolated(unsafe) private static var stubs: [String: SeerrStub] = [:]

    let host = "seerr-\(UUID().uuidString.prefix(8).lowercased()).test"
    private let handler: Handler
    private var log: [URLRequest] = []

    init(_ handler: @escaping Handler) {
        self.handler = handler
        Self.lock.withLock { Self.stubs[host] = self }
    }

    deinit { Self.lock.withLock { _ = Self.stubs.removeValue(forKey: host) } }

    var requests: [URLRequest] { Self.lock.withLock { log } }
    func reset() { Self.lock.withLock { log = [] } }

    var session: URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SeerrStubProtocol.self]
        return URLSession(configuration: configuration)
    }

    /// The JSON body a request carried. URLSession hands a protocol the body as a stream.
    func body(of request: URLRequest) throws -> NSDictionary {
        var data = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                data.append(buffer, count: count)
            }
        }
        return try #require(JSONSerialization.jsonObject(with: data) as? NSDictionary)
    }

    fileprivate static func answer(_ request: URLRequest) -> (Int, [String: String], String)? {
        lock.withLock {
            guard let host = request.url?.host(), let stub = stubs[host] else { return nil }
            stub.log.append(request)
            return stub.handler(request)
        }
    }
}

private final class SeerrStubProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let (status, headers, body) = SeerrStub.answer(request),
              let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
