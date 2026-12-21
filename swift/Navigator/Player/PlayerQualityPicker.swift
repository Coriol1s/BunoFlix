import NavigatorKit
import SwiftUI

// parity: player.quality-picker
/// Keep the quality choice in the existing tracks drawer instead of
/// adding another chrome button.
struct PlayerQualityPicker: View {
    let quality: StreamingQuality
    let onSelect: (StreamingQuality) -> Void

    var body: some View {
        HStack(spacing: 10) {
            Text("Streaming quality")
                .playerFont(.drawerRow)
                .foregroundStyle(.white.opacity(0.92))
                .accessibilityHidden(true)
            Spacer(minLength: 0)
            Picker("Streaming quality", selection: Binding(
                get: { quality },
                set: { value in
                    guard value != quality else { return }
                    PlayerHaptics.selection()
                    onSelect(value)
                }
            )) {
                ForEach(StreamingQuality.allCases, id: \.self) { quality in
                    Text(quality.title).tag(quality)
                }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            // the player drawer is always dark, even when the app uses light appearance.
            .environment(\.colorScheme, .dark)
            .foregroundStyle(.white)
            .tint(.white)
            .accessibilityIdentifier("player-quality")
        }
        .padding(.horizontal, 10)
        .frame(minHeight: 48)
    }
}
