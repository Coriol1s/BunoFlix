import SwiftUI
import UIKit

/// Sunghyun Sans, the Navigator typeface. The four faces ship in
/// `DesignSystem/Fonts` and are registered with `UIAppFonts` in Info.plist.
/// They match the four `font-nav` families in `mobile/tailwind.config.js`.
enum NavigatorFace: String, Sendable {
    /// `font-nav`
    case regular = "SunghyunSans-Regular"
    /// `font-nav-medium`
    case medium = "SunghyunSans-Medium"
    /// `font-nav-semibold`
    case semibold = "SunghyunSans-SemiBold"
    /// `font-nav-bold`
    case bold = "SunghyunSans-Bold"

    /// The face's natural line height as a multiple of its size. All four
    /// faces share the same vertical metrics: 1.2 times the size.
    static let naturalLineHeight: CGFloat = UIFont(name: NavigatorFace.regular.rawValue, size: 100).map { $0.lineHeight / 100 } ?? 1.2
}

/// A named text style from the mobile app. Each role keeps the mobile face,
/// size, line height and letter spacing. Tailwind sizes carry their default
/// line heights (`text-xs` 12/16, `text-sm` 14/20, `text-base` 16/24,
/// `text-lg` 18/28, `text-xl` 20/28, `text-2xl` 24/32, `text-3xl` 30/36), and
/// inline mobile styles keep their own values.
///
/// Apply a role with `.navigatorFont(_:)`. Every role scales with Dynamic
/// Type along the curve of its `textStyle`. tvOS sizes are larger for the
/// 10-foot distance.
struct TypeRole: Sendable {
    let face: NavigatorFace
    let size: CGFloat
    /// The line box height at the default text size, as React Native's
    /// `lineHeight`. nil keeps the face's natural height, which is what mobile
    /// gets from an arbitrary size such as `text-[17px]`.
    var lineHeight: CGFloat?
    /// The Dynamic Type curve the role follows.
    let textStyle: Font.TextStyle
    /// Letter spacing as a fraction of the size. Tailwind `tracking-tight`
    /// is -0.025.
    var tracking: CGFloat = 0

    #if os(tvOS)
    /// The TV scale. A 17-point iOS body becomes 29 points, as tvOS does.
    static let platformScale: CGFloat = 1.7
    #else
    static let platformScale: CGFloat = 1
    #endif

    /// The size at the default text size on this platform.
    var pointSize: CGFloat { (size * Self.platformScale).rounded() }

    /// The face at this size, scaled with Dynamic Type. Use it for a run
    /// inside an interpolated `Text`; use `.navigatorFont(_:)` everywhere else.
    var font: Font { .custom(face.rawValue, size: pointSize, relativeTo: textStyle) }

    /// The same role in another face, such as a bold separator in a medium line.
    func face(_ face: NavigatorFace) -> TypeRole {
        TypeRole(face: face, size: size, lineHeight: lineHeight, textStyle: textStyle, tracking: tracking)
    }

    /// The same role at another iOS size. The line height keeps its ratio.
    func size(_ newSize: CGFloat) -> TypeRole {
        TypeRole(face: face, size: newSize, lineHeight: lineHeight.map { $0 * newSize / size }, textStyle: textStyle, tracking: tracking)
    }

    /// Letter spacing and extra leading in points at a Dynamic Type size.
    func metrics(at dynamicTypeSize: DynamicTypeSize) -> (tracking: CGFloat, leading: CGFloat) {
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(dynamicTypeSize))
        let scale = UIFontMetrics(forTextStyle: textStyle.uiTextStyle)
        let scaledSize = scale.scaledValue(for: pointSize, compatibleWith: traits)
        guard let lineHeight else { return (tracking * scaledSize, 0) }
        let scaledLineHeight = scale.scaledValue(for: (lineHeight * Self.platformScale).rounded(), compatibleWith: traits)
        return (tracking * scaledSize, max(0, scaledLineHeight - scaledSize * NavigatorFace.naturalLineHeight))
    }
}

