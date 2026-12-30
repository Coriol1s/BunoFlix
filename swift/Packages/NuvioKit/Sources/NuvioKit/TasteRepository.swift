import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Keeps the taste log in a private GitHub repository, so devices learn as
/// one without a home server.
public struct TasteRepository: Sendable {
    public enum Failure: LocalizedError, Equatable {
        case notSetUp, badName, badToken, notFound, isPublic, readOnly, conflict, unreachable
        case status(Int)

        public var errorDescription: String? {
            switch self {
            case .notSetUp: "Add the repository and its token first."
            case .badName: "Write the repository as owner/name."
            case .badToken: "GitHub didn't accept the token."
            case .notFound: "The token can't see that repository."
            case .isPublic: "That repository is public. Make it private first."
            case .readOnly: "The token needs the Contents permission set to Read and write."
            case .conflict: "Another device saved at the same moment."
            case .unreachable: "GitHub didn't answer."
            case let .status(code): "GitHub answered with an error (\(code))."
            }
        }
    }

    public var repository: String
    public var token: String
    private let web: URLSession
    private let base: String

    public init(repository: String, token: String, web: URLSession = .shared, base: String = "https://api.github.com") {
        var name = repository.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["https://github.com/", "http://github.com/", "github.com/"] where name.hasPrefix(prefix) { name.removeFirst(prefix.count) }
        if name.hasSuffix("/") { name.removeLast() }
        if name.hasSuffix(".git") { name.removeLast(4) }
        self.repository = name
        self.token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        self.web = web
        self.base = base
    }

    public var isSetUp: Bool { !repository.isEmpty && !token.isEmpty }

    private func send(_ path: String, method: String = "GET", body: JSONValue? = nil) async throws -> (Int, JSONValue) {
        guard isSetUp else { throw Failure.notSetUp }
        guard repository.range(of: #"^[A-Za-z0-9-]+/[A-Za-z0-9._-]+$"#, options: .regularExpression) != nil,
              let url = URL(string: "\(base)/repos/\(repository)\(path)") else { throw Failure.badName }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.httpMethod = method
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue(AddonClient.userAgent, forHTTPHeaderField: "User-Agent")
        request.httpBody = body?.data
        guard let (data, response) = try? await web.data(for: request) else {
            try Task.checkCancellation()
            throw Failure.unreachable
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401 { throw Failure.badToken }
        return (status, JSONValue(data: data) ?? .null)
    }

    /// Checks the token, and that the repository is private.
    public func check() async throws {
        let (status, repo) = try await send("")
        switch status {
        case 200: break
        case 403, 404: throw Failure.notFound
        default: throw Failure.status(status)
        }
        guard repo["private"]?.bool == true else { throw Failure.isPublic }
        if let push = repo["permissions"]?["push"]?.bool, !push { throw Failure.readOnly }
    }

    /// The saved log and its version, or nil before the first save.
    public func read(_ file: String) async throws -> (text: String, version: String)? {
        let (status, j) = try await send("/contents/\(file)")
        if status == 404 { return nil }
        guard status == 200, let version = j["sha"]?.text else { throw Failure.status(status) }
        if let content = j["content"]?.text, let data = Data(base64Encoded: content, options: .ignoreUnknownCharacters), !data.isEmpty {
            return (String(decoding: data, as: UTF8.self), version)
        }
        // files over a megabyte come without their content.
        let (blobStatus, blob) = try await send("/git/blobs/\(version)")
        guard blobStatus == 200, let content = blob["content"]?.text,
              let data = Data(base64Encoded: content, options: .ignoreUnknownCharacters) else { throw Failure.status(blobStatus) }
        return (String(decoding: data, as: UTF8.self), version)
    }

    /// Saves over `version`. Throws `conflict` when another device saved first.
    public func write(_ file: String, _ text: String, over version: String?) async throws {
        var body: [String: JSONValue] = ["message": "Update taste", "content": .string(Data(text.utf8).base64EncodedString())]
        if let version { body["sha"] = .string(version) }
        let (status, _) = try await send("/contents/\(file)", method: "PUT", body: .object(body))
        switch status {
        case 200, 201: return
        case 409, 422: throw Failure.conflict
        case 403, 404: throw Failure.readOnly
        default: throw Failure.status(status)
        }
    }

    /// `taste-coriolis.json`, one per person.
    public static func file(for user: String) -> String {
        let safe = user.lowercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
        return "taste-\(safe.isEmpty ? "me" : safe).json"
    }
}
