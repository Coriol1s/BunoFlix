import NavigatorKit
import SwiftUI

// BunoFlix: Home, Library, title page, tab bar, stream caps, subtitle box
// and download settings carried over from the Flutter app, in this app's
// grouped-list style.

struct BunoHomeSettingsSection: View {
    @Environment(AppModel.self) private var model
    @AppStorage(BunoUIPrefs.Key.nextUp) private var nextUp = false
    @AppStorage(BunoUIPrefs.Key.moonbaseRows) private var moonbaseRows = true
    @AppStorage(BunoUIPrefs.Key.posterBadges) private var badges = true
    @AppStorage(BunoUIPrefs.Key.downloadsTab) private var downloadsTab = true
    @AppStorage(BunoUIPrefs.Key.sportsTab) private var sportsTab = true
    @AppStorage(BunoHero.Key.source) private var heroSource = "recent"
    @AppStorage(BunoHero.Key.followed) private var heroFollowed = true
    @AppStorage(BunoHero.Key.skipWatched) private var heroSkipWatched = true

    var body: some View {
        Section {
            Picker("Hero banner", selection: $heroSource) {
                ForEach(BunoHero.Source.allCases, id: \.self) { Text($0.title).tag($0.rawValue) }
            }
            .pickerStyle(.menu)
            Toggle("Shows you're watching first", isOn: $heroFollowed)
            Toggle("Skip watched titles", isOn: $heroSkipWatched)
            NavigationLink {
                BunoHomeRowsView()
            } label: {
                Label("Home rows", systemImage: "list.bullet")
            }
            Toggle("Next Up in Continue Watching", isOn: $nextUp)
                .onChange(of: nextUp) { model.reloadHomeRows() }
            Toggle("Moonbase rows", isOn: $moonbaseRows)
            Toggle("Poster badges", isOn: $badges)
                .onChange(of: badges) { _, on in if on { model.homeStore.refreshExtraSections() } }
            #if os(iOS)
            Toggle("Sports tab", isOn: $sportsTab)
            Toggle("Downloads tab", isOn: $downloadsTab)
            #endif
        } header: {
            ListHeader("Home")
        } footer: {
            ListFooter("The hero banner picks from every library title on Home. Next Up adds the next episode of shows you're watching. Poster badges are the labels Moonbase puts on cards. An iPhone fits five tabs; with both Sports and Downloads on, some move under More.")
        }
        .groupedRows()
    }
}

/// Show, hide and reorder every Home row, Jellyfin, BunoFlix and Moonbase alike.
struct BunoHomeRowsView: View {
    @Environment(AppModel.self) private var model
    @AppStorage(BunoUIPrefs.Key.homeRowsChanged) private var revision = 0
    @State private var rows: [BunoOrderRow] = []
    @State private var hidden: Set<String> = []

    var body: some View {
        List {
            Section {
                ForEach(rows) { row in
                    Toggle(row.name, isOn: Binding(
                        get: { !hidden.contains(row.id) },
                        set: { shown in
                            if shown { hidden.remove(row.id) } else { hidden.insert(row.id) }
                            save()
                        }
                    ))
                }
                .onMove { from, to in
                    rows.move(fromOffsets: from, toOffset: to)
                    save()
                }
            } footer: {
                ListFooter(rows.isEmpty
                    ? "Open Home once so its rows load, then come back."
                    : "Drag to reorder. Rows that turn up later (a new mood, a new Moonbase row) slot in where they first appear.")
            }
            if !rows.isEmpty {
                Section {
                    Button("Reset to default order", role: .destructive) {
                        BunoUIPrefs.setList(BunoUIPrefs.Key.homeOrder, [])
                        BunoUIPrefs.setList(BunoUIPrefs.Key.homeHidden, [])
                        revision += 1
                        load()
                    }
                }
            }
        }
        .environment(\.editMode, .constant(.active))
        .navigationTitle("Home rows")
        .onAppear(perform: load)
    }

    private func load() {
        hidden = Set(BunoUIPrefs.list(BunoUIPrefs.Key.homeHidden))
        let sections = model.homeStore.content?.sections ?? []
        // every loaded row, hidden ones included, in the saved order.
        let saved = BunoUIPrefs.list(BunoUIPrefs.Key.homeOrder)
        var seen = Set<String>()
        var list: [BunoOrderRow] = []
        let byID = Dictionary(sections.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        for id in saved where seen.insert(id).inserted {
            if let name = byID[id] { list.append(BunoOrderRow(id: id, name: name)) } else { seen.remove(id) }
        }
        for section in sections where seen.insert(section.id).inserted {
            list.append(BunoOrderRow(id: section.id, name: section.id == "buno:mood" ? "In the mood" : section.name))
        }
        rows = list
    }

    private func save() {
        // keep the order of rows not loaded right now, after the loaded ones.
        let current = rows.map(\.id)
        let others = BunoUIPrefs.list(BunoUIPrefs.Key.homeOrder).filter { !current.contains($0) }
        BunoUIPrefs.setList(BunoUIPrefs.Key.homeOrder, current + others)
        BunoUIPrefs.setList(BunoUIPrefs.Key.homeHidden, Array(hidden))
        revision += 1
    }
}

struct BunoLibrarySettingsSection: View {
    @AppStorage(BunoUIPrefs.Key.watchedMarks) private var watchedMarks = false
    @AppStorage(BunoUIPrefs.Key.ratingChips) private var ratingChips = true
    @AppStorage(BunoUIPrefs.Key.episodeRatings) private var episodeRatings = true

