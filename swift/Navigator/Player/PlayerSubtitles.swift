import NavigatorKit
import NavigatorPlayer
import SwiftUI

// parity: player.subtitle-text
/// Host-drawn text subtitles: Sunghyun Sans Medium with a black outline and
/// a faint halo, no box. Size, color and outline follow the viewer's
/// Subtitles settings, with the same choices as the web player.
struct PlayerSubtitleText: View {
    let text: String
    /// The width-based size before the viewer's size choice.
    let fontSize: CGFloat
    var size: SubtitleSize = .standard
    var color: SubtitleColor = .white
    var outline: SubtitleOutline = .thin

    var body: some View {
        let fontSize = fontSize * size.scale
        let spacing = fontSize * (PlayerSubtitleStyle.lineHeight - 1.2)
        ZStack {
            // The outline: eight copies around the glyphs.
            ForEach(Array(PlayerSubtitleStyle.outlineOffsets(width: outline.strokeWidth).enumerated()), id: \.offset) { _, offset in
                Text(text)
                    .playerFont(.subtitle(fontSize))
                    .lineSpacing(spacing)
                    .foregroundStyle(.black)
                    .offset(x: offset.x, y: offset.y)
            }
            Text(text)
                .playerFont(.subtitle(fontSize))
                .lineSpacing(spacing)
                .foregroundStyle(Color(subtitle: color))
        }
        .multilineTextAlignment(.center)
        // Combine the outline and fill before shadowing so the glyph copies
        // do not cast overlapping shadows. Keep the edge sharp, not raised.
        .compositingGroup()
        .shadow(color: .black.opacity(outline == .none ? 0 : 0.3), radius: 1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text)
        .accessibilityIdentifier("player-subtitle")
    }
}

// parity: player.subtitle-bitmap
/// Picture subtitles placed where they were authored in the picture.
struct PlayerSubtitleBitmaps: View {
    let engine: any PlayerEngine

    var body: some View {
        GeometryReader { proxy in
            let bounds = CGRect(origin: .zero, size: proxy.size)
            let picture = engine.pictureRect(in: bounds)
            let coded = engine.codedVideoSize
            ForEach(engine.subtitleBitmaps) { bitmap in
                let frame = SubtitleBitmapLayout.frame(position: bitmap.position, canvasSize: bitmap.canvasSize, codedSize: coded, picture: picture)
                Image(decorative: bitmap.image, scale: 1)
                    .resizable()
                    .frame(width: frame.width, height: frame.height)
                    .position(x: frame.midX, y: frame.midY)
            }
        }
        .allowsHitTesting(false)
        // Hidden from VoiceOver; UI tests still find the identifier.
        .accessibilityElement(children: .ignore)
        .accessibilityIdentifier("player-subtitle-bitmap")
        .accessibilityHidden(true)
    }
}

extension Color {
    init(subtitle: SubtitleColor) {
        let rgb = subtitle.rgb
        self.init(
            .sRGB,
            red: Double((rgb >> 16) & 0xFF) / 255,
            green: Double((rgb >> 8) & 0xFF) / 255,
            blue: Double(rgb & 0xFF) / 255
        )
    }
}
