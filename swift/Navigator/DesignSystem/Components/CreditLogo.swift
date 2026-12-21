import NavigatorKit
import SwiftUI

/// How the licenses screen draws an entry's logo. Logo images live in
/// `Assets.xcassets` as `credit-<id>`, with their sources in
/// `DesignSystem/Licenses/CreditLogos-NOTICE.txt`.
enum CreditLogo: Hashable, Sendable {
    /// A logo image in its own colors. A one-color logo needs a dark
    /// appearance variant in its image set so it stays visible.
    case color(String)
    /// A square, full-bleed app icon image, clipped to rounded corners.
    case appIcon(String)
    /// A Lucide icon on a muted tile, for an entry with no logo of its own.
    case symbol(Lucide)
    /// Short text on a muted tile, for an entry with no logo of its own.
    case monogram(String)
}

/// An entry's logo, fitted inside a square of `size` points so names line
/// up in the list. Decorative: the row's label names the entry.
struct CreditLogoView: View {
    let logo: CreditLogo
    var size: CGFloat

    /// The corner radius of an app icon or tile, as a share of its size.
    private static let cornerRatio: CGFloat = 0.225

    var body: some View {
        content
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private var content: some View {
        let shape = RoundedRectangle(cornerRadius: size * Self.cornerRatio, style: .continuous)
        switch logo {
        case .color(let name):
            Image(name)
                .resizable()
                .scaledToFit()
        case .appIcon(let name):
            Image(name)
                .resizable()
                .scaledToFit()
                .clipShape(shape)
        case .symbol(let icon):
            LucideIcon(icon, size: size * 0.6)
                .foregroundStyle(Palette.mutedForeground)
                .frame(width: size, height: size)
                .background(Palette.muted, in: shape)
                .overlay(shape.strokeBorder(Palette.border))
        case .monogram(let text):
            // A fixed size: the tile does not grow with Dynamic Type.
            Text(verbatim: text)
                .font(.custom(NavigatorFace.semibold.rawValue, fixedSize: size * 0.46))
                .foregroundStyle(Palette.mutedForeground)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .frame(width: size, height: size)
                .background(Palette.muted, in: shape)
                .overlay(shape.strokeBorder(Palette.border))
        }
    }
}
