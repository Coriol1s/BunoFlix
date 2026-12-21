import NavigatorKit
import Observation

/// One title page's request state on the connected Seerr server.
@MainActor
@Observable
final class SeerrTitleModel {
    /// Nil hides the Request pill: not connected, the title has no TMDB ID,
    /// or Seerr did not answer. A page does not show Seerr's errors; Settings
    /// is where a lost sign-in is fixed.
    private(set) var status: SeerrTitleStatus?
    private(set) var isSending = false
    /// What went wrong sending a request, until the next try.
    var errorMessage: String?

    /// The TMDB ID found for the title, kept so each return to the
    /// foreground reads the state without another lookup.
    @ObservationIgnored private var resolved: (key: String, tmdbID: Int)?

    /// Whether the title page shows the Request pill. A title that is all
    /// on the server has nothing left to request.
    var isVisible: Bool { status.map { $0.state != .available } ?? false }

    /// Reads the title's state from Seerr. Without a connection the pill goes away.
    func refresh(account: SeerrAccount?, metadata: MetadataClient, title: CatalogTitle, type: SeerrMediaType) async {
        guard let session = account?.session else {
            status = nil
            return
        }
        guard let tmdbID = await tmdbID(for: title, metadata: metadata) else {
            status = nil
            return
        }
        do {
            let next = try await account?.client.titleStatus(session, type: type, tmdbID: tmdbID)
            guard !Task.isCancelled else { return }
            status = next
        } catch {
            guard !Task.isCancelled else { return }
            status = nil
        }
    }

    /// Sends a request and reads the state again. Returns whether it went through.
    func send(account: SeerrAccount?, title: CatalogTitle, metadata: MetadataClient, type: SeerrMediaType, seasons: [Int] = []) async -> Bool {
        guard !isSending, let session = account?.session, let tmdbID = await tmdbID(for: title, metadata: metadata) else { return false }
        isSending = true
        errorMessage = nil
        defer { isSending = false }
        do {
            try await account?.client.request(session, type: type, tmdbID: tmdbID, seasons: seasons,
                                              userID: Int(BunoConfig.shared.seerrUserId.bunoTrim))
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
        // the new state decides the pill; a failed read leaves the old one
        if let next = try? await account?.client.titleStatus(session, type: type, tmdbID: tmdbID) { status = next }
        return true
    }

    /// BunoFlix: the request sheet needs the TMDB ID too.
    func resolveTMDBID(for title: CatalogTitle, metadata: MetadataClient) async -> Int? {
        await tmdbID(for: title, metadata: metadata)
    }

    private func tmdbID(for title: CatalogTitle, metadata: MetadataClient) async -> Int? {
        let key = "\(title.kind)-\(title.id)-\(title.tmdbID ?? 0)"
        if let resolved, resolved.key == key { return resolved.tmdbID }
        guard let id = await metadata.tmdbID(for: title) else { return nil }
        resolved = (key, id)
        return id
    }
}
