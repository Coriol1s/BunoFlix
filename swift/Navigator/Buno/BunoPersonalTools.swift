import NavigatorKit
import SwiftUI

/// BunoFlix Personal Tools: Server Health, Radarr/Sonarr queue & calendar,
/// Trakt 14-day upcoming episodes, and franchise Watch Order lookup.
struct BunoPersonalToolsView: View {
    @Environment(AppModel.self) private var model
    @Environment(HapticsService.self) private var haptics

    @State private var tab = 0
    @State private var health: [HealthItem] = []
    @State private var healthBusy = false

    @State private var arrQueue: [ArrRow] = []
    @State private var arrCalendar: [ArrRow] = []
    @State private var arrBusy = false
    @State private var arrMessage = ""
    @State private var arrKind = 0
    @State private var arrQuery = ""
    @State private var arrMovieHits: [BunoArr.MovieHit] = []
    @State private var arrSeriesHits: [BunoArr.SeriesHit] = []
    @State private var arrAddingId: Int?
    @State private var pickerTarget: PickerTarget?

    private struct PickerTarget: Identifiable {
        let id: Int
        let title: String
        let tvdbId: Int
    }

    @State private var traktItems: [CalendarRow] = []
    @State private var calendarFilter = "All"
    @State private var traktBusy = false
    @State private var traktMessage = ""
    @State private var moonbaseBusy = false
    @State private var pinInput = ""
    @State private var pinMessage = ""
    @State private var notifyMessage = ""

    @State private var orderQuery = ""
    @State private var orderItems: [OrderRow] = []
    @State private var orderBusy = false
    @State private var orderMessage = ""

    private struct HealthItem: Identifiable {
        let id = UUID()
        let name: String
        let url: String
        let ok: Bool
        let detail: String
    }

    private struct ArrRow: Identifiable {
        let id: String
        let service: String
        let title: String
        let subtitle: String
    }

    private struct CalendarRow: Identifiable {
        let id: String
        let source: String
        let title: String
        let subtitle: String
        let date: String
        /// Set when Moonbase can remind about it, or already does.
        let reminder: BunoMoonbaseExtras.Reminder?
    }

    private struct OrderRow: Identifiable {
        let id: String
        let index: Int
        let title: String
        let date: String
    }

    var body: some View {
        Form {
            Section {
                Picker("Tool", selection: $tab) {
                    Text("Health").tag(0)
                    Text("Arr").tag(1)
                    Text("Calendar").tag(2)
                    Text("Order").tag(3)
                    Text("Moonbase").tag(4)
                }
                .pickerStyle(.segmented)
            }
            .listRowBackground(Color.clear)

            switch tab {
            case 0: healthSection
            case 1: arrSection
            case 2: traktCalendarSection
            case 3: watchOrderSection
            default: moonbaseSection
            }
        }
        .groupedList()
        #if os(iOS)
        .listPageHeader("Personal Tools", large: true)
        #else
        .navigationTitle("Personal Tools")
        #endif
        .task {
            if health.isEmpty { await runHealth() }
        }
        .onChange(of: tab) { _, next in
            Task {
                if next == 1, arrQueue.isEmpty, arrCalendar.isEmpty { await loadArr() }
                if next == 2, traktItems.isEmpty { await loadTraktCalendar() }
                if next == 4 { await BunoMoonbaseExtras.shared.refreshStatus() }
            }
        }
        .sheet(item: $pickerTarget) { target in
            BunoEpisodePickerSheet(title: target.title, tvdbId: target.tvdbId)
        }
    }

    // MARK: Server Health

    private var healthSection: some View {
        Section {
            Button {
                haptics.play(.selection)
                Task { await runHealth() }
            } label: {
                HStack {
                    Text("Run health check")
                    Spacer()
                    if healthBusy { ProgressView().controlSize(.small) }
                }
            }
            .disabled(healthBusy)

            ForEach(health) { row in
                HStack(spacing: 10) {
                    Circle()
                        .fill(row.ok ? Color.green : Color.red)
                        .frame(width: 9, height: 9)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(row.name)
                        Text(row.url)
                            .font(TypeRole.rowDetail.font)
                            .foregroundStyle(Palette.mutedForeground)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer()
                    Text(row.detail)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(Palette.mutedForeground)
                }
            }
            LabeledContent("Last freeze", value: StallMonitor.shared.lastStall?.formatted(date: .abbreviated, time: .shortened) ?? "None")
        } header: {
            ListHeader("Server Health")
        }
        .groupedRows()
    }

