#if os(iOS)
import NavigatorKit
import SwiftUI

/// The versions of a title with several files. The title page opens them
/// as its Streams page in download mode, zooming from `zoomSource`.
struct DownloadVersionChoice: Identifiable {
    let item: MediaItem
    let selection: StreamSelection
    var zoomSource: String?
    var id: String { item.id }
}

/// Download state that belongs to one title page: which items are being
/// prepared, the version list to show, and the last error. The saved
/// records themselves live in `DownloadManager`.
@MainActor
@Observable
final class TitleDownloadState {
    private(set) var preparing: Set<String> = []
    /// Items whose versions are still loading. The pill says
    /// "Searching" then, because a title with several versions opens the
    /// Streams page next instead of starting a download.
    private(set) var findingVersions: Set<String> = []
    var versionChoice: DownloadVersionChoice?
    /// A batch of episodes to review in the episodes sheet. The title page
    /// presents it.
    var batch: EpisodeDownloadScope?
    var errorMessage: String?

    /// The phase a control for `itemID` shows.
    func phase(for itemID: String, account: DownloadAccount?, downloads: DownloadManager) -> DownloadPhase {
        DownloadPhase(downloads.record(forItem: itemID, account: account), preparing: preparing.contains(itemID))
    }

    /// Starts a download. One version starts at once; several open the
    /// Streams page to choose one.
    func download(_ item: MediaItem, zoomSource: String? = nil, service: JellyfinService,
                  metadata: MetadataClient? = nil, downloads: DownloadManager,
                  haptics: HapticsService) {
        guard preparing.insert(item.id).inserted else { return }
        // Set with `preparing`, so the pill never shows "Starting" first.
        findingVersions.insert(item.id)
        haptics.play(.impact)
        Task {
            defer { preparing.remove(item.id) }
            defer { findingVersions.remove(item.id) }
            do {
                // ready already when the title page prefetched it.
                let selection = try await PlaybackPrefetch.shared.versions(for: item, service: service)
                findingVersions.remove(item.id)
                if selection.sources.count > 1 {
                    versionChoice = DownloadVersionChoice(item: item, selection: selection, zoomSource: zoomSource)
                    return
                }
                try await downloads.start(item, sourceID: selection.sources.first?.id, service: service, metadata: metadata)
            } catch is CancellationError {
            } catch {
                haptics.play(.failure)
                errorMessage = error.localizedDescription
            }
        }
    }

    /// Starts the version chosen on the Streams page.
    func download(_ item: MediaItem, source: JellyfinMediaSource, service: JellyfinService,
                  metadata: MetadataClient? = nil, downloads: DownloadManager,
                  haptics: HapticsService) {
        guard preparing.insert(item.id).inserted else { return }
        haptics.play(.impact)
        Task {
            defer { preparing.remove(item.id) }
            do {
                try await downloads.start(item, sourceID: source.id, service: service, metadata: metadata)
            } catch is CancellationError {
            } catch {
                haptics.play(.failure)
                errorMessage = error.localizedDescription
            }
        }
    }

    /// Saves several episodes as one release, on the Streams page.
    let episodes = EpisodeBatchDownload()

    /// Shows the version lookup on the pill for `itemID`.
    func beginPreparing(_ itemID: String) {
        preparing.insert(itemID)
        findingVersions.insert(itemID)
    }

    func endPreparing(_ itemID: String) {
        preparing.remove(itemID)
        findingVersions.remove(itemID)
    }
}

// MARK: Title button

/// The episodes a show's Download pill offers on touch and hold.
struct TitleBatchOptions {
    /// The episode on the Play button, where "next 3" starts.
    var next: EpisodeCoordinates?
    /// The selected season.
    var season: Int
    /// Its name from the season menu ("Season 1", "Specials").
    var seasonName: String?
}

/// The Download pill under Play. The pill you press becomes the progress:
/// its ring fills and the label counts up, then it closes into a check.
/// Once a file exists, the pill opens a menu to play, pause, resume or
/// remove it.
struct TitleDownloadButton: View {
    let item: MediaItem
    let state: TitleDownloadState
    /// What the Streams page zooms from when it opens to choose a version.
    var zoomSource: String?
    /// On a show, touch and hold offers more episodes to download.
    var batch: TitleBatchOptions?

