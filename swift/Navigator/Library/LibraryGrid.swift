#if os(iOS)
// the library tab is iphone and ipad only; apple tv browses from home and search.
import NavigatorKit
import SwiftUI

/// Where the grid is scrolled, apart from the grid's own state, so the
/// scrubber's letter follows the scroll without redrawing the grid.
@MainActor
@Observable
final class LibraryScrollState {
    /// The first item at the top of the screen.
    var topIndex = 0
}

// the grid is a swiftui lazyvgrid, not a uicollectionview. every cell has a
// fixed size, so the grid lays out a 10,000-title library from row
// arithmetic alone, a letter jump is an exact scroll to an item id, and the
// card zoom into the title page, the bar's scroll edge effect and rotation
// keep working as they do on the other tabs. a collection view would need
// its own zoom and bar handling for little gain at this cell weight.
/// The library grid and its header, states and letter scrubber.
struct LibraryGrid: View {
    let model: LibraryBrowserModel
    let layout: LibraryGridLayout
    let viewportHeight: CGFloat
    /// The art width to ask the server for, snapped to a tier.
    let imagePixels: CGFloat
    /// The decoded image's long side in pixels.
    let maxPixel: CGFloat
    let open: (LibraryGridItem) -> Void
    /// What a held cell offers: the same Go to and Play as a Home or Search poster.
    var menuTarget: (LibraryGridItem) -> TitleCardTarget? = { _ in nil }

    @Environment(HapticsService.self) private var haptics
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var position = ScrollPosition(idType: Int.self)
    @State private var chipPosition = ScrollPosition(idType: String.self)
    @State private var headerHeight: CGFloat = 0
    @State private var scroll = LibraryScrollState()
    @State private var atTop = true
    @State private var announcesCount = false

