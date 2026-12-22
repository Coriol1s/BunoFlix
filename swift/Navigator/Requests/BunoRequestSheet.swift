#if os(iOS)
import NavigatorKit
import SwiftUI

/// Request a movie or show through Seerr, as the Flutter app did: pick
/// seasons (or single episodes, straight to Sonarr), 4K, and which server,
/// quality profile and folder it goes to.
struct BunoRequestSheet: View {
    let item: SeerrMediaItem

    @Environment(SeerrAccount.self) private var seerr: SeerrAccount?
    @Environment(AppRouter.self) private var router
    @Environment(HapticsService.self) private var haptics
    @Environment(\.dismiss) private var dismiss

    private enum Mode: String, CaseIterable { case seasons = "Whole seasons", episodes = "Pick episodes" }

    @State private var details: SeerrMediaItem?
    @State private var status: SeerrTitleStatus?
    @State private var picked: Set<Int> = []
    @State private var mode: Mode = .seasons
    @State private var servers: [SeerrServiceServer] = []
    @State private var serviceDetails: SeerrServiceDetails?
    @State private var want4K = false
    @State private var serverID: Int?
    @State private var profileID: Int?
    @State private var rootFolder: String?
    @State private var languageProfileID: Int?
    @State private var loading = true
    @State private var sending = false
    @State private var message: String?
    @State private var done = false

    private var shown: SeerrMediaItem { details ?? item }
    private var canPickEpisodes: Bool { item.type == .tv && BunoConfig.shared.sonarrDirect && shown.tvdbID != nil }