    @Environment(AppModel.self) private var app
    @Environment(DownloadManager.self) private var downloads
    @Environment(PlaybackController.self) private var playback
    @Environment(AppRouter.self) private var router
    @Environment(HapticsService.self) private var haptics
    @Environment(MetadataSettings.self) private var metadataSettings: MetadataSettings?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var removal: DownloadRecord?
    @State private var resuming = false

    var body: some View {
        let record = downloads.record(forItem: item.id, account: app.downloadAccount)
        let phase = resuming ? .preparing : DownloadPhase(record, preparing: state.preparing.contains(item.id))
        Group {
            if let record {
                Menu {
                    menu(record)
                    if let batch {
                        Section { batchButtons(batch) }
                    }
                } label: {
                    label(phase, speed: DownloadDisplay.speed(record))
                }
                .menuStyle(.button)
            } else if let batch {
                // A menu with a primary action, not `.contextMenu`: the
                // context menu lifts a snapshot of the glass pill and blinks
                // as it cross-fades with the live button. A tap downloads
                // the episode; touch and hold offers more.
                Menu {
                    Button("Download episode", systemImage: "arrow.down.circle", action: start)
                    batchButtons(batch)
                } label: {
                    label(phase)
                } primaryAction: {
                    start()
                }
                .menuOrder(.fixed)
                .disabled(phase == .preparing)
            } else {
                Button(action: start) {
                    label(phase)
                }
                .disabled(phase == .preparing)
            }
        }
        .pillButton(.secondary)
        // The spoken name starts with the visible text.
        .accessibilityLabel(phase == .none ? downloadTitle : statusText(phase))
        .accessibilityValue(phase.percent.map { "\($0) percent" } ?? "")
        .accessibilityHint(record != nil ? "Shows download options"
                           : batch != nil ? "Saves this episode to watch offline. Touch and hold for more episodes."
                           : "Saves this title to watch offline")
        .accessibilityIdentifier("title-download")
        .confirmationDialog(removal?.state == .ready ? "Remove download?" : "Cancel download?", isPresented: Binding(
            get: { removal != nil },
            set: { if !$0 { removal = nil } }
        ), titleVisibility: .visible, presenting: removal) { record in
            Button(record.state == .ready ? "Remove download" : "Cancel download", role: .destructive) {
                DownloadMotion.remove([record.id], from: downloads, reduceMotion: reduceMotion, haptics: haptics)
                removal = nil
            }
            Button(record.state == .ready ? "Keep download" : "Keep downloading", role: .cancel) {}
        } message: { record in
            Text(record.state == .ready
                 ? "Delete \(record.item.name) from this device? You can download it again later."
                 : "Stop downloading \(record.item.name) and delete the partial file?")
        }
    }

    /// The status text: while the versions load, it names that step.
    private func statusText(_ phase: DownloadPhase) -> String {
        isFindingVersions(phase) ? "Finding versions" : phase.label
    }

    private func isFindingVersions(_ phase: DownloadPhase) -> Bool {
        phase == .preparing && state.findingVersions.contains(item.id)
    }

    private func start() {
        guard let service = app.service else { return }
        state.download(item, zoomSource: zoomSource, service: service,
                       metadata: metadataSettings?.client, downloads: downloads, haptics: haptics)
    }

    @ViewBuilder
    private func batchButtons(_ batch: TitleBatchOptions) -> some View {
        if let next = batch.next {
            Button("Download next 3 episodes", systemImage: "text.append") {
                state.batch = .upcoming(from: next, count: 3)
            }
        }
        // The season keeps its name from the season menu, so "Season 1"
        // reads the same in both places.
        Button("Download \(batch.seasonName ?? (batch.season == 0 ? "Specials" : "Season \(batch.season)"))", systemImage: "rectangle.stack") {
            state.batch = .season(batch.season)
        }
        Button("Download unwatched episodes", systemImage: "eye.slash") {
            state.batch = .unwatched
        }
        Button("Download all episodes", systemImage: "arrow.down.to.line") {
            state.batch = .all
        }
    }

    private var downloadTitle: String {
        item.kind == .episode ? "Download episode" : "Download"
    }

