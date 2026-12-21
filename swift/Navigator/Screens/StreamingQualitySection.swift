import NavigatorKit
import SwiftUI

// parity: settings.streaming-quality
struct StreamingQualitySection: View {
    @Environment(PlaybackPreferences.self) private var preferences
    @Environment(HapticsService.self) private var haptics

    var body: some View {
        Section {
            Picker("Streaming quality", selection: Binding(
                get: { preferences.streamingQuality },
                set: { value in
                    guard value != preferences.streamingQuality else { return }
                    haptics.play(.selection)
                    preferences.streamingQuality = value
                }
            )) {
                ForEach(StreamingQuality.allCases, id: \.self) { quality in
                    Text(quality.title).tag(quality)
                }
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("settings-streaming-quality")
        } footer: {
            ListFooter("Lower quality makes your Jellyfin server convert the video when needed.")
        }
        .groupedRows()
    }
}
