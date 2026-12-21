import NavigatorKit
import SwiftUI

// parity: title.catalog
/// A Search or catalog title. It need not be in the library, and there
/// need not be a signed-in server.
///
/// A title the signed-in library has gets the library title page, as
/// mobile's Search does. Every other title gets the same page from the
/// public catalog: signed out, Play offers sign in; signed in, it says the
/// library does not have the title.
struct CatalogTitleView: View {
    @Environment(AppModel.self) private var model

    let entry: CatalogEntry
    /// The card's art. The library page that replaces the catalog page keeps
    /// it, so the backdrop and logo do not go blank and load again.
    let artwork: TitleArtwork

    @State private var availability: LibraryAvailability?
    @State private var libraryItem: MediaItem?
    @State private var failed = false
    @State private var attempt = 0
    /// The logo the catalog page shows, often the provider's, which arrives
    /// after the card's art.
    @State private var shownLogo: URL?

    var body: some View {
        // A title prefetching already found in the library opens as the
        // library page from the first frame.
        if let libraryItem = libraryItem ?? TitlePrefetch.shared.libraryItem(for: entry.title, service: model.service) {
            // The library page keeps the logo on screen instead of starting
            // over from the server's logo, which would blink and resize.
            TitleScreen(item: libraryItem, artwork: handoff)
        } else {
            TitleScreen(catalog: entry, access: access, artwork: artwork, onLogo: { shownLogo = $0 }) { attempt += 1 }
                .task(id: "\(model.service.map { ObjectIdentifier($0).hashValue } ?? 0)-\(attempt)") {
                    await resolveLibraryItem()
                }
        }
    }

    private var handoff: TitleArtwork {
        var handoff = artwork
        if let shownLogo { handoff.logo = shownLogo }
        return handoff
    }

    private var access: CatalogAccess {
        guard model.service != nil else { return .signedOut }
        if failed { return .unknown }
        switch availability {
        case .missing?: return .missing
        case .unknown?: return .unknown
        case .available?, nil: return .checking
        }
    }

    private func resolveLibraryItem() async {
        guard let service = model.service else {
            availability = nil
            failed = false
            return
        }
        failed = false
        availability = nil
        do {
            let found = try await service.libraryAvailability(for: entry)
            try Task.checkCancellation()
            availability = found
            guard case let .available(id) = found else { return }
            let item = try await service.loadItem(id: id)
            try Task.checkCancellation()
            libraryItem = item
        } catch {
            if !Task.isCancelled { failed = true }
        }
    }
}
