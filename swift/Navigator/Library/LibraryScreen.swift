#if os(iOS)
// the library tab is iphone and ipad only; apple tv browses from home and search.
import NavigatorKit
import SwiftUI

// parity: browse.library-grid
/// The Library tab: the user's movie and show libraries as a grid they can
/// sort, filter and jump through by letter. Signed out, it offers sign-in.
struct LibraryScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(\.horizontalSizeClass) private var sizeClass

    @State private var model: LibraryBrowserModel?
    /// The source the model was made for.
    @State private var modelKey: String?
    @State private var showsSignIn = false
    @State private var signedOutWidth: CGFloat = 0

    var body: some View {
        Group {
            if let model {
                LibraryBrowser(model: model)
                    .id(ObjectIdentifier(model))
            } else {
                signedOut
            }
        }
        // the title on the bar buttons' line, as on Downloads.
        .tabRootTitle("Library")
        .task(id: sourceKey) { makeModel() }
        .sheet(isPresented: $showsSignIn) {
            #if os(iOS)
            // as Home presents it: a dialog on wide windows, a drawer on phones.
            SignInView(presentation: sizeClass == .regular ? .dialog : .sheet)
            #else
            SignInView()
            #endif
        }
        .onChange(of: app.service != nil) { _, signedIn in
            if signedIn { showsSignIn = false }
        }
        .accessibilityIdentifier("library")
    }

    /// A new user or server gets a new model, so nothing from the last
    /// account shows for a frame.
    private var sourceKey: String {
        #if DEBUG
        if let count = LibraryFakeSource.requestedCount { return "fake-\(count)" }
        #endif
        guard let session = app.service?.session else { return "signed-out" }
        return "\(session.server.absoluteString)|\(session.userID)|\(session.accessToken)"
    }

    private func makeModel() {
        // the task runs again whenever the tab root reappears, as after
        // Settings closes; the same source keeps its model and its place.
        guard modelKey != sourceKey else { return }
        modelKey = sourceKey
        #if DEBUG
        if let count = LibraryFakeSource.requestedCount {
            model = LibraryBrowserModel(source: LibraryFakeSource(count: count), userID: "fake", server: "fake")
            return
        }
        #endif
        guard let service = app.service else {
            model = nil
            return
        }
        model = LibraryBrowserModel(source: service, userID: service.session.userID, server: service.session.server.absoluteString)
    }

    private var signedOut: some View {
        ContentUnavailableView {
            Label {
                Text("Browse your library")
            } icon: {
                LucideIcon(.clapperboard, size: 40)
            }
        } description: {
            Text("Sign in to Jellyfin to see your movies and shows, sorted and filtered your way.")
        } actions: {
            Button("Sign in") { showsSignIn = true }
                .pillButton(.secondary)
                .accessibilityIdentifier("library-sign-in")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .top) {
            // ipad: the title stays at the top of the signed-out page too.
            TabRootLargeTitle(gutter: LayoutMetrics(size: CGSize(width: signedOutWidth, height: 0)).gutter)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { signedOutWidth = $0 }
        .background(Palette.background)
        .toolbar {
            if sizeClass != .regular { AccountToolbarItem() }
        }
        .tabBarRowControls { AccountPill() }
    }
}

// parity: browse.collections
/// A box set opened from a collections chip: the same grid for its movies
/// and shows, with its name in the bar and Back. Sort and filters work as
/// in a library, and the A to Z rail follows the same rules. It has no
/// chips, since it is one box set, and no account button, which belongs to
/// tab roots.
struct CollectionScreen: View {
    let id: String
    let name: String

    @Environment(AppModel.self) private var app
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var model: LibraryBrowserModel?
    @State private var modelKey: String?

    var body: some View {
        Group {
            if let model {
                LibraryBrowser(model: model)
                    .id(ObjectIdentifier(model))
            } else {
                Palette.background.ignoresSafeArea()
            }
        }
        .modifier(CollectionHeader(name: name, regular: sizeClass == .regular))
        .task(id: sourceKey) { makeModel() }
        .accessibilityIdentifier("collection")
    }

    private var sourceKey: String {
        #if DEBUG
        if let count = LibraryFakeSource.requestedCount { return "fake-\(count)" }
        #endif
        guard let session = app.service?.session else { return "signed-out" }
        return "\(session.server.absoluteString)|\(session.userID)|\(session.accessToken)"
    }

