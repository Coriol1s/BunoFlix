import NavigatorKit
import NavigatorPlayer
import SwiftUI

// BunoFlix: the Flutter app's player settings, in this app's grouped-list
// style. Values live in UserDefaults under `BunoPlayerPrefs.Key`, which the
// player reads directly.

struct BunoPlayerControlsSection: View {
    @AppStorage(BunoPlayerPrefs.Key.skipBack) private var skipBack: Double = 10
    @AppStorage(BunoPlayerPrefs.Key.skipForward) private var skipForward: Double = 10
    @AppStorage(BunoPlayerPrefs.Key.controlsHide) private var hide: Double = 5
    @AppStorage(BunoPlayerPrefs.Key.timeDisplay) private var timeDisplay = BunoPlayerPrefs.TimeDisplay.remaining.rawValue
    @AppStorage(BunoPlayerPrefs.Key.chapterMarkers) private var chapterMarkers = true
    @AppStorage(BunoPlayerPrefs.Key.defaultFit) private var fit = "fit"
    @AppStorage(BunoPlayerPrefs.Key.rememberSpeed) private var rememberSpeed = false

    var body: some View {
        Section {
            Picker("Skip back", selection: $skipBack) { seconds(BunoPlayerPrefs.skipChoices) }
            Picker("Skip forward", selection: $skipForward) { seconds(BunoPlayerPrefs.skipChoices) }
            Picker("Hide controls after", selection: $hide) { seconds(BunoPlayerPrefs.hideChoices) }
            Picker("Clock shows", selection: $timeDisplay) {
                ForEach(BunoPlayerPrefs.TimeDisplay.allCases, id: \.self) { Text($0.title).tag($0.rawValue) }
            }
            Picker("Picture", selection: $fit) {
                Text("Fit").tag("fit")
                Text("Fill").tag("fill")
                Text("Stretch").tag("stretch")
            }
            Toggle("Chapter marks on the timeline", isOn: $chapterMarkers)
            Toggle("Remember playback speed", isOn: $rememberSpeed)
        } header: {
            Text("Player")
        } footer: {
            ListFooter("Skip lengths also apply to the keyboard and the lock screen. Tap the clock in the player to switch what it shows.")
        }
        .pickerStyle(.menu)
        .groupedRows()
    }

    @ViewBuilder private func seconds(_ values: [Double]) -> some View {
        ForEach(values, id: \.self) { Text("\(Int($0)) seconds").tag($0) }
    }
}

struct BunoResumeSection: View {
    @AppStorage(BunoPlayerPrefs.Key.resumeRewind) private var resumeRewind: Double = 0
    @AppStorage(BunoPlayerPrefs.Key.unpauseRewind) private var unpauseRewind: Double = 0
    @AppStorage("bunoflix.home.continueAction") private var continueAction = "play"

    var body: some View {
        Section {
            Picker("Continue Watching opens", selection: $continueAction) {
                Text("The player").tag("play")
                Text("The title page").tag("details")
            }
            Picker("Rewind when resuming", selection: $resumeRewind) { options }
            Picker("Rewind when unpausing", selection: $unpauseRewind) { options }
        } footer: {
            ListFooter("Steps back a little so you pick up where the scene was.")
        }
        .pickerStyle(.menu)
        .groupedRows()
    }

    @ViewBuilder private var options: some View {
        ForEach(BunoPlayerPrefs.rewindChoices, id: \.self) { value in
            Text(value == 0 ? "Off" : "\(Int(value)) seconds").tag(value)
        }
    }
}

struct BunoTrackFallbackSection: View {
    @AppStorage(BunoPlayerPrefs.Key.fallbackAudio) private var fallbackAudio = ""
    @AppStorage(BunoPlayerPrefs.Key.fallbackSubtitle) private var fallbackSubtitle = ""
    @AppStorage(BunoPlayerPrefs.Key.preferText) private var preferText = true
    @AppStorage(BunoPlayerPrefs.Key.preferSDH) private var preferSDH = false
    @AppStorage(BunoPlayerPrefs.Key.preferExternal) private var preferExternal = false

    var body: some View {
        Section {
            language("Fallback audio language", $fallbackAudio)
            language("Fallback subtitle language", $fallbackSubtitle)
            Toggle("Prefer text subtitles", isOn: $preferText)
            Toggle("Prefer SDH subtitles", isOn: $preferSDH)
            Toggle("Prefer external subtitles", isOn: $preferExternal)
        } footer: {
            ListFooter("Fallbacks apply when a title has nothing in your main language. Text subtitles stay sharp and can be restyled; image ones (PGS) cannot.")
        }
        .groupedRows()
    }

    private func language(_ title: String, _ value: Binding<String>) -> some View {
        let codes = TrackLanguage.commonLanguages
            .sorted { TrackLanguage.nativeName($0).localizedCompare(TrackLanguage.nativeName($1)) == .orderedAscending }
        return Picker(title, selection: value) {
            Text("None").tag("")
            ForEach(codes.filter { $0 != "OriginalLanguage" }, id: \.self) { code in
                Text(verbatim: TrackLanguage.nativeName(code)).tag(code)
            }
        }
        .pickerStyle(.menu)
    }
}

struct BunoWatchPartySettingsSection: View {
    @Environment(AppModel.self) private var model
    @Environment(AppRouter.self) private var router
    @AppStorage(BunoPlayerPrefs.Key.partyEnabled) private var enabled = true
    @AppStorage(BunoPlayerPrefs.Key.syncCorrection) private var correction = true
    @AppStorage(BunoPlayerPrefs.Key.speedToSync) private var speedToSync = true
    @AppStorage(BunoPlayerPrefs.Key.skipToSync) private var skipToSync = true
    @State private var party = BunoSyncPlay.shared
    @State private var looked = false

    var body: some View {
        Section {
            Toggle("Watch party button in the player", isOn: $enabled)
            Toggle("Keep everyone in sync", isOn: $correction)
            if correction {
                Toggle("Speed up or slow down to catch up", isOn: $speedToSync)
                Toggle("Jump when far behind", isOn: $skipToSync)
            }
            if let group = party.group {
                LabeledContent(group.name, value: party.statusText)
                Button("Leave party", role: .destructive) { Task { await party.leave() } }
            } else {
                Button(party.busy ? "Looking…" : "Find open parties") {
                    party.configure(service: model.service, playback: router.playback)
                    Task {
                        await party.refreshGroups()
                        looked = true
                    }
                }
                .disabled(model.service == nil)
                ForEach(party.groups) { group in
                    Button {
                        party.configure(service: model.service, playback: router.playback)
                        Task { await party.join(group.id) }
                    } label: {
                        LabeledContent(group.name, value: "Join · \(group.participants.count) watching")
                    }
                }
                if looked, party.groups.isEmpty {
                    Text("No parties are open on your server.").foregroundStyle(.secondary)
                }
            }
            if let error = party.lastError {
                Text(error).foregroundStyle(.red)
            }
        } header: {
            Text("Watch party")
        } footer: {
            ListFooter("Uses Jellyfin SyncPlay, so friends can join from BunoFlix or any Jellyfin app. Joining opens the party's title in the player.")
        }
        .groupedRows()
    }
}
