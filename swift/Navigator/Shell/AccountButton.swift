import NavigatorKit
import SwiftUI

/// The signed-in user's picture as a circle: their Jellyfin profile
/// picture over a generated avatar (a gradient from their user ID with the
/// first letter of their name), which shows while the picture loads and
/// when there is none. Signed out, the Lucide user icon. Settings and the
/// account button share it.
struct AccountAvatar: View {
    @Environment(AppModel.self) private var model
    @Environment(\.displayScale) private var displayScale

    let size: CGFloat
    /// Signed out, draws the icon on the neutral circle. Off where the
    /// button's own glass is the circle.
    var framed = true

    var body: some View {
        ZStack {
            if let session = model.service?.session {
                GeneratedAvatarView(userID: session.userID, name: model.account?.name ?? session.userName, size: size)
                if let pictureURL {
                    // the generated avatar stays under the picture until it loads, or if it fails.
                    ArtworkImage(url: pictureURL, placeholder: .clear, identity: pictureURL.absoluteString, symbol: false)
                        .clipShape(Circle())
                }
            } else {
                if framed { Circle().fill(Palette.secondary) }
                LucideIcon(.user, size: (size * 0.5).rounded())
                    .foregroundStyle(Palette.foreground)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    private var pictureURL: URL? {
        guard let account = model.account, let service = model.service, account.userID == service.session.userID else { return nil }
        return service.userImageURL(tag: account.imageTag, maxWidth: ArtworkSize.tier(forPixels: size * displayScale))
    }
}

/// The drawn avatar: one of eight gradients picked from the user ID, with
/// the name's first letter, or a person icon when there is no name. Drawn
/// here rather than fetched, so the name never goes to another service.
struct GeneratedAvatarView: View {
    let userID: String
    let name: String?
    let size: CGFloat

    var body: some View {
        let colors = GeneratedAvatar.colors(userID: userID)
        Circle()
            .fill(LinearGradient(colors: [Color(hex: colors.top), Color(hex: colors.bottom)],
                                 startPoint: .topLeading, endPoint: .bottomTrailing))
            .overlay {
                if let initial = GeneratedAvatar.initial(of: name) {
                    Text(initial)
                        // a fixed size: the letter belongs to the circle, which does not grow.
                        .font(.custom(NavigatorFace.semibold.rawValue, fixedSize: (size * 0.42).rounded()))
                        .foregroundStyle(.white)
                } else {
                    LucideIcon(.user, size: (size * 0.5).rounded())
                        .foregroundStyle(.white)
                }
            }
            .frame(width: size, height: size)
    }
}

// parity: account.avatar-button
/// The round account button at the top trailing edge of Home, Library and
/// Downloads. It opens Settings on the current tab. Account switching and
/// a list of sources will open from here later, so it stays one reusable
/// view.
struct AccountButton: View {
    /// The picture's size everywhere it shows as a button: the height of
    /// the bar's glass buttons on iOS 26, so it lines up with the one
    /// beside it, and a plain bar button's height before that.
    static var size: CGFloat {
        if #available(iOS 26, *) { 44 } else { 32 }
    }

    @Environment(AppRouter.self) private var router
    @Environment(HapticsService.self) private var haptics

    var body: some View {
        Button(action: open) {
            // no frame or padding: the bar centers the item on its own line,
            // and home's overlay puts it on that same line.
            AccountAvatar(size: Self.size)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Account and settings")
        .accessibilityIdentifier("account-button")
    }

    private func open() {
        haptics.play(.selection)
        router.open(.settings)
    }
}

#if os(iOS)
// parity: account.avatar-button
/// The account button and Ask Navigator in one glass capsule of two square
/// slots: the mark in the leading one, the picture inset in the trailing one. Both act on the
/// whole app rather than the page, so they share one place at the top
/// instead of Ask taking a tab. With Ask off in Settings or not supported,
/// the plain account button.
struct AccountPill: View {
    @Environment(\.openAskNavigator) private var openAsk
    @Environment(AppRouter.self) private var router
    @Environment(HapticsService.self) private var haptics

    /// The picture sits this far inside the capsule on three sides, so its
    /// circle is concentric with the capsule's end.
    static let inset: CGFloat = 4

    var body: some View {
        if let openAsk {
            pill(openAsk)
        } else {
            AccountButton()
        }
    }

    private func pill(_ openAsk: @escaping @MainActor () -> Void) -> some View {
        // the height of the bar's glass buttons, as the account button's picture.
        let height = AccountButton.size
        return HStack(spacing: 0) {
            Button(action: openAsk) {
                Image("ask-buno")
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
                    .frame(width: ControlMetrics.iconSize + 2, height: ControlMetrics.iconSize + 2)
                    .foregroundStyle(Palette.foreground)
                    // a slot as wide as the pill is tall: the mark sits where a round button's icon would.
                    .frame(width: height, height: height)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Ask Buno")
            .accessibilityIdentifier("ask-navigator")

            Button(action: openAccount) {
                // the same square slot, so both halves get a full-size target
                // and the picture sits 4 points inside the capsule's end.
                AccountAvatar(size: height - 2 * Self.inset)
                    .frame(width: height, height: height)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Account and settings")
            .accessibilityIdentifier("account-button")
        }
        .buttonStyle(.plain)
        .glassSurface(in: Capsule(), interactive: true, fallback: .fill(Palette.secondary))
    }

    private func openAccount() {
        haptics.play(.selection)
        router.open(.settings)
    }
}
#endif

/// The account pill as a trailing navigation bar item. On iOS 26 the bar's
/// shared glass is hidden, because the pill draws its own capsule (and a
/// lone picture is not boxed in a second circle, as the App Store does).
struct AccountToolbarItem: ToolbarContent {
    var body: some ToolbarContent {
        #if os(iOS)
        if #available(iOS 26, *) {
            ToolbarItem(placement: .topBarTrailing) {
                AccountPill()
            }
            .sharedBackgroundVisibility(.hidden)
        } else {
            ToolbarItem(placement: .topBarTrailing) {
                AccountPill()
            }
        }
        #else
        ToolbarItem {
            AccountButton()
        }
        #endif
    }
}

#if os(iOS)
extension View {
    /// Puts the account pill on Home where the bar puts it on Library and
    /// Downloads: the same row and trailing margin, so it stays still when
    /// the tab changes. Home hides its bar, so it draws the pill itself.
    ///
    /// `scrollSpace` is the scroll view's viewport space. The pill keeps its
    /// place while the page is pulled down past its top, and scrolls away
    /// with the page as normal.
    func accountButtonOverlay(topInset: CGFloat, scrollSpace: NamedCoordinateSpace) -> some View {
        modifier(AccountButtonOverlay(topInset: topInset, scrollSpace: scrollSpace))
    }
}

private struct AccountButtonOverlay: ViewModifier {
    let topInset: CGFloat
    let scrollSpace: NamedCoordinateSpace

    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var width: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .overlay(alignment: .topTrailing) {
            AccountPill()
                // on ipad the page's gutter, as on library, downloads and title pages.
                .padding(.trailing, sizeClass == .regular ? LayoutMetrics(size: CGSize(width: width, height: 0)).homeRailGutter : TabRootBar.margin(sizeClass))
                .padding(.top, top)
                .visualEffect { [scrollSpace] content, proxy in
                    // the pull-down stretches the hero but should not drag
                    // the pill with it, so cancel the overscroll. this is
                    // the same render-time read the hero's stretch uses, not
                    // a second scroll observer.
                    content.offset(y: -max(0, proxy.frame(in: scrollSpace).minY))
                }
        }
    }

    /// The pill's top edge, centered on the bar's button row.
    private var top: CGFloat {
        // the bar's row starts at the window's top inset (the status bar) on
        // iphone and ipad alike. home's own inset is the same on a phone, but
        // on an ipad it also clears the tab bar, which shares the bar's row.
        let window = Self.windowTopInset ?? topInset
        // on ipad the row is the floating tab bar's, which ipados 26 puts 8 points lower.
        let row = sizeClass == .regular ? CGFloat(ArtworkToolbar.tabBarTop(windowTopInset: Double(window))) : window
        return row + (TabRootBar.rowHeight - AccountButton.size) / 2
    }

    /// The window's top safe area (the status bar), without the inset the
    /// iPad floating tab bar adds.
    @MainActor
    private static var windowTopInset: CGFloat? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        return scene?.keyWindow?.safeAreaInsets.top
    }
}
#endif
