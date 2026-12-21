import Foundation

/// How host-drawn text subtitles look. The choices, names and values match
/// the web player's `lib/subtitle-appearance.ts` and
/// `components/subtitle-text.module.css`, so a viewer's habits carry over.
/// Picture subtitles (PGS, DVD) are images and keep their own look.
public enum SubtitleSize: String, CaseIterable, Sendable {
    case extraSmall = "extra-small"
    case small
    case standard
    case large
    case extraLarge = "extra-large"
    case xxLarge = "xx-large"

    public var title: String {
        switch self {
        case .extraSmall: "Extra small"
        case .small: "Small"
        case .standard: "Standard"
        case .large: "Large"
        case .extraLarge: "Extra large"
        case .xxLarge: "Huge"
        }
    }

    /// Multiplies the player's width-based size (18 to 30 points).
    public var scale: Double {
        switch self {
        case .extraSmall: 0.65
        case .small: 0.8
        case .standard: 1
        case .large: 1.2
        case .extraLarge: 1.5
        case .xxLarge: 1.8
        }
    }
}

public enum SubtitleColor: String, CaseIterable, Sendable {
    case white
    case warmWhite = "warm-white"
    case yellow
    case lightBlue = "light-blue"

    public var title: String {
        switch self {
        case .white: "White"
        case .warmWhite: "Warm white"
        case .yellow: "Yellow"
        case .lightBlue: "Light blue"
        }
    }

    /// sRGB, 0xRRGGBB.
    public var rgb: UInt32 {
        switch self {
        case .white: 0xFFFFFF
        case .warmWhite: 0xFFF4DC
        case .yellow: 0xFFE45C
        case .lightBlue: 0xBDE7FF
        }
    }
}

public enum SubtitleOutline: String, CaseIterable, Sendable {
    case thin
    case strong
    case none

    public var title: String {
        switch self {
        case .thin: "Thin"
        case .strong: "Strong"
        case .none: "None"
        }
    }

    /// The black stroke around each glyph, in points. None also drops the
    /// soft shadow, as on the web.
    public var strokeWidth: Double {
        switch self {
        case .thin: 1.5
        case .strong: 3
        case .none: 0
        }
    }
}

/// Where the second subtitle track sits. The values match the web player's
/// `secondarySubtitlePlacement` setting.
public enum SecondarySubtitlePlacement: String, CaseIterable, Sendable {
    /// Near the top of the picture, clear of the main subtitles.
    case top
    /// Stacked directly above the main subtitle block.
    case above

    public var title: String {
        switch self {
        case .top: "Top"
        case .above: "Above main"
        }
    }
}

/// How see-through the second subtitle track is, as a whole percent. Matches
/// the web player's `secondarySubtitleOpacity`.
public enum SecondarySubtitleOpacity {
    public static let range = 30...100
    public static let step = 10
    public static let standard = 80

    /// Snaps any stored or dragged value to the nearest step inside the
    /// range, so an old or hand-edited value cannot dim the text past reading.
    public static func clamp(_ percent: Int) -> Int {
        let snapped = Int((Double(percent) / Double(step)).rounded()) * step
        return min(range.upperBound, max(range.lowerBound, snapped))
    }
}
