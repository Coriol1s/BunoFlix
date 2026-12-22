import SwiftUI
import UIKit

/// The neutral Navigator palette. Values are the sRGB conversions of
/// `mobile/global.css` (and `mobile/lib/theme.ts`). Every color resolves for
/// the current color scheme, so `preferredColorScheme` and
/// `.environment(\.colorScheme, ...)` switch them without extra code.
enum Palette {
    static let background = Color(light: 0xFFFFFF, dark: 0x0A0A0A)
    static let foreground = Color(light: 0x0A0A0A, dark: 0xFAFAFA)
    static let brand = Color(light: 0x27272A, dark: 0xFFFFFF)
    static let card = Color(light: 0xFFFFFF, dark: 0x171717)
    static let cardForeground = foreground
    static let popover = card
    static let popoverForeground = foreground
    /// The accent chosen in Settings.
    static var primary: Color { AccentTheme.shared.accent.swiftUIColor }
    static var primaryForeground: Color { AccentTheme.shared.accent == .monochrome ? background : .white }
    static let secondary = Color(light: 0xF4F4F5, dark: 0x27272A)
    static let secondaryForeground = Color(light: 0x18181B, dark: 0xFAFAFA)
    static let muted = Color(light: 0xF5F5F5, dark: 0x262626)
    static let mutedForeground = Color(light: 0x636363, dark: 0xA1A1A1)
    /// Secondary text on a translucent sheet. Blurred artwork can darken the
    /// glass to about #BDBDBD in light mode, so this stays at 4.5:1 there.
    static let glassMutedForeground = Color(light: 0x4D4D4D, dark: 0xA1A1A1)
    static let accent = muted
    static let accentForeground = Color(light: 0x171717, dark: 0xFAFAFA)
    static let destructive = Color(light: 0xDF2225, dark: 0xFF6467)
    static let destructiveForeground = Color(light: 0xFAFAFA, dark: 0xFB2C36)
    static let border = Color(light: 0xE5E5E5, dark: 0x232323)
    static let input = Color(light: 0xE5E5E5, dark: 0x2F2F2F)
    static var ring: Color { primary }
    /// Behind a grouped list (Settings, licenses), as iOS draws its system
    /// grouped background: a pale gray in light mode, the page black in dark.
    /// The gray is deliberate. iOS uses it to mark settings and forms, apart
    /// from white content pages.
    static let groupedBackground = Color(light: 0xF2F2F2, dark: 0x0A0A0A)
    /// The rows of a grouped list, raised from `groupedBackground`.
    static let groupedRow = Color(light: 0xFFFFFF, dark: 0x1A1A1A)
    /// Loading skeletons: a step darker than `muted` in light mode so the
    /// shapes show on white, as mobile's skeleton shade.
    static let skeleton = Color(light: 0xDEDEDE, dark: 0x242424)

    /// Text and controls drawn over artwork (hero and title headers). Light
    /// mode puts dark text on a white wash; dark mode puts white text on a
    /// dark scrim.
    enum OnArtwork {
        static let title = foreground
        static let metadata = Color(light: 0x333333, dark: 0xFFFFFF, darkOpacity: 0.85)
        static let separator = Color(light: 0x666666, dark: 0xFFFFFF, darkOpacity: 0.65)
        static let description = Color(light: 0x202020, dark: 0xFFFFFF, darkOpacity: 0.88)
        static let dotActive = Color(light: 0x202020, dark: 0xFFFFFF)
        static let dotInactive = Color(light: 0x000000, lightOpacity: 0.26, dark: 0xFFFFFF, darkOpacity: 0.44)
    }

    /// The View and Play pills. They invert the theme: a light pill with dark
    /// text in dark mode, a dark pill with light text in light mode. Resolve
    /// these with `colors(for:)` before entering a forced glass appearance.
    enum Action {
        struct Colors {
            /// Glass tint, and the solid fill where glass is off.
            let fill: Color
            /// Label and icon color: the page background.
            let label: Color
            /// The quieter episode detail after Play's verb.
            let detail: Color
            /// The glass appearance that matches the fill.
            let glassScheme: ColorScheme
        }

        static func colors(for scheme: ColorScheme) -> Colors {
            scheme == .dark
                ? Colors(fill: Color(hex: 0xFFFFFF), label: Color(hex: 0x0A0A0A), detail: Color(hex: 0x555555), glassScheme: .light)
                : Colors(fill: Color(hex: 0x0A0A0A), label: Color(hex: 0xFFFFFF), detail: Color(hex: 0xD4D4D4), glassScheme: .dark)
        }
    }

    /// Continue Watching cards are always dark artwork cards.
    enum Resume {
        static let surface = Color(hex: 0x171717)
        static let text = Color(hex: 0xDEDEDE)
        static let track = Color(hex: 0xFFFFFF, opacity: 0.25)
        static let fill = Color(hex: 0xDEDEDE)
        static let outline = Color(hex: 0xFFFFFF, opacity: 0.12)
    }

    /// The dark artwork scrim color, rgb(6, 10, 12).
    static let scrim = Color(red: 6 / 255, green: 10 / 255, blue: 12 / 255)
}

extension Color {
    /// An sRGB color from a 24-bit hex value.
    init(hex: UInt32, opacity: Double = 1) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: opacity
        )
    }

    /// A color with separate light and dark values.
    init(light: UInt32, lightOpacity: Double = 1, dark: UInt32, darkOpacity: Double = 1) {
        self.init(uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(hex: dark, alpha: darkOpacity)
                : UIColor(hex: light, alpha: lightOpacity)
        })
    }
}

private extension UIColor {
    convenience init(hex: UInt32, alpha: Double) {
        self.init(
            red: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: alpha
        )
    }
}