    private var store: LibraryPageStore { model.store }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                // ipad: the tab root's title, under the tab bar on the grid's edge.
                TabRootLargeTitle(gutter: layout.gutter)
                header
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { headerHeight = $0 }
                content
            }
            .padding(.bottom, Spacing.xxl)
        }
        .scrollPosition($position)
        .scrollTargetBehavior(LandingReporter { rect in landing(rect) })
        .onScrollGeometryChange(for: VisibleItems.self) { geometry in
            visibleItems(geometry)
        } action: { _, visible in
            show(visible)
        }
        .onScrollGeometryChange(for: Bool.self) { geometry in
            geometry.contentOffset.y <= -geometry.contentInsets.top + 1
        } action: { _, top in
            atTop = top
        }
        .tabRootCollapses(!atTop)
        .onScrollPhaseChange { _, phase in
            // the anchor for rotation and resizing is where scrolling came to rest.
            if phase == .idle { model.anchorIndex = scroll.topIndex }
        }
        .refreshable { await model.refresh() }
        .overlay(alignment: .trailing) {
            if model.showsLetterIndex {
                LetterIndexOverlay(letters: model.letters, order: model.preferences.order, scroll: scroll, jump: jump)
                    // a quick fade in, a quicker one out, and no movement; at once with reduce motion.
                    .transition(reduceMotion ? .identity : .asymmetric(
                        insertion: .opacity.animation(Motion.easeOut(0.15)),
                        removal: .opacity.animation(Motion.easeOut(0.1))
                    ))
            }
        }
        .onChange(of: model.letters) { _, letters in
            // a letter touched before the counts arrived jumps once they land.
            guard letters != nil, let letter = model.takePendingLetter() else { return }
            jump(letter)
        }
        .onChange(of: model.preferences.filters) { announcesCount = true }
        .onChange(of: store.total) { _, total in
            // the count is only at the end of the grid, so say it after a
            // filter change, where VoiceOver would otherwise not hear it.
            guard announcesCount, let total else { return }
            announcesCount = false
            AccessibilityNotification.Announcement(Self.count(total)).post()
        }
        .onChange(of: model.query?.resultKey) {
            // a new list starts at the top. only when scrolled: a scroll to
            // the top edge while already there lands under the large title
            // and hides the header. a view change keeps the same titles, so
            // it keeps its place below instead.
            if !atTop { position.scrollTo(edge: .top) }
        }
        .onChange(of: layout) {
            // rotation, stage manager and a view change keep the first
            // title on screen: the same offset would land elsewhere.
            let anchor = layout.rowStart(model.anchorIndex)
            guard anchor > 0 else { return }
            // after the grid has laid out at its new sizes: a scroll in the
            // same update measures the old rows and lands short.
            Task { @MainActor in
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) { position.scrollTo(id: anchor, anchor: .top) }
                store.land(on: anchor..<min(store.total ?? 0, anchor + layout.columns * layout.rows(filling: viewportHeight)))
            }
        }
        .accessibilityIdentifier("library-grid")
    }

    // MARK: Header

    /// The library picker when there is more than one library. The grid
    /// follows it at the section spacing Search uses under its filters.
    @ViewBuilder private var header: some View {
        if model.viewsPhase == .loading {
            // the libraries' control at its own size, as Search holds
            // its filters' place, so the grid does not drop when they load.
            Capsule()
                .fill(Palette.skeleton)
                .frame(height: ControlMetrics.railHeight)
                .padding(.horizontal, layout.gutter)
                .padding(.top, Spacing.m)
                .padding(.bottom, chipsToGrid)
                .accessibilityHidden(true)
        } else if model.views.count > 1 {
            libraryPicker
                .padding(.top, Spacing.m)
                .padding(.bottom, chipsToGrid)
        } else {
            Color.clear.frame(height: Spacing.s)
        }
    }

    /// Three steps down the page: the title, the chips a step under it, and
    /// the grid twice the row gap under the chips, so the chips read as the
    /// grid's control and not as one more row.
    private var chipsToGrid: CGFloat { max(Spacing.xxl, layout.gap * 2) }

    /// One library of several: filter chips in a row that scrolls. Always
    /// chips, never a segmented control, so the row looks the same on every
    /// server. The chip plays the selection tick.
    private var libraryPicker: some View {
        ScrollView(.horizontal) {
            HStack(spacing: Spacing.s) {
                ForEach(model.views) { view in
                    FilterChip(view.name, selected: view.id == model.selectedID, identifier: "library-view-\(view.id)") {
                        model.select(view.id)
                    }
                    .id(view.id)
                }
            }
            .scrollTargetLayout()
            .padding(.horizontal, layout.gutter)
        }
        // the row's own position, not a ScrollViewReader: that also scrolls the grid around it to the top.
        .scrollPosition($chipPosition)
        // long library names push a chosen chip past the edge; centre it, which stops at the row's ends.
        // the restored library on first show too, without motion.
        .onAppear {
            if let id = model.selectedID { chipPosition.scrollTo(id: id, anchor: .center) }
        }
        .onChange(of: model.selectedID) { _, id in
            guard let id else { return }
            withAnimation(reduceMotion ? nil : Motion.easeOut(0.25)) { chipPosition.scrollTo(id: id, anchor: .center) }
        }
        .scrollIndicators(.hidden)
        .scrollClipDisabled()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Libraries")
        .accessibilityIdentifier("library-views")
    }

    /// "1,284 titles", in the person's number format.
    static func count(_ total: Int) -> String {
        "\(total.formatted()) \(total == 1 ? "title" : "titles")"
    }

    // MARK: Content

    @ViewBuilder private var content: some View {
        switch model.viewsPhase {
        case .loading:
            skeletons
        case .failed:
            LibraryMessage(title: "Could not load your libraries", hint: "Check your connection and try again.") {
                retryButton
            }
        case .loaded:
            if model.views.isEmpty {
                LibraryMessage(title: "No movie or TV libraries",
                               hint: "Add a movies or shows library on your Jellyfin server. Then pull down to refresh.") { EmptyView() }
            } else {
                library
            }
        }
    }

    @ViewBuilder private var library: some View {
        switch store.phase {
        case .idle, .loading:
            if let total = store.total, total > 0 { grid(total: total) } else { skeletons }
        case .failed:
            if let total = store.total, total > 0 {
                grid(total: total)
            } else {
                // a fixed hint, as Search gives: the server's own error text is often technical.
                LibraryMessage(title: model.isPushed ? "Could not load this collection" : "Could not load this library",
                               hint: "Check your connection and try again.") {
                    retryButton
                }
            }
        case .loaded:
            let total = store.total ?? 0
            if total > 0 {
                grid(total: total)
            } else if model.filtersActive {
                LibraryMessage(title: "No titles match these filters",
                               hint: "Clear filters to see the whole library.") {
                    Button("Clear filters") {
                        haptics.play(.selection)
                        model.clearFilters()
                    }
                    .navigatorButton(.secondary)
                    .accessibilityIdentifier("library-empty-clear-filters")
                }
            } else {
                // the words say what is missing: titles in a collection, collections in a collection library, or titles in a library.
                let empty = emptyMessage
                LibraryMessage(title: empty.title, hint: empty.hint) { EmptyView() }
            }
        }
    }

    private var emptyMessage: (title: String, hint: String) {
        if model.isPushed {
            return ("This collection is empty",
                    "Add movies or shows to this collection on your Jellyfin server. Then pull down to refresh.")
        }
        if model.content == .boxSets {
            return ("No collections yet", "Create a collection on your Jellyfin server. Then pull down to refresh.")
        }
        return ("This library is empty", "Add movies or shows to it on your Jellyfin server. Then pull down to refresh.")
    }

    private var retryButton: some View {
        Button("Try again") {
            haptics.play(.selection)
            model.retry()
        }
        .navigatorButton(.secondary)
        .accessibilityIdentifier("library-retry")
    }

    private var columns: [GridItem] {
        Array(repeating: GridItem(.fixed(layout.cellWidth), spacing: layout.gap, alignment: .topLeading), count: layout.columns)
    }

    private func grid(total: Int) -> some View {
        VStack(spacing: 0) {
            LazyVGrid(columns: columns, alignment: .leading, spacing: layout.rowSpacing) {
                ForEach(0..<total, id: \.self) { index in
                    let item = store.item(at: index)
                    LibraryCell(item: item, layout: layout, imageURL: imageURL(item), maxPixel: maxPixel, open: open,
                                menuTarget: menuTarget)
                        .equatable()
                }
            }
            .padding(.leading, layout.gutter)
            .padding(.trailing, layout.trailingInset)
            // the count once, at the end of the grid, as Photos and Music show it.
            Text(Self.count(total))
                .navigatorFont(.caption)
                .monospacedDigit()
                .foregroundStyle(Palette.mutedForeground)
                .frame(maxWidth: .infinity)
                .padding(.top, Spacing.xl)
                .accessibilityIdentifier("library-count")
        }
    }

    /// A screen of loading cells in the grid's own sizes, so the real cells
    /// land in place.
    private var skeletons: some View {
        LazyVGrid(columns: columns, alignment: .leading, spacing: layout.rowSpacing) {
            ForEach(0..<(layout.columns * layout.rows(filling: viewportHeight)), id: \.self) { _ in
                LibraryCell(item: nil, layout: layout, imageURL: nil, maxPixel: maxPixel, open: { _ in })
            }
        }
        .padding(.leading, layout.gutter)
        .padding(.trailing, layout.trailingInset)
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Loading titles")
        .accessibilityIdentifier("library-loading")
    }

    private func imageURL(_ item: LibraryGridItem?) -> URL? {
        guard let image = item?.image else { return nil }
        // a lower quality than full-size art: at cell size the difference
        // does not show, and each image is a third smaller.
        return model.source.libraryImageURL(image, maxWidth: Int(imagePixels), quality: 75)
    }

    // MARK: Scrolling

    private struct VisibleItems: Equatable {
        /// Everything inside the scroll view, bars included.
        var range: Range<Int>
        /// The first item below the top bar.
        var top: Int
    }

    private func visibleItems(_ geometry: ScrollGeometry) -> VisibleItems {
        let total = store.total ?? 0
        let rect = geometry.visibleRect
        let range = layout.items(from: rect.minY - headerHeight, to: rect.maxY - headerHeight, total: total)
        // a point of slack: a jump puts a row's top exactly under the bar,
        // and rounding must not count the row above it.
        let barEdge = rect.minY + geometry.contentInsets.top - headerHeight + 1
        let top = layout.items(from: barEdge, to: barEdge + 1, total: total).lowerBound
        return VisibleItems(range: range, top: top)
    }

    private func show(_ visible: VisibleItems) {
        scroll.topIndex = visible.top
        store.show(visible: visible.range)
        prefetchArt(around: visible.range)
    }

    /// A fling is about to settle on `rect`: load its pages first.
    private func landing(_ rect: CGRect) {
        let range = layout.items(from: rect.minY - headerHeight, to: rect.maxY - headerHeight, total: store.total ?? 0)
        guard !range.isEmpty else { return }
        store.land(on: range)
    }

    /// Three screens of art ahead and two behind, for titles whose page is
    /// in, as Android's `LibraryArtWarmer` decodes them.
    private func prefetchArt(around range: Range<Int>) {
        guard let total = store.total, !range.isEmpty else { return }
        let ahead = range.upperBound..<min(total, range.upperBound + range.count * 3)
        let behind = max(0, range.lowerBound - range.count * 2)..<range.lowerBound
        // ahead first: most scrolling goes down.
        let urls = (Array(ahead) + Array(behind).reversed()).compactMap { imageURL(store.item(at: $0)) }
        LibraryImageLoader.shared.prefetch(urls, maxPixel: maxPixel)
    }

    private func jump(_ letter: String) {
        guard let letters = model.letters else {
            model.jumpWhenCounted(letter)
            return
        }
        guard let total = store.total, total > 0 else { return }
        let index = layout.rowStart(letters.offset(of: letter, order: model.preferences.order))
        // instant, as the system index jumps: an animated scroll across
        // thousands of rows would load every page on the way.
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { position.scrollTo(id: index, anchor: .top) }
        let screen = layout.columns * layout.rows(filling: viewportHeight)
        store.land(on: index..<min(total, index + screen))
        scroll.topIndex = index
        model.anchorIndex = index
    }
}

