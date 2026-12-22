#if os(iOS)
import NavigatorKit
import SwiftUI

/// The Requests tab: Seerr's discover lists, your requests, and live server
/// downloads read straight from Radarr and Sonarr.
struct RequestsScreen: View {
    @Environment(SeerrAccount.self) private var seerr: SeerrAccount?
    @Environment(\.horizontalSizeClass) private var sizeClass

    enum Pane: String, CaseIterable { case discover = "Discover", requests = "My requests", downloading = "Downloading" }

    @State private var section: Pane = .discover
    @State private var hub = SeerrHub.shared
    @State private var queue = BunoArrQueue.shared
    @State private var selected: SeerrMediaItem?
    @State private var showsConnect = false

    var body: some View {
        GeometryReader { proxy in
            let metrics = LayoutMetrics(size: proxy.size)
            let wide = sizeClass == .regular && proxy.size.width >= 900
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    TabRootLargeTitle(gutter: metrics.gutter)
                    if seerr?.session == nil && !queue.configured {
                        notConnected.padding(.horizontal, metrics.gutter)
                    } else {
                        picker(wide: wide).padding(.horizontal, metrics.gutter)
                        if wide, section == .discover {
                            HStack(alignment: .top, spacing: 28) {
                                discover(gutter: 0)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                downloadingPanel
                                    .frame(width: 340)
                            }
                            .padding(.horizontal, metrics.gutter)
                        } else {
                            switch section {
                            case .discover: discover(gutter: metrics.gutter)
                            case .requests: RequestsList(select: { selected = $0 }).padding(.horizontal, metrics.gutter)
                            case .downloading: QueueList().padding(.horizontal, metrics.gutter)
                            }
                        }
                    }
                }
                .padding(.bottom, 120)
            }
        }
        .background(Palette.background)
        .toolbar {
            if sizeClass != .regular { AccountToolbarItem() }
        }
        .tabBarRowControls { AccountPill() }
        .tabRootTitle("Requests")
        .sheet(item: $selected) { item in
            BunoRequestSheet(item: item)
        }
        .sheet(isPresented: $showsConnect) { SeerrConnectView() }
        .task(id: seerr?.revision ?? 0) { await hub.loadDiscover(seerr) }
        .onAppear { queue.beginWatching() }
        .onDisappear { queue.endWatching() }
        .refreshable {
            await hub.loadDiscover(seerr, force: true)
            await queue.refresh()
        }
        .accessibilityIdentifier("requests-screen")
    }

    private func picker(wide: Bool) -> some View {
        Picker("Section", selection: $section) {
            ForEach(Pane.allCases, id: \.self) { item in
                Text(item == .downloading && queue.activeCount > 0 ? "Downloading · \(queue.activeCount)" : item.rawValue)
                    .tag(item)
            }
        }
        .pickerStyle(.segmented)
        .frame(maxWidth: 520)
    }

    private var notConnected: some View {
        ContentUnavailableView {
            Label("Connect Seerr", systemImage: "plus.circle")
        } description: {
            Text("Connect your Seerr server to browse and request titles, and add Radarr and Sonarr in Settings › BunoFlix to watch downloads live.")
        } actions: {
            Button("Connect Seerr") { showsConnect = true }
                .pillButton(.secondary)
        }
        .frame(maxWidth: .infinity, minHeight: 360)
    }

    @ViewBuilder private func discover(gutter: CGFloat) -> some View {
        if seerr?.session == nil {
            Text("Connect Seerr in Settings to browse and request titles.")
                .foregroundStyle(Palette.mutedForeground)
                .padding(.horizontal, gutter)
        } else {
            VStack(alignment: .leading, spacing: 26) {
                if let error = hub.errorMessage {
                    Text(error).font(.footnote).foregroundStyle(.red).padding(.horizontal, gutter)
                }
                SeerrRail(title: "Trending", items: hub.rails[.trending] ?? [], gutter: gutter, loading: hub.loadingDiscover) { selected = $0 }
                SeerrRail(title: "Popular movies", items: hub.rails[.popularMovies] ?? [], gutter: gutter, loading: hub.loadingDiscover) { selected = $0 }
                SeerrRail(title: "Popular shows", items: hub.rails[.popularShows] ?? [], gutter: gutter, loading: hub.loadingDiscover) { selected = $0 }
                SeerrRail(title: "Coming soon to cinemas", items: hub.rails[.upcomingMovies] ?? [], gutter: gutter, loading: hub.loadingDiscover) { selected = $0 }
                SeerrRail(title: "New shows coming", items: hub.rails[.upcomingShows] ?? [], gutter: gutter, loading: hub.loadingDiscover) { selected = $0 }
            }
        }
    }

    private var downloadingPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Downloading").font(.headline)
                Spacer()
                LiveDot(updatedAt: queue.updatedAt)
            }
            QueueList(compact: true)
        }
        .padding(16)
        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(Color.white.opacity(0.1)))
    }
}

// MARK: Rails

