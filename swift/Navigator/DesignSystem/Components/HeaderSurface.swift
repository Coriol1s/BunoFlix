import SwiftUI

/// The floating header of the title and stream pages scrolls content under
/// it in one of two ways:
///
/// - With Liquid Glass (iOS 26), the system's hard scroll edge effect blurs
///   the content under the header and draws a thin divider below it, as
///   under the Settings navigation bar. `headerScrollEdge` makes the header
///   the scroll view's bar, which sizes the effect, and
///   `underHeaderScrollEdge` moves the content up by the same height, so
///   artwork still starts at the top of the screen. The soft style fades
///   out too early to blur the content beside the controls.
/// - Otherwise `HeaderSurface` draws a solid fill that fades out at its
///   lower edge.
enum HeaderScrollEdge {
    /// Whether the system draws the edge effect.
    static func isSystem(usesLiquidGlass: Bool) -> Bool {
        if #available(iOS 26, tvOS 26, *) { return usesLiquidGlass }
        return false
    }
}

extension View {
    /// Shows `bar` as the scroll view's header, `height` points tall from
    /// the top of the screen, with the system edge effect under it. Without
    /// Liquid Glass the bar is a plain overlay. Apply it inside any
    /// `ignoresSafeArea(edges: .top)`, so the bar starts at the top of the
    /// screen. `shown` turns the effect off while artwork sits under the
    /// header at rest.
    func headerScrollEdge<Bar: View>(height: CGFloat, shown: Bool, @ViewBuilder bar: () -> Bar) -> some View {
        modifier(HeaderScrollEdgeModifier(height: height, shown: shown, bar: bar()))
    }

    /// Moves scroll content up under the header bar that `headerScrollEdge`
    /// adds, so the page lays out as if the bar were not there.
    func underHeaderScrollEdge(height: CGFloat) -> some View {
        modifier(UnderHeaderScrollEdgeModifier(height: height))
    }
}

private struct HeaderScrollEdgeModifier<Bar: View>: ViewModifier {
    let height: CGFloat
    let shown: Bool
    let bar: Bar

    @Environment(\.usesLiquidGlass) private var usesLiquidGlass

    func body(content: Content) -> some View {
        if #available(iOS 26, tvOS 26, *), usesLiquidGlass {
            content
                .safeAreaBar(edge: .top, spacing: 0) {
                    bar.frame(height: height, alignment: .top)
                }
                .scrollEdgeEffectStyle(.hard, for: .top)
                .scrollEdgeEffectHidden(!shown, for: .top)
        } else {
            content.overlay(alignment: .top) { bar }
        }
    }
}

private struct UnderHeaderScrollEdgeModifier: ViewModifier {
    let height: CGFloat

    @Environment(\.usesLiquidGlass) private var usesLiquidGlass

    func body(content: Content) -> some View {
        content.padding(.top, HeaderScrollEdge.isSystem(usesLiquidGlass: usesLiquidGlass) ? -height : 0)
    }
}

/// The fill behind a floating page header without Liquid Glass. It is
/// solid behind the status bar and the controls, then fades out over
/// `fade` points, so content scrolls softly under the header instead of
/// meeting a hard edge. With Liquid Glass it draws nothing, and the system
/// scroll edge effect takes its place.
///
/// The area behind the controls takes taps once the header is mostly
/// shown, so taps meant for the header do not reach the buttons scrolled
/// under it. The fade never takes taps.
struct HeaderSurface: View {
    let color: Color
    /// How far the surface has faded in, from 0 to 1.
    let progress: Double
    let fade: CGFloat

    @Environment(\.usesLiquidGlass) private var usesLiquidGlass

    var body: some View {
        let system = HeaderScrollEdge.isSystem(usesLiquidGlass: usesLiquidGlass)
        VStack(spacing: 0) {
            (system ? Color.clear : color)
                .contentShape(Rectangle())
                .allowsHitTesting(progress > 0.5)
            if system {
                Color.clear
                    .frame(height: fade)
                    .allowsHitTesting(false)
            } else {
                // Eased stops, so the fade has no visible start or end line.
                LinearGradient(stops: [
                    .init(color: color, location: 0),
                    .init(color: color.opacity(0.86), location: 0.3),
                    .init(color: color.opacity(0.48), location: 0.6),
                    .init(color: color.opacity(0.14), location: 0.85),
                    .init(color: color.opacity(0), location: 1),
                ], startPoint: .top, endPoint: .bottom)
                    .frame(height: fade)
                    .allowsHitTesting(false)
            }
        }
        .opacity(progress)
        .accessibilityHidden(true)
    }
}
