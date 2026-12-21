import NavigatorKit
import SwiftUI

// parity: settings.subtitle-appearance
/// Text size, color and outline for text subtitles, with a live preview.
/// The same choices as the web player's subtitle appearance settings
/// (`components/subtitle-settings.tsx`), saved on this device.
struct SubtitleAppearanceSection: View {
    @Environment(AppSettings.self) private var settings
    @Environment(HapticsService.self) private var haptics

    var body: some View {
        @Bindable var settings = settings
        Section {
            SubtitlePreview(
                size: settings.subtitleSize, color: settings.subtitleColor, outline: settings.subtitleOutline,
                secondaryPlacement: settings.secondarySubtitlePlacement, secondarySize: settings.secondarySubtitleSize,
                secondaryOpacity: settings.secondarySubtitleOpacity
            )
                // the preview fills the row, like a frame of video
                .listRowInsets(EdgeInsets())
                #if os(iOS)
                // a separator line would cut across the bottom of the picture
                .listRowSeparator(.hidden)
                #endif

            Picker("Text size", selection: $settings.subtitleSize) {
                ForEach(SubtitleSize.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("settings-subtitle-size")

            Picker("Text color", selection: $settings.subtitleColor) {
                ForEach(SubtitleColor.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("settings-subtitle-color")

            Picker("Outline", selection: $settings.subtitleOutline) {
                ForEach(SubtitleOutline.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("settings-subtitle-outline")

        } header: {
            ListHeader("Subtitle appearance")
        } footer: {
            ListFooter("Applies to text subtitles. Picture subtitles, such as those on Blu-ray discs, keep their own look.")
        }
        .groupedRows()
        .onChange(of: settings.subtitleSize) { haptics.play(.selection) }
        .onChange(of: settings.subtitleColor) { haptics.play(.selection) }
        .onChange(of: settings.subtitleOutline) { haptics.play(.selection) }

        // parity: player.subtitle-secondary
        Section {
            Picker("Placement", selection: $settings.secondarySubtitlePlacement) {
                ForEach(SecondarySubtitlePlacement.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("settings-second-subtitle-placement")

            Picker("Size", selection: $settings.secondarySubtitleSize) {
                ForEach(SubtitleSize.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("settings-second-subtitle-size")

            HStack {
                Text("Opacity")
                Slider(
                    value: Binding(
                        get: { Double(settings.secondarySubtitleOpacity) },
                        set: { settings.secondarySubtitleOpacity = Int($0) }
                    ),
                    in: Double(SecondarySubtitleOpacity.range.lowerBound)...Double(SecondarySubtitleOpacity.range.upperBound),
                    step: Double(SecondarySubtitleOpacity.step)
                )
                .accessibilityLabel("Opacity")
                .accessibilityValue("\(settings.secondarySubtitleOpacity)%")
                .accessibilityIdentifier("settings-second-subtitle-opacity")
                Text("\(settings.secondarySubtitleOpacity)%")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 44, alignment: .trailing)
                    .accessibilityHidden(true)
            }

            Button("Reset to defaults") {
                haptics.play(.selection)
                settings.resetSubtitleAppearance()
            }
            .disabled(settings.subtitleAppearanceIsDefault)
            .accessibilityIdentifier("settings-subtitle-reset")
        } header: {
            ListHeader("Second subtitles")
        } footer: {
            ListFooter("Pick a second subtitle track in the player. It uses the color and outline above.")
        }
        .groupedRows()
        .onChange(of: settings.secondarySubtitlePlacement) { haptics.play(.selection) }
        .onChange(of: settings.secondarySubtitleSize) { haptics.play(.selection) }
    }
}

/// Two lines over the web preview's photograph, drawn by the player's own
/// subtitle view so the preview is exactly what plays.
private struct SubtitlePreview: View {
    let size: SubtitleSize
    let color: SubtitleColor
    let outline: SubtitleOutline
    let secondaryPlacement: SecondarySubtitlePlacement
    let secondarySize: SubtitleSize
    let secondaryOpacity: Int

    var body: some View {
        // 16:9 like a video frame and the web preview; the bright sky shows what each outline does
        Color.clear
            .aspectRatio(16 / 9, contentMode: .fit)
            .background {
                Image("subtitle-preview")
                    .resizable()
                    .scaledToFill()
            }
            .overlay(alignment: .bottom) {
                GeometryReader { proxy in
                    VStack(spacing: 4) {
                        if secondaryPlacement == .above { secondary }
                        PlayerSubtitleText(text: "Every story\nstarts somewhere.", fontSize: 20, size: size, color: color, outline: outline)
                    }
                        .padding(.horizontal, 16)
                        .frame(width: proxy.size.width)
                        // the web's default position: 10% up from the bottom
                        .padding(.bottom, proxy.size.height * 0.1)
                        .frame(maxHeight: .infinity, alignment: .bottom)
                        .animation(.easeOut(duration: 0.15), value: size)
                        .animation(.easeOut(duration: 0.15), value: secondarySize)
                        .animation(.easeOut(duration: 0.15), value: secondaryPlacement)
                    if secondaryPlacement == .top {
                        secondary
                            .padding(.horizontal, 16)
                            .frame(width: proxy.size.width)
                            .padding(.top, proxy.size.height * 0.08)
                            .frame(maxHeight: .infinity, alignment: .top)
                            .animation(.easeOut(duration: 0.15), value: secondarySize)
                    }
                }
            }
            .clipped()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Subtitle preview: \(size.title), \(color.title), \(outline.title.lowercased()) outline")
            .accessibilityIdentifier("settings-subtitle-preview")
    }

    /// A sample line in another language, drawn as the player draws it.
    private var secondary: some View {
        PlayerSubtitleText(text: "Cada historia empieza\nen algún lugar.", fontSize: 20, size: secondarySize, color: color, outline: outline)
            .opacity(Double(secondaryOpacity) / 100)
    }
}
