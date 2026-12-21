import NavigatorKit
import SwiftUI

// parity: platform.large-screen
/// Sizes derived from the current window, not the device. Every screen reads
/// these from the window size SwiftUI hands it, so rotation and Stage Manager
/// resizing re-layout in the same pass as the system's own resize.
///
/// Values follow the mobile app (`lib/hero-presentation.ts` `heroLayout`,
/// `components/media/media-section.tsx`, `lib/continue-watching.ts`). Never
/// read the device idiom or orientation here.
struct LayoutMetrics: Equatable {
    let size: CGSize

    init(size: CGSize) {
        self.size = size
    }

    /// Metrics for a screen that draws under the system bars: the width
    /// between the side insets and the full window height, as the mobile
    /// app's window dimensions measure it.
    init(container proxy: GeometryProxy) {
        let insets = proxy.safeAreaInsets
        self.init(size: CGSize(width: proxy.size.width, height: proxy.size.height + insets.top + insets.bottom))
    }

    var width: CGFloat { size.width }
    var height: CGFloat { size.height }

    #if os(tvOS)
    static let isTV = true
    #else
    static let isTV = false
    #endif

    /// 16 points on phones, 24 on medium windows, and 40 or 48 on a big
    /// iPad (`TitleLayout.wideGutter`).
    var gutter: CGFloat {
        if Self.isTV { return 80 }
        if width < 600 { return 16 }
        if width < 1000 { return 24 }
        return wideGutter ?? 32
    }

    /// The shared margin of a big window, or nil below 1000 points.
    var wideGutter: CGFloat? {
        if Self.isTV { return nil }
        return TitleLayout.wideGutter(width: Double(width)).map { CGFloat($0) }
    }

    var isLandscape: Bool { width > height }

    /// Rails, cards and detail columns switch to their roomy sizes at 720
    /// points.
    var isRoomy: Bool { Self.isTV || width >= 720 }

    /// The hero puts its copy on the leading edge from 768 points, or from
    /// 720 points in landscape so a phone turned sideways gets it too.
    var isWide: Bool { Self.isTV || width >= 768 || (isLandscape && width >= 720) }

    /// Section heading role for the current width.
    var sectionTitleRole: TypeRole { isRoomy ? .title : .sectionTitle }

    /// Room under the last row of a page that scrolls under the bottom
    /// safe area.
    // clears the floating tab bar on phones (90 pt covers bar + home
    // indicator), or just the home indicator when tabs sit at the top on a
    // roomy ipad. a fixed floor, not the inset alone, because the inset
    // shrinks while the stream page hides the tab bar.
    func endClearance(bottomInset: CGFloat) -> CGFloat {
        isRoomy ? max(bottomInset, 16) + 8 : max(bottomInset, 90) + 16
    }

    // MARK: Hero

    /// About 68% of the height in landscape and a cinematic share in
    /// portrait, at most 740 points, so the first rail stays in view.
    /// Includes the top safe area: the hero runs under the status bar.
    var heroHeight: CGFloat {
        if Self.isTV { return height * 0.72 }
        if isWide {
            return min(740, height * 0.72, max(384, min(width * 0.66, height * 0.68)))
        }
        return min(704, max(480, min(width * 1.34, height * 0.8)))
    }

    /// The width the hero copy (wordmark, facts, synopsis) may use.
    var heroCopyWidth: CGFloat {
        if Self.isTV { return 900 }
        return isWide ? min(460, width * 0.5) : max(0, width - 32)
    }

    /// The reserved wordmark slot. It stays this size while the logo loads.
    var logoSize: CGSize {
        if Self.isTV { return CGSize(width: 640, height: 200) }
        let height: CGFloat = isWide ? 136 : 112
        let width = max(0, min(heroCopyWidth * 0.92, isWide ? 440 : 380))
        return CGSize(width: width, height: height)
    }

    /// Side padding of the hero copy: 32 points when wide (more on a big
    /// iPad), 16 when centered.
    var heroPadding: CGFloat {
        if Self.isTV { return 80 }
        return isWide ? wideGutter ?? 32 : 16
    }

    /// Space under the dot rail at the bottom of the hero.
    var heroBottomGap: CGFloat { isWide ? 20 : 16 }

    /// Gap between the wordmark and the metadata line.
    var heroIdentityGap: CGFloat { isWide ? 16 : 12 }

    var homeRailGutter: CGFloat {
        if Self.isTV { return gutter }
        if let wideGutter { return wideGutter }
        return isRoomy ? 24 : 16
    }

    // MARK: Rails

    var railSpacing: CGFloat { Self.isTV ? 48 : Spacing.m }

    /// 2:3 poster width. Phones fit about 2.7 cards; roomy windows use 144.
    var posterWidth: CGFloat {
        if Self.isTV { return 220 }
        if isRoomy { return 144 }
        return min(152, max(116, ((width - 32 - 2.35 * Spacing.m) / 2.7).rounded(.down)))
    }

    /// Continue Watching card width. Roomy windows fit about two full cards
    /// and part of a third, at most 360 points.
    var continueWidth: CGFloat {
        if Self.isTV { return 480 }
        if isRoomy {
            return min(360, ((width - homeRailGutter - 2 * railSpacing) / 2.4).rounded(.down))
        }
        let preferred = min(264, max(216, (width * 0.64).rounded()))
        return max(1, min(preferred, width - 32))
    }
}