    private func runHealth() async {
        healthBusy = true
        defer { healthBusy = false }
        let c = BunoConfig.shared
        var targets: [(String, String, String, [String: String])] = []
        if !c.jellyfinVpn.bunoTrim.isEmpty { targets.append(("Jellyfin (VPN)", c.jellyfinVpn, "/System/Info/Public", [:])) }
        if !c.jellyfinFunnel.bunoTrim.isEmpty { targets.append(("Jellyfin (Funnel)", c.jellyfinFunnel, "/System/Info/Public", [:])) }
        if let active = model.service?.session.server.absoluteString {
            targets.append(("Moonbase", active, "/Moonfin/Ping", model.buno?.headers ?? [:]))
        }
        if !c.seerrUrl.bunoTrim.isEmpty { targets.append(("Seerr (VPN)", c.seerrUrl, "/api/v1/status", [:])) }
        if !c.seerrFunnel.bunoTrim.isEmpty { targets.append(("Seerr (Funnel)", c.seerrFunnel, "/api/v1/status", [:])) }
        if !c.radarrUrl.bunoTrim.isEmpty { targets.append(("Radarr (VPN)", c.radarrUrl, "/api/v3/system/status", c.radarrKey.isEmpty ? [:] : ["X-Api-Key": c.radarrKey])) }
        if !c.radarrFunnel.bunoTrim.isEmpty { targets.append(("Radarr (Funnel)", c.radarrFunnel, "/api/v3/system/status", c.radarrKey.isEmpty ? [:] : ["X-Api-Key": c.radarrKey])) }
        if !c.sonarrUrl.bunoTrim.isEmpty { targets.append(("Sonarr (VPN)", c.sonarrUrl, "/api/v3/system/status", c.sonarrKey.isEmpty ? [:] : ["X-Api-Key": c.sonarrKey])) }
        if !c.sonarrFunnel.bunoTrim.isEmpty { targets.append(("Sonarr (Funnel)", c.sonarrFunnel, "/api/v3/system/status", c.sonarrKey.isEmpty ? [:] : ["X-Api-Key": c.sonarrKey])) }
        if !c.qbitUrl.bunoTrim.isEmpty { targets.append(("qBittorrent (VPN)", c.qbitUrl, "/api/v2/app/version", [:])) }
        if !c.qbitFunnel.bunoTrim.isEmpty { targets.append(("qBittorrent (Funnel)", c.qbitFunnel, "/api/v2/app/version", [:])) }
        if !c.dispatcharrUrl.bunoTrim.isEmpty { targets.append(("Dispatcharr", c.dispatcharrUrl, "/api/channels/groups/", c.dispatcharrKey.isEmpty ? [:] : ["X-API-Key": c.dispatcharrKey])) }
        if !c.mlUrl.bunoTrim.isEmpty { targets.append(("ML Server", c.mlUrl, "/health", c.mlToken.isEmpty ? [:] : ["Authorization": "Bearer \(c.mlToken)"])) }

        var results: [HealthItem] = []
        for t in targets {
            let p = await BunoNetwork.probeLatency(t.1, path: t.2, headers: t.3)
            let detail = p.ok ? "\(p.ms) ms" : (p.status > 0 ? "HTTP \(p.status)" : "Unreachable")
            results.append(HealthItem(name: t.0, url: t.1, ok: p.ok, detail: detail))
        }
        health = results
    }

    // MARK: Radarr & Sonarr

