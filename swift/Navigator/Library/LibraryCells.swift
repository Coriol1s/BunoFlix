#if os(iOS)
// the library tab is iphone and ipad only; apple tv browses from home and search.
import NavigatorKit
import SwiftUI

/// One grid cell. Light on purpose: no sheets of its own and no environment
/// reads beyond the zoom namespace, so ten thousand of them scroll at full
/// frame rate. A cell with no item yet draws the loading skeleton in the
/// same frame, so nothing moves when its page lands.
///
/// Press and hold is the same as on every title card (`titleCardMenu`):
/// Go to and Play, or Go to Collection for a box set.
///
/// Equatable, so a page landing redraws only the cells whose item changed.
struct LibraryCell: View, Equatable {
    let item: LibraryGridItem?
    let layout: LibraryGridLayout
    let imageURL: URL?
    let maxPixel: CGFloat
    let open: (LibraryGridItem) -> Void
    /// What a hold offers for an item, or nil to press only.
    var menuTarget: (LibraryGridItem) -> TitleCardTarget? = { _ in nil }

    nonisolated static func == (lhs: LibraryCell, rhs: LibraryCell) -> Bool {
        lhs.item == rhs.item && lhs.layout == rhs.layout && lhs.imageURL == rhs.imageURL
    }

    @Environment(\.zoomNamespace) private var zoomNamespace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if let item {
                let button = Button { open(item) } label: { content(item, zoomSource: true) }
                    .cardButton(pressScale: !MediaZoom.isEnabled(namespace: zoomNamespace, reduceMotion: reduceMotion))
                    .accessibilityLabel(Self.spoken(item))
                    .accessibilityHint(item.isBoxSet ? "Open collection" : "Open title details")
                    .accessibilityIdentifier("library-item-\(item.id)")
                if let target = menuTarget(item) {
                    button.titleCardMenu(target, cornerRadius: radius, open: { open(item) }) {
                        // the cell as it sits in the grid, without a second zoom source. a list row
                        // drops its own air above and below, so the plate's padding is its only margin.
                        content(item, zoomSource: false)
                            .frame(width: layout.cellWidth,
                                   height: layout.kind == .list ? layout.art.height : layout.cellHeight,
                                   alignment: .topLeading)
                    }
                } else {
                    button
                }
            } else {
                skeleton
                    .accessibilityHidden(true)
            }
        }
        .frame(width: layout.cellWidth, height: layout.cellHeight, alignment: .topLeading)
    }

    static func zoomID(_ item: LibraryGridItem) -> String { "library-\(item.id)" }

    @ViewBuilder
    private func content(_ item: LibraryGridItem, zoomSource: Bool) -> some View {
        switch layout.kind {
        case .posters, .landscape:
            VStack(alignment: .leading, spacing: 0) {
                artwork(item, zoomSource: zoomSource)
                caption(item)
                    .padding(.top, LibraryGridLayout.captionGap)
            }
            .contentShape(Rectangle())
        case .list:
            // the text sits centered on the poster, as in Music and Files lists, so a short title never floats at the top.
            HStack(spacing: Spacing.m) {
                artwork(item, zoomSource: zoomSource)
                VStack(alignment: .leading, spacing: Spacing.xxs) {
                    // the episode row's title role: a list row is art and text side by side, as an episode row is.
                    Text(item.name)
                        .navigatorFont(.episodeTitle)
                        .foregroundStyle(Palette.foreground)
                        .lineLimit(2)
                    let detail = Self.listDetail(item)
                    if !detail.isEmpty {
                        Text(detail)
                            .navigatorFont(.facts)
                            .monospacedDigit()
                            .foregroundStyle(Palette.mutedForeground)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
        }
    }

    @ViewBuilder
    private func artwork(_ item: LibraryGridItem, zoomSource: Bool) -> some View {
        let art = LibraryArtwork(url: imageURL, maxPixel: maxPixel, identity: item.id)
            .frame(width: layout.art.width, height: layout.art.height)
            // nothing on the art or in the caption: started titles live in
            // continue watching, and watched state is on the title page and
            // in the watched filter. the cell's label still says it.
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            // BunoFlix: an optional watched mark (Settings > Library).
            .overlay(alignment: .topTrailing) {
                if item.isPlayed, BunoUIPrefs.watchedMarks {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: layout.kind == .list ? 14 : 20, weight: .semibold))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, Color.accentColor)
                        .shadow(color: .black.opacity(0.35), radius: 3)
                        .padding(6)
                        .accessibilityHidden(true)
                }
            }
        if zoomSource {
            art.zoomSource(Self.zoomID(item), cornerRadius: radius)
        } else {
            art
        }
    }

    /// A list row's second line: "24 titles" for a collection, else the
    /// year with the runtime or age rating.
    static func listDetail(_ item: LibraryGridItem) -> String {
        if item.isBoxSet { return item.titleCount.map(LibraryGrid.count) ?? "" }
        return item.listDetail
    }

    private var radius: CGFloat { layout.kind == .list ? Radius.medium : Radius.large }

    /// The title, then the year right under its last line. The caption
    /// keeps a fixed height so every row is the same, with the spare room
    /// below the year rather than between the two.
    private func caption(_ item: LibraryGridItem) -> some View {
        VStack(alignment: .leading, spacing: Spacing.xxs) {
            Text(item.name)
                .navigatorFont(.cardTitle)
                .foregroundStyle(Palette.foreground)
                // one line with a tail ellipsis, so every row is the same height;
                // the cell's label still speaks the whole title.
                .lineLimit(1)
                .truncationMode(.tail)
            // a collection has no year line: its row keeps no room for one.
            if !item.isBoxSet, let year = item.year {
                Text(String(year))
                    .navigatorFont(.cardSubtitle)
                    .foregroundStyle(Palette.mutedForeground)
                    .lineLimit(1)
            }
        }
        .frame(width: layout.cellWidth,
               height: layout.titleLine + layout.detailBlock,
               alignment: .topLeading)
    }

    /// The loading cell: the art and bars where the text will be.
    private var skeleton: some View {
        let bars = VStack(alignment: .leading, spacing: Spacing.xxs) {
            bar(width: layout.kind == .list ? 160 : layout.cellWidth * 0.8, height: layout.kind == .list ? 14 : 12, line: layout.titleLine)
            if layout.detailLine > 0 {
                bar(width: layout.kind == .list ? 72 : layout.cellWidth * 0.45, height: 10, line: layout.detailLine)
            }
        }
        return Group {
            if layout.kind == .list {
                HStack(spacing: Spacing.m) {
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .fill(Palette.skeleton)
                        .frame(width: layout.art.width, height: layout.art.height)
                    bars
                    Spacer(minLength: 0)
                }
                .frame(maxHeight: .infinity)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .fill(Palette.skeleton)
                        .frame(width: layout.art.width, height: layout.art.height)
                    bars.padding(.top, LibraryGridLayout.captionGap)
                }
            }
        }
    }

    private func bar(width: CGFloat, height: CGFloat, line: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: height / 2)
            .fill(Palette.skeleton)
            .frame(width: width, height: height)
            .frame(height: line)
    }

    /// "The Matrix, 1999, Watched", or "…, In progress, 33 minutes left".
    /// A collection says only its name, what it is and its title count: it
    /// has no watched state of its own.
    static func spoken(_ item: LibraryGridItem) -> String {
        if item.isBoxSet {
            return (["\(item.name)", "Collection"] + [item.titleCount.map(LibraryGrid.count)].compactMap { $0 })
                .joined(separator: ", ")
        }
        var parts = [item.name]
        if let year = item.year { parts.append(String(year)) }
        if item.kind == .series { parts.append("TV show") }
        // nothing on screen shows these, so the label carries them.
        if item.isPlayed {
            parts.append("Watched")
        } else if let progress = item.progress {
            parts.append("In progress")
            parts.append(item.timeLeft?.spoken ?? "\(Int((progress * 100).rounded())) percent watched")
        }
        return parts.joined(separator: ", ")
    }
}

