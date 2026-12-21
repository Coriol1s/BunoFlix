import SwiftUI

/// Spindle S11 from assets/identity/navigator-mark.svg. The surrounding
/// control or message supplies the accessible name.
struct NavigatorMark: View {
    let size: CGFloat
    /// Brand teal in Ask's own messages; a control passes its glyph color,
    /// so the mark reads as an icon beside the bar's other icons.
    var tint: Color = Palette.brand

    var body: some View {
        Image("navigator-mark")
            .resizable()
            .scaledToFit()
            .frame(width: size, height: size)
            .foregroundStyle(tint)
            .accessibilityHidden(true)
    }
}
