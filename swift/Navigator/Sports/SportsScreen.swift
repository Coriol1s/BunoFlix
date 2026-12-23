#if os(iOS)
import NavigatorKit
import SwiftUI

/// The Sports tab: matches on now, later ones from the guide, and the sports
/// channels of the server's Live TV.
struct SportsScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(PlaybackController.self) private var playback
    @Environment(AppRouter.self) private var router
    @Environment(HapticsService.self) private var haptics
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(SportsHub.everyChannelKey) private var everyChannel = false

    @State private var hub = SportsHub.shared
    @State private var sport: String?
    @State private var notificationsOff = false

    var body: some View {
        GeometryReader { proxy in
            let metrics = LayoutMetrics(size: proxy.size)
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    TabRootLargeTitle(gutter: metrics.gutter)
                    if hub.loaded { options(gutter: metrics.gutter) }
                    if hub.board.isEmpty, hub.groups.isEmpty {
                        empty.padding(.horizontal, metrics.gutter)
                    } else {
                        lists(width: proxy.size.width - metrics.gutter * 2, gutter: metrics.gutter)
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
        .tabRootTitle("Sports")
        .task(id: "\(app.service?.session.server.absoluteString ?? "")|\(everyChannel)|\(scenePhase == .active)") {
            guard scenePhase == .active else { return }
            await hub.load(app.service)
            await hub.readGuideState(app.service)
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                guard !Task.isCancelled else { return }
                await hub.load(app.service)
            }
        }
        .refreshable { await hub.load(app.service) }
        .alert("Notifications are off", isPresented: $notificationsOff) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Turn on notifications for BunoFlix in the Settings app to get match reminders.")
        }
        .accessibilityIdentifier("sports-screen")
    }

    // MARK: Menu

    private var menu: some View {
        Menu {
            if hub.groups.isEmpty { Toggle("Show every channel", isOn: $everyChannel) }
            if let guide = hub.guide {
                Section {
                    Button {
                        haptics.play(.selection)
                        Task { await hub.refreshGuide(app.service) }
                    } label: {
                        Label(hub.refreshingGuide ? "Updating matches…" : "Update matches on server", systemImage: "arrow.clockwise")
                    }
                    .disabled(hub.refreshingGuide)
                } header: {
                    if let date = guide.updatedAt { Text("Jellyfin last updated \(date.formatted(.relative(presentation: .named)))") }
                }
            }
        } label: {
            if hub.refreshingGuide {
                ProgressView().controlSize(.small)
            } else {
                Image(systemName: "line.3.horizontal.decrease")
            }
        }
        .accessibilityLabel("Sports options")
    }

    // MARK: Lists

    private func shown(_ matches: [LiveMatch]) -> [LiveMatch] {
        guard hub.groups.isEmpty, let sport, hub.board.sports.contains(sport) else { return matches }
        return matches.filter { $0.sport == sport }
    }

    @ViewBuilder private func lists(width: CGFloat, gutter: CGFloat) -> some View {
        let live = shown(hub.board.live)
        let upcoming = shown(hub.board.upcoming)
        let channels = shown(hub.board.channels)
        let wide = sizeClass == .regular
        let grid = [GridItem(.adaptive(minimum: wide ? 230 : 150), spacing: 14, alignment: .top)]

        if let problem = hub.problem {
            Text(problem).font(.footnote).foregroundStyle(.orange).padding(.horizontal, gutter)
        }

        if !hub.groups.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                heading("Browse")
                LazyVGrid(columns: [GridItem(.adaptive(minimum: wide ? 210 : 150), spacing: 12)], spacing: 12) {
                    ForEach(hub.groups) { group in
                        LiveGroupTile(name: group.name, count: group.channels.count) { open(group.id, group.name) }
                    }
                    LiveGroupTile(name: "All channels", count: hub.every.count, every: true) { open(LiveGroup.everyID, "All channels") }
                }
                if let problem = hub.groupProblem {
                    Text(problem).font(.footnote).foregroundStyle(Palette.mutedForeground)
                }
            }
            .padding(.horizontal, gutter)
        }

        if !live.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                heading("Live now")
                // a phone leads with one large match; an iPad has room for all.
                if !wide, let first = live.first {
                    MatchCard(match: first, large: true) { play(first) }
                }
                LazyVGrid(columns: grid, alignment: .leading, spacing: 18) {
                    ForEach(wide ? live : Array(live.dropFirst())) { match in
                        MatchCard(match: match) { play(match) }
                    }
                }
            }
            .padding(.horizontal, gutter)
        }

        if !upcoming.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                heading("Coming up").padding(.bottom, 6)
                ForEach(upcoming.prefix(40)) { match in
                    UpcomingRow(match: match, reminded: hub.reminders.contains(match.id)) {
                        haptics.play(.selection)
                        Task { if await !hub.toggleReminder(match) { notificationsOff = true } }
                    }
                }
            }
            .padding(.horizontal, gutter)
        }

        // with groups, these are on the groups' pages.
        if !channels.isEmpty, hub.groups.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                heading(live.isEmpty ? "Channels" : "Not live yet and other channels")
                LazyVGrid(columns: grid, alignment: .leading, spacing: 18) {
                    ForEach(channels) { match in
                        MatchCard(match: match) { play(match) }
                    }
                }
            }
            .padding(.horizontal, gutter)
        }

        if live.isEmpty, upcoming.isEmpty, channels.isEmpty, hub.groups.isEmpty {
            Text("Nothing for this sport right now.")
                .foregroundStyle(Palette.mutedForeground)
                .padding(.horizontal, gutter)
        }
    }

    private func heading(_ text: String) -> some View {
        Text(text).navigatorFont(.sectionTitle).accessibilityAddTraits(.isHeader)
    }

    private func options(gutter: CGFloat) -> some View {
        HStack(spacing: 4) {
            if hub.groups.isEmpty, hub.board.sports.count > 1 {
                filters(gutter: gutter)
            } else if let updated = hub.guide?.updatedAt {
                Text("Updated \(updated.formatted(.relative(presentation: .named)))")
                    .font(.footnote)
                    .foregroundStyle(Palette.mutedForeground)
                    .padding(.leading, gutter)
            }
            Spacer(minLength: 0)
            menu.frame(width: 44, height: 44).padding(.trailing, max(0, gutter - 10))
        }
    }

    private func filters(gutter: CGFloat) -> some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                chip("All", value: nil)
                ForEach(hub.board.sports, id: \.self) { chip($0, value: $0) }
            }
            .padding(.horizontal, gutter)
        }
        .scrollIndicators(.hidden)
    }

    private func chip(_ title: String, value: String?) -> some View {
        let on = sport == value
        return Button {
            haptics.play(.selection)
            sport = value
        } label: {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(on ? Palette.primaryForeground : Palette.foreground)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(on ? Palette.primary : Palette.muted, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    @ViewBuilder private var empty: some View {
        if !hub.loaded, hub.problem == nil {
            ProgressView().frame(maxWidth: .infinity, minHeight: 300)
        } else {
            ContentUnavailableView {
                Label(hub.problem == nil ? "No sports right now" : "Couldn't load sports", systemImage: "sportscourt")
            } description: {
                Text(hub.problem ?? "Matches and sports channels from Live TV in Jellyfin show up here.")
            } actions: {
                Button("Try again") { Task { await hub.load(app.service) } }
                    .pillButton(.secondary)
            }
            .frame(maxWidth: .infinity, minHeight: 360)
        }
    }

    private func open(_ id: String, _ name: String) {
        haptics.play(.selection)
        router.open(.liveGroup(id: id, name: name))
    }

    private func play(_ match: LiveMatch) {
        haptics.play(.impact)
        playback.playLive(match, artwork: match.image.flatMap { app.service?.imageURL($0, maxWidth: 1280) })
    }
}

// MARK: Cards

struct LiveTag: View {
    var body: some View {
        Text("LIVE")
            .font(.caption2.weight(.heavy))
            .foregroundStyle(.white)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(Color(red: 0.82, green: 0.18, blue: 0.18), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .accessibilityLabel("Live")
    }
}

struct MatchCard: View {
    let match: LiveMatch
    var large = false
    let action: () -> Void
    @Environment(AppModel.self) private var app

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 8) {
                art
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        if match.isLive { LiveTag() }
                        Text(match.title)
                            .font(large ? .title3.weight(.bold) : .footnote.weight(.semibold))
                            .foregroundStyle(Palette.foreground)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                    if !line.isEmpty {
                        Text(line).font(large ? .subheadline : .caption).foregroundStyle(Palette.mutedForeground).lineLimit(1)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("Plays the stream")
    }

    private var line: String {
        let until = match.isLive ? match.end.map { "until \($0.formatted(date: .omitted, time: .shortened))" } : nil
        return [match.detail, large ? match.sport : nil, until].compactMap { $0 }.joined(separator: " · ")
    }

    private var art: some View {
        // the source draws these at about 4:3.
        Color.clear
            .aspectRatio(large ? 1.5 : 1.36, contentMode: .fit)
            .overlay {
                if let image = match.image, let url = app.service?.imageURL(image, maxWidth: large ? 1000 : 600) {
                    ArtworkImage(url: url, identity: "sport-\(match.id)", symbol: false)
                } else {
                    ZStack {
                        Palette.muted
                        Image(systemName: "sportscourt").font(.system(size: large ? 44 : 28)).foregroundStyle(Palette.mutedForeground)
                    }
                }
            }
            .overlay(alignment: .bottomTrailing) {
                Image(systemName: "play.fill")
                    .font(.system(size: large ? 18 : 12, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: large ? 46 : 32, height: large ? 46 : 32)
                    .background(.black.opacity(0.55), in: Circle())
                    .padding(large ? 12 : 8)
            }
            .overlay(alignment: .bottom) {
                if match.isLive, let progress = match.progress(at: Date()) {
                    GeometryReader { proxy in
                        Rectangle().fill(Palette.primary).frame(width: proxy.size.width * progress)
                    }
                    .frame(height: 3)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: large ? 22 : 16, style: .continuous))
    }
}

private struct UpcomingRow: View {
    let match: LiveMatch
    let reminded: Bool
    let remind: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                if let start = match.start {
                    Text(start.formatted(date: .omitted, time: .shortened)).font(.subheadline.weight(.semibold))
                    Text(day(start)).font(.caption).foregroundStyle(Palette.mutedForeground)
                }
            }
            .frame(width: 78, alignment: .leading)
            VStack(alignment: .leading, spacing: 1) {
                Text(match.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                Text([match.detail, match.sport, match.channel == match.title ? nil : match.channel].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(Palette.mutedForeground).lineLimit(1)
            }
            Spacer(minLength: 8)
            Button(action: remind) {
                Image(systemName: reminded ? "bell.fill" : "bell")
                    .foregroundStyle(reminded ? Palette.primary : Palette.foreground)
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(reminded ? "Remove reminder for \(match.title)" : "Remind me when \(match.title) starts")
        }
        .foregroundStyle(Palette.foreground)
        .padding(.vertical, 4)
    }

    private func day(_ date: Date) -> String {
        if Calendar.current.isDateInToday(date) { return "Today" }
        if Calendar.current.isDateInTomorrow(date) { return "Tomorrow" }
        return date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))
    }
}
#endif