    private func makeModel() {
        // as the tab root: the task runs again when a page pushed on top closes; keep the place.
        guard modelKey != sourceKey else { return }
        modelKey = sourceKey
        // mixed: a box set holds movies and shows, so it lists both.
        let only = LibraryView(id: id, name: name, kind: .mixed)
        #if DEBUG
        if let count = LibraryFakeSource.requestedCount {
            model = LibraryBrowserModel(source: LibraryFakeSource(count: count), userID: "fake", server: "fake", only: only)
            return
        }
        #endif
        guard let service = app.service else {
            model = nil
            return
        }
        model = LibraryBrowserModel(source: service, userID: service.session.userID,
                                    server: service.session.server.absoluteString, only: only)
    }
}

/// A collection's name and Back. A phone keeps the system bar. iPad hides
/// it, as every page there does, and draws Back and the name on the tab
/// bar's row, as Settings does, so the bar never toggles on a push.
private struct CollectionHeader: ViewModifier {
    let name: String
    let regular: Bool

    func body(content: Content) -> some View {
        if regular {
            content
                .listPageHeader(name)
                .navigationTitle(name)
        } else {
            content
                .navigationTitle(name)
                .navigationBarTitleDisplayMode(.inline)
        }
    }
}

/// One user's libraries: the chip row, the count, the grid and its
/// states, and the view options in the bar. On a collection page, one box
/// set's titles with no chips and no account button.
private struct LibraryBrowser: View {
    let model: LibraryBrowserModel

    @Environment(AppModel.self) private var app
    @Environment(AppRouter.self) private var router
    @Environment(HapticsService.self) private var haptics
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.displayScale) private var displayScale
    @ScaledMetric(relativeTo: .subheadline) private var titleLine: CGFloat = 20
    @ScaledMetric(relativeTo: .caption) private var detailLine: CGFloat = 16
    // a list row's larger title (episodeTitle) and its facts line.
    @ScaledMetric(relativeTo: .callout) private var listTitleLine: CGFloat = 20
    @ScaledMetric(relativeTo: .footnote) private var listDetailLine: CGFloat = 18

    @State private var showsFilters = false
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        GeometryReader { proxy in
            let list = model.preferences.layout == .list
            let layout = LibraryGridLayout(
                kind: model.preferences.layout,
                metrics: LayoutMetrics(size: proxy.size),
                textScale: dynamicTypeSize.isAccessibilitySize ? 1.5 : 1,
                // collections have no year, so their grid rows keep no room for one: poster and title.
                // a list row always has a second line: the year and runtime, or a collection's title count.
                titleLine: list ? listTitleLine : titleLine,
                detailLine: list ? listDetailLine : model.content == .boxSets ? 0 : detailLine,
                letterLane: model.reservesLetterLane ? LibraryLetterScrubber.lane : 0
            )
            LibraryGrid(model: model, layout: layout, viewportHeight: proxy.size.height,
                        imagePixels: CGFloat(layout.artPixelWidth(scale: displayScale)),
                        maxPixel: max(layout.art.width, layout.art.height) * displayScale,
                        open: open, menuTarget: menuTarget)
        }
        .background(Palette.background)
        .task { await model.start() }
        .toolbar {
            // ipad hides the bar; its buttons go on the tab bar's row below.
            if sizeClass != .regular {
                if model.selectedID != nil {
                    ToolbarItem(placement: .topBarTrailing) {
                        LibraryViewOptions(model: model, showsFilters: $showsFilters)
                    }
                    if #available(iOS 26, *), !model.isPushed {
                        // its own glass circle, apart from the avatar's.
                        ToolbarSpacer(.fixed, placement: .topBarTrailing)
                    }
                }
                // the account button belongs to tab roots only.
                if !model.isPushed { AccountToolbarItem() }
            }
        }
        .tabBarRowControls {
            if model.selectedID != nil {
                LibraryViewOptions(model: model, showsFilters: $showsFilters, ownGlass: true)
            }
            if !model.isPushed { AccountPill() }
        }
        // a sheet on a phone, a drawer from the trailing edge on ipad.
        .sheet(isPresented: Binding(get: { showsFilters && sizeClass != .regular }, set: { showsFilters = $0 })) {
            LibraryFiltersSheet(model: model)
        }
        .overlay {
            if showsFilters && sizeClass == .regular {
                LibraryFiltersDrawer(model: model) { showsFilters = false }
            }
        }
    }

    private func open(_ item: LibraryGridItem) {
        haptics.play(.selection)
        if item.isBoxSet {
            // a box set opens a page of its titles; that page's own model loads them.
            router.open(.collection(id: item.id, name: item.name), zoomSourceID: LibraryCell.zoomID(item))
            return
        }
        let entry = model.source.catalogEntry(for: item, libraryArtwork: app.metadataSettings.client.usesLibraryMetadata)
        router.open(.catalogTitle(entry), zoomSourceID: LibraryCell.zoomID(item), artwork: .catalog(entry.title))
    }

    /// What a held cell offers: the same Go to and Play as a Home or Search
    /// poster, or Go to Collection. With no server (the sample library)
    /// there is nothing to play, so cells only press.
    private func menuTarget(_ item: LibraryGridItem) -> TitleCardTarget? {
        if item.isBoxSet { return .collection }
        guard app.service != nil else { return nil }
        let entry = model.source.catalogEntry(for: item, libraryArtwork: app.metadataSettings.client.usesLibraryMetadata)
        return TitleCardTarget(item: entry.homeItem, catalog: entry)
    }
}