    var body: some View {
        VStack(spacing: 0) {
            if canPickEpisodes {
                Picker("Request", selection: $mode) {
                    ForEach(Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                .padding(.top, 14)
                .padding(.bottom, 6)
            }
            if mode == .episodes, let tvdb = shown.tvdbID {
                BunoEpisodePickerSheet(title: shown.title, tvdbId: tvdb)
            } else {
                NavigationStack { form }
            }
        }
        .task { await load() }
    }

    // MARK: Form

    private var form: some View {
        Form {
            Section {
                HStack(alignment: .top, spacing: 14) {
                    ArtworkImage(sources: shown.poster.map { [$0] } ?? [], identity: shown.id)
                        .frame(width: 84, height: 126)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    VStack(alignment: .leading, spacing: 6) {
                        Text(shown.title).font(.title3.weight(.bold))
                        Text([shown.year.map(String.init), shown.type == .movie ? "Movie" : "Series"].compactMap { $0 }.joined(separator: " · "))
                            .font(.subheadline).foregroundStyle(.secondary)
                        SeerrStateBadge(state: status?.displayState(for: item.type) ?? shown.state,
                                        progress: status.map { BunoAvailability.shared.progress($0, type: item.type) } ?? BunoAvailability.shared.progress(shown))
                        if let overview = shown.overview {
                            Text(overview).font(.footnote).foregroundStyle(.secondary).lineLimit(5)
                        }
                    }
                }
                .padding(.vertical, 4)
                if shown.imdbID != nil {
                    Button("Open title page", action: openTitle)
                }
            }

            if loading {
                Section { HStack { ProgressView(); Text("Asking Seerr…").foregroundStyle(.secondary) } }
            }

            if item.type == .tv, let seasons = status?.seasons, !seasons.isEmpty {
                Section {
                    ForEach(seasons) { season in
                        Toggle(isOn: Binding(
                            get: { picked.contains(season.seasonNumber) || !season.isOpen },
                            set: { on in
                                if on { picked.insert(season.seasonNumber) } else { picked.remove(season.seasonNumber) }
                            }
                        )) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(season.name)
                                Text(seasonNote(season)).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .disabled(!season.isOpen)
                    }
                } header: {
                    HStack {
                        Text("Seasons")
                        Spacer()
                        let open = seasons.filter(\.isOpen).map(\.seasonNumber)
                        if !open.isEmpty {
                            Button(Set(open).isSubset(of: picked) ? "None" : "All") {
                                picked = Set(open).isSubset(of: picked) ? [] : Set(open)
                            }
                            .font(.caption)
                        }
                    }
                }
            }

            if !servers.isEmpty {
                Section {
                    if servers.contains(where: \.is4K) {
                        Toggle("Request in 4K", isOn: $want4K)
                    }
                    let choices = servers.filter { $0.is4K == want4K }
                    if choices.count > 1 {
                        Picker("Server", selection: $serverID) {
                            ForEach(choices) { Text($0.name).tag(Optional($0.id)) }
                        }
                    }
                    if let serviceDetails {
                        if !serviceDetails.profiles.isEmpty {
                            Picker("Quality", selection: $profileID) {
                                ForEach(serviceDetails.profiles) { Text($0.name).tag(Optional($0.id)) }
                            }
                        }
                        if !serviceDetails.rootFolders.isEmpty {
                            Picker("Folder", selection: $rootFolder) {
                                ForEach(serviceDetails.rootFolders) { folder in
                                    Text(folderLabel(folder)).tag(Optional(folder.path))
                                }
                            }
                        }
                        if !serviceDetails.languageProfiles.isEmpty {
                            Picker("Language", selection: $languageProfileID) {
                                ForEach(serviceDetails.languageProfiles) { Text($0.name).tag(Optional($0.id)) }
                            }
                        }
                    } else {
                        HStack { ProgressView(); Text("Loading profiles…").foregroundStyle(.secondary) }
                    }
                } header: {
                    Text("Options")
                } footer: {
                    Text("Starts with the server's defaults from Seerr.")
                }
            }

            if let message {
                Section { Text(message).foregroundStyle(done ? Color.green : Color.red) }
            }

            Section {
                Button(action: send) {
                    HStack {
                        Spacer()
                        if sending { ProgressView() } else { Text(buttonTitle).bold() }
                        Spacer()
                    }
                }
                .disabled(!canSend)
            } footer: {
                if let requester = requesterLine { Text(requester) }
            }
        }
        .navigationTitle("Request")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
        }
        .onChange(of: want4K) { _, _ in
            let choices = servers.filter { $0.is4K == want4K }
            serverID = (choices.first(where: \.isDefault) ?? choices.first)?.id
        }
        .onChange(of: serverID) { _, id in
            Task { await loadServer(id) }
        }
    }

    private var buttonTitle: String {
        if done { return "Requested" }
        if item.type == .movie { return "Request movie" }
        let count = picked.count
        return count == 1 ? "Request season \(picked.first ?? 0)" : count == 0 ? "Choose seasons" : "Request \(count) seasons"
    }

    private var canSend: Bool {
        guard !sending, !done, seerr?.session != nil, status?.canRequest != false else { return false }
        return item.type == .movie ? seerrStateRequestable(status?.state ?? shown.state) : !picked.isEmpty
    }

    private var requesterLine: String? {
        guard let session = seerr?.session else { return "Connect Seerr in Settings to request." }
        if session.method == .key {
            let id = BunoConfig.shared.seerrUserId.bunoTrim
            return id.isEmpty ? "Requested with the API key, as the admin. Set your Seerr User ID in Settings › BunoFlix to request as yourself." : "Requested as Seerr user \(id)."
        }
        return "Requested as \(session.userName)."
    }

    private func seasonNote(_ season: SeerrSeason) -> String {
        let episodes = season.episodeCount > 0 ? "\(season.episodeCount) episodes" : nil
        let state: String? = switch season.state {
        case .available: "In library"
        case .processing: status.flatMap { BunoAvailability.shared.progress(season, of: $0)?.label } ?? "Approved"
        case .pending: "Waiting for approval"
        case .declined: "Declined before"
        case .failed: "Failed before"
        default: nil
        }
        return [state, episodes].compactMap { $0 }.joined(separator: " · ")
    }

    private func folderLabel(_ folder: SeerrRootFolder) -> String {
        guard let free = folder.freeSpace, free > 0 else { return folder.path }
        return "\(folder.path) · \(ByteCountFormatter.string(fromByteCount: Int64(free), countStyle: .file)) free"
    }

    // MARK: Loading and sending

    private func load() async {
        defer { loading = false }
        guard let seerr, let session = seerr.session else { return }
        details = await SeerrHub.shared.details(seerr, item)
        let client = seerr.client
        let type = item.type
        let tmdbID = item.tmdbID
        async let statusTask = try? client.titleStatus(session, type: type, tmdbID: tmdbID)
        async let serversTask = try? client.services(session, type: type)
        status = await statusTask
        let found = await serversTask ?? []
        servers = found
        let choices = found.filter { !$0.is4K }
        serverID = (choices.first(where: \.isDefault) ?? choices.first ?? found.first)?.id
        if let serverID { await loadServer(serverID) }
    }

    private func loadServer(_ id: Int?) async {
        guard let id, let seerr, let session = seerr.session,
              let server = servers.first(where: { $0.id == id }) else { return }
        serviceDetails = nil
        guard let found = try? await seerr.client.serviceDetails(session, type: item.type, serverID: id) else { return }
        serviceDetails = found
        profileID = found.profiles.first(where: { $0.id == server.defaultProfileID })?.id ?? found.profiles.first?.id
        rootFolder = found.rootFolders.first(where: { $0.path == server.defaultRootFolder })?.path ?? found.rootFolders.first?.path
        languageProfileID = found.languageProfiles.first(where: { $0.id == server.defaultLanguageProfileID })?.id
            ?? found.languageProfiles.first?.id
    }

    private func send() {
        guard let seerr, let session = seerr.session else { return }
        sending = true
        message = nil
        let options = servers.isEmpty ? nil : SeerrRequestOptions(serverID: serverID, profileID: profileID,
                                                                  rootFolder: rootFolder, languageProfileID: languageProfileID)
        let seasons = Array(picked)
        let userID = SeerrHub.shared.requesterID(session)
        Task {
            defer { sending = false }
            do {
                try await seerr.client.request(session, type: item.type, tmdbID: item.tmdbID, seasons: seasons,
                                               is4K: want4K, userID: userID, options: options)
                haptics.play(.selection)
                done = true
                message = "Requested. Its label changes to Downloading once a download starts."
                status = try? await seerr.client.titleStatus(session, type: item.type, tmdbID: item.tmdbID)
            } catch {
                message = error.localizedDescription
            }
        }
    }

    private func openTitle() {
        guard let imdb = shown.imdbID else { return }
        var title = CatalogTitle(id: imdb, kind: item.type == .movie ? .movie : .series, name: shown.title)
        title.tmdbID = item.tmdbID
        title.poster = shown.poster
        title.backdrop = shown.backdrop
        title.year = shown.year
        title.overview = shown.overview
        dismiss()
        router.open(.catalogTitle(CatalogEntry(title: title)))
    }
}

/// A small coloured label for a title's Seerr state.
struct SeerrStateBadge: View {
    let state: SeerrState
    /// Splits an approved request into downloading, unreleased and unavailable.
    var progress: SeerrProgress?

