import Foundation
import Get
import JellyfinAPI

/// A Jellyfin server found behind what the user typed, before sign-in.
public struct ResolvedServer: Equatable, Sendable {
    public var url: URL
    public var name: String?

    public init(url: URL, name: String?) {
        self.url = url
        self.name = name
    }
}

// MARK: Finding the server

extension JellyfinService {
    /// Tries each address candidate with `GetPublicSystemInfo` and returns
    /// the first that answers as a Jellyfin server.
    public static func resolveServer(address: String, deviceID: String, clientInfo: ClientInfo) async throws -> ResolvedServer {
        let candidates = ServerAddress.candidates(for: address)
        guard !candidates.isEmpty else { throw ServiceError.invalidAddress }
        for url in candidates {
            try Task.checkCancellation()
            let probe = makeClient(url: url, token: nil, deviceID: deviceID, info: clientInfo)
            if let info = try? await probe.send(Paths.getPublicSystemInfo).value, info.id != nil {
                return ResolvedServer(url: url, name: info.serverName)
            }
        }
        try Task.checkCancellation()
        throw ServiceError.serverUnreachable
    }
}

// MARK: Quick Connect sign-in

extension JellyfinService {
    /// True when the server has Quick Connect turned on. Any failure reads
    /// as off, so the app never offers an action that cannot work.
    public static func isQuickConnectEnabled(on server: ResolvedServer, deviceID: String, clientInfo: ClientInfo) async -> Bool {
        let client = makeClient(url: server.url, token: nil, deviceID: deviceID, info: clientInfo)
        return await quickConnectEnabled(client)
    }

    /// Asks the server for a new code. The device ID must stay the same for
    /// the whole sign-in, because the server ties the code to it.
    public static func initiateQuickConnect(on server: ResolvedServer, deviceID: String, clientInfo: ClientInfo) async throws -> QuickConnectCode {
        let client = makeClient(url: server.url, token: nil, deviceID: deviceID, info: clientInfo)
        let result = try await quickConnectCall(.initiate) { try await client.send(Paths.initiateQuickConnect).value }
        guard let code = result.code, let secret = result.secret, !code.isEmpty, !secret.isEmpty else {
            throw QuickConnectError.rejected
        }
        return QuickConnectCode(code: code, secret: secret)
    }

    /// Whether a signed-in device has approved the code yet.
    public static func quickConnectState(_ code: QuickConnectCode, on server: ResolvedServer, deviceID: String, clientInfo: ClientInfo) async throws -> QuickConnectState {
        let client = makeClient(url: server.url, token: nil, deviceID: deviceID, info: clientInfo)
        let result = try await quickConnectCall(.poll) { try await client.send(Paths.getQuickConnectState(secret: code.secret)).value }
        return QuickConnectState(authenticated: result.isAuthenticated)
    }

    /// Trades an approved code for a session, the same session password
    /// sign-in returns.
    public static func authenticateWithQuickConnect(_ code: QuickConnectCode, on server: ResolvedServer, deviceID: String, clientInfo: ClientInfo) async throws -> StoredSession {
        let client = makeClient(url: server.url, token: nil, deviceID: deviceID, info: clientInfo)
        let body = QuickConnectDto(secret: code.secret)
        let result = try await quickConnectCall(.authenticate) { try await client.send(Paths.authenticateWithQuickConnect(body)).value }
        guard let token = result.accessToken, let user = result.user, let userID = user.id else {
            throw QuickConnectError.rejected
        }
        return StoredSession(
            server: server.url,
            serverName: server.name,
            userID: userID,
            userName: user.name ?? "",
            accessToken: token,
            deviceID: deviceID
        )
    }
}

// MARK: Authorizing another device

extension JellyfinService {
    /// True when this server has Quick Connect turned on.
    public func isQuickConnectEnabled() async -> Bool {
        await Self.quickConnectEnabled(client)
    }

    /// Approves the device that shows `code`, for the signed-in user.
    public func authorizeQuickConnect(code input: String) async throws {
        let code = QuickConnect.normalizedCode(input)
        guard code.count == QuickConnect.codeLength else { throw QuickConnectError.incompleteCode }
        let data = try await Self.quickConnectCall(.authorize) {
            try await client.send(Paths.authorizeQuickConnect(code: code, userID: session.userID)).value
        }
        // The server answers `true` when it approved the request.
        if let approved = try? JSONDecoder().decode(Bool.self, from: data), !approved {
            throw QuickConnectError.unknownCode
        }
    }
}

// MARK: Shared

extension JellyfinService {
    static func quickConnectEnabled(_ client: JellyfinClient) async -> Bool {
        guard let data = try? await client.send(Paths.getQuickConnectEnabled).value else { return false }
        return (try? JSONDecoder().decode(Bool.self, from: data)) ?? false
    }

    /// Runs one Quick Connect call and turns its failure into a
    /// `QuickConnectError`. Cancellation passes through unchanged.
    static func quickConnectCall<T>(_ step: QuickConnectError.Step, _ call: () async throws -> T) async throws -> T {
        do {
            return try await call()
        } catch let error as CancellationError {
            throw error
        } catch let error as QuickConnectError {
            throw error
        } catch let APIError.unacceptableStatusCode(status) {
            throw QuickConnectError.forStatus(status, at: step)
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch {
            if Task.isCancelled { throw CancellationError() }
            throw QuickConnectError.forTransport(error) ?? .rejected
        }
    }
}