    @ViewBuilder
    private var arrSection: some View {
        Section {
            Picker("Type", selection: $arrKind) {
                Text("Radarr (Movies)").tag(0)
                Text("Sonarr (Shows)").tag(1)
            }
            .pickerStyle(.segmented)
            HStack {
                TextField(arrKind == 0 ? "Search movie to add…" : "Search show to pick episodes…", text: $arrQuery)
                    .onSubmit { Task { await searchArr() } }
                Button("Search") { Task { await searchArr() } }
                    .disabled(arrBusy || arrQuery.bunoTrim.isEmpty)
            }
            if arrKind == 0 {
                ForEach(arrMovieHits.prefix(12)) { hit in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(hit.title)
                            if let year = hit.year {
                                Text("\(year)").font(TypeRole.rowDetail.font).foregroundStyle(Palette.mutedForeground)
                            }
                        }
                        Spacer()
                        if hit.inLibrary {
                            Text("In Radarr").font(.caption).foregroundStyle(.green)
                        } else {
                            Button {
                                Task { await addRadarrMovie(hit) }
                            } label: {
                                if arrAddingId == hit.id {
                                    ProgressView().controlSize(.small)
                                } else {
                                    Text("Add").font(.caption.weight(.semibold))
                                }
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .disabled(arrAddingId != nil)
                        }
                    }
                }
            } else {
                ForEach(arrSeriesHits.prefix(12)) { hit in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(hit.title)
                            if let year = hit.year {
                                Text("\(year)").font(TypeRole.rowDetail.font).foregroundStyle(Palette.mutedForeground)
                            }
                        }
                        Spacer()
                        Button("Pick Episodes") {
                            haptics.play(.selection)
                            pickerTarget = PickerTarget(id: hit.tvdbId, title: hit.title, tvdbId: hit.tvdbId)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                }
            }
        } header: {
            ListHeader("Search & Add")
        }
        .groupedRows()

        Section {
            Button {
                haptics.play(.selection)
                Task { await loadArr() }
            } label: {
                HStack {
                    Text("Refresh queue & calendar")
                    Spacer()
                    if arrBusy { ProgressView().controlSize(.small) }
                }
            }
            .disabled(arrBusy)
            if !arrMessage.isEmpty {
                Text(arrMessage).font(TypeRole.rowDetail.font).foregroundStyle(Palette.mutedForeground)
            }
        } header: {
            ListHeader("Arr Controls")
        }
        .groupedRows()