/// A horizontal row of Seerr posters with their request state.
struct SeerrRail: View {
    let title: String
    let items: [SeerrMediaItem]
    var gutter: CGFloat = 20
    var loading = false
    var width: CGFloat = 118
    let select: (SeerrMediaItem) -> Void

    var body: some View {
        if !items.isEmpty || loading {
            VStack(alignment: .leading, spacing: 10) {
                Text(title)
                    .navigatorFont(.sectionTitle)
                    .padding(.horizontal, gutter)
                    .accessibilityAddTraits(.isHeader)
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: 12) {
                        if items.isEmpty {
                            ForEach(0..<6, id: \.self) { _ in
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .fill(Palette.muted)
                                    .frame(width: width, height: width * 1.5)
                            }
                        }
                        ForEach(items) { item in
                            SeerrPosterCard(item: item, width: width) { select(item) }
                        }
                    }
                    .padding(.horizontal, gutter)
                }
                .scrollIndicators(.hidden)
            }
        }
    }
}

struct SeerrPosterCard: View {
    let item: SeerrMediaItem
    let width: CGFloat
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                ArtworkImage(sources: item.poster.map { [$0] } ?? [], identity: item.id)
                    .frame(width: width, height: width * 1.5)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(alignment: .topLeading) {
                        SeerrStateBadge(state: item.state, progress: BunoAvailability.shared.progress(item)).padding(7)
                    }
                    .overlay(alignment: .topTrailing) {
                        if seerrStateRequestable(item.state) {
                            Image(systemName: "plus")
                                .font(.system(size: 13, weight: .bold))
                                .foregroundStyle(.white)
                                .frame(width: 28, height: 28)
                                .background(Palette.primary, in: Circle())
                                .padding(7)
                        }
                    }
                Text(item.title)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Palette.foreground)
                    .lineLimit(2)
                Text([item.year.map(String.init), item.type == .movie ? "Movie" : "Series"].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(Palette.mutedForeground)
            }
            .frame(width: width, alignment: .leading)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(item.title), \(item.type == .movie ? "movie" : "series")")
        .accessibilityHint("Opens the request sheet")
    }
}

// MARK: Requests

private struct RequestsList: View {
    let select: (SeerrMediaItem) -> Void
    @Environment(SeerrAccount.self) private var seerr: SeerrAccount?
    @State private var hub = SeerrHub.shared
    @State private var everyone = false

    private var isAdmin: Bool {
        guard let session = seerr?.session else { return false }
        return session.method == .key || session.permissions & SeerrPermission.admin == SeerrPermission.admin
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if isAdmin {
                Toggle("Everyone's requests", isOn: $everyone)
                    .font(.subheadline)
            }
            let entries = everyone ? hub.everyoneRequests : hub.myRequests
            if hub.loadingRequests && entries.isEmpty {
                ProgressView().frame(maxWidth: .infinity).padding(.top, 40)
            } else if entries.isEmpty {
                Text(seerr?.session == nil ? "Connect Seerr in Settings to see your requests." : "No requests yet. Request something from Discover.")
                    .foregroundStyle(Palette.mutedForeground)
                    .padding(.top, 20)
            }
            ForEach(entries) { entry in
                RequestRow(entry: entry, showsRequester: everyone, open: { media in select(media) })
            }
            if let error = hub.errorMessage {
                Text(error).font(.footnote).foregroundStyle(.red)
            }
        }
        .task(id: everyone) { await hub.loadRequests(seerr, everyone: everyone) }
        .task { await BunoAvailability.shared.load() }
    }
}

private struct RequestRow: View {
    let entry: SeerrHub.RequestEntry
    let showsRequester: Bool
    let open: (SeerrMediaItem) -> Void
    @Environment(SeerrAccount.self) private var seerr: SeerrAccount?
    @State private var hub = SeerrHub.shared

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ArtworkImage(sources: entry.media?.poster.map { [$0] } ?? [], identity: "request-\(entry.id)")
                .frame(width: 56, height: 84)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline) {
                    Text(entry.media?.title ?? "Loading…").font(.subheadline.weight(.semibold)).lineLimit(2)
                    Spacer(minLength: 6)
                    SeerrStateBadge(state: entry.row.state, progress: BunoAvailability.shared.progress(entry.row, media: entry.media))
                }
                Text(detail).font(.caption).foregroundStyle(Palette.mutedForeground)
                HStack(spacing: 10) {
                    if entry.row.state == .failed {
                        Button("Retry") { Task { await hub.retry(seerr, entry) } }
                    }
                    if entry.row.requestStatus == SeerrRequestStatus.pending || entry.row.state == .failed || entry.row.state == .declined {
                        Button("Remove", role: .destructive) { Task { await hub.delete(seerr, entry) } }
                    }
                }
                .font(.caption.weight(.semibold))
                .buttonStyle(.borderless)
            }
        }
        .padding(12)
        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture { if let media = entry.media { open(media) } }
    }

    private var detail: String {
        var parts: [String] = [entry.row.type == .movie ? "Movie" : "Series"]
        if !entry.row.seasons.isEmpty {
            parts.append(entry.row.seasons.count == 1 ? "Season \(entry.row.seasons[0])" : "Seasons \(entry.row.seasons.map(String.init).joined(separator: ", "))")
        }
        if entry.row.is4K { parts.append("4K") }
        if showsRequester { parts.append(entry.row.requestedBy) }
        if let date = entry.row.createdAt { parts.append(date.formatted(.relative(presentation: .named))) }
        return parts.joined(separator: " · ")
    }
}

