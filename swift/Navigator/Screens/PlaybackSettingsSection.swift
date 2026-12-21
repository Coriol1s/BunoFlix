import NavigatorPlayer
import NavigatorKit
import SwiftUI

// parity: settings.playback
/// Playback settings: the server's next-episode autoplay, the still
/// watching check, what to do with each kind of skip segment, and
/// online skip timings. Plan: apple/docs/skip-and-next-episode.md, section 4.
struct PlaybackSettingsSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let signedIn = model.service != nil
        if signedIn {
            AutoplaySection()
        }
        StillWatchingSection(showsHeader: !signedIn)
        StreamingQualitySection()
        #if os(iOS)
        SeekLengthSection()
        TrickplaySection()
        #endif
        if signedIn {
            AudioSubtitleSettingsSection()
        }
        // next to the track languages, so all subtitle choices sit together
        SubtitleAppearanceSection()
        SkipActionsSection()
        OnlineSkipTimingsSection()
        PrefetchSection()
    }
}

#if os(iOS)
private struct TrickplaySection: View {
    @Environment(PlaybackPreferences.self) private var preferences

    var body: some View {
        Section {
            Toggle("Prefer trickplay", isOn: Binding(
                get: { preferences.preferTrickplay },
                set: { preferences.preferTrickplay = $0 }
            ))
            .accessibilityIdentifier("settings-prefer-trickplay")
        } footer: {
            ListFooter("Use the server’s preview images when it has them. Otherwise previews come from the video.")
        }
        .groupedRows()
    }
}
#endif

/// "Load before you press Play": the title page and stream list start the
/// lookup and the first bytes early. On by default, as on desktop.
private struct PrefetchSection: View {
    @Environment(PlaybackPreferences.self) private var preferences

    var body: some View {
        Section {
            Toggle("Load before you press Play", isOn: Binding(
                get: { preferences.prefetchPlayback },
                set: { preferences.prefetchPlayback = $0 }
            ))
            .accessibilityIdentifier("settings-prefetch")
        } footer: {
            // say what it costs: data on wi-fi, a little on cellular, none
            // in low data mode.
            ListFooter("Title pages and the stream list start loading the first few seconds, so Play starts sooner. On cellular, only the stream lookup loads. Off in Low Data Mode.")
        }
        .groupedRows()
    }
}

/// "Autoplay next episode", saved on the Jellyfin server so it stays in step
/// with jellyfin-web and other apps. Loads when it appears; a failed save
/// puts the old value back.
private struct AutoplaySection: View {
    private enum Load: Equatable {
        case loading
        case loaded(Bool)
        case failed
    }

    @Environment(AppModel.self) private var model
    @State private var load = Load.loading
    @State private var saving = false
    @State private var error: String?
    /// Bumped by Try again to load once more.
    @State private var attempt = 0
    /// The request that produced the shown value. The list stops the task
    /// when the row scrolls away; this keeps it from loading again on return.
    @State private var loadedKey: TaskKey?

    var body: some View {
        Section {
            row
        } header: {
            ListHeader("Playback")
        } footer: {
            if let error {
                ListFooter(error, isError: true)
                    .accessibilityIdentifier("settings-autoplay-error")
            } else {
                ListFooter("Saved to your Jellyfin account, so other Jellyfin apps use it too.")
            }
        }
        .groupedRows()
        .task(id: TaskKey(token: model.service?.session.accessToken, attempt: attempt)) {
            await loadValue(TaskKey(token: model.service?.session.accessToken, attempt: attempt))
        }
    }

