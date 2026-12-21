import SwiftUI

/// The official Jellyfin icon from github.com/jellyfin/jellyfin-ux
/// (CC BY-SA 4.0), drawn in one color so it sits with Navigator's type, as
/// in `mobile/components/details/jellyfin-mark.tsx`. Fill it with
/// `.foregroundStyle`.
struct JellyfinMark: View {
    var size: CGFloat

    var body: some View {
        JellyfinMarkShape()
            .fill(style: FillStyle(eoFill: true))
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

/// The icon's two SVG paths on a 512-point canvas, with the relative and
/// smooth curves written out as absolute control points. Even-odd filling
/// cuts the ring's hole and keeps the inner triangle solid.
private struct JellyfinMarkShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        // Inner triangle.
        path.move(to: CGPoint(x: 256, y: 201.6))
        path.addCurve(to: CGPoint(x: 179.8, y: 341.0), control1: CGPoint(x: 235.6, y: 201.6), control2: CGPoint(x: 169.8, y: 320.9))
        path.addCurve(to: CGPoint(x: 332.2, y: 341.0), control1: CGPoint(x: 189.8, y: 361.1), control2: CGPoint(x: 322.3, y: 360.9))
        path.addCurve(to: CGPoint(x: 256, y: 201.6), control1: CGPoint(x: 342.1, y: 321.1), control2: CGPoint(x: 276.5, y: 201.6))
        path.closeSubpath()
        // Outer ring.
        path.move(to: CGPoint(x: 256, y: 23.3))
        path.addCurve(to: CGPoint(x: 26.4, y: 443.4), control1: CGPoint(x: 194.4, y: 23.3), control2: CGPoint(x: -3.8, y: 382.7))
        path.addCurve(to: CGPoint(x: 485.6, y: 443.4), control1: CGPoint(x: 56.6, y: 504.1), control2: CGPoint(x: 455.7, y: 503.4))
        path.addCurve(to: CGPoint(x: 256, y: 23.3), control1: CGPoint(x: 515.5, y: 383.4), control2: CGPoint(x: 317.6, y: 23.3))
        path.closeSubpath()
        // The ring's hole.
        path.move(to: CGPoint(x: 406.5, y: 390.8))
        path.addCurve(to: CGPoint(x: 105.6, y: 390.8), control1: CGPoint(x: 386.9, y: 430.1), control2: CGPoint(x: 125.4, y: 430.6))
        path.addCurve(to: CGPoint(x: 256, y: 115.5), control1: CGPoint(x: 85.8, y: 351.0), control2: CGPoint(x: 215.7, y: 115.5))
        path.addCurve(to: CGPoint(x: 406.5, y: 390.8), control1: CGPoint(x: 296.3, y: 115.5), control2: CGPoint(x: 426.1, y: 351.4))
        path.closeSubpath()
        let scale = min(rect.width, rect.height) / 512
        return path.applying(
            CGAffineTransform(translationX: rect.midX - 256 * scale, y: rect.midY - 256 * scale).scaledBy(x: scale, y: scale)
        )
    }
}
