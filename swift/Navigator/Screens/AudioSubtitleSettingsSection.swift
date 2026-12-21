import NavigatorKit
import SwiftUI

// parity: settings.languages
/// Server-synced language preferences and the last known values for downloads.
struct AudioSubtitleSettingsSection: View {
    @Environment(AppModel.self) private var model
    @Environment(HapticsService.self) private var haptics
    @State private var value: TrackPreferences?
    @State private var loadedKey: TaskKey?
    @State private var saving = false
    @State private var error: String?
    @State private var attempt = 0

    private struct TaskKey: Equatable {
        var token: String?
        var attempt: Int
    }

    private var key: TaskKey { TaskKey(token: model.service?.session.accessToken, attempt: attempt) }

    var body: some View {
        Section {
            languagePicker("Audio language", audio: true)
                .disabled(value == nil || saving)
                .accessibilityIdentifier("settings-audio-language")
            languagePicker("Subtitle language", audio: false)
                .disabled(value == nil || saving)
                .accessibilityIdentifier("settings-subtitle-language")
            Picker("Subtitles", selection: Binding(
                get: { value?.subtitleMode ?? .default },
                set: { save(.subtitleMode($0)) }
            )) {
                ForEach(SubtitleMode.allCases, id: \.self) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .pickerStyle(.menu)
            .disabled(value == nil || saving)
            .accessibilityIdentifier("settings-subtitle-mode")
            Toggle("Remember choices", isOn: Binding(
                get: { value.map { $0.rememberAudio || $0.rememberSubtitles } ?? false },
                set: { save(.remember($0)) }
            ))
            .disabled(value == nil || saving)
            .accessibilityIdentifier("settings-remember-tracks")
        } header: {
            ListHeader("Audio & subtitles")
        } footer: {
            if let error {
                ListFooter(error, isError: true)
                if value == nil {
                    Button("Try again") { attempt += 1 }
                }
            } else if value == nil {
                ProgressView()
                    .accessibilityLabel("Loading audio and subtitle preferences")
            } else {
                ListFooter("Saved to your Jellyfin account. Smart shows subtitles when the audio is in another language. Remember choices keeps your track languages for the next episode on this device.")
            }
        }
        .groupedRows()
        .task(id: key) { await load(key) }
    }

    private func languagePicker(_ title: String, audio: Bool) -> some View {
        let selected = language(audio: audio)
        let codes = Set(TrackLanguage.commonLanguages + (selected.isEmpty ? [] : [selected]))
            .sorted { TrackLanguage.nativeName($0).localizedCompare(TrackLanguage.nativeName($1)) == .orderedAscending }
        return Picker(title, selection: Binding(
            get: { language(audio: audio) },
            set: { raw in
                let language = raw.isEmpty ? nil : raw
                save(audio ? .audioLanguage(language) : .subtitleLanguage(language))
            }
        )) {
            Text("Default").tag("")
            ForEach(codes, id: \.self) { code in
                Text(verbatim: code == "OriginalLanguage" ? "Original language" : TrackLanguage.nativeName(code)).tag(code)
            }
        }
        .pickerStyle(.menu)
    }

    private func language(audio: Bool) -> String {
        guard let value else { return "" }
        if audio, value.playDefaultAudio { return "" }
        let raw = audio ? value.audioLanguage : value.subtitleLanguage
        return TrackLanguage.normalize(raw) ?? raw ?? ""
    }

    private func load(_ key: TaskKey) async {
        guard let service = model.service, loadedKey != key else { return }
        value = nil
        error = nil
        do {
            let fetched = try await service.trackPreferences()
            guard !Task.isCancelled, model.service?.session.accessToken == key.token else { return }
            TrackPreferenceStore(session: service.session).cache(fetched)
            value = fetched
            loadedKey = key
        } catch {
            guard !Task.isCancelled else { return }
            self.error = "Could not load audio and subtitle preferences from Jellyfin."
        }
    }

    private func save(_ change: TrackPreferenceChange) {
        guard let previous = value, !saving, let service = model.service else { return }
        let next = change.applying(to: previous)
        guard next != previous else { return }
        haptics.play(.selection)
        value = next
        error = nil
        saving = true
        Task {
            defer { saving = false }
            do {
                try await service.setTrackPreference(change)
                TrackPreferenceStore(session: service.session).cache(next)
            } catch {
                guard model.service?.session.accessToken == service.session.accessToken else { return }
                value = previous
                self.error = "Could not save to Jellyfin. Try again."
                AccessibilityNotification.Announcement("Could not save audio and subtitle preferences").post()
            }
        }
    }
}
