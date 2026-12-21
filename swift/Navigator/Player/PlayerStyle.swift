import NavigatorKit
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// Every text style in the player, one case per style in the mobile player
/// components, with its size, Sunghyun Sans face and tabular figures. The
/// player sets type only through `playerFont(_:)`.
///
/// Draws the bundled Sunghyun Sans faces (registered in Info.plist by the
/// design system) at fixed player sizes, scaled for Dynamic Type where the
/// mobile player scales.
enum PlayerFont {
    /// `titleText`: 22 points on phones, 26 on tablets, tracking -0.3.
    case title(CGFloat)
    /// `metadataText`: the year or episode line above the title.
    case metadata
    /// `timeText`: elapsed and remaining time.
    case time
    /// `statusPillText`: "2× speed", "Buffering…", "+10s".
    case status
    /// `speedBadgeText`: the speed on the speed button when it is not 1×.
    case speedBadge
    /// `errorTitle`, `errorSubtitle` and `retryText`.
    case errorTitle, errorDetail, retry
    /// `loadingFallback`: the title when the wordmark is missing.
    case loadingTitle
    /// Drawer `title`, `sectionLabel`, `rowLabel`, `rowDetail` and `empty`.
    case drawerTitle, drawerSection, drawerRow, drawerDetail, drawerEmpty
    /// Host-drawn subtitles, sized by the window and not by Dynamic Type.
    case subtitle(CGFloat)
    /// The skip pill: "Skip intro", "Undo". 15 points, 17 on a tablet.
    case skipPill(CGFloat)
    /// The Up Next card: the "Up next" caption, the episode line, its text
    /// buttons and the "Plays in 8 s" timer.
    case upNextCaption, upNextTitle, upNextAction, upNextTimer

    enum Face: String {
        case regular = "SunghyunSans-Regular"
        case medium = "SunghyunSans-Medium"
        case semibold = "SunghyunSans-SemiBold"

        var weight: Font.Weight {
            switch self {
            case .regular: .regular
            case .medium: .medium
            case .semibold: .semibold
            }
        }
    }

    var size: CGFloat {
        switch self {
        case .title(let size), .subtitle(let size), .skipPill(let size): size
        case .metadata, .errorDetail, .drawerEmpty, .upNextAction: 14
        case .time, .status, .drawerDetail: 13
        case .speedBadge, .drawerSection, .upNextCaption, .upNextTimer: 12
        case .errorTitle: 18
        case .retry, .drawerRow, .upNextTitle: 15
        case .loadingTitle: 24
        case .drawerTitle: 17
        }
    }

    var face: Face {
        switch self {
        case .metadata, .drawerRow, .subtitle, .upNextCaption, .upNextTimer: .medium
        case .errorDetail, .drawerDetail, .drawerEmpty: .regular
        default: .semibold
        }
    }

    var tabular: Bool {
        switch self {
        case .time, .status, .speedBadge, .drawerDetail, .upNextTimer: true
        default: false
        }
    }

    var tracking: CGFloat {
        if case .title = self { return -0.3 }
        return 0
    }

    /// Mobile text follows the system text size, except subtitles.
    var scalesWithDynamicType: Bool {
        if case .subtitle = self { return false }
        return true
    }
}

extension View {
    func playerFont(_ style: PlayerFont) -> some View {
        modifier(PlayerFontModifier(style: style))
    }
}

struct PlayerFontModifier: ViewModifier {
    let style: PlayerFont
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    func body(content: Content) -> some View {
        content
            // Sunghyun Sans at the size above; Dynamic Type is applied there.
            .font(.custom(style.face.rawValue, fixedSize: size))
            .tracking(style.tracking)
            .monospacedDigit(style.tabular)
    }

    private var size: CGFloat {
        #if os(iOS)
        guard style.scalesWithDynamicType else { return style.size }
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(dynamicTypeSize))
        return UIFontMetrics.default.scaledValue(for: style.size, compatibleWith: traits)
        #else
        return style.size
        #endif
    }
}

private extension View {
    @ViewBuilder func monospacedDigit(_ enabled: Bool) -> some View {
        if enabled { monospacedDigit() } else { self }
    }
}

/// Colour and motion for the player chrome, from `mobile/DESIGN.md` and the
/// mobile player components. Kept here so the chrome stays self-contained
/// while the shared design system lands separately.
enum PlayerStyle {

    /// cubic-bezier(0.23, 1, 0.32, 1), the overlay ease.
    static func ease(_ duration: Double) -> Animation { .timingCurve(0.23, 1, 0.32, 1, duration: duration) }

    static let scrimStops: [Gradient.Stop] = [
        .init(color: .black.opacity(0.49), location: 0),
        .init(color: .black.opacity(0.22), location: 0.22),
        .init(color: .black.opacity(0.22), location: 0.56),
        .init(color: .black.opacity(0.56), location: 0.78),
        .init(color: .black.opacity(0.88), location: 1),
    ]

    static let timeColor = Color.white.opacity(0.72)
    static let metadataColor = Color.white.opacity(0.78)
    static let fallbackFill = Color(red: 26 / 255, green: 26 / 255, blue: 30 / 255).opacity(0.8)
    static let statusFallbackFill = Color(red: 18 / 255, green: 18 / 255, blue: 22 / 255).opacity(0.84)
    static let drawerFallbackFill = Color(red: 20 / 255, green: 20 / 255, blue: 24 / 255)
}

/// Haptics on the mobile app's vocabulary. Apple TV has none. Every call
/// goes through the app's `HapticsService`, so the Haptic feedback setting
/// turns the player's haptics off too.
@MainActor
enum PlayerHaptics {
    /// Set once at launch. The player's code is not always a view (the model
    /// fires haptics too), so it cannot read the environment.
    static var service: HapticsService?

    #if os(iOS)
    private static let lightGenerator = UIImpactFeedbackGenerator(style: .light)
    private static let softGenerator = UIImpactFeedbackGenerator(style: .soft)
    #endif

    /// A light tick for a button or a choice.
    static func selection() {
        play(.selection)
    }

    /// Plays any feedback of the shared vocabulary through the setting.
    static func play(_ feedback: HapticFeedback) {
        service?.play(feedback)
    }

    /// The firmer press of holding the timeline, as on the Home rail.
    static func railPress() {
        #if os(iOS)
        guard service?.isEnabled == true else { return }
        softGenerator.impactOccurred(intensity: 0.9)
        #endif
    }

    /// A chapter crossing while scrubbing.
    static func railDot() {
        #if os(iOS)
        guard service?.isEnabled == true else { return }
        lightGenerator.impactOccurred(intensity: 0.5)
        #endif
    }

    static func prepare() {
        service?.prepare(.selection)
        #if os(iOS)
        guard service?.isEnabled == true else { return }
        softGenerator.prepare()
        #endif
    }
}
