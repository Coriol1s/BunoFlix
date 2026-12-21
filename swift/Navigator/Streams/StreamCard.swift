import NavigatorKit
import SwiftUI

/// One file version on the stream page (`mobile/components/details/stream-card.tsx`):
/// the resolution with its source, the size, the provider's stars and
/// lightning, the technical summary and filename, then format badges with
/// the bundled logos. The whole card is one glass button.
struct StreamCard: View {
    let source: JellyfinMediaSource
    var hint = "Play this stream"
    #if os(iOS)
    /// On the download page: a small ring after the size, since the whole
    /// card downloads. Nil hides it.
    var downloadPhase: DownloadPhase?
    #endif
    let select: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.usesLiquidGlass) private var usesLiquidGlass
    @Environment(HapticsService.self) private var haptics

    private var heading: String {
        source.resolution ?? source.source ?? source.versionTitle ?? source.name ?? source.serverName
    }

    /// The summary lines, without one that only repeats the heading.
    private var detailText: String {
        source.summary.filter { $0 != heading }.joined(separator: "\n")
    }

    var body: some View {
        Button {
            haptics.play(.selection)
            select()
        } label: {
            content
                .padding(Spacing.l)
                .frame(maxWidth: .infinity, minHeight: ControlMetrics.minHeight, alignment: .leading)
                .contentShape(RoundedRectangle(cornerRadius: Radius.surface, style: .continuous))
                .glassSurface(
                    in: RoundedRectangle(cornerRadius: Radius.surface, style: .continuous),
                    interactive: true,
                    fallback: .fill(colorScheme == .dark ? Palette.card : Palette.muted)
                )
        }
        .cardButton(pressScale: !usesLiquidGlass, scale: Motion.episodePressScale)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spokenLabel)
        .accessibilityHint(hint)
        #if os(iOS)
        .accessibilityValue(downloadPhase.map { $0 == .none ? "" : $0.spokenValue } ?? "")
        #endif
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("stream-card-\(source.id)")
    }

    #if os(iOS)
    /// Touch and hold offers `items` over a still copy of the card.
    ///
    /// The menu cannot lift the live card: its interactive glass samples
    /// the page behind it, and the snapshot the system takes of it comes
    /// out empty. The card then blinks out on press and nothing returns
    /// on release. The copy sits on the solid fill the card uses without
    /// glass, so the menu lifts it and shrinks it back into place.
    func menu<Items: View>(@ViewBuilder _ items: @escaping () -> Items) -> some View {
        StreamCardMenu(card: self, items: items)
    }

    /// The card's face on a solid plate, at the card's measured width.
    fileprivate func menuPreview(width: CGFloat, colorScheme: ColorScheme) -> some View {
        content
            .padding(Spacing.l)
            .frame(width: width, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .background(
                colorScheme == .dark ? Palette.card : Palette.muted,
                in: RoundedRectangle(cornerRadius: Radius.surface, style: .continuous)
            )
            .environment(\.colorScheme, colorScheme)
    }
    #endif

    private var content: some View {
        VStack(alignment: .leading, spacing: Spacing.m) {
            VStack(alignment: .leading, spacing: Spacing.xs) {
                HStack(alignment: .center, spacing: Spacing.m) {
                    FlowLayout(spacing: Spacing.s, lineSpacing: Spacing.xs) {
                        name
                        if source.hasLightning {
                            LucideIcon(.zap, size: 14, filled: true)
                                .foregroundStyle(Color(hex: 0xEAB308))
                        }
                    }
                    .layoutPriority(1)
                    Spacer(minLength: 0)
                    // The size and the ring read as one pair, so they sit
                    // closer together than the gap that separates the name.
                    HStack(spacing: Spacing.s) {
                        if let size = source.sizeLabel {
                            Text(size)
                                .navigatorFont(TypeRole.metadata.face(.semibold))
                                .monospacedDigit()
                                .foregroundStyle(Palette.foreground)
                        }
                        #if os(iOS)
                        if let downloadPhase {
                            DownloadRing(phase: downloadPhase, diameter: 18, tint: Palette.foreground, stroke: 1.5)
                        }
                        #endif
                    }
                }
                if !source.stars.isEmpty {
                    HStack(spacing: Spacing.xxs) {
                        ForEach(Array(source.stars.enumerated()), id: \.offset) { _, filled in
                            LucideIcon(.star, size: 14, filled: filled)
                        }
                    }
                    .foregroundStyle(Palette.foreground)
                }
            }
            if !detailText.isEmpty || source.filename != nil {
                VStack(alignment: .leading, spacing: 6) {
                    if !detailText.isEmpty {
                        Text(detailText)
                            .navigatorFont(.caption)
                            .foregroundStyle(Palette.mutedForeground)
                    }
                    if let filename = source.filename {
                        Text(filename)
                            .navigatorFont(.caption)
                            .foregroundStyle(Palette.mutedForeground)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            if !source.badges.isEmpty {
                FlowLayout(spacing: 6) {
                    ForEach(source.badges, id: \.self) { badge in
                        StreamBadge(text: badge)
                    }
                }
            }
        }
    }

    /// The version's name as one run of text, so the source sits just over a
    /// word space after the resolution ("2160p Remux"): the same size, a
    /// lighter weight and the muted color.
    private var name: some View {
        var text = Text(heading).foregroundStyle(Palette.foreground)
        if source.resolution != nil, let label = source.source {
            // A word space plus 2 points: about 6 points at 15, between a
            // plain space and the 8-point gap between separate items.
            text = text + Text(" ").tracking(2) + Text(label)
                .font(TypeRole.streamHeading.face(.medium).font)
                .foregroundStyle(Palette.mutedForeground)
        }
        return text.navigatorFont(.streamHeading)
    }

    private var spokenLabel: String {
        let stars = source.stars.isEmpty ? nil : "\(source.stars.filter { $0 }.count) of \(source.stars.count) stars"
        return [heading, source.resolution != nil ? source.source : nil, source.hasLightning ? "Provider lightning badge" : nil,
                source.sizeLabel, stars, detailText.isEmpty ? nil : detailText, source.filename]
            .compactMap { $0 }
            .joined(separator: ", ") + (source.badges.isEmpty ? "" : ", " + source.badges.joined(separator: ", "))
    }
}

#if os(iOS)
private struct StreamCardMenu<Items: View>: View {
    let card: StreamCard
    let items: () -> Items

    @Environment(\.colorScheme) private var colorScheme
    @State private var width: CGFloat = 0

    var body: some View {
        card
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: Radius.surface, style: .continuous))
            .contextMenu {
                items()
            } preview: {
                card.menuPreview(width: width, colorScheme: colorScheme)
            }
    }
}
#endif

/// A small glass format badge: the format's logo where one is bundled,
/// otherwise its name.
private struct StreamBadge: View {
    let text: String
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Group {
            if StreamFormat.logoKey(text) != nil {
                StreamFormatLogo(format: text, color: Palette.foreground, compact: true)
            } else {
                Text(text)
                    .navigatorFont(TypeRole.chip.face(.semibold))
                    .foregroundStyle(Palette.foreground)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, Spacing.xs)
        .frame(minHeight: ControlMetrics.chipHeight)
        .glassSurface(
            in: RoundedRectangle(cornerRadius: Radius.small, style: .continuous),
            fallback: .fill(colorScheme == .dark ? Palette.secondary : Palette.background)
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text)
    }
}

/// Bundled format artwork shared by stream badges and quality filter chips
/// (`stream-format-logo.tsx`). Dolby Vision and Atmos are the stacked
/// lockups. DD and DD+ draw Dolby's double-D glyph beside the label.
struct StreamFormatLogo: View {
    let format: String
    var color: Color = Palette.foreground
    /// Whether `color` is a light ink. Defaults to the theme's foreground.
    var lightInk: Bool?
    var compact = false

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let scale = (compact ? 0.8 : 1) * min(2, max(1, TypeRole.chip.fontScale(at: dynamicTypeSize)))
        switch StreamFormat.logoKey(format) {
        case let key? where key == "dd" || key == "dd+":
            HStack(spacing: Spacing.xs) {
                DoubleDGlyph()
                    .fill(color)
                    .frame(width: 20 * scale, height: 14 * scale)
                Text(key.uppercased())
                    .navigatorFont(TypeRole.control.face(.semibold).size(compact ? 12 : 14))
                    .foregroundStyle(color)
            }
            .accessibilityHidden(true)
        case let key?:
            if let size = StreamFormat.logoSize(key) {
                logo(key)
                    .resizable()
                    .scaledToFit()
                    .frame(width: size.width * scale, height: size.height * scale)
                    .accessibilityHidden(true)
            }
        case nil:
            EmptyView()
        }
    }

    /// AV1 ships black and white artwork; the rest are template images
    /// tinted with the label color.
    private func logo(_ key: String) -> Image {
        if key == "av1" {
            return Image(lightInk ?? (colorScheme == .dark) ? "format-av1-white" : "format-av1-black")
        }
        return Image("format-\(key)").renderingMode(.template)
    }
}