/// A cell's art from the grid loader. It draws a cached image on its first
/// frame, fades a cold one in, and shows the film icon when the title has
/// no art or it fails to load.
private struct LibraryArtwork: View {
    let url: URL?
    let maxPixel: CGFloat
    let identity: String

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var image: UIImage?
    @State private var failed = false

    init(url: URL?, maxPixel: CGFloat, identity: String) {
        self.url = url
        self.maxPixel = maxPixel
        self.identity = identity
        // a recycled cell draws a cached image at once, with no fade.
        _image = State(initialValue: url.flatMap { LibraryImageLoader.shared.cached($0) })
    }

    var body: some View {
        Palette.muted
            .overlay {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .transition(.opacity)
                } else if url == nil || failed {
                    LucideIcon(.film, size: 24)
                        .foregroundStyle(Palette.mutedForeground)
                }
            }
            .clipped()
            .task(id: url) { await load() }
    }

    private func load() async {
        guard let url else { image = nil; return }
        if let cached = LibraryImageLoader.shared.cached(url) {
            image = cached
            return
        }
        image = nil
        failed = false
        let loaded = await LibraryImageLoader.shared.image(for: url, maxPixel: maxPixel)
        guard !Task.isCancelled else { return }
        if let loaded {
            withAnimation(reduceMotion ? nil : Motion.easeOut(0.2)) { image = loaded }
        } else {
            failed = true
        }
    }
}
#endif
