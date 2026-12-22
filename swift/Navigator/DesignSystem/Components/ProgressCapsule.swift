import SwiftUI

/// The app's one watch progress bar: a 36 by 4 point capsule that sits
/// before a short status, such as the episode facts, the Continue Watching
/// card's row and a library caption. The fill is the accent; the
/// track follows the text beside it, and so does the fill in Monochrome.
struct ProgressCapsule: View {
    let progress: Double
    let track: Color
    let fill: Color

    static let width: CGFloat = 36
    static let height: CGFloat = 4
    /// The space between the capsule and the text after it.
    static let gap: CGFloat = 6

    var body: some View {
        Capsule()
            .fill(track)
            .frame(width: Self.width, height: Self.height)
            .overlay(alignment: .leading) {
                Capsule()
                    .fill(AccentTheme.shared.accent == .monochrome ? fill : Palette.primary)
                    .frame(width: Self.width * min(1, max(0, progress)), height: Self.height)
            }
            .accessibilityHidden(true)
    }
}