    var body: some View {
        Section {
            #if os(iOS)
            NavigationLink {
                BunoLibrariesView()
            } label: {
                Label("Libraries", systemImage: "rectangle.stack")
            }
            #endif
            Toggle("Watched marks on library posters", isOn: $watchedMarks)
            Toggle("Rating chips on title pages", isOn: $ratingChips)
            Toggle("Episode ratings", isOn: $episodeRatings)
        } header: {
            ListHeader("Library & titles")
        } footer: {
            ListFooter("Rating chips are the IMDb, star and Rotten Tomatoes scores under a title.")
        }
        .groupedRows()
    }
}

/// Show, hide and reorder the Library tab's chips.
struct BunoLibrariesView: View {
    @State private var rows: [BunoOrderRow] = []
    @State private var hidden: Set<String> = []

    var body: some View {
        List {
            Section {
                ForEach(rows) { row in
                    Toggle(row.name, isOn: Binding(
                        get: { !hidden.contains(row.id) },
                        set: { shown in
                            if shown { hidden.remove(row.id) } else { hidden.insert(row.id) }
                            save()
                        }
                    ))
                }
                .onMove { from, to in
                    rows.move(fromOffsets: from, toOffset: to)
                    save()
                }
            } footer: {
                ListFooter(rows.isEmpty
                    ? "Open the Library tab once so your libraries load, then come back."
                    : "Drag to reorder. Changes show the next time the Library tab loads.")
            }
        }
        .environment(\.editMode, .constant(.active))
        .navigationTitle("Libraries")
        .onAppear {
            hidden = Set(BunoUIPrefs.list(BunoUIPrefs.Key.libraryHidden))
            let order = BunoUIPrefs.list(BunoUIPrefs.Key.libraryOrder)
            let known = BunoUIPrefs.knownLibraries
            rows = known.map { BunoOrderRow(id: $0.id, name: $0.name) }.sorted {
                (order.firstIndex(of: $0.id) ?? Int.max) < (order.firstIndex(of: $1.id) ?? Int.max)
            }
        }
    }

    private func save() {
        BunoUIPrefs.setList(BunoUIPrefs.Key.libraryOrder, rows.map(\.id))
        BunoUIPrefs.setList(BunoUIPrefs.Key.libraryHidden, Array(hidden))
    }
}

struct BunoStreamCapsSection: View {
    @AppStorage(BunoPlaybackCaps.widthKey) private var maxWidth = 0
    @AppStorage(BunoPlaybackCaps.channelsKey) private var maxChannels = 0

    var body: some View {
        Section {
            Picker("Maximum resolution", selection: $maxWidth) {
                Text("No limit").tag(0)
                Text("4K").tag(3840)
                Text("1440p").tag(2560)
                Text("1080p").tag(1920)
                Text("720p").tag(1280)
                Text("480p").tag(854)
            }
            Picker("Audio channels", selection: $maxChannels) {
                Text("As the file has").tag(0)
                Text("7.1").tag(8)
                Text("5.1").tag(6)
                Text("Stereo").tag(2)
            }
        } footer: {
            ListFooter("Anything above a limit is converted by your Jellyfin server. With no limits the file plays as it is.")
        }
        .pickerStyle(.menu)
        .groupedRows()
    }
}

struct BunoSubtitleBoxSection: View {
    @AppStorage(BunoUIPrefs.Key.subtitleBackground) private var background = "off"
    @AppStorage(BunoUIPrefs.Key.subtitleRaise) private var raise: Double = 0

    var body: some View {
        Section {
            Picker("Background", selection: $background) {
                Text("None").tag("off")
                Text("Translucent").tag("translucent")
                Text("Solid").tag("solid")
            }
            Picker("Position", selection: $raise) {
                Text("Bottom").tag(0.0)
                Text("A little higher").tag(30.0)
                Text("Higher").tag(70.0)
                Text("Much higher").tag(120.0)
            }
        } footer: {
            ListFooter("For text subtitles. Raise them if they sit on burned-in captions or a letterbox you've zoomed into.")
        }
        .pickerStyle(.menu)
        .groupedRows()
    }
}

struct BunoDownloadNetworkSection: View {
    @AppStorage("bunoflix.downloads.cellular") private var cellular = false

    var body: some View {
        Section {
            Toggle("Download over mobile data", isOn: $cellular)
        } footer: {
            ListFooter("Off waits for Wi-Fi. Takes effect the next time BunoFlix opens.")
        }
        .groupedRows()
    }
}

/// One row in an ordering list (Home rows, libraries).
struct BunoOrderRow: Identifiable, Equatable {
    let id: String
    let name: String
}
