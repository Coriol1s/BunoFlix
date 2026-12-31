import NavigatorKit
import NuvioKit
import SwiftUI

/// A title whose sources are listed.
struct NuvioSourceRequest: Identifiable, Hashable {
    let id = UUID()
    var title: NuvioTitle
    var item: MediaItem
    var artwork: PlayerArtwork?
    var startSeconds: Double?
    /// Why the list is showing, such as a source that didn't play.
    var note: String?
}

#if os(iOS)
/// Every source the addons and plugins find for a title, in the order set
/// in Settings. The list fills as they answer; none waits for another.
struct NuvioSourcesView: View {
    let request: NuvioSourceRequest

    @Environment(AppModel.self) private var model
    @Environment(PlaybackController.self) private var playback
    @Environment(HapticsService.self) private var haptics
    @Environment(\.dismiss) private var dismiss
    @State private var nuvio = NuvioStore.shared
    @State private var streams: [AddonStream] = []
    /// Addons and plugins that haven't answered yet.
    @State private var waiting: [String] = []
    @State private var problems: [Problem] = []
    /// Results this app can't play.
    @State private var torrents = 0
    @State private var finished = false
    @State private var attempt = 0
    @State private var only: String?

    private struct Problem: Identifiable {
        let id: String
        let text: String
    }

    private var playable: [AddonStream] { only == nil ? streams : streams.filter { $0.addon == only } }
    private var addons: [String] {
        var seen = Set<String>()
        return streams.map(\.addon).filter { seen.insert($0).inserted }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: Spacing.m) {
                    if let note = request.note {
                        Label(note, systemImage: "exclamationmark.triangle")
                            .font(.subheadline)
                            .foregroundStyle(Palette.destructive)
                    }
                    if addons.count > 1 { filter }
                    ForEach(playable) { stream in
                        NuvioSourceCard(stream: stream) { playback.play(stream, for: request) }
                    }
                    status
                }
                .padding(.horizontal, Spacing.l)
                .padding(.vertical, Spacing.m)
                .frame(maxWidth: 720)
                .frame(maxWidth: .infinity)
            }
            .background(Palette.background)
            .navigationTitle(heading)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    Button("Search again", systemImage: "arrow.clockwise") { attempt += 1 }
                        .disabled(!finished)
                }
            }
        }
        .task(id: attempt) { await search() }
        .accessibilityIdentifier("nuvio-sources")
    }

    private var heading: String {
        guard let season = request.title.season, let episode = request.title.episode else { return request.title.name }
        return "\(request.title.name) · S\(season) E\(episode)"
    }

    private var progress: String {
        guard !waiting.isEmpty else { return "Looking for sources…" }
        let names = waiting.prefix(3).joined(separator: ", ")
        return waiting.count > 3 ? "Waiting for \(names) and \(waiting.count - 3) more" : "Waiting for \(names)"
    }

    private var filter: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Spacing.s) {
                chip("All", nil)
                ForEach(addons, id: \.self) { chip($0, $0) }
            }
        }
        .scrollClipDisabled()
    }

    private func chip(_ label: String, _ addon: String?) -> some View {
        Button {
            haptics.play(.selection)
            only = addon
        } label: {
            Text(label)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(only == addon ? Palette.background : Palette.foreground)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(only == addon ? Palette.foreground : Palette.muted, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(only == addon ? .isSelected : [])
    }

    @ViewBuilder private var status: some View {
        if !finished {
            HStack(spacing: Spacing.m) {
                ProgressView()
                Text(progress)
                    .font(.subheadline)
                    .foregroundStyle(Palette.mutedForeground)
            }
            .padding(.vertical, Spacing.s)
        } else if playable.isEmpty {
            if nuvio.canFindSources {
                NuvioEmpty(symbol: "magnifyingglass", title: "No sources found",
                           message: torrents > 0 ? "Only torrent sources came back, and this app doesn't play those." : "None of your addons has this title right now.")
            } else {
                NuvioEmpty(symbol: "puzzlepiece.extension", title: "No addons for streams yet",
                           message: "Add one in Nuvio's Addons tab, then come back here.")
            }
        }
        if torrents > 0, !playable.isEmpty {
            Text("\(torrents) torrent-only result\(torrents == 1 ? "" : "s") hidden")
                .font(.footnote)
                .foregroundStyle(Palette.mutedForeground)
        }
        ForEach(problems) { problem in
            Text("\(problem.id): \(problem.text)")
                .font(.footnote)
                .foregroundStyle(Palette.mutedForeground)
        }
    }

    private func search() async {
        streams = []
        problems = []
        waiting = []
        torrents = 0
        finished = false
        var title = request.title
        if title.tmdbID == nil, nuvio.pluginsEnabled {
            title.tmdbID = await NuvioCatalog.tmdbID(title.contentID, isMovie: title.isMovie, metadata: model.metadataSettings.client)
        }
        for await update in nuvio.sources(for: title) {
            switch update {
            case let .started(names): waiting = names
            case let .finished(name, found, problem):
                if let place = waiting.firstIndex(of: name) { waiting.remove(at: place) }
                if let problem, !problems.contains(where: { $0.id == name }) { problems.append(Problem(id: name, text: problem)) }
                torrents += found.count { $0.kind == .torrent }
                withAnimation(.easeOut(duration: 0.2)) { streams = nuvio.listed(streams + found, for: title) }
            }
        }
        if !Task.isCancelled { finished = true }
    }
}

/// One source: its quality and size, what the addon says about it, and
/// which addon it came from.
private struct NuvioSourceCard: View {
    let stream: AddonStream
    let select: () -> Void

    @Environment(HapticsService.self) private var haptics
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.usesLiquidGlass) private var usesLiquidGlass

    var body: some View {
        Button {
            haptics.play(.impact)
            select()
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    Text(stream.facts.line.isEmpty ? stream.name : stream.facts.line)
                        .font(.headline)
                        .foregroundStyle(Palette.foreground)
                    Spacer(minLength: Spacing.m)
                    if let size = stream.facts.sizeLabel {
                        Text(size)
                            .font(.subheadline.weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(Palette.foreground)
                    }
                }
                if !stream.detail.isEmpty {
                    Text(stream.detail)
                        .font(.footnote)
                        .foregroundStyle(Palette.mutedForeground)
                        .lineLimit(5)
                }
                Text(stream.addon)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(Palette.primary)
            }
            .multilineTextAlignment(.leading)
            .padding(Spacing.l)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(RoundedRectangle(cornerRadius: Radius.surface, style: .continuous))
            .glassSurface(in: RoundedRectangle(cornerRadius: Radius.surface, style: .continuous), interactive: true,
                          fallback: .fill(colorScheme == .dark ? Palette.card : Palette.muted))
        }
        .cardButton(pressScale: !usesLiquidGlass, scale: Motion.episodePressScale)
        .accessibilityHint("Play this source")
    }
}
#endif
