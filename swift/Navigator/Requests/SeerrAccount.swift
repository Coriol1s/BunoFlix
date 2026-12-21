import Foundation
import NavigatorKit
import Observation

/// The connected Seerr server, if any. The session lives in the Keychain
/// under its own account, apart from the Jellyfin one. Signing out of
/// Jellyfin in Settings disconnects it too, as on the web.
@MainActor
@Observable
final class SeerrAccount {
    private(set) var session: SeerrSession?
    /// Goes up when the connection changes, so open title pages read their
    /// request state again.
    private(set) var revision = 0

    @ObservationIgnored let client: SeerrClient
    @ObservationIgnored private let keychain: KeychainStore

    init(keychain: KeychainStore = KeychainStore(account: "seerr"), client: SeerrClient = SeerrClient()) {
        self.keychain = keychain
        self.client = client
        session = try? keychain.load(SeerrSession.self)
    }

    /// Checks the address and credentials, then keeps the session.
    func connect(_ input: SeerrConnectInput) async throws {
        let connected = try await client.connect(input)
        try keychain.save(connected)
        session = connected
        revision += 1
    }

    /// Forgets the connection on this device, and ends the account session
    /// on the server when it answers. An API key stays valid there.
    func disconnect() throws {
        let previous = session
        try keychain.delete()
        session = nil
        revision += 1
        guard let previous else { return }
        let client = client
        Task { try? await client.signOut(previous) }
    }

    /// The server's host, as Settings shows it.
    var host: String? {
        guard let server = session?.server else { return nil }
        return URL(string: server)?.host() ?? server
    }
}