/// The view options button: sort, order, view and filters in a native
/// menu, with a dot while filters are on.
private struct LibraryViewOptions: View {
    let model: LibraryBrowserModel
    @Binding var showsFilters: Bool
    /// Draws its own glass circle, off the system bar (iPad).
    var ownGlass = false

    @Environment(HapticsService.self) private var haptics

    var body: some View {
        let preferences = model.preferences
        let filtersActive = model.filtersActive
        Menu {
            // a submenu, so the whole menu fits a phone without scrolling to
            // reach filters. it shows the current sort under its name.
            Picker(selection: Binding(get: { preferences.sort }, set: { choose { model.setSort($0) }($0) })) {
                ForEach(model.content.sorts, id: \.self) { sort in
                    Text(sort.label).tag(sort)
                }
            } label: {
                // the second line shows the current sort, as system menus do.
                Label {
                    Text("Sort by")
                    Text(preferences.sort.label)
                } icon: {
                    Image(systemName: "arrow.up.arrow.down")
                }
            }
            .pickerStyle(.menu)
            Picker("Order", selection: Binding(get: { preferences.order }, set: { choose { model.setOrder($0) }($0) })) {
                ForEach(preferences.sort.orders, id: \.self) { order in
                    Text(preferences.sort.orderLabel(order)).tag(order)
                }
            }
            .pickerStyle(.inline)
            Picker("View", selection: Binding(get: { preferences.layout }, set: { choose { model.setLayout($0) }($0) })) {
                ForEach(LibraryLayout.allCases, id: \.self) { layout in
                    Label(layout.label, systemImage: Self.symbol(layout)).tag(layout)
                }
            }
            .pickerStyle(.inline)
            // box sets have no filters that mean anything, so the menu leaves them out.
            if model.content.offersFilters {
                Section {
                    Button {
                        showsFilters = true
                    } label: {
                        Label("Filters…", systemImage: "line.3.horizontal.decrease")
                    }
                    .accessibilityIdentifier("library-open-filters")
                    if preferences.filters.isActive {
                        Button {
                            haptics.play(.selection)
                            model.clearFilters()
                        } label: {
                            Label("Clear filters", systemImage: "xmark.circle")
                        }
                        .accessibilityIdentifier("library-clear-filters")
                    }
                }
            }
        } label: {
            // just the icon: the bar draws its own circular glass and runs the
            // menu's morph. the dot is an overlay, so it never changes the size.
            LucideIcon(.slidersHorizontal, size: 20)
                .foregroundStyle(Palette.foreground)
                .overlay(alignment: .topTrailing) {
                    if filtersActive {
                        Circle()
                            .fill(Palette.primary)
                            .frame(width: 8, height: 8)
                            .offset(x: 3, y: -3)
                            .allowsHitTesting(false)
                    }
                }
                .modifier(OwnGlassCircle(enabled: ownGlass))
        }
        .accessibilityLabel("View options")
        .accessibilityValue(filtersActive
            ? "\(preferences.filters.activeCount) \(preferences.filters.activeCount == 1 ? "filter" : "filters") on" : "")
        .accessibilityIdentifier("library-view-options")
    }

    private func choose<Value>(_ apply: @escaping (Value) -> Void) -> (Value) -> Void {
        { value in
            haptics.play(.selection)
            apply(value)
        }
    }

    private static func symbol(_ layout: LibraryLayout) -> String {
        switch layout {
        case .posters: "square.grid.3x2"
        case .landscape: "rectangle.grid.1x2"
        case .list: "list.bullet"
        }
    }
}
/// The bar's round glass for a button drawn off the bar: as tall as the
/// account pill beside it.
private struct OwnGlassCircle: ViewModifier {
    let enabled: Bool

    func body(content: Content) -> some View {
        if enabled {
            content
                .frame(width: AccountButton.size, height: AccountButton.size)
                .contentShape(Circle())
                .glassSurface(in: Circle(), interactive: true, fallback: .fill(Palette.secondary))
        } else {
            content
        }
    }
}
#endif
