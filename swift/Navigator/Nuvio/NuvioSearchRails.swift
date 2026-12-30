#if os(iOS)
import NavigatorKit
import NuvioKit
import SwiftUI

/// What the addons' own catalogs find for a search, one row each, over the
/// metadata source's results.
struct NuvioSearchRails: View {
    let term: String
    let width: CGFloat
    let gap: CGFloat
    let onOpen: () -> Void

    @State private var nuvio = NuvioStore.shared
    @State private var rows: [CatalogSection] = []
    @State private var searched = ""

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.xl) {
            if searched == term {
                ForEach(rows) { row in
                    VStack(alignment: .leading, spacing: Spacing.m) {
                        Text(row.name)
                            .navigatorFont(.sectionTitle)
                            .foregroundStyle(Palette.foreground)
                            .accessibilityAddTraits(.isHeader)
                        ScrollView(.horizontal) {
                            LazyHStack(alignment: .top, spacing: gap) {
                                ForEach(row.items) { entry in
                                    MediaCard(item: entry.title.mediaSummary, width: width, titleLines: 2, catalog: entry, onOpen: onOpen,
                                              zoomSource: "\(row.id)-\(entry.id)", artworkTitle: entry.title)
                                }
                            }
                        }
                        .scrollIndicators(.hidden)
                        .scrollClipDisabled()
                    }
                }
            }
        }
        .padding(.bottom, searched == term && !rows.isEmpty ? Spacing.l : 0)
        .task(id: term) {
            guard term.count > 1, term != searched, (try? await Task.sleep(for: .milliseconds(450))) != nil else { return }
            let found = await nuvio.search(term).compactMap { row -> CatalogSection? in
                let titles = AddonTitles.catalog(row.metas.data)
                return titles.isEmpty ? nil : CatalogSection(id: row.id, name: row.name, items: titles.prefix(30).map { CatalogEntry(title: $0) })
            }
            guard !Task.isCancelled else { return }
            rows = found
            searched = term
        }
    }
}

/// Settings > Playback for Nuvio's sources.
struct NuvioPlaybackSection: View {
    @State private var nuvio = NuvioStore.shared
    @State private var modes = AppModeStore.shared
    @State private var config = BunoConfig.shared

    private static let languages: [(code: String, name: String)] = [
        ("", "No preference"), ("hi", "Hindi"), ("en", "English"), ("ta", "Tamil"), ("te", "Telugu"), ("ml", "Malayalam"), ("kn", "Kannada"),
        ("bn", "Bengali"), ("mr", "Marathi"), ("pa", "Punjabi"), ("ja", "Japanese"), ("ko", "Korean"), ("zh", "Chinese"), ("es", "Spanish"),
        ("fr", "French"), ("de", "German"), ("it", "Italian"), ("pt", "Portuguese"), ("ru", "Russian"),
    ]

    var body: some View {
        if !modes.hidesNuvio {
            Section {
                Toggle("Play the best source", isOn: Binding(get: { nuvio.playsBest }, set: { nuvio.playsBest = $0 }))
                    .accessibilityIdentifier("settings-nuvio-best")
                Picker("Preferred language", selection: Binding(get: { nuvio.language }, set: { nuvio.language = $0 })) {
                    ForEach(Self.languages, id: \.code) { Text($0.name).tag($0.code) }
                }
                .pickerStyle(.menu)
                Picker("Highest quality", selection: Binding(get: { nuvio.maxResolution }, set: { nuvio.maxResolution = $0 })) {
                    Text("4K").tag(2160)
                    Text("1080p").tag(1080)
                    Text("720p").tag(720)
                }
                .pickerStyle(.menu)
                Toggle("Sort addon rows by your taste", isOn: Binding(get: { nuvio.ranksCatalogs }, set: { nuvio.ranksCatalogs = $0 }))
                LabeledContent("Trakt", value: config.traktSignedIn ? (config.traktUser.isEmpty ? "Sends what you play" : "Sends to \(config.traktUser)") : "Not signed in")
            } header: {
                ListHeader("Nuvio playback")
            } footer: {
                ListFooter(nuvio.playsBest
                    ? "Play picks the source that fits these choices and what worked before. The arrow beside Play still lists every source."
                    : "Play opens the list of sources to pick from.")
            }
            .groupedRows()
        }
    }
}
#endif
