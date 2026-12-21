#if os(iOS)
import NavigatorKit
import SwiftUI

// parity: platform.page-headers
/// The header of a pushed grouped page (Settings and the pages under it):
/// the title page's round Back control in the same place, and the title
/// in the page, not in the system bar.
///
/// Why not the system navigation bar: its Liquid Glass back button is
/// larger than the title page's and draws a second style of Back. On iPad
/// it also put the large title on a row of its own at the bar's margin,
/// away from the settings column, and during a half back swipe to Home
/// (whose bar is hidden) the large title vanished and cropped back in. A
/// hidden bar, as on the title page, keeps one Back everywhere and lets the
/// title slide with the page.
///
/// A large page shows its title as the first row, on the leading edge of
/// the list column, and a compact title fades into the header once it
/// scrolls under. An inline page (`large: false`) shows the compact title
/// from the start, as the system inline title does.
struct ListPageHeaderModifier: ViewModifier {
    let title: String
    let large: Bool

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.usesLiquidGlass) private var usesLiquidGlass
    @State private var offset: CGFloat = 0
    @State private var topInset: CGFloat = 0
    // a regular width ipad shows the floating tab bar, whose row back joins.
    @Environment(\.horizontalSizeClass) private var sizeClass

    func body(content: Content) -> some View {
        GeometryReader { proxy in
            let geometry = ListPageGeometry(size: proxy.size, topInset: topInset, windowTopInset: Self.windowTopInset,
                                            tabBarOnTop: sizeClass == .regular)
            let fade = progress(geometry)
            content
                .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y + $0.contentInsets.top } action: { _, value in
                    offset = value
                }
                .contentMargins(.top, HeaderScrollEdge.isSystem(usesLiquidGlass: usesLiquidGlass) ? 0 : geometry.toolbar.height,
                                for: .scrollContent)
                .headerScrollEdge(height: geometry.toolbar.height, shown: fade.surface > 0) {
                    bar(geometry, progress: fade)
                }
                .ignoresSafeArea(edges: .top)
                .environment(\.listPageLargeTitle, large ? title : nil)
                // ipad: a page's own buttons (a collection's view options) mirror back on its row,
                // above the header so they take taps once it has filled in.
                .tabBarRowControlsHost(top: geometry.toolbar.paddingTop, height: ControlMetrics.minHeight,
                                       trailing: geometry.toolbar.backGutter)
        }
        .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.top } action: { topInset = $0 }
        .toolbar(.hidden, for: .navigationBar)
        // the bar is hidden, so uikit's own delegate would refuse the edge swipe.
        .background { InteractivePopGesture(isEnabled: true) }
    }

    /// The surface comes in as soon as rows pass under the header; the
    /// compact title once most of the large title has.
    private func progress(_ geometry: ListPageGeometry) -> (surface: Double, title: Double) {
        let surface = Double(min(1, max(0, offset / 12)))
        guard large else { return (surface, 1) }
        let height = ListPageTitleRow.height
        let title = Double(min(1, max(0, (offset - height * 0.4) / (height * 0.5))))
        return (surface, title)
    }

    private func bar(_ geometry: ListPageGeometry, progress: (surface: Double, title: Double)) -> some View {
        let toolbar = geometry.toolbar
        return ZStack(alignment: .topLeading) {
            HeaderSurface(color: Palette.groupedBackground, progress: progress.surface, fade: toolbar.paddingBottom)
            Text(title)
                // ipad: 20 points, so the title holds its own beside the
                // 40-point back button and the tab bar's 17-point labels.
                // a phone keeps the system's 17-point bar title.
                .navigatorFont(geometry.tablet ? .sectionTitle : .navigationTitle)
                .foregroundStyle(Palette.foreground)
                .lineLimit(1)
                .frame(maxWidth: geometry.compactWidth, alignment: geometry.tablet ? .leading : .center)
                .frame(height: ControlMetrics.minHeight)
                .padding(.top, toolbar.paddingTop)
                .padding(.horizontal, geometry.compactInset)
                .frame(maxWidth: .infinity, alignment: geometry.tablet ? .leading : .center)
                .opacity(progress.title)
                .offset(y: reduceMotion ? 0 : 4 * (1 - progress.title))
                .allowsHitTesting(false)
                .accessibilityAddTraits(.isHeader)
                .accessibilityHidden(large && progress.title < 0.5)
            BackControl(identifier: "page-back") { dismiss() }
                .padding(.leading, toolbar.backGutter - (ControlMetrics.minHeight - ControlMetrics.compactHeight) / CGFloat(2))
                .padding(.top, toolbar.paddingTop)
        }
        .frame(height: toolbar.height)
    }

    /// The window's top safe area (the status bar), without the inset the
    /// iPad floating tab bar adds, so Back joins the tab bar's row.
    @MainActor
    private static var windowTopInset: CGFloat? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        return scene?.keyWindow?.safeAreaInsets.top
    }
}

