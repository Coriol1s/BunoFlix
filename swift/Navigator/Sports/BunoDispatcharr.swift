#if os(iOS)
import Foundation
import NavigatorKit

/// Reads the channel groups from Dispatcharr, with the names and the order
/// they have there.
@MainActor
final class BunoDispatcharr {
    static let shared = BunoDispatcharr()

    private(set) var problem: String?
    private var base: String?
    private var usedSettings = ""
    /// Dispatcharr locks an address out after some wrong keys, so one refusal
    /// stops the tries until the settings change.
    private var refused = false
    private var retryAfter = Date.distantPast
    private var last: (groups: [LiveGroupSource], at: Date)?

    private init() {}

    var configured: Bool {
        let config = BunoConfig.shared
        return !config.dispatcharrUrl.bunoTrim.isEmpty && !config.dispatcharrKey.bunoTrim.isEmpty
    }

    /// The groups, or nil when Dispatcharr isn't set up or can't be reached.
    func groups() async -> [LiveGroupSource]? {
        let config = BunoConfig.shared
        let settings = config.dispatcharrUrl + "|" + config.dispatcharrKey
        if usedSettings != settings {
            usedSettings = settings
            base = nil
            refused = false
            retryAfter = .distantPast
            problem = nil
            last = nil
        }
        guard configured, !refused else { return nil }
        guard Date() >= retryAfter else { return recent }
        let read = await read()
        guard usedSettings == settings else { return nil }
        guard let read else {
            base = nil
            retryAfter = Date().addingTimeInterval(45)
            return refused ? nil : recent
        }
        problem = nil
        last = (read, Date())
        return read
    }

    /// One missed answer must not change the page.
    private var recent: [LiveGroupSource]? {
        last.flatMap { Date().timeIntervalSince($0.at) < 900 ? $0.groups : nil }
    }

    /// For the Test button. Tries again even after a refusal.
    func test() async -> String {
        guard configured else { return "Enter Dispatcharr's address and an API key first." }
        usedSettings = ""
        guard let groups = await groups() else { return problem ?? "Couldn't reach Dispatcharr." }
        let channels = groups.reduce(0) { $0 + $1.channels.count }
        return "Working. \(groups.count) group\(groups.count == 1 ? "" : "s") with \(channels) channel\(channels == 1 ? "" : "s")."
    }

    private func read() async -> [LiveGroupSource]? {
        if base == nil {
            base = await BunoNetwork.firstReachable([BunoConfig.shared.dispatcharrUrl], path: "/api/channels/groups/", timeout: 4)
        }
        guard let base else {
            problem = "Couldn't reach Dispatcharr. Is Tailscale on?"
            return nil
        }
        guard let groupData = await get(base, "/api/channels/groups/"), let channelData = await get(base, "/api/channels/channels/") else { return nil }
        guard let groups = await Self.parse(groups: groupData, channels: channelData) else {
            problem = "Dispatcharr's answer couldn't be read."
            return nil
        }
        return groups
    }

    private func get(_ base: String, _ path: String) async -> Data? {
        guard let url = BunoHTTP.url(base, path) else { return nil }
        let headers = ["X-API-Key": BunoConfig.shared.dispatcharrKey.bunoTrim, "Accept": "application/json"]
        guard let answer = await BunoHTTP.send(BunoHTTP.request(url, headers: headers, timeout: 12)) else {
            problem = "Couldn't reach Dispatcharr."
            return nil
        }
        switch answer.status {
        case 200: return answer.data
        case 401, 403:
            refused = true
            problem = "Dispatcharr refused the API key."
        case 429:
            refused = true
            problem = "Dispatcharr is refusing this device for now after too many wrong keys. Wait a while, then test again."
        default: problem = "Dispatcharr answered with an error (\(answer.status))."
        }
        return nil
    }

    @concurrent
    nonisolated static func parse(groups groupData: Data, channels channelData: Data) async -> [LiveGroupSource]? {
        guard let groups = list(groupData), let channels = list(channelData) else { return nil }
        var members: [Int: [LiveGroupSource.Channel]] = [:]
        for row in channels {
            // "effective" values carry the person's own changes to an automatic channel.
            guard let group = row.int("effective_channel_group_id") ?? row.int("channel_group_id") else { continue }
            let name = row.str("effective_name") ?? row.str("name") ?? ""
            let number = row.str("effective_channel_number") ?? row.str("channel_number")
            members[group, default: []].append(LiveGroupSource.Channel(number: number, name: name))
        }
        return groups
            .compactMap { row -> (order: Int, source: LiveGroupSource)? in
                guard let id = row.int("id"), let name = row.str("name"), let channels = members[id] else { return nil }
                return (row.int("sort_order") ?? .max, LiveGroupSource(name: name, channels: channels))
            }
            .sorted { ($0.order, $0.source.name.lowercased()) < ($1.order, $1.source.name.lowercased()) }
            .map(\.source)
    }

    /// A plain list, or one page of a paged one.
    private nonisolated static func list(_ data: Data) -> [JSONObject]? {
        if let rows = BunoJSON.array(data) { return rows.compactMap { $0 as? JSONObject } }
        return (BunoJSON.object(data)?["results"] as? [Any])?.compactMap { $0 as? JSONObject }
    }
}
#endif