    @ViewBuilder
    private var row: some View {
        switch load {
        case .loading:
            LabeledContent("Autoplay next episode") {
                ProgressView()
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Autoplay next episode")
            .accessibilityValue("Loading")
            .accessibilityIdentifier("settings-autoplay")
        case .failed:
            LabeledContent("Autoplay next episode") {
                Button("Try again") { attempt += 1 }
                    .accessibilityIdentifier("settings-autoplay-retry")
            }
            .accessibilityIdentifier("settings-autoplay")
        case .loaded(let enabled):
            Toggle("Autoplay next episode", isOn: Binding(get: { enabled }, set: { save($0) }))
                .disabled(saving)
                .accessibilityIdentifier("settings-autoplay")
        }
    }

    private struct TaskKey: Equatable {
        var token: String?
        var attempt: Int
    }

    private func loadValue(_ key: TaskKey) async {
        guard let service = model.service, key != loadedKey else { return }
        load = .loading
        error = nil
        do {
            let enabled = try await service.nextEpisodeAutoplay()
            load = .loaded(enabled)
            loadedKey = key
        } catch {
            // A row that scrolled away stops its task. That is not a failure.
            guard !Task.isCancelled else { return }
            load = .failed
            self.error = "Could not load this setting from Jellyfin."
        }
    }

    private func save(_ enabled: Bool) {
        guard case .loaded(let previous) = load, previous != enabled, !saving,
              let service = model.service else { return }
        load = .loaded(enabled)
        saving = true
        error = nil
        Task {
            defer { saving = false }
            do {
                try await service.setNextEpisodeAutoplay(enabled)
            } catch {
                load = .loaded(previous)
                self.error = "Could not save to Jellyfin. Try again."
                AccessibilityNotification.Announcement("Could not save autoplay").post()
            }
        }
    }
}

/// After how many episodes in a row with no input the player asks
/// "Still watching?". Carries the Playback header when signed out, because
/// autoplay is then hidden.
private struct StillWatchingSection: View {
    @Environment(PlaybackPreferences.self) private var preferences
    @Environment(HapticsService.self) private var haptics
    let showsHeader: Bool

    var body: some View {
        Section {
            Picker("Ask if still watching", selection: Binding(
                get: { preferences.stillWatching },
                set: { value in
                    guard value != preferences.stillWatching else { return }
                    haptics.play(.selection)
                    preferences.stillWatching = value
                }
            )) {
                ForEach(StillWatchingPreset.allCases, id: \.self) { preset in
                    Text(preset.title).tag(preset)
                }
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("settings-still-watching")
        } header: {
            if showsHeader { ListHeader("Playback") }
        } footer: {
            ListFooter("Asks before the next episode plays when you have not used the app for a while.")
        }
        .groupedRows()
    }
}

/// Ask, Skip automatically or Off for intros, recaps, credits and previews.
/// Commercials keep their default (off): Jellyfin servers rarely mark them.
private struct SkipActionsSection: View {
    @Environment(PlaybackPreferences.self) private var preferences
    @Environment(HapticsService.self) private var haptics

    private static let kinds: [SkipSegment.Kind] = [.intro, .recap, .credits, .preview]

    var body: some View {
        Section {
            ForEach(Self.kinds, id: \.self) { kind in
                Picker(kind.settingsTitle, selection: Binding(
                    get: { preferences.action(for: kind) },
                    set: { action in
                        guard action != preferences.action(for: kind) else { return }
                        haptics.play(.selection)
                        preferences.setAction(action, for: kind)
                    }
                )) {
                    ForEach(SkipSegmentAction.allCases, id: \.self) { action in
                        Text(action.settingsTitle).tag(action)
                    }
                }
                .pickerStyle(.menu)
                .accessibilityIdentifier("settings-skip-\(kind.rawValue)")
            }
        } header: {
            ListHeader("Skipping")
        } footer: {
            ListFooter("Choose Ask to see a Skip button when timings are available.")
        }
        .groupedRows()
    }
}

// parity: settings.skip-timing-order
/// The switch for online skip timings, then one row per provider
/// with its logo. Names and logos come from the licenses list, so both
/// screens show the same credit.
private struct OnlineSkipTimingsSection: View {
    @Environment(PlaybackPreferences.self) private var preferences
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Match the 20-point service icons in the web credits.
    private static let logoSize: CGFloat = 20