/// Dolby's double-D mark, from the original `dolby-vision.svg` artwork.
private struct DoubleDGlyph: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        // Left D.
        path.move(to: CGPoint(x: 0, y: 12.0119934))
        path.addLine(to: CGPoint(x: 1.7720032, y: 12.0119934))
        path.addCurve(to: CGPoint(x: 7.7779999, y: 6.006012), control1: CGPoint(x: 5.0809937, y: 12.0119934), control2: CGPoint(x: 7.7779999, y: 9.3139954))
        path.addCurve(to: CGPoint(x: 1.7720032, y: 0), control1: CGPoint(x: 7.7779999, y: 2.6960144), control2: CGPoint(x: 5.0809937, y: 0))
        path.addLine(to: CGPoint(x: 0, y: 0))
        path.closeSubpath()
        // Right D, mirrored.
        path.move(to: CGPoint(x: 17.0869904, y: 0))
        path.addLine(to: CGPoint(x: 15.3150025, y: 0))
        path.addCurve(to: CGPoint(x: 9.3079987, y: 6.006012), control1: CGPoint(x: 12.0059968, y: 0), control2: CGPoint(x: 9.3079987, y: 2.6960144))
        path.addCurve(to: CGPoint(x: 15.3150025, y: 12.0119934), control1: CGPoint(x: 9.3079987, y: 9.3139954), control2: CGPoint(x: 12.0059968, y: 12.0119934))
        path.addLine(to: CGPoint(x: 17.0869904, y: 12.0119934))
        path.closeSubpath()
        return path.applying(CGAffineTransform(scaleX: rect.width / 17.0869904, y: rect.height / 12.0119934)
            .concatenating(CGAffineTransform(translationX: rect.minX, y: rect.minY)))
    }
}
