import SwiftUI

/// A 4-point spacing unit with an 8-point primary rhythm (mobile DESIGN.md,
/// Adaptive layout). Page gutters live in `LayoutMetrics` because they
/// depend on the window width.
enum Spacing {
    static let xxs: CGFloat = 2
    static let xs: CGFloat = 4
    static let s: CGFloat = 8
    /// Gap between a section heading and its rail, and between rail cards.
    static let m: CGFloat = 12
    static let l: CGFloat = 16
    static let xl: CGFloat = 20
    static let xxl: CGFloat = 24
    static let xxxl: CGFloat = 32
    static let huge: CGFloat = 48
}

/// Corner radii. `--radius` is 0.625rem (10 points) in global.css.
enum Radius {
    /// `rounded-sm`, and the age rating badge.
    static let small: CGFloat = 6
    /// `rounded-md`.
    static let medium: CGFloat = 8
    /// `rounded-lg`: poster artwork and episode stills.
    static let large: CGFloat = 10
    /// `rounded-xl` and ordinary buttons: Continue Watching cards, cards.
    static let card: CGFloat = 12
    /// Large buttons.
    static let largeButton: CGFloat = 14
    /// The default glass surface.
    static let surface: CGFloat = 16
    /// Lifted menu plates, concentric with 10-point artwork.
    static let plate: CGFloat = 22
}

/// Control sizes shared across screens.
enum ControlMetrics {
    /// Primary controls and touch targets.
    static let minHeight: CGFloat = 48
    /// Compact glass buttons (Back) draw 40 points inside a 48-point target.
    static let compactHeight: CGFloat = 40
    /// The hero dot rail keeps a 44-point touch height.
    static let railHeight: CGFloat = 44
    /// View keeps at least this width.
    static let pillMinWidth: CGFloat = 128
    /// Pill horizontal padding (`px-6`).
    static let pillPadding: CGFloat = 24
    /// Icons inside pills and glass buttons.
    static let iconSize: CGFloat = 20
    /// The Lucide stroke for icon buttons beside the play button: about
    /// 2.1 points at 20 points, the stem of its semibold label, so the row
    /// reads at one weight.
    static let actionIconStroke: CGFloat = 2.5
    /// Metadata and genre chips.
    static let chipHeight: CGFloat = 24
}
