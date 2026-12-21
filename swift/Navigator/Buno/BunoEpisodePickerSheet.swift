import NavigatorKit
import SwiftUI

/// Native SwiftUI sheet for picking individual Sonarr episodes grouped by season.
struct BunoEpisodePickerSheet: View {
    let title: String
    let tvdbId: Int
    var anime: Bool = false

    @Environment(\.dismiss) private var dismiss
    @Environment(HapticsService.self) private var haptics

    @State private var episodes: [BunoArr.SonarrEpisode] = []
    @State private var selected = Set<Int>()
    @State private var loading = true
    @State private var submitting = false
    @State private var errorMessage: String?

    private var groupedSeasons: [(season: Int, items: [BunoArr.SonarrEpisode])] {
        let dict = Dictionary(grouping: episodes, by: \.season)
        return dict.keys.sorted().map { ($0, dict[$0] ?? []) }
    }

    private var selectableIds: Set<Int> {
        Set(episodes.filter { !$0.hasFile }.map(\.id))
    }

    var body: some View {
        NavigationStack {
            Group {
                if loading {
                    VStack(spacing: 12) {
                        ProgressView()
                        Text("Loading episodes from Sonarr…")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let errorMessage, episodes.isEmpty {
                    ContentUnavailableView("Couldn't load episodes", systemImage: "exclamationmark.triangle", description: Text(errorMessage))
                } else {
                    List {
                        if let errorMessage {
                            Text(errorMessage).font(.caption).foregroundStyle(.red)
                        }
                        ForEach(groupedSeasons, id: \.season) { group in
                            Section {
                                ForEach(group.items) { ep in
                                    row(ep)
                                }
                            } header: {
                                HStack {
                                    Text(group.season == 0 ? "Specials" : "Season \(group.season)")
                                    Spacer()
                                    let seasonFree = Set(group.items.filter { !$0.hasFile }.map(\.id))
                                    if !seasonFree.isEmpty {
                                        let allPicked = seasonFree.isSubset(of: selected)
                                        Button(allPicked ? "Clear" : "All") {
                                            if allPicked {
                                                selected.subtract(seasonFree)
                                            } else {
                                                selected.formUnion(seasonFree)
                                            }
                                            haptics.play(.selection)
                                        }
                                        .font(.caption)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle(title)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    if !selectableIds.isEmpty {
                        Button(selected.count == selectableIds.count ? "Clear All" : "Select All") {
                            if selected.count == selectableIds.count {
                                selected.removeAll()
                            } else {
                                selected = selectableIds
                            }
                        }
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                if !episodes.isEmpty {
                    Button {
                        Task { await submit() }
                    } label: {
                        HStack {
                            Spacer()
                            if submitting { ProgressView().controlSize(.small).tint(.black) }
                            Text(selected.isEmpty ? "Select episodes" : "Request \(selected.count) episode\(selected.count == 1 ? "" : "s")")
                                .font(.headline)
                            Spacer()
                        }
                        .padding(.vertical, 12)
                        .background(selected.isEmpty ? Color.gray.opacity(0.35) : Color.white, in: Capsule())
                        .foregroundStyle(selected.isEmpty ? Color.secondary : Color.black)
                    }
                    .buttonStyle(.plain)
                    .disabled(selected.isEmpty || submitting)
                    .padding()
                    .background(.ultraThinMaterial)
                }
            }
        }
        .task {
            await load()
        }
    }

    private func row(_ ep: BunoArr.SonarrEpisode) -> some View {
        let isOn = selected.contains(ep.id)
        return Button {
            guard !ep.hasFile else { return }
            if isOn { selected.remove(ep.id) } else { selected.insert(ep.id) }
            haptics.play(.selection)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: ep.hasFile ? "checkmark.circle.fill" : (isOn ? "checkmark.circle.fill" : "circle"))
                    .foregroundStyle(ep.hasFile ? Color.green : (isOn ? Color.accentColor : Color.secondary))
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(ep.number). \(ep.title)")
                        .foregroundStyle(ep.hasFile ? .secondary : .primary)
                        .lineLimit(1)
                    if let air = ep.airDate, !air.isEmpty {
                        Text(String(air.prefix(10)))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if ep.hasFile {
                    Text("Downloaded")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.green)
                }
            }
        }
        .buttonStyle(.plain)
        .disabled(ep.hasFile)
    }

    private func load() async {
        loading = true
        errorMessage = nil
        defer { loading = false }
        do {
            let loaded = try await BunoArr.loadEpisodes(tvdbId: tvdbId, anime: anime)
            episodes = loaded.episodes
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func submit() async {
        submitting = true
        errorMessage = nil
        defer { submitting = false }
        do {
            try await BunoArr.requestEpisodes(Array(selected).sorted())
            haptics.play(.impact)
            dismiss()
        } catch {
            haptics.play(.failure)
            errorMessage = error.localizedDescription
        }
    }
}