extension TypeRole {
    /// Screen titles: Settings, Search. `text-3xl font-nav-semibold tracking-tight`.
    static let largeTitle = TypeRole(face: .semibold, size: 30, lineHeight: 36, textStyle: .largeTitle, tracking: -0.025)
    /// Page headings such as "Sign in to Jellyfin". `text-[28px] leading-[34px] font-nav-semibold`.
    static let pageHeading = TypeRole(face: .semibold, size: 28, lineHeight: 34, textStyle: .title)
    /// The sign-in drawer and dialog heading. `text-[22px] leading-7 font-nav-semibold`.
    static let sheetHeading = TypeRole(face: .semibold, size: 22, lineHeight: 28, textStyle: .title2)
    /// A Quick Connect code: large, widely spaced digits that read across a
    /// room. Use it with `.monospacedDigit()`.
    static let code = TypeRole(face: .semibold, size: 44, lineHeight: 52, textStyle: .largeTitle, tracking: 0.12)
    /// Section headings on roomy windows (720 points and wider). `text-2xl font-nav-semibold tracking-tight`.
    static let title = TypeRole(face: .semibold, size: 24, lineHeight: 32, textStyle: .title2, tracking: -0.025)
    /// Section headings on compact windows. `text-xl font-nav-semibold tracking-tight`.
    static let sectionTitle = TypeRole(face: .semibold, size: 20, lineHeight: 28, textStyle: .title3, tracking: -0.025)
    /// Group headings inside a screen, such as Appearance in Settings. `text-lg font-nav-medium`.
    static let headline = TypeRole(face: .medium, size: 18, lineHeight: 28, textStyle: .headline)
    /// Running text, the mobile `Text` default. `text-base font-nav`.
    static let body = TypeRole(face: .regular, size: 16, lineHeight: 24, textStyle: .callout)
    /// Emphasized running text and list labels. `text-base font-nav-medium`.
    static let bodyMedium = TypeRole(face: .medium, size: 16, lineHeight: 24, textStyle: .callout)
    /// The hero overview on wide windows. `text-[16px] leading-[22px]`.
    static let heroDescription = TypeRole(face: .regular, size: 16, lineHeight: 22, textStyle: .callout)
    /// Title page overviews. `text-[15px] leading-[23px]`.
    static let synopsis = TypeRole(face: .regular, size: 15, lineHeight: 23, textStyle: .subheadline)
    /// Inline errors and notices. `text-[15px] leading-5`.
    static let notice = TypeRole(face: .regular, size: 15, lineHeight: 20, textStyle: .subheadline)
    /// View and Play pills. `text-[17px] font-nav-semibold`.
    static let action = TypeRole(face: .semibold, size: 17, textStyle: .body)
    /// The quieter detail after the verb in a Play pill, such as "S1 E3". `text-[17px] font-nav-medium`.
    static let actionDetail = TypeRole(face: .medium, size: 17, textStyle: .body)
    /// Ordinary buttons. `text-sm font-nav-medium`.
    static let control = TypeRole(face: .medium, size: 14, lineHeight: 20, textStyle: .subheadline)
    /// Poster card titles. `text-sm font-nav-medium`.
    static let cardTitle = TypeRole(face: .medium, size: 14, lineHeight: 20, textStyle: .subheadline)
    /// Poster card year and type. `text-xs`. Use with `Palette.mutedForeground`.
    static let cardSubtitle = TypeRole(face: .regular, size: 12, lineHeight: 16, textStyle: .caption)
    /// Hero facts on compact windows. 14/20 `font-nav-medium`.
    static let metadata = TypeRole(face: .medium, size: 14, lineHeight: 20, textStyle: .subheadline)
    /// Hero facts on wide windows. 15/20 `font-nav-medium`.
    static let metadataWide = TypeRole(face: .medium, size: 15, lineHeight: 20, textStyle: .subheadline)
    /// Continue Watching captions and other small facts. 13/18 `font-nav`.
    static let footnote = TypeRole(face: .regular, size: 13, lineHeight: 18, textStyle: .footnote)
    /// A status line of short facts beside a progress capsule: episode
    /// facts and library captions. 13/18 `font-nav-medium`, with
    /// monospaced digits at the call site.
    static let facts = TypeRole(face: .medium, size: 13, lineHeight: 18, textStyle: .footnote)
    /// Muted helper text. `variant="muted"`: `text-sm`.
    static let caption = TypeRole(face: .regular, size: 14, lineHeight: 20, textStyle: .subheadline)
    /// The "EPISODE 3" eyebrow on episode cards. 12/15 `font-nav-medium`, 0.4 letter spacing.
    static let episodeEyebrow = TypeRole(face: .medium, size: 12, lineHeight: 15, textStyle: .caption, tracking: 0.4 / 12)
    /// Episode card titles and Library list row titles. 16/20 `font-nav-medium`.
    static let episodeTitle = TypeRole(face: .medium, size: 16, lineHeight: 20, textStyle: .callout)
    /// Episode card synopses. 14/18 `font-nav`.
    static let episodeSynopsis = TypeRole(face: .regular, size: 14, lineHeight: 18, textStyle: .subheadline)
    /// Season menu labels and title page rail headings. `text-xl font-nav-semibold`.
    static let railTitle = TypeRole(face: .semibold, size: 20, lineHeight: 28, textStyle: .title3)
    /// Cast names. 15/19 `font-nav-semibold`.
    static let castName = TypeRole(face: .semibold, size: 15, lineHeight: 19, textStyle: .subheadline)
    /// Cast roles. 14/19 `font-nav`, muted.
    static let castRole = TypeRole(face: .regular, size: 14, lineHeight: 19, textStyle: .subheadline)
    /// Stream card headings ("2160p"). `text-[15px] font-nav-semibold`.
    static let streamHeading = TypeRole(face: .semibold, size: 15, lineHeight: 20, textStyle: .subheadline)
    /// The episode title beside the iPad stream list. 36/42 `font-nav-semibold tracking-tight`.
    static let streamEpisodeTitle = TypeRole(face: .semibold, size: 36, lineHeight: 42, textStyle: .largeTitle, tracking: -0.025)
    /// Chips and badges. `text-xs font-nav-medium`.
    static let chip = TypeRole(face: .medium, size: 12, lineHeight: 16, textStyle: .caption)
    /// Hero wordmark fallback when a title has no logo. `text-3xl font-nav-bold tracking-tight`.
    static let wordmarkFallback = TypeRole(face: .bold, size: 30, lineHeight: 36, textStyle: .largeTitle, tracking: -0.025)
    /// Title page wordmark fallback. `text-[32px] font-nav-semibold tracking-tight leading-[37px]`.
    static let detailWordmarkFallback = TypeRole(face: .semibold, size: 32, lineHeight: 37, textStyle: .largeTitle, tracking: -0.025)
    /// Continue Watching wordmark fallback. 20/24 `font-nav-semibold`.
    static let resumeWordmarkFallback = TypeRole(face: .semibold, size: 20, lineHeight: 24, textStyle: .title3)
    /// Grouped list rows: the system's 17-point body. Use with `.font(_:)`
    /// so rows keep the list's own row height.
    static let row = TypeRole(face: .regular, size: 17, textStyle: .body)
    /// A second line or trailing value in a grouped list row.
    static let rowDetail = TypeRole(face: .regular, size: 15, textStyle: .subheadline)
    /// Grouped list section headers and footers: the system's 13-point footnote.
    static let listNote = TypeRole(face: .regular, size: 13, textStyle: .footnote)
    /// Inline navigation bar titles, the system's 17-point semibold title.
    static let navigationTitle = TypeRole(face: .semibold, size: 17, textStyle: .headline)
    /// Tab bar labels: the system's 10-point semibold label, in Sunghyun Sans.
    static let tabLabel = TypeRole(face: .semibold, size: 10, textStyle: .caption2)
}

