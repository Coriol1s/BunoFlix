import NavigatorKit
import SwiftUI

extension EnvironmentValues {
    /// True when glass surfaces draw native Liquid Glass. `RootView` sets it
    /// once from `LiquidGlassPolicy`: the system draws glass (iOS 26 or tvOS
    /// 26), Reduce Transparency is off, and the app setting is on.
    @Entry var usesLiquidGlass = false
}

enum LiquidGlass {
    /// Whether this OS can draw Liquid Glass at all.
    static var isSupported: Bool {
        if #available(iOS 26, tvOS 26, *) { return true }
        return false
    }
}

/// What a glass surface draws when Liquid Glass is off.
enum GlassFallback {
    /// The card color with a hairline border, the mobile `GlassSurface` default.
    case surface
    /// A solid fill and no border, for buttons, chips and the dot rail.
    case fill(Color)
}

extension View {
    /// Draws the view on Navigator's glass material: native Liquid Glass on
    /// iOS 26 and tvOS 26, a solid fallback elsewhere, with Reduce
    /// Transparency, or with the setting off.
    ///
    /// - `tint`: glass tint, also the natural fallback fill for actions.
    /// - `interactive`: native press scale and highlight. Use it only on
    ///   controls, and pass false while disabled so the glass stops reacting.
    /// - `appearance`: forces light or dark glass (View and Play invert the
    ///   theme). Resolve label colors before this, since it also changes the
    ///   color scheme of the content.
    func glassSurface<S: Shape>(
        in shape: S,
        tint: Color? = nil,
        interactive: Bool = false,
        appearance: ColorScheme? = nil,
        fallback: GlassFallback = .surface
    ) -> some View {
        modifier(GlassSurfaceModifier(shape: shape, tint: tint, interactive: interactive, appearance: appearance, fallback: fallback))
    }
}

private struct GlassSurfaceModifier<S: Shape>: ViewModifier {
    @Environment(\.usesLiquidGlass) private var usesLiquidGlass
    @Environment(\.displayScale) private var displayScale
    @Environment(\.colorScheme) private var colorScheme

    let shape: S
    let tint: Color?
    let interactive: Bool
    let appearance: ColorScheme?
    let fallback: GlassFallback

    func body(content: Content) -> some View {
        if usesLiquidGlass {
            if #available(iOS 26, tvOS 26, *) {
                nativeGlass(content)
            } else {
                solid(content)
            }
        } else {
            solid(content)
        }
    }

    /// One path whether or not `appearance` is set. Branching on it gave a
    /// surface that toggles its appearance, such as a filter chip, a new
    /// identity on every toggle: the glass was rebuilt and blinked, and its
    /// content's animations restarted from the end state.
    @available(iOS 26, tvOS 26, *)
    private func nativeGlass(_ content: Content) -> some View {
        content
            .glassEffect(material, in: shape)
            .environment(\.colorScheme, appearance ?? colorScheme)
    }

    @available(iOS 26, tvOS 26, *)
    private var material: Glass {
        var glass = Glass.regular
        if let tint { glass = glass.tint(tint) }
        return glass.interactive(interactive)
    }

    private func solid(_ content: Content) -> some View {
        content.background {
            switch fallback {
            case .surface:
                shape.fill(Palette.card)
                    .overlay { shape.stroke(Palette.border, lineWidth: 1 / displayScale) }
            case let .fill(color):
                shape.fill(color)
            }
        }
    }
}

/// Groups nearby glass shapes so they sample and blend together. A plain
/// container where Liquid Glass is unavailable.
struct GlassGroup<Content: View>: View {
    var spacing: CGFloat?
    @ViewBuilder let content: Content

    var body: some View {
        if #available(iOS 26, tvOS 26, *) {
            GlassEffectContainer(spacing: spacing) { content }
        } else {
            content
        }
    }
}
