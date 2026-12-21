import SwiftUI

extension View {
    /// The text field surface from `mobile/components/ui/input.tsx`: at least
    /// 48 points high, 12-point corners, the card fill with a hairline input
    /// 1-point input border (React Native's `border`) that turns to the ring
    /// color while focused, 16-point text. Give the field a muted prompt
    /// with `navigatorPrompt(_:)`, as mobile's placeholder color.
    /// tvOS keeps the system field so focus looks native.
    @ViewBuilder
    func navigatorField(focused: Bool) -> some View {
        #if os(tvOS)
        self
        #else
        modifier(NavigatorFieldModifier(focused: focused))
        #endif
    }
}

private struct NavigatorFieldModifier: ViewModifier {
    let focused: Bool

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
        content
            .navigatorFont(.body)
            .foregroundStyle(Palette.foreground)
            .tint(Palette.primary)
            .padding(.horizontal, Spacing.m)
            .padding(.vertical, Spacing.s)
            .frame(minHeight: ControlMetrics.minHeight)
            .background(Palette.card, in: shape)
            .overlay {
                shape.strokeBorder(focused ? Palette.ring : Palette.input, lineWidth: focused ? 1.5 : 1)
            }
    }
}

extension View {
    /// The glass field from the sign-in drawer: an interactive Liquid Glass
    /// capsule, 52 points high, with 17-point text, as in the iOS 27 Apple
    /// Account sheet. `invalid` tints it red. Without Liquid Glass it is the
    /// card fill with a hairline border.
    /// `leading` and `trailing` inset the content, for a field that holds
    /// an icon or a button.
    func glassField(invalid: Bool = false, leading: CGFloat = 18, trailing: CGFloat = Spacing.m) -> some View {
        modifier(GlassFieldModifier(invalid: invalid, leading: leading, trailing: trailing))
    }
}

private struct GlassFieldModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    let invalid: Bool
    let leading: CGFloat
    let trailing: CGFloat

    func body(content: Content) -> some View {
        let dark = colorScheme == .dark
        let red = Color(red: 1, green: dark ? 69 / 255 : 59 / 255, blue: dark ? 58 / 255 : 48 / 255)
        content
            .font(TypeRole.body.size(17).font)
            .tint(Palette.foreground)
            .padding(.leading, leading)
            .padding(.trailing, trailing)
            .frame(minHeight: 52)
            .background {
                // a sibling layer, so the glass reacts to touches without
                // taking them from the text field
                Color.clear
                    .glassSurface(
                        in: Capsule(),
                        tint: invalid ? red.opacity(dark ? 0.22 : 0.16) : nil,
                        interactive: true,
                        fallback: invalid ? .fill(red.opacity(dark ? 0.16 : 0.1)) : .surface
                    )
                    .allowsHitTesting(false)
            }
    }
}

/// A field placeholder in mobile's muted foreground, instead of the fainter
/// system placeholder gray.
func navigatorPrompt(_ text: String) -> Text {
    Text(text).foregroundStyle(Palette.mutedForeground)
}
