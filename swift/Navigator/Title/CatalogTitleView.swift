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
        if model.nuvioMode {
            // the catalog page, with the library's copy offered beside it.
            TitleScreen(catalog: entry, access: .nuvio, artwork: artwork, libraryItem: libraryItem) {}
                .task(id: model.service.map { ObjectIdentifier($0) }) { await resolveLibraryItem() }
        } else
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
        if model.nuvioMode {
            guard AddonTitles.isIMDb(entry.title.id), let service = model.service,
                  case let .available(id)? = try? await service.libraryAvailability(for: entry),
                  let item = try? await service.loadItem(id: id), !Task.isCancelled else { return }
            libraryItem = item
            return
        }
        guard let service = model.service else {
            availability = nil
            failed = false
            return
        }
        failed = false
        availability = nil
        for attempt in 0..<2 {
            if let found = try? await service.libraryAvailability(for: entry), found != .unknown {
                guard case let .available(id) = found else {
                    if !Task.isCancelled { availability = found }
                    return
                }
                if let item = try? await service.loadItem(id: id) {
                    if !Task.isCancelled { libraryItem = item }
                    return
                }
            }
            guard !Task.isCancelled else { return }
            guard attempt == 0 else { break }
            #if os(iOS)
            // moving to the other address replaces the service, which starts this over.
            await BunoNetwork.shared.recover()
            #endif
            guard !Task.isCancelled else { return }
            try? await Task.sleep(for: .seconds(1))
        }
        if !Task.isCancelled { failed = true }
    }
}