    private func label(_ phase: DownloadPhase, speed: String? = nil) -> some View {
        HStack(spacing: Spacing.s) {
            // A wait of unknown length takes the system spinner; the ring
            // appears once there is progress to show.
            ZStack {
                if phase.shimmers {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    DownloadRing(phase: phase, diameter: ControlMetrics.iconSize + 2)
                }
            }
            .frame(width: ControlMetrics.iconSize + 2, height: ControlMetrics.iconSize + 2)
            text(phase, speed: speed)
        }
        // A cancel or remove swaps the whole label as one piece, so
        // "Downloading 50%" and "Download" never overlap at different widths.
        .id(phase == .none)
        .transition(reduceMotion ? .opacity : AnyTransition(.blurReplace))
        // finishing moves instead: the label narrows, so the ring slides into
        // its new place while the text morphs. one spring for every part, so
        // the ring, its arc and the text travel together
        .animation(reduceMotion ? nil : DownloadMotion.finish, value: phase == .ready)
        // The status changes in place, as a system button's does. A fade
        // would show the old and new labels over each other at different
        // widths. The percent and the ring keep their own animations.
        .transaction { transaction in
            // only the removal animates; the item is leaving, so a snap read as a glitch
            if !transaction.removesDownload { transaction.animation = nil }
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private func text(_ phase: DownloadPhase, speed: String?) -> some View {
        switch phase {
        case .none:
            ViewThatFits(in: .horizontal) {
                Text(downloadTitle)
                Text("Download")
            }
        case .transferring(_?), .ready:
            // "Download" stays one text that never changes, so as the label
            // narrows it only slides with the ring. only the ending swaps,
            // with the same blur swap as the percent. morphing the whole line
            // drew the old and new words over each other at two positions.
            // the menu's label does not animate a swapped view, so both
            // phases share these texts instead of switching views
            let done = phase == .ready
            let ending = done ? "ed" : "ing \(phase.percent ?? 0)%"
            // The speed follows the percent while it fits on one line.
            let fullEnding = done ? ending : speed.map { "\(ending) · \($0)" } ?? ending
            ViewThatFits(in: .horizontal) {
                statusLine(ending: fullEnding, done: done)
                statusLine(ending: ending, done: done)
            }
        case .paused:
            Text(phase.percent.map { "Paused · \($0)%" } ?? "Paused")
                .monospacedDigit()
        case .failed:
            Text(phase.label)
        case .preparing where isFindingVersions(phase):
            // the full phrase when the pill has room; beside shuffle it
            // falls back to one word. voiceover always reads the full phrase
            ViewThatFits(in: .horizontal) {
                shimmer("Finding versions")
                shimmer("Searching")
            }
        case .preparing, .queued, .waiting, .transferring(nil):
            shimmer(phase.label)
        }
    }

    private func shimmer(_ text: String) -> some View {
        ShimmerText(text: text, role: .action, color: Palette.mutedForeground, highlight: Palette.foreground)
    }

    /// "Downloading 45%" or "Downloaded", as a fixed stem and an ending.
    private func statusLine(ending: String, done: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            Text("Download")
            // the hidden text sets the width, so the label narrows on the
            // finish spring. the visible endings sit over it and only change
            // opacity: the menu's label animates that, but not a swapped text,
            // and a per-letter roll from "ing 98%" to "ed" read as broken
            Text(done ? "ed" : ending)
                .monospacedDigit()
                .hidden()
                .overlay(alignment: .leading) {
                    ZStack(alignment: .leading) {
                        // the percent holds at 99 until the file is ready, so
                        // 99 is what was on screen. state kept for it inside
                        // the menu's label did not update reliably
                        Text(done ? "ing 99%" : ending)
                            .monospacedDigit()
                            // no digit roll while it fades, or the roll plays
                            // through the fade
                            .contentTransition(reduceMotion || done ? .identity : .numericText())
                            .animation(reduceMotion ? nil : Motion.easeOut(0.2), value: ending)
                            // the exit runs shorter than the enter, so the two
                            // endings barely overlap
                            .opacity(done ? 0 : 1)
                            .blur(radius: done && !reduceMotion ? 2 : 0)
                            .animation(reduceMotion ? nil : Motion.easeOut(0.15), value: done)
                        Text("ed")
                            .opacity(done ? 1 : 0)
                            .blur(radius: done || reduceMotion ? 0 : 2)
                            .animation(reduceMotion ? nil : DownloadMotion.finish, value: done)
                    }
                    .fixedSize()
                }
        }
        .fixedSize()
    }

    @ViewBuilder
    private func menu(_ record: DownloadRecord) -> some View {
        let action = DownloadRingAction(record, canResume: downloads.canResume(record.id))
        switch action {
        case .play:
            Button(action.title(for: record), systemImage: "play.fill") {
                if let message = DownloadPlayback.unavailableMessage(record, downloads: downloads) {
                    state.errorMessage = message
                    return
                }
                playback.playDownload(record)
            }
        case .pause:
            Button(action.title(for: record), systemImage: "pause.fill") {
                downloads.pause(record.id)
            }
        case .resume:
            Button(action.title(for: record), systemImage: record.state == .failed ? "arrow.clockwise" : "arrow.down.circle") {
                resume(record)
            }
        }
        Button("Show in Downloads", systemImage: "arrow.down.circle") {
            // show the shelf even if the downloads tab still has a title open.
            router.popToRoot(.downloads)
            router.tab = .downloads
        }
        Button(role: .destructive) {
            removal = record
        } label: {
            DestructiveMenuLabel(record.state == .ready ? "Remove download" : "Cancel download",
                                 systemImage: DownloadRemoval.symbol(cancels: record.state != .ready))
        }
    }

    private func resume(_ record: DownloadRecord) {
        guard !resuming else { return }
        resuming = true
        Task {
            defer { resuming = false }
            do {
                try await downloads.resume(record, service: app.service)
            } catch {
                state.errorMessage = error.localizedDescription
            }
        }
    }
}

// MARK: Episode badge

/// An episode card's facts for its download, shared by the title page and
/// the downloaded title page so both cards read the same: the time left or
/// runtime and the size once saved, or the transfer while on its way.
enum DownloadEpisodeFacts {
    static func facts(_ record: DownloadRecord?, phase: DownloadPhase) -> [EpisodeFact] {
        func fact(_ text: String) -> EpisodeFact { EpisodeFact(text: text, spoken: text) }
        switch phase {
        case .ready:
            guard let record else { return [fact(phase.label)] }
            var facts: [EpisodeFact] = []
            if let episode = SeriesEpisode(download: record), let left = episode.timeLeft {
                facts.append(EpisodeFact(text: left.label, spoken: left.spoken))
            } else if record.isPlayed {
                facts.append(fact("Watched"))
            } else if let duration = record.durationSeconds, duration > 0 {
                facts.append(fact(runtime(duration)))
            }
            facts.append(fact(DownloadDisplay.bytes(record.receivedBytes)))
            return facts
        case .transferring(_?):
            guard let record else { return [fact(phase.label)] }
            return [fact(DownloadDisplay.amount(record))] + (DownloadDisplay.speed(record).map { [fact($0)] } ?? [])
        case .paused:
            guard let record else { return [fact(phase.label)] }
            return [fact("Paused"), fact(DownloadDisplay.amount(record))]
        case .failed:
            return [fact("Download failed")]
        case .none, .preparing, .queued, .waiting, .transferring(nil):
            return [fact(phase.label)]
        }
    }

    /// While bytes arrive, the line first drops the total, then the speed.
    static func shorter(_ record: DownloadRecord?) -> [[EpisodeFact]] {
        guard let record, let speed = DownloadDisplay.speed(record) else { return [] }
        let received = DownloadDisplay.bytes(record.receivedBytes)
        return [
            [EpisodeFact(text: received, spoken: received), EpisodeFact(text: speed, spoken: speed)],
            [EpisodeFact(text: received, spoken: received)],
        ]
    }

    /// "2h 46m" or "48m".
    static func runtime(_ seconds: Double) -> String {
        let minutes = Int((seconds / 60).rounded())
        return minutes >= 60 ? "\(minutes / 60)h \(minutes % 60)m" : "\(minutes)m"
    }
}

#endif
