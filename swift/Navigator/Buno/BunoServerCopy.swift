import Foundation
import NavigatorKit

/// Titles whose details or artwork were changed by hand on the server.
/// Pages usually show the TMDB or Cinemeta copy, which would hide the change,
/// so for these the server's own copy wins.
@MainActor
@Observable
final class BunoServerCopy {
    static let shared = BunoServerCopy()
    private static let key = "bunoflix.admin.serverCopy"

    /// Item ID to what changed ("Metadata", "Primary", "Backdrop"...) and when.
    private var changes: [String: [String: Double]]

    private init() {
        changes = UserDefaults.standard.dictionary(forKey: Self.key) as? [String: [String: Double]] ?? [:]
    }

    func mark(_ id: String, _ what: String) {
        changes[id, default: [:]][what] = Date().timeIntervalSince1970.rounded()
        UserDefaults.standard.set(changes, forKey: Self.key)
    }

    /// A new match replaces everything, so the provider's copy is right again.
    func clear(_ id: String) {
        guard changes[id] != nil else { return }
        changes[id] = nil
        UserDefaults.standard.set(changes, forKey: Self.key)
    }

    /// The title page draws the server's details, backdrop and logo.
    func ownsPage(_ id: String) -> Bool {
        guard let changed = changes[id] else { return false }
        return changed["Metadata"] != nil || changed["Backdrop"] != nil || changed["Logo"] != nil
    }

    /// The server's poster, when it was picked by hand.
    func poster(_ id: String, service: JellyfinService?, pixels: CGFloat) -> URL? {
        guard let stamp = changes[id]?["Primary"], let service else { return nil }
        var parts = URLComponents(url: service.session.server.appending(path: "Items/\(id)/Images/Primary"), resolvingAgainstBaseURL: false)
        parts?.queryItems = [
            URLQueryItem(name: "maxWidth", value: String(ArtworkSize.tier(forPixels: pixels))),
            URLQueryItem(name: "quality", value: "90"),
            // a new address after each change, so the old picture is not read from the cache.
            URLQueryItem(name: "v", value: String(Int(stamp))),
        ]
        return parts?.url
    }
}
