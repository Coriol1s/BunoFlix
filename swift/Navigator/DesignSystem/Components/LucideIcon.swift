import NavigatorKit
import SwiftUI

/// A Lucide icon, drawn the way `lucide-react-native` draws it: the 24 x 24
/// grid scaled to `size`, a round-capped stroke of `strokeWidth` grid units
/// (so it thickens with the size, as Lucide's default does), tinted by the
/// foreground style.
///
///     LucideIcon(.arrowRight, size: 20, strokeWidth: 2.25)
///     LucideIcon(.play, size: 12, filled: true)
///
/// `filled` also fills the outline, as mobile's `fill={color}` does for Play
/// and Star. Icons are decorative; label the control that contains them.
/// Use SF Symbols only where mobile does: the tab bar and native menus.
struct LucideIcon: View {
    let icon: Lucide
    var size: CGFloat = 24
    var strokeWidth: CGFloat?
    var filled = false

    init(_ icon: Lucide, size: CGFloat = 24, strokeWidth: CGFloat? = nil, filled: Bool = false) {
        self.icon = icon
        self.size = size
        self.strokeWidth = strokeWidth
        self.filled = filled
    }

    var body: some View {
        let width = (strokeWidth ?? icon.defaultStrokeWidth) * size / 24
        ZStack {
            if filled {
                LucideShape(icon: icon).fill()
            }
            LucideShape(icon: icon)
                .stroke(style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// The icon's outline scaled from the 24 x 24 grid into the given rect.
struct LucideShape: Shape {
    let icon: Lucide

    func path(in rect: CGRect) -> Path {
        let scale = min(rect.width, rect.height) / 24
        var transform = CGAffineTransform(translationX: rect.midX - 12 * scale, y: rect.midY - 12 * scale)
            .scaledBy(x: scale, y: scale)
        let source = icon.path
        return Path(source.copy(using: &transform) ?? source)
    }
}