    var body: some View {
        Section {
            Toggle("Online skip timings", isOn: Binding(
                get: { preferences.onlineSkipTimingsEnabled },
                set: { enabled in
                    // Rows slide in and out with the list's own animation.
                    // Reduce Motion shows or hides them at once.
                    withAnimation(reduceMotion ? nil : Motion.easeOut(0.3)) {
                        preferences.onlineSkipTimingsEnabled = enabled
                    }
                }
            ))
            .accessibilityHint("Gets skip timings from TheIntroDB, SkipDB and IntroDB")
            .accessibilityIdentifier("settings-online-skips")

            if preferences.onlineSkipTimingsEnabled {
                // rows follow the viewer's priority. touch and hold to drag a
                // row; the list lifts it without edit mode.
                ForEach(preferences.onlineSourceOrder, id: \.self) { source in
                    providerRow(source)
                }
                .onMove { offsets, destination in
                    var order = preferences.onlineSourceOrder
                    order.move(fromOffsets: offsets, toOffset: destination)
                    withAnimation(reduceMotion ? nil : Motion.easeOut(0.3)) {
                        preferences.setOnlineSourceOrder(order)
                    }
                }
            }
        } footer: {
            ListFooter("Touch and hold a service, then drag it to choose which one Navigator prefers. To find missing timings, Navigator sends title IDs to the selected services. For shows, it includes season and episode numbers. Some services also receive the runtime. Turn this off to use only Jellyfin.")
        }
        .groupedRows()
    }

    private func providerRow(_ source: SkipSegment.Source) -> some View {
        let credit = BundledLicense.all.first { $0.id == source.creditID }
        let name = credit?.name ?? source.rawValue
        return Toggle(isOn: Binding(
            get: { preferences.isEnabled(source) },
            set: { preferences.setEnabled($0, for: source) }
        )) {
            HStack(spacing: Spacing.m) {
                // The whole row still lifts with onMove. Keep the grip away from the switch.
                Image(systemName: "line.3.horizontal")
                    .font(.body.weight(.medium))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                if let logo = credit?.logo {
                    CreditLogoView(logo: logo, size: Self.logoSize)
                        .frame(width: LicensesView.logoSize)
                }
                Text(verbatim: name)
                    #if os(iOS)
                    // Start the separator at the provider name.
                    .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
                    #endif
            }
        }
        .accessibilityLabel(name)
        // a custom value replaces the switch's own on or off, so say both.
        .accessibilityValue(accessibilityValue(source))
        // dragging is hard with VoiceOver, so offer the same moves as actions.
        .accessibilityActions {
            if source != preferences.onlineSourceOrder.first {
                Button("Move up") { preferences.moveOnlineSource(source, by: -1) }
            }
            if source != preferences.onlineSourceOrder.last {
                Button("Move down") { preferences.moveOnlineSource(source, by: 1) }
            }
        }
        .accessibilityIdentifier("settings-online-\(source.creditID)")
    }
}

private extension OnlineSkipTimingsSection {
    func accessibilityValue(_ source: SkipSegment.Source) -> String {
        let state = preferences.isEnabled(source) ? "On" : "Off"
        let order = preferences.onlineSourceOrder
        guard let index = order.firstIndex(of: source) else { return state }
        return "\(state), priority \(index + 1) of \(order.count)"
    }
}

private extension SkipSegment.Kind {
    var settingsTitle: String {
        switch self {
        case .intro: "Intros"
        case .recap: "Recaps"
        case .credits: "Credits"
        case .preview: "Previews"
        case .commercial: "Commercials"
        }
    }
}

private extension SkipSegmentAction {
    var settingsTitle: String {
        switch self {
        case .ask: "Ask"
        case .skip: "Skip automatically"
        case .off: "Off"
        }
    }
}

private extension SkipSegment.Source {
    /// The entry's ID in `BundledLicense.all`.
    var creditID: String {
        switch self {
        case .jellyfin: "jellyfin"
        case .theIntroDB: "theintrodb"
        case .skipDB: "skipdb"
        case .introDB: "introdb"
        }
    }
}


/// BunoFlix: how far the skip buttons, arrow keys and lock-screen skips jump.
private struct SeekLengthSection: View {
    @AppStorage(PlayerTimelineMath.seekStepKey) private var step: Double = 10

    var body: some View {
        Section {
            Picker("Skip back and forward", selection: $step) {
                ForEach(PlayerTimelineMath.seekStepChoices, id: \.self) { value in
                    Text("\(Int(value)) seconds").tag(value)
                }
            }
        } footer: {
            Text("Used by the player's skip buttons, the keyboard and the lock screen.")
        }
    }
}
