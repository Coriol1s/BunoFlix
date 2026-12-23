#if os(iOS)
import Foundation
import NavigatorKit
import Observation
import UserNotifications

/// What the Sports tab and the player's channel list show.
@MainActor
@Observable
final class SportsHub {
    static let shared = SportsHub()
    static let everyChannelKey = "bunoflix.sports.everyChannel"

    private(set) var board = LiveSportsBoard()
    /// Channel groups, from Dispatcharr or the category plugin.
    private(set) var groups: [LiveGroup] = []
    private(set) var every: [LiveMatch] = []
    /// Why the groups are not Dispatcharr's, when they should be.
    private(set) var groupProblem: String?
    private(set) var loaded = false
    private(set) var problem: String?
    private(set) var guide: LiveGuideState?
    private(set) var refreshingGuide = false
    /// Programs with a reminder set.
    private(set) var reminders: Set<String> = []

    @ObservationIgnored private var server: String?
    @ObservationIgnored private var loading = false
    @ObservationIgnored private var pluginGroups: (groups: [LiveGroupSource]?, at: Date)?

    private init() {}

    func load(_ service: JellyfinService?) async {
        guard let service, !loading else { return }
        loading = true
        defer { loading = false }
        let account = service.session.server.absoluteString + service.session.userID
        if server != account {
            server = account
            board = LiveSportsBoard()
            groups = []
            every = []
            pluginGroups = nil
            loaded = false
            guide = nil
        }
        do {
            let sources = await groupSources(service)
            let next = try await service.livePage(groups: sources, everyChannel: UserDefaults.standard.bool(forKey: Self.everyChannelKey))
            if next.board != board { board = next.board }
            if next.groups != groups { groups = next.groups }
            if next.every != every { every = next.every }
            let dispatcharr = BunoDispatcharr.shared
            let trouble = dispatcharr.configured ? dispatcharr.problem : nil
            if groupProblem != trouble { groupProblem = trouble }
            problem = nil
            loaded = true
        } catch is CancellationError {
            return
        } catch {
            // keep the last list on one missed answer.
            if !Task.isCancelled { problem = "Couldn't load your channels from Jellyfin." }
        }
        await readReminders()
    }

    /// Dispatcharr's groups, or the plugin's when it can't be reached.
    private func groupSources(_ service: JellyfinService) async -> [LiveGroupSource] {
        if let groups = await BunoDispatcharr.shared.groups() { return groups }
        // the plugin itself only looks every five minutes.
        if let pluginGroups, Date().timeIntervalSince(pluginGroups.at) < 300 { return pluginGroups.groups ?? [] }
        let found = await service.pluginLiveGroups()
        pluginGroups = (found, Date())
        return found ?? []
    }

    func readGuideState(_ service: JellyfinService?) async {
        guard let service else { return }
        guide = await service.liveGuideState()
    }

    /// Has Jellyfin read its sources again, then shows the new list.
    func refreshGuide(_ service: JellyfinService?) async {
        guard let service, !refreshingGuide else { return }
        refreshingGuide = true
        defer { refreshingGuide = false }
        if let state = await service.liveGuideState() {
            guide = state
            if !state.isRunning { try? await service.refreshLiveGuide(state) }
            for _ in 0..<40 {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled, let now = await service.liveGuideState() else { break }
                guide = now
                if !now.isRunning { break }
            }
        }
        await load(service)
    }

    // MARK: Reminders

    private static let prefix = "bunoflix.sport."

    private func readReminders() async {
        let pending: [String] = await withCheckedContinuation { continuation in
            UNUserNotificationCenter.current().getPendingNotificationRequests { continuation.resume(returning: $0.map(\.identifier)) }
        }
        let next = Set(pending.filter { $0.hasPrefix(Self.prefix) }.map { String($0.dropFirst(Self.prefix.count)) })
        if next != reminders { reminders = next }
    }

    /// Sets or removes a reminder for when a match starts. False when
    /// notifications are turned off for the app.
    func toggleReminder(_ match: LiveMatch) async -> Bool {
        let center = UNUserNotificationCenter.current()
        let id = Self.prefix + match.id
        if reminders.contains(match.id) {
            center.removePendingNotificationRequests(withIdentifiers: [id])
            reminders.remove(match.id)
            return true
        }
        guard let start = match.start, start > Date(),
              (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return false }
        let content = UNMutableNotificationContent()
        content.title = match.title
        content.body = [match.detail, "Starting now on \(match.channel)"].compactMap { $0 }.joined(separator: " · ")
        content.sound = .default
        let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: start)
        let request = UNNotificationRequest(identifier: id, content: content,
                                            trigger: UNCalendarNotificationTrigger(dateMatching: parts, repeats: false))
        guard (try? await center.add(request)) != nil else { return false }
        reminders.insert(match.id)
        return true
    }
}
#endif