/// Where the header's controls go: the title page's toolbar rules, so Back
/// sits in the same place on both kinds of page.
private struct ListPageGeometry {
    let toolbar: ArtworkToolbar
    let tablet: Bool
    let compactInset: CGFloat
    let compactWidth: CGFloat

    init(size: CGSize, topInset: CGFloat, windowTopInset: CGFloat?, tabBarOnTop: Bool) {
        let width = Double(size.width)
        let gutter = TitleLayout.gutter(width: width)
        tablet = TitleLayout.isTablet(width: width, height: Double(size.height + topInset))
        let windowTop = windowTopInset.map(Double.init)
        toolbar = ArtworkToolbar(topInset: Double(topInset), fontScale: 1, gutter: gutter, tablet: tablet,
                                 windowTopInset: windowTop, tabBarOnTop: tabBarOnTop)
        // a phone centers the title clear of Back on both sides, as on the title page.
        // ipad leads with it 12 points after Back's glass, close enough to read
        // as the page's name beside its way back.
        let inset = tablet ? gutter + Double(ControlMetrics.compactHeight + Spacing.m) : gutter + 60
        var room = width - 2 * inset
        if ArtworkToolbar.sharesTabBarRow(topInset: Double(topInset), windowTopInset: windowTop, tablet: tablet, tabBarOnTop: tabBarOnTop) {
            // it shares the row with the centered tab bar, so it stops 12 points before the bar.
            room = width / 2 - ArtworkToolbar.tabBarHalfWidth - Double(Spacing.m) - inset
        }
        compactInset = CGFloat(inset)
        compactWidth = CGFloat(max(80, min(room, 360)))
    }
}

extension EnvironmentValues {
    /// The large title a list page's first row shows, set by `listPageHeader`.
    @Entry var listPageLargeTitle: String?
}

/// The large title as the first row of a list page, on the column's
/// leading edge, so it lines up with the rows under it on every width.
struct ListPageTitleRow: View {
    /// The row's height: the large title's line and the room under it.
    static let height: CGFloat = 52

    @Environment(\.listPageLargeTitle) private var title

    var body: some View {
        if let title {
            Section {
                Text(title)
                    .navigatorFont(.largeTitle)
                    .foregroundStyle(Palette.foreground)
                    .lineLimit(2)
                    // the row clips at its edges, and a round letter such as the s
                    // of settings overhangs its box; 2 points keep it whole and
                    // line it up optically with the rows' text.
                    .padding(.leading, 2)
                    .frame(maxWidth: .infinity, minHeight: Self.height, alignment: .bottomLeading)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                    .accessibilityAddTraits(.isHeader)
            }
        }
    }
}

extension View {
    /// Hides the system bar and shows the title page's Back with `title`:
    /// large as the page's first row (put `ListPageTitleRow()` first in the
    /// form) or inline in the header.
    func listPageHeader(_ title: String, large: Bool = false) -> some View {
        modifier(ListPageHeaderModifier(title: title, large: large))
    }
}
#endif