        if !arrQueue.isEmpty {
            Section {
                ForEach(arrQueue) { item in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.title)
                        Text("\(item.service) · \(item.subtitle)")
                            .font(TypeRole.rowDetail.font)
                            .foregroundStyle(Palette.mutedForeground)
                    }
                }
            } header: {
                ListHeader("Active Queue")
            }
            .groupedRows()
        }

        if !arrCalendar.isEmpty {
            Section {
                ForEach(arrCalendar) { item in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.title)
                        Text("\(item.service) · \(item.subtitle)")
                            .font(TypeRole.rowDetail.font)
                            .foregroundStyle(Palette.mutedForeground)
                    }
                }
            } header: {
                ListHeader("Upcoming")
            }
            .groupedRows()
        }
    }

    private func searchArr() async {
        let q = arrQuery.bunoTrim
        guard !q.isEmpty else { return }
        arrBusy = true
        arrMessage = ""
        defer { arrBusy = false }
        do {
            if arrKind == 0 {
                arrMovieHits = try await BunoArr.lookupMovies(term: q)
                if arrMovieHits.isEmpty { arrMessage = "No matching movies in Radarr." }
            } else {
                arrSeriesHits = try await BunoArr.lookupSeries(term: q)
                if arrSeriesHits.isEmpty { arrMessage = "No matching shows in Sonarr." }
            }
        } catch {
            arrMessage = error.localizedDescription
        }
    }

    private func addRadarrMovie(_ hit: BunoArr.MovieHit) async {
        arrAddingId = hit.id
        arrMessage = ""
        defer { arrAddingId = nil }
        do {
            try await BunoArr.addMovie(tmdbId: hit.tmdbId)
            haptics.play(.impact)
            arrMessage = "Added \(hit.title) to Radarr and started searching."
            arrMovieHits = arrMovieHits.map {
                $0.id == hit.id ? BunoArr.MovieHit(id: $0.id, title: $0.title, year: $0.year, tmdbId: $0.tmdbId, inLibrary: true) : $0
            }
        } catch {
            haptics.play(.failure)
            arrMessage = error.localizedDescription
        }
    }

    private func loadArr() async {
        arrBusy = true
        arrMessage = ""
        defer { arrBusy = false }
        let c = BunoConfig.shared
        var queue: [ArrRow] = []
        var cal: [ArrRow] = []

        let today = Self.ymd(Date())
        let end = Self.ymd(Date().addingTimeInterval(14 * 86_400))

        for (label, candidates, key) in [
            ("Radarr", c.radarrCandidates, c.radarrKey.bunoTrim),
            ("Sonarr", c.sonarrCandidates, c.sonarrKey.bunoTrim),
        ] {
            guard !candidates.isEmpty, !key.isEmpty,
                  let base = await BunoNetwork.firstReachable(candidates, path: "/api/v3/system/status") else { continue }
            let headers = ["X-Api-Key": key, "Accept": "application/json"]
            if let qURL = BunoHTTP.url(base, "/api/v3/queue", ["pageSize": "20"]),
               let res = await BunoHTTP.send(BunoHTTP.request(qURL, headers: headers)),
               res.status == 200,
               let records = BunoJSON.object(res.data)?[arr: "records"] {
                for case let rec as JSONObject in records {
                    let title = rec.str("title") ?? "Unknown"
                    let status = rec.str("status") ?? ""
                    let left = rec.str("timeleft") ?? ""
                    queue.append(ArrRow(id: "\(label)-q-\(rec.int("id") ?? title.hashValue)",
                                        service: label, title: title, subtitle: [status, left].filter { !$0.isEmpty }.joined(separator: " · ")))
                }
            }
            if let cURL = BunoHTTP.url(base, "/api/v3/calendar", ["start": today, "end": end]),
               let res = await BunoHTTP.send(BunoHTTP.request(cURL, headers: headers)),
               res.status == 200,
               let arr = BunoJSON.array(res.data) {
                for case let item as JSONObject in arr.prefix(25) {
                    let title = item.str("title") ?? "Untitled"
                    let date = (item.str("airDateUtc") ?? item.str("inCinemas") ?? item.str("digitalRelease") ?? "").prefix(10)
                    let ep = item.int("seasonNumber").flatMap { s in item.int("episodeNumber").map { "S\(s)E\($0)" } } ?? ""
                    cal.append(ArrRow(id: "\(label)-c-\(item.int("id") ?? title.hashValue)",
                                      service: label, title: title, subtitle: [ep, String(date)].filter { !$0.isEmpty }.joined(separator: " · ")))
                }
            }
        }
        arrQueue = queue
        arrCalendar = cal
        if queue.isEmpty && cal.isEmpty {
            arrMessage = "Nothing queued or upcoming, or Radarr/Sonarr aren't configured yet."
        }
    }

    // MARK: Unified Calendar (Trakt + Radarr + Sonarr + Moonbase Reminders)

    private var filteredCalendar: [CalendarRow] {
        let base = calendarFilter == "All" ? traktItems : traktItems.filter { $0.source == calendarFilter }
        return base.sorted { $0.date < $1.date }
    }

    @ViewBuilder
    private var traktCalendarSection: some View {
        Section {
            Picker("Source", selection: $calendarFilter) {
                ForEach(["All", "Trakt", "Radarr", "Sonarr", "Reminder"], id: \.self) { src in
                    Text(src).tag(src)
                }
            }
            .pickerStyle(.segmented)
            Button {
                haptics.play(.selection)
                Task { await loadTraktCalendar() }
            } label: {
                HStack {
                    Text("Refresh unified 14-day calendar")
                    Spacer()
                    if traktBusy { ProgressView().controlSize(.small) }
                }
            }
            .disabled(traktBusy)

            if !traktMessage.isEmpty {
                Text(traktMessage).font(TypeRole.rowDetail.font).foregroundStyle(Palette.mutedForeground)
            }
            ForEach(filteredCalendar) { row in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(row.source.uppercased())
                                .font(.system(size: 9, weight: .bold))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .background(sourceColor(row.source).opacity(0.22), in: Capsule())
                                .foregroundStyle(sourceColor(row.source))
                            Text(row.title).lineLimit(1)
                        }
                        if !row.subtitle.isEmpty {
                            Text(row.subtitle).font(TypeRole.rowDetail.font).foregroundStyle(Palette.mutedForeground)
                        }
                    }
                    Spacer()
                    Text(row.date).font(.caption.monospacedDigit()).foregroundStyle(Palette.mutedForeground)
                    if BunoMoonbase.shared.installed, let reminder = row.reminder {
                        let on = BunoMoonbaseExtras.shared.hasReminder(reminder)
                        Button {
                            Task {
                                let ok = await (on ? BunoMoonbaseExtras.shared.deleteReminder(id: reminder.id)
                                    : BunoMoonbaseExtras.shared.addReminder(reminder))
                                haptics.play(ok ? (on ? .toggleOff : .toggleOn) : .failure)
                                if ok, on, row.source == "Reminder" { traktItems.removeAll { $0.id == row.id } }
                            }
                        } label: {
                            Image(systemName: on ? "bell.fill" : "bell")
                                .font(.body)
                                .frame(width: 36, height: 36)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(on ? "Remove reminder" : "Remind me when it arrives")
                    }
                }
            }
        } header: {
            ListHeader("Unified Calendar")
        } footer: {
            if BunoMoonbase.shared.installed {
                ListFooter("Tap a bell and Moonbase notifies your account when that episode or movie lands in your library. Its notifications are listed under Moonbase.")
            }
        }
        .groupedRows()
    }

    private static func episodeReminder(title: String, subtitle: String, tvdb: Int?, season: Int, episode: Int) -> BunoMoonbaseExtras.Reminder? {
        let reminder = BunoMoonbaseExtras.Reminder(kind: "episode", title: title, subtitle: subtitle.isEmpty ? nil : subtitle,
                                                   tvdbID: tvdb, season: season, episode: episode)
        return reminder.isValid ? reminder : nil
    }

    private func sourceColor(_ source: String) -> Color {
        switch source {
        case "Trakt": .red
        case "Radarr": .orange
        case "Sonarr": .blue
        default: .purple
        }
    }

    private func loadTraktCalendar() async {
        traktBusy = true
        traktMessage = ""
        defer { traktBusy = false }
        var out: [CalendarRow] = []
        let start = Self.ymd(Date())
        let end = Self.ymd(Date().addingTimeInterval(14 * 86_400))

        // 1. Trakt
        if BunoConfig.shared.traktSignedIn {
            await BunoConfig.shared.traktEnsureFresh()
            if let url = URL(string: "https://api.trakt.tv/calendars/my/shows/\(start)/14"),
               let res = await BunoHTTP.send(BunoHTTP.request(url, headers: BunoConfig.shared.traktHeaders)),
               res.status == 200,
               let list = BunoJSON.array(res.data) {
                for case let entry as JSONObject in list {
                    let show = entry[obj: "show"]?.str("title") ?? "Show"
                    let ep = entry[obj: "episode"]
                    let s = ep?.int("season") ?? 0
                    let e = ep?.int("number") ?? 0
                    let epTitle = ep?.str("title") ?? ""
                    let date = String((entry.str("first_aired") ?? "").prefix(10))
                    out.append(CalendarRow(id: "trakt-\(show)-\(s)-\(e)-\(date)", source: "Trakt", title: show, subtitle: "S\(s)E\(e) · \(epTitle)", date: date, reminder: Self.episodeReminder(
                        title: show, subtitle: epTitle, tvdb: entry[obj: "show"]?[obj: "ids"]?.int("tvdb"), season: s, episode: e)))
                }
            }
        }

        // 2. Radarr & Sonarr
        let c = BunoConfig.shared
        for (label, candidates, key) in [
            ("Radarr", c.radarrCandidates, c.radarrKey.bunoTrim),
            ("Sonarr", c.sonarrCandidates, c.sonarrKey.bunoTrim),
        ] {
            guard !candidates.isEmpty, !key.isEmpty,
                  let base = await BunoNetwork.firstReachable(candidates, path: "/api/v3/system/status"),
                  let cURL = BunoHTTP.url(base, "/api/v3/calendar", ["start": start, "end": end, "includeSeries": "true"]),
                  let res = await BunoHTTP.send(BunoHTTP.request(cURL, headers: ["X-Api-Key": key, "Accept": "application/json"])),
                  res.status == 200,
                  let arr = BunoJSON.array(res.data) else { continue }
            for case let item as JSONObject in arr.prefix(25) {
                let season = item.int("seasonNumber")
                let episode = item.int("episodeNumber")
                let date = String((item.str("airDateUtc") ?? item.str("digitalRelease") ?? item.str("inCinemas") ?? "").prefix(10))
                let name = item.str("title") ?? "Untitled"
                if let season, let episode {
                    let series = item[obj: "series"]
                    let show = series?.str("title") ?? name
                    out.append(CalendarRow(id: "\(label)-\(item.int("id") ?? name.hashValue)", source: label, title: show,
                                           subtitle: "S\(season)E\(episode) · \(name)", date: date,
                                           reminder: Self.episodeReminder(title: show, subtitle: name, tvdb: series?.int("tvdbId"), season: season, episode: episode)))
                } else {
                    let reminder = BunoMoonbaseExtras.Reminder(kind: "movie", title: name, tmdbID: item.int("tmdbId"), imdbID: item.str("imdbId"))
                    out.append(CalendarRow(id: "\(label)-\(item.int("id") ?? name.hashValue)", source: label, title: name, subtitle: "", date: date,
                                           reminder: reminder.isValid ? reminder : nil))
                }
            }
        }

        // 3. Moonbase Reminders
        if BunoMoonbase.shared.installed {
            await BunoMoonbaseExtras.shared.refreshReminders()
            for r in BunoMoonbaseExtras.shared.reminders {
                out.append(CalendarRow(id: "rem-\(r.id)", source: "Reminder", title: r.title, subtitle: "\(r.detail) · when it arrives", date: "", reminder: r))
            }
        }

        traktItems = out.sorted { $0.date < $1.date }
        if out.isEmpty {
            traktMessage = "No upcoming releases or reminders in the next 14 days."
        }
    }

    // MARK: Moonbase

    @ViewBuilder
    private var moonbaseSection: some View {
        let moon = BunoMoonbase.shared
        let extras = BunoMoonbaseExtras.shared
        Section {
            LabeledContent("Status", value: moon.status)
            if !moon.version.isEmpty {
                LabeledContent("Version", value: moon.version)
            }
            if !extras.accessWindowSummary.isEmpty {
                LabeledContent("Access window", value: extras.accessWindowSummary)
            }
            Button {
                guard !moonbaseBusy else { return }
                moonbaseBusy = true
                haptics.play(.selection)
                Task {
                    await extras.refreshStatus()
                    moonbaseBusy = false
                }
            } label: {
                HStack {
                    Text("Refresh Moonbase status")
                    Spacer()
                    if moonbaseBusy { ProgressView().controlSize(.small) }
                }
            }
        } header: {
            ListHeader("Moonbase Plugin")
        }
        .groupedRows()

        if moon.installed {
            Section {
                if !extras.notificationsSummary.isEmpty {
                    Text(extras.notificationsSummary).font(TypeRole.rowDetail.font).foregroundStyle(Palette.mutedForeground)
                }
                Button("Send test notification") {
                    Task {
                        let sent = await extras.sendTestNotification()
                        notifyMessage = sent.message
                        haptics.play(sent.ok ? .impact : .failure)
                    }
                }
                if !notifyMessage.isEmpty {
                    Text(notifyMessage).font(TypeRole.rowDetail.font).foregroundStyle(Palette.mutedForeground)
                }
                HStack {
                    SecureField("Profile PIN", text: $pinInput)
                    Button("Verify") {
                        Task {
                            let checked = await extras.verifyPin(pinInput)
                            pinMessage = checked.message
                            haptics.play(checked.ok ? .impact : .failure)
                        }
                    }
                    .disabled(pinInput.isEmpty)
                }
                if !pinMessage.isEmpty {
                    Text(pinMessage).font(TypeRole.rowDetail.font).foregroundStyle(Palette.mutedForeground)
                }
            } header: {
                ListHeader("Notifications & PIN")
            }
            .groupedRows()

            messageList("Messages from the admin", extras.messages)
            messageList("Recent notifications", extras.history)
        }
    }

    @ViewBuilder
    private func messageList(_ title: String, _ items: [BunoMoonbaseExtras.Message]) -> some View {
        if !items.isEmpty {
            Section {
                ForEach(items) { msg in
                    HStack(alignment: .firstTextBaseline) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(msg.title)
                            if !msg.body.isEmpty {
                                Text(msg.body).font(TypeRole.rowDetail.font).foregroundStyle(Palette.mutedForeground)
                            }
                        }
                        Spacer()
                        Text(msg.createdAt).font(.caption.monospacedDigit()).foregroundStyle(Palette.mutedForeground)
                    }
                }
            } header: {
                ListHeader(title)
            }
            .groupedRows()
        }
    }

    // MARK: Watch Order

    private var watchOrderSection: some View {
        Section {
            HStack {
                TextField("Franchise, movie, or show…", text: $orderQuery)
                    .onSubmit { Task { await lookupWatchOrder() } }
                Button("Search") { Task { await lookupWatchOrder() } }
                    .disabled(orderBusy || orderQuery.bunoTrim.isEmpty)
            }
            if orderBusy { ProgressView() }
            if !orderMessage.isEmpty {
                Text(orderMessage).font(TypeRole.rowDetail.font).foregroundStyle(Palette.mutedForeground)
            }
            ForEach(orderItems) { row in
                HStack(spacing: 10) {
                    Text("\(row.index)")
                        .font(.caption.monospacedDigit().weight(.bold))
                        .foregroundStyle(Palette.mutedForeground)
                        .frame(width: 22)
                    Text(row.title)
                    Spacer()
                    Text(row.date).font(.caption.monospacedDigit()).foregroundStyle(Palette.mutedForeground)
                }
            }
        } header: {
            ListHeader("Watch Order")
        }
        .groupedRows()
    }

    private func lookupWatchOrder() async {
        let q = orderQuery.bunoTrim
        guard !q.isEmpty else { return }
        guard BunoConfig.shared.hasTmdb else {
            orderMessage = "Add a TMDB key in Settings › BunoFlix first."
            return
        }
        orderBusy = true
        orderMessage = ""
        orderItems = []
        defer { orderBusy = false }

        guard let search = await BunoRanker.shared.tmdb("/search/multi", ["query": q, "include_adult": "false"]),
              let first = (search[arr: "results"].compactMap { $0 as? JSONObject }.first { ["movie", "tv"].contains($0.str("media_type") ?? "") }),
              let type = first.str("media_type"),
              let id = first.str("id") else {
            orderMessage = "No matching franchise or show found."
            return
        }

        guard let detail = await BunoRanker.shared.tmdb("/\(type)/\(id)") else {
            orderMessage = "Could not load TMDB details."
            return
        }

        if type == "movie", let colID = detail[obj: "belongs_to_collection"]?.str("id"),
           let col = await BunoRanker.shared.tmdb("/collection/\(colID)") {
            let parts = col[arr: "parts"].compactMap { $0 as? JSONObject }
                .sorted { ($0.str("release_date") ?? "9999") < ($1.str("release_date") ?? "9999") }
            orderItems = parts.enumerated().map { idx, p in
                OrderRow(id: p.str("id") ?? "\(idx)", index: idx + 1, title: p.str("title") ?? "Untitled",
                         date: String((p.str("release_date") ?? "").prefix(4)))
            }
            orderMessage = col.str("name") ?? ""
        } else if type == "tv" {
            let seasons = detail[arr: "seasons"].compactMap { $0 as? JSONObject }
                .filter { ($0.int("season_number") ?? 0) > 0 }
            orderItems = seasons.enumerated().map { idx, s in
                OrderRow(id: s.str("id") ?? "\(idx)", index: s.int("season_number") ?? (idx + 1),
                         title: "\(s.str("name") ?? "Season \(idx + 1)") (\(s.int("episode_count") ?? 0) eps)",
                         date: String((s.str("air_date") ?? "").prefix(4)))
            }
            orderMessage = detail.str("name") ?? ""
        } else {
            orderMessage = "No collection found for \(detail.str("title") ?? q)."
        }
    }

    private static func ymd(_ d: Date) -> String {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: d)
    }
}