    var body: some View {
        badge.task(id: state) {
            if state == .processing { await BunoAvailability.shared.load() }
        }
    }

    @ViewBuilder private var badge: some View {
        if let style {
            Text(style.0)
                .font(.caption.weight(.bold))
                .foregroundStyle(.black.opacity(0.85))
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(style.1, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
    }

    private var style: (String, Color)? {
        switch progress {
        case .downloading: return ("Downloading", Color(red: 0.35, green: 0.65, blue: 1))
        case .unreleased: return ("Unreleased", Color(red: 0.75, green: 0.65, blue: 1))
        case .unavailable: return ("Unavailable", Color(red: 1, green: 0.82, blue: 0.3))
        case .ready: return ("In library", Color(red: 0.2, green: 0.78, blue: 0.35))
        case nil: break
        }
        return switch state {
        case .available: ("In library", Color(red: 0.2, green: 0.78, blue: 0.35))
        case .partial: ("Partly in library", Color(red: 0.55, green: 0.85, blue: 0.55))
        case .processing: ("Approved", Color(red: 0.35, green: 0.65, blue: 1))
        case .pending: ("Requested", Color(red: 1, green: 0.62, blue: 0.04))
        case .declined: ("Declined", Color(red: 1, green: 0.45, blue: 0.45))
        case .failed: ("Failed", Color(red: 1, green: 0.45, blue: 0.45))
        case .blocked: ("Blocked", Color.gray)
        case .requestable: nil
        }
    }
}
#endif