/// Reports where a fling will stop, as `scrollViewWillEndDragging` does,
/// without changing it.
private struct LandingReporter: ScrollTargetBehavior {
    let report: (CGRect) -> Void

    func updateTarget(_ target: inout ScrollTarget, context: TargetContext) {
        report(target.rect)
    }
}

/// The scrubber, reading the scroll position on its own so the grid does
/// not redraw as the letter changes.
private struct LetterIndexOverlay: View {
    /// Nil until the counts arrive.
    let letters: LibraryLetterIndex?
    let order: LibrarySortOrder
    let scroll: LibraryScrollState
    let jump: (String) -> Void

    var body: some View {
        LibraryLetterScrubber(index: letters, order: order, current: letters?.letter(at: scroll.topIndex, order: order), jump: jump)
            .padding(.vertical, Spacing.s)
    }
}

/// An empty or error state under the header: a title, a hint and actions.
private struct LibraryMessage<Actions: View>: View {
    let title: String
    let hint: String
    @ViewBuilder let actions: Actions

    var body: some View {
        VStack(spacing: Spacing.m) {
            LucideIcon(.clapperboard, size: 24)
                .foregroundStyle(Palette.mutedForeground)
                .frame(width: 48, height: 48)
                .background(Palette.muted, in: RoundedRectangle(cornerRadius: Radius.largeButton))
            Text(title)
                .navigatorFont(.sectionTitle)
                .accessibilityAddTraits(.isHeader)
            Text(hint)
                .navigatorFont(.caption)
                .foregroundStyle(Palette.mutedForeground)
                .frame(maxWidth: 320)
            FlowLayout(spacing: Spacing.s) {
                actions
            }
            .padding(.top, Spacing.xs)
        }
        // the same block as Search's empty state.
        .multilineTextAlignment(.center)
        .padding(.horizontal, Spacing.s)
        .padding(.vertical, Spacing.xxxl)
        .frame(maxWidth: .infinity, minHeight: 260)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("library-message")
    }
}
#endif
