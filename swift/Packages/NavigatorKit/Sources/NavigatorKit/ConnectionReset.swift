import Foundation

/// Remembers the URLSession a Jellyfin client made for itself, which the
/// client keeps private, so its connections can be dropped.
final class SessionHolder: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private weak var held: URLSession?

    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
        lock.withLock { held = session }
    }

    var session: URLSession? { lock.withLock { held } }
}

/// Makes the next requests open new connections.
///
/// After a VPN or Wi-Fi change an open connection can be dead without either
/// side saying so. URLSession keeps sending new requests down it, and each
/// one waits for its time limit, so every page looks stuck until the app
/// restarts. Requests already running are left alone.
public enum ConnectionReset {
    public static func run(service: JellyfinService?, others: [URLSession] = []) {
        let sessions = [URLSession.shared, CatalogHTTP.providerSession, SeerrClient.defaultSession, service?.connection.session].compactMap { $0 } + others
        for session in sessions { session.flush {} }
    }
}