extension View {
    /// Applies a type role: the Sunghyun Sans face and size, its letter
    /// spacing and its line height, all scaled with Dynamic Type.
    ///
    ///     Text(item.name).navigatorFont(.cardTitle)
    ///
    /// The line height works like React Native's and CSS's: lines are
    /// `lineHeight` apart and half the extra leading sits above the first line
    /// and below the last, so a one-line label is as tall as on mobile. Apply
    /// it to a `Text` or a one-line label. A container gets the outer leading
    /// once, not per child.
    func navigatorFont(_ role: TypeRole) -> some View {
        modifier(NavigatorFontModifier(role: role))
    }
}

private struct NavigatorFontModifier: ViewModifier {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let role: TypeRole

    func body(content: Content) -> some View {
        let metrics = role.metrics(at: dynamicTypeSize)
        content
            .font(role.font)
            .tracking(metrics.tracking)
            .lineSpacing(metrics.leading)
            .padding(.vertical, metrics.leading / 2)
    }
}

extension TypeRole {
    /// The role as a UIKit font, for UIKit appearance proxies such as the
    /// navigation and tab bars. Scaled with Dynamic Type.
    var uiFont: UIFont { uiFont(scaled: true) }

    /// The role as a UIKit font, optionally at its fixed size.
    func uiFont(scaled: Bool) -> UIFont {
        let base = UIFont(name: face.rawValue, size: pointSize) ?? .systemFont(ofSize: pointSize)
        return scaled ? UIFontMetrics(forTextStyle: textStyle.uiTextStyle).scaledFont(for: base) : base
    }
}

extension Font.TextStyle {
    var uiTextStyle: UIFont.TextStyle {
        switch self {
        #if os(tvOS)
        // tvOS has no large title style.
        case .largeTitle: .title1
        #else
        case .largeTitle: .largeTitle
        #endif
        case .title: .title1
        case .title2: .title2
        case .title3: .title3
        case .headline: .headline
        case .subheadline: .subheadline
        case .body: .body
        case .callout: .callout
        case .footnote: .footnote
        case .caption: .caption1
        case .caption2: .caption2
        default: .body
        }
    }
}
