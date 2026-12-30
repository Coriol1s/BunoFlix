#if os(iOS)
import NavigatorKit
import SwiftUI

/// What a held title card offers: Go to and Play for a title, Go to
/// Collection for a box set, which has nothing of its own to play.
struct TitleCardTarget {
    /// The title Play resolves and the Go to label names, or nil for a collection.
    var item: MediaItem?
    /// A Search, catalog or Library title: Play checks that the server has it.
    var catalog: CatalogEntry?
    /// The art the player's loading screen shows.
    var artworkTitle: CatalogTitle?

    static let collection = TitleCardTarget(item: nil)
}

// parity: home.continue-watching-menu
/// Press and hold on a title card (`mobile/DESIGN.md`, "Press and hold").
/// The system lifts the card onto the plate, with Go to and Play under it.
/// Poster cards on Home, Search and title pages and every Library cell use
/// this one modifier, so a hold looks and works the same on all of them.
struct TitleCardMenu<Preview: View>: ViewModifier {
    @Environment(AppModel.self) private var model
    @Environment(AppRouter.self) private var router
    @Environment(HapticsService.self) private var haptics
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    let target: TitleCardTarget
    let cornerRadius: CGFloat
    var onOpen: (() -> Void)?
    let open: () -> Void
    let preview: Preview

    @State private var resolving = false
    @State private var playError: String?
    @State private var showsSignIn = false

    func body(content: Content) -> some View {
        content
            .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .contextMenu {
                menu
            } preview: {
                // mobile lifts the card and its caption onto a plate.
                preview
                    .padding(14)
                    .background(Palette.card, in: RoundedRectangle(cornerRadius: Radius.plate))
            }
            // made only when there is something to show: an alert and a sheet
            // on every card slowed each row as it scrolled in.
            .background {
                if playError != nil || showsSignIn { notices }
            }
    }

    private var notices: some View {
        Color.clear
            .alert("Could not start playback", isPresented: Binding(
                get: { playError != nil },
                set: { if !$0 { playError = nil } }
            )) {
                Button("OK") { playError = nil }
            } message: {
                Text(playError ?? "")
            }
            .sheet(isPresented: $showsSignIn) {
                SignInView(presentation: horizontalSizeClass == .regular ? .dialog : .sheet)
            }
            .onChange(of: model.phase) {
                if model.phase == .signedIn { showsSignIn = false }
            }
    }

    @ViewBuilder private var menu: some View {
        Button(action: open) {
            Label(detailsLabel, systemImage: "info.circle")
        }
        .accessibilityIdentifier("poster-menu-details")

        if target.item != nil {
            Button {
                Task { await play() }
            } label: {
                Label("Play", systemImage: "play.fill")
            }
            .disabled(resolving)
            .accessibilityIdentifier("poster-menu-play")
        }

        if let item = target.item, let tmdb = target.catalog?.title.tmdbID ?? target.artworkTitle?.tmdbID {
            let kindKey = item.kind == .series ? "tv" : "movie"
            let catKind: CatalogKind = item.kind == .series ? .series : .movie
            Divider()
            if BunoConfig.shared.traktSignedIn {
                Button {
                    haptics.play(.selection)
                    Task {
                        let ok = await BunoRows.addToTraktWatchlist(kind: catKind, tmdbID: tmdb)
                        haptics.play(ok ? .impact : .failure)
                    }
                } label: {
                    Label("Add to Trakt Watchlist", systemImage: "bookmark.fill")
                }
                .accessibilityIdentifier("poster-menu-trakt-watchlist")
            }
            Button(role: .destructive) {
                haptics.play(.remove)
                BunoTaste.shared.recordDismiss("\(kindKey):\(tmdb)")
                model.homeStore.refreshExtraSections()
            } label: {
                Label("Not Interested", systemImage: "hand.thumbsdown")
            }
            .accessibilityIdentifier("poster-menu-not-interested")
        }
    }

    private var detailsLabel: LocalizedStringKey {
        switch target.item?.kind {
        case .movie?: "Go to Movie"
        case .series?: "Go to Series"
        case .episode?: "Go to Episode"
        case nil: "Go to Collection"
        }
    }

    private func play() async {
        guard !resolving, let item = target.item else { return }
        if model.nuvioMode, target.catalog != nil || !NuvioCatalog.isLibraryID(item.id) {
            haptics.play(.impact)
            resolving = true
            defer { resolving = false }
            let shown = target.catalog?.title.mediaSummary ?? item
            guard let playable = await NuvioCatalog.playTarget(shown, metadata: model.metadataSettings.client) else {
                playError = "Couldn't find an episode to play."
                return
            }
            onOpen?()
            router.open(.player(playable, artwork: (target.catalog?.title ?? target.artworkTitle).map { PlayerArtwork.catalog($0) }))
            return
        }
        guard let service = model.service else {
            onOpen?()
            showsSignIn = true
            return
        }
        haptics.play(.impact)
        resolving = true
        defer { resolving = false }
        do {
            let libraryItem: MediaItem
            if let catalog = target.catalog {
                // search cards carry catalog ids even when the server has the title.
                switch try await service.libraryAvailability(for: catalog) {
                case let .available(id):
                    libraryItem = CatalogEntry(title: catalog.title, libraryItemID: id).homeItem
                case .missing:
                    if model.service?.session == service.session { playError = "Not in your Jellyfin library" }
                    return
                case .unknown:
                    throw JellyfinService.ServiceError.noPlayableSource
                }
            } else {
                libraryItem = item
            }
            let playTarget = try await service.playTarget(for: libraryItem)
            guard model.service?.session == service.session else { return }
            // the player reads the current resume position as it opens the default version.
            // the cached candidate first, so the loading screen never loads one that failed.
            let artwork = (target.catalog?.title ?? target.artworkTitle).map { PlayerArtwork.catalog($0) }
            onOpen?()
            router.open(.player(playTarget, artwork: artwork))
        } catch {
            if !Task.isCancelled, model.service?.session == service.session { playError = error.localizedDescription }
        }
    }
}

extension View {
    /// Press and hold for `target`'s menu. `preview` is the card as it
    /// lifts, usually its art and caption; the plate goes around it.
    func titleCardMenu<Preview: View>(_ target: TitleCardTarget, cornerRadius: CGFloat = Radius.large,
                                      onOpen: (() -> Void)? = nil, open: @escaping () -> Void,
                                      @ViewBuilder preview: () -> Preview) -> some View {
        modifier(TitleCardMenu(target: target, cornerRadius: cornerRadius, onOpen: onOpen, open: open, preview: preview()))
    }
}
#endif