// MARK: Live downloads

struct LiveDot: View {
    let updatedAt: Date?

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let fresh = updatedAt.map { context.date.timeIntervalSince($0) < 8 } ?? false
            HStack(spacing: 6) {
                Circle().fill(fresh ? Color.green : Color.gray).frame(width: 8, height: 8)
                Text(fresh ? "Live" : "Connecting").font(.caption).foregroundStyle(Palette.mutedForeground)
            }
        }
    }
}

struct QueueList: View {
    var compact = false
    @State private var queue = BunoArrQueue.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !compact {
                HStack {
                    LiveDot(updatedAt: queue.updatedAt)
                    Text("· from Radarr and Sonarr every 2 s").font(.caption).foregroundStyle(Palette.mutedForeground)
                    Spacer()
                    let total = queue.items.compactMap(\.speed).reduce(0, +)
                    if total > 0 { Text("\(Self.rate(total)) total").font(.caption).foregroundStyle(Palette.mutedForeground) }
                }
            }
            if !queue.configured {
                Text("Add Radarr and Sonarr (address and API key) in Settings › BunoFlix to watch downloads live.")
                    .font(.footnote).foregroundStyle(Palette.mutedForeground)
            } else if queue.items.isEmpty {
                Text(queue.updatedAt == nil ? "Checking Radarr and Sonarr…" : "Nothing downloading right now.")
                    .font(.footnote).foregroundStyle(Palette.mutedForeground)
            }
            ForEach(queue.items) { item in
                QueueRow(item: item, compact: compact)
            }
            if let error = queue.lastError {
                Text(error).font(.caption).foregroundStyle(.orange)
            }
        }
    }

    static func rate(_ bytesPerSecond: Double) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytesPerSecond), countStyle: .file) + "/s"
    }
}

private struct QueueRow: View {
    let item: BunoArrQueue.Item
    let compact: Bool
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            if !compact {
                ArtworkImage(sources: item.poster.map { [$0] } ?? [], identity: "queue-\(item.id)")
                    .frame(width: 52, height: 78)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    Text(item.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                    Spacer(minLength: 6)
                    Text(phaseLabel).font(.caption2.weight(.bold)).foregroundStyle(phaseColor)
                }
                Text([item.detail, item.quality].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(Palette.mutedForeground).lineLimit(1)
                if item.phase != .failed {
                    ProgressView(value: item.progress)
                        .tint(phaseColor)
                        .animation(.linear(duration: 1.8), value: item.progress)
                }
                HStack {
                    Text(progressText)
                    Spacer()
                    Text([item.speed.map(QueueList.rate), item.phase == .downloading ? item.timeLeft : nil]
                        .compactMap { $0 }.joined(separator: " · "))
                }
                .font(.caption.monospacedDigit())
                .foregroundStyle(Palette.mutedForeground)
                if let message = item.message, item.phase == .stalled || item.phase == .failed {
                    Text(message).font(.caption).foregroundStyle(.orange).lineLimit(3)
                }
                if item.phase == .stalled || item.phase == .failed {
                    HStack(spacing: 14) {
                        Button("Search again") { act { try await BunoArrQueue.shared.searchAgain(item) } }
                        Button("Remove", role: .destructive) { act { try await BunoArrQueue.shared.remove(item) } }
                    }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.borderless)
                    .disabled(busy)
                }
                if let error { Text(error).font(.caption).foregroundStyle(.red) }
            }
        }
        .padding(compact ? 0 : 12)
        .background(compact ? Color.clear : Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func act(_ work: @escaping @MainActor () async throws -> Void) {
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do { try await work() } catch { self.error = error.localizedDescription }
        }
    }

    private var progressText: String {
        if item.phase == .importing { return "Moving into your library" }
        guard item.size > 0 else { return item.phase == .queued ? "Queued" : "" }
        let done = ByteCountFormatter.string(fromByteCount: Int64(max(0, item.size - item.sizeLeft)), countStyle: .file)
        let total = ByteCountFormatter.string(fromByteCount: Int64(item.size), countStyle: .file)
        return "\(Int((item.progress * 100).rounded()))% · \(done) of \(total)"
    }

    private var phaseLabel: String {
        switch item.phase {
        case .downloading: "Downloading"
        case .queued: "Queued"
        case .paused: "Paused"
        case .importing: "Importing"
        case .stalled: "Stalled"
        case .failed: "Failed"
        }
    }

    private var phaseColor: Color {
        switch item.phase {
        case .downloading: Palette.primary
        case .importing: .green
        case .queued, .paused: .gray
        case .stalled: .orange
        case .failed: .red
        }
    }
}
#endif
