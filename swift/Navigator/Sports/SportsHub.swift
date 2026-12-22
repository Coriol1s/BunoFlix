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
    private(set) var loaded = false
    private(set) var problem: String?
    private(set) var guide: LiveGuideState?
    private(set) var refreshingGuide = false
    /// Programs with a reminder set.
    private(set) var reminders: Set<String> = []

    @ObservationIgnored private var server: String?
    @ObservationIgnored private var loading = false

    private init() {}

    func load(_ service: JellyfinService?) async {
        guard let service, !loading else { return }
        loading = true
        defer { loading = false }
        let account = service.session.server.absoluteString + service.session.userID
        if server != account {
            server = account
            board = LiveSportsBoard()
            loaded = false
            guide = nil
        }
        do {
            let next = try await service.liveSports(everyChannel: UserDefaults.standard.bool(forKey: Self.everyChannelKey))
            if next != board { board = next }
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
