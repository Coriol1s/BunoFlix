import Foundation
import NavigatorKit
import NavigatorPlayer
import Observation

/// What the watch party needs from the open player.
@MainActor
protocol BunoSyncPlayer: AnyObject {
    var syncItemID: String { get }
    var syncPosition: Double { get }
    var syncIsPlaying: Bool { get }
    /// Has a picture and is not buffering.
    var syncIsReady: Bool { get }
    func syncPlay()
    func syncPause()
    func syncSeek(_ seconds: Double)
    func syncRate(_ rate: Double)
    /// Switch to another title in place, as Up Next does.
    func syncOpen(_ item: MediaItem, at seconds: Double)
}

/// Watch parties on Jellyfin's own SyncPlay, as the Flutter app did: start
/// one with what's playing, join one that's open on the server, and everyone
/// plays, pauses and seeks together, in BunoFlix or any Jellyfin app with
/// SyncPlay. Commands arrive over the server's WebSocket, timed against the
/// server clock, and drift is corrected by nudging speed or skipping.
@MainActor
@Observable
final class BunoSyncPlay {
    static let shared = BunoSyncPlay()

    struct Group: Identifiable, Equatable {
        let id: String
        var name: String
        var participants: [String]
        var state: String
    }

    private(set) var groups: [Group] = []
    private(set) var group: Group?
    /// The group's playback state: Idle, Waiting, Paused or Playing.
    private(set) var groupState = "Idle"
    private(set) var notices: [String] = []
    private(set) var busy = false
    private(set) var connected = false
    private(set) var correcting = false
    var lastError: String?

    var inGroup: Bool { group != nil }

    var statusText: String {
        guard group != nil else { return "" }
        if !connected { return "Reconnecting…" }
        switch groupState {
        case "Waiting": return "Waiting for everyone to be ready"
        case "Playing": return correcting ? "Catching up" : "Playing together"
        case "Paused": return "Paused for everyone"
        default: return "Nothing playing yet"
        }
    }

    @ObservationIgnored weak var player: BunoSyncPlayer?
    @ObservationIgnored weak var playback: PlaybackController?
    @ObservationIgnored private var service: JellyfinService?
    @ObservationIgnored private var socket: URLSessionWebSocketTask?
    @ObservationIgnored private var receiveTask: Task<Void, Never>?
    @ObservationIgnored private var keepAliveTask: Task<Void, Never>?
    @ObservationIgnored private var commandTask: Task<Void, Never>?
    @ObservationIgnored private var rateResetTask: Task<Void, Never>?
    /// Server clock minus local clock, in seconds.
    @ObservationIgnored private var offset: Double = 0
    @ObservationIgnored private var rtt: Double = 0.1
    @ObservationIgnored private var playlistItemID: String?
    @ObservationIgnored private var queueItemID: String?
    /// The last Unpause: where the group was at a moment, to measure drift against.
    @ObservationIgnored private var anchor: (position: Double, at: Date)?
    @ObservationIgnored private var readySentFor: String?
    @ObservationIgnored private var wasBuffering = false
    @ObservationIgnored private var lastCorrection = Date.distantPast
    @ObservationIgnored private var lastPing = Date.distantPast
    /// Set when this device starts a party from the player: its item becomes the queue.
    @ObservationIgnored private var pendingQueue: (itemID: String, position: Double)?
    /// A title this device is opening because the party moved to it.
    @ObservationIgnored private var openingItemID: String?
    @ObservationIgnored private var pendingStart: Double?
    @ObservationIgnored private var advanceTask: Task<Void, Never>?

    private init() {}

    func configure(service: JellyfinService?, playback: PlaybackController?) {
        if self.service?.session != service?.session {
            disconnect()
            group = nil
        }
        self.service = service
        if let playback { self.playback = playback }
    }

    // MARK: HTTP

    private func send(_ path: String, method: String = "POST", body: [String: Any]? = nil, timeout: TimeInterval = 10) async -> (Int, Data)? {
        await send(path, method: method, json: body.flatMap { try? JSONSerialization.data(withJSONObject: $0) }, timeout: timeout)
    }

    private func send(_ path: String, method: String = "POST", json: Data?, timeout: TimeInterval = 10) async -> (Int, Data)? {
        guard let service, let url = URL(string: service.session.server.absoluteString
            .replacingOccurrences(of: #"/+$"#, with: "", options: .regularExpression) + path) else { return nil }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = method
        request.setValue(service.authorizationHeader, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let json {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = json
        }
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse else { return nil }
        return (http.statusCode, data)
    }

    private func post(_ path: String, _ body: [String: Any] = [:]) {
        let json = try? JSONSerialization.data(withJSONObject: body)
        Task { _ = await send(path, json: json) }
    }

    // MARK: Groups

    func refreshGroups() async {
        await connect()
        guard let (status, data) = await send("/SyncPlay/List", method: "GET"), (200..<300).contains(status),
              let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return }
        groups = list.compactMap(Self.parseGroup)
    }

    /// Starts a party with what's playing now.
    func startParty(itemID: String?, position: Double) async {
        busy = true
        lastError = nil
        defer { busy = false }
        await connect()
        guard connected else { lastError = "Could not connect to your Jellyfin server."; return }
        if let itemID { pendingQueue = (itemID, position) }
        let name = "\(service?.session.userName ?? "BunoFlix")'s party"
        guard let (status, data) = await send("/SyncPlay/New", body: ["GroupName": name]) else {
            lastError = "Could not reach your Jellyfin server."
            return
        }
        if !(200..<300).contains(status) {
            pendingQueue = nil
            lastError = status == 403
                ? "Your Jellyfin account isn't allowed to use SyncPlay. An admin can turn it on under the user's permissions."
                : Self.serverMessage(data) ?? "Could not start the party (\(status))."
        }
    }

    func join(_ groupID: String) async {
        busy = true
        lastError = nil
        defer { busy = false }
        await connect()
        guard connected else { lastError = "Could not connect to your Jellyfin server."; return }
        guard let (status, data) = await send("/SyncPlay/Join", body: ["GroupId": groupID]) else {
            lastError = "Could not reach your Jellyfin server."
            return
        }
        if !(200..<300).contains(status) {
            lastError = status == 403
                ? "Your Jellyfin account isn't allowed to join SyncPlay groups."
                : Self.serverMessage(data) ?? "Could not join (\(status))."
        }
    }

    func leave() async {
        _ = await send("/SyncPlay/Leave")
        clearGroup()
    }

    private func clearGroup() {
        group = nil
        groupState = "Idle"
        anchor = nil
        playlistItemID = nil
        queueItemID = nil
        readySentFor = nil
        pendingQueue = nil
        commandTask?.cancel()
        resetRate()
    }

    // MARK: Requests from the player

    func requestPlay() { post("/SyncPlay/Unpause") }
    func requestPause() { post("/SyncPlay/Pause") }
    func requestSeek(_ seconds: Double) { post("/SyncPlay/Seek", ["PositionTicks": Self.ticks(seconds)]) }

    private func report(_ endpoint: String, player: BunoSyncPlayer) {
        guard let playlistItemID else { return }
        post("/SyncPlay/\(endpoint)", [
            "When": Self.iso(serverNow),
            "PositionTicks": Self.ticks(player.syncPosition),
            "IsPlaying": player.syncIsPlaying || groupState == "Playing",
            "PlaylistItemId": playlistItemID,
        ])
    }

    /// A player opened. If it's a new title this device moved to on its own
    /// (Up Next, a next-episode tap), the party follows it.
    func attach(_ player: BunoSyncPlayer) {
        self.player = player
        guard inGroup else { return }
        let itemID = player.syncItemID
        if openingItemID == itemID {
            openingItemID = nil
            return
        }
        guard let queueItemID, queueItemID != itemID else { return }
        advanceTask?.cancel()
        // a moment's grace: when everyone's Up Next fires together, the first
        // queue change wins and the others see the party already moved.
        advanceTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1500))
            guard let self, !Task.isCancelled, self.inGroup, self.queueItemID != itemID,
                  self.player?.syncItemID == itemID else { return }
            self.post("/SyncPlay/SetNewQueue", [
                "PlayingQueue": [itemID],
                "PlayingItemPosition": 0,
                "StartPositionTicks": 0,
            ])
        }
    }

    /// Called by the player about once a second.
    func tick(_ player: BunoSyncPlayer) {
        self.player = player
        guard inGroup else { return }
        guard let playlistItemID, queueItemID == player.syncItemID else { return }
        if player.syncIsReady, let start = pendingStart {
            pendingStart = nil
            if abs(player.syncPosition - start) > 1 { player.syncSeek(start) }
        }
        if player.syncIsReady {
            if readySentFor != playlistItemID || wasBuffering {
                readySentFor = playlistItemID
                wasBuffering = false
                report("Ready", player: player)
            }
            correctDrift(player)
        } else if readySentFor == playlistItemID, !wasBuffering {
            wasBuffering = true
            report("Buffering", player: player)
        }
        if Date().timeIntervalSince(lastPing) > 30 {
            lastPing = Date()
            post("/SyncPlay/Ping", ["Ping": Int(rtt * 1000)])
        }
    }

    /// The player closed: leave, so the others aren't left waiting. Moving
    /// to the next episode isn't leaving.
    func playerClosed(_ player: BunoSyncPlayer, advancing: Bool = false) {
        guard self.player === player else { return }
        self.player = nil
        if advancing { return }
        if inGroup {
            notices.append("You left the watch party.")
            Task { await leave() }
        }
    }

    private func correctDrift(_ player: BunoSyncPlayer) {
        guard BunoPlayerPrefs.syncCorrection, groupState == "Playing", let anchor, player.syncIsPlaying,
              Date().timeIntervalSince(lastCorrection) > 3 else { return }
        let expected = anchor.position + Date().timeIntervalSince(anchor.at)
        let drift = expected - player.syncPosition
        if abs(drift) > 2, BunoPlayerPrefs.skipToSync {
            lastCorrection = Date()
            resetRate()
            player.syncSeek(expected + 0.3)
        } else if abs(drift) > 0.2, BunoPlayerPrefs.speedToSync, rateResetTask == nil {
            lastCorrection = Date()
            let rate = drift > 0 ? 1.1 : 0.9
            correcting = true
            player.syncRate(rate)
            let duration = min(abs(drift) / 0.1, 15)
            rateResetTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(duration))
                self?.resetRate()
            }
        }
    }

    private func resetRate() {
        rateResetTask?.cancel()
        rateResetTask = nil
        if correcting { player?.syncRate(1) }
        correcting = false
    }

    // MARK: WebSocket

    func connect() async {
        guard socket == nil, let service else { return }
        await syncClock()
        var base = service.session.server.absoluteString.replacingOccurrences(of: #"/+$"#, with: "", options: .regularExpression)
        if base.hasPrefix("https://") { base = "wss://" + base.dropFirst(8) } else if base.hasPrefix("http://") { base = "ws://" + base.dropFirst(7) }
        var components = URLComponents(string: base + "/socket")
        components?.queryItems = [
            URLQueryItem(name: "api_key", value: service.session.accessToken),
            URLQueryItem(name: "deviceId", value: service.session.deviceID),
        ]
        guard let url = components?.url else { return }
        var request = URLRequest(url: url)
        request.setValue(service.authorizationHeader, forHTTPHeaderField: "Authorization")
        let task = URLSession.shared.webSocketTask(with: request)
        socket = task
        task.resume()
        connected = true
        receiveTask = Task { [weak self] in await self?.receiveLoop(task) }
        // the server needs a beat to register the socket before SyncPlay calls.
        try? await Task.sleep(for: .milliseconds(400))
    }

    private func disconnect() {
        receiveTask?.cancel()
        keepAliveTask?.cancel()
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
        connected = false
    }

    private func receiveLoop(_ task: URLSessionWebSocketTask) async {
        while !Task.isCancelled {
            guard let message = try? await task.receive() else { break }
            let data: Data? = switch message {
            case .string(let text): Data(text.utf8)
            case .data(let data): data
            @unknown default: nil
            }
            guard let data, let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            handle(object)
        }
        guard socket === task else { return }
        socket = nil
        connected = false
        keepAliveTask?.cancel()
        // reconnect while in a party.
        if inGroup, !Task.isCancelled {
            try? await Task.sleep(for: .seconds(2))
            await connect()
        }
    }

    private func sendSocket(_ object: [String: Any]) {
        guard let socket, let data = try? JSONSerialization.data(withJSONObject: object),
              let text = String(data: data, encoding: .utf8) else { return }
        socket.send(.string(text)) { _ in }
    }

    private func handle(_ message: [String: Any]) {
        let type = message["MessageType"] as? String ?? ""
        switch type {
        case "ForceKeepAlive":
            let interval = max(10, (message["Data"] as? Double) ?? 60)
            keepAliveTask?.cancel()
            sendSocket(["MessageType": "KeepAlive"])
            keepAliveTask = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(interval / 2))
                    self?.sendSocket(["MessageType": "KeepAlive"])
                }
            }
        case "SyncPlayGroupUpdate":
            if let data = message["Data"] as? [String: Any] { handleGroupUpdate(data) }
        case "SyncPlayCommand":
            if let data = message["Data"] as? [String: Any] { handleCommand(data) }
        default:
            break
        }
    }

    // MARK: Group updates

    private func handleGroupUpdate(_ update: [String: Any]) {
        let type = update["Type"] as? String ?? ""
        let payload = update["Data"]
        switch type {
        case "GroupJoined":
            if let info = payload as? [String: Any], let parsed = Self.parseGroup(info) {
                group = parsed
                groupState = parsed.state
                lastError = nil
                Task { await syncClock() }
                if let pendingQueue {
                    self.pendingQueue = nil
                    post("/SyncPlay/SetNewQueue", [
                        "PlayingQueue": [pendingQueue.itemID],
                        "PlayingItemPosition": 0,
                        "StartPositionTicks": Self.ticks(pendingQueue.position),
                    ])
                }
            }
        case "UserJoined":
            if let name = payload as? String {
                group?.participants.append(name)
                notice("\(name) joined")
            }
        case "UserLeft":
            if let name = payload as? String {
                if let index = group?.participants.firstIndex(of: name) { group?.participants.remove(at: index) }
                notice("\(name) left")
            }
        case "GroupLeft", "NotInGroup":
            clearGroup()
        case "StateUpdate":
            if let info = payload as? [String: Any], let state = info["State"] as? String {
                groupState = state
                if state != "Playing" { anchor = nil; resetRate() }
            }
        case "PlayQueue":
            if let info = payload as? [String: Any] { handleQueue(info) }
        case "GroupDoesNotExist":
            lastError = "That party has ended."
            clearGroup()
        case "CreateGroupDenied", "JoinGroupDenied":
            lastError = "Your Jellyfin account isn't allowed to use SyncPlay."
            clearGroup()
        case "LibraryAccessDenied":
            lastError = "Someone in the party can't access this title on the server."
        default:
            break
        }
    }

    private func handleQueue(_ info: [String: Any]) {
        let playlist = info["Playlist"] as? [[String: Any]] ?? []
        let index = (info["PlayingItemIndex"] as? Int) ?? 0
        guard playlist.indices.contains(index),
              let itemID = playlist[index]["ItemId"] as? String,
              let playlistID = playlist[index]["PlaylistItemId"] as? String else { return }
        let start = Double((info["StartPositionTicks"] as? Int64) ?? Int64((info["StartPositionTicks"] as? Double) ?? 0)) / 10_000_000
        let changed = playlistID != playlistItemID
        playlistItemID = playlistID
        queueItemID = itemID
        if changed { readySentFor = nil }
        if player?.syncItemID == itemID { advanceTask?.cancel() }
        // the party is on another title: open it, in the open player when there is one.
        if player?.syncItemID != itemID, let service {
            openingItemID = itemID
            pendingStart = start
            Task {
                guard let item = try? await service.loadItem(id: itemID) else {
                    self.lastError = "Couldn't open the party's title."
                    self.openingItemID = nil
                    return
                }
                if let player = self.player {
                    player.syncOpen(item, at: start)
                } else {
                    self.playback?.play(item, startSeconds: start)
                }
            }
        } else if let player, changed {
            if abs(player.syncPosition - start) > 1 { player.syncSeek(start) }
        }
    }

    // MARK: Commands

    private func handleCommand(_ command: [String: Any]) {
        guard let player, let name = command["Command"] as? String else { return }
        if let playlist = command["PlaylistItemId"] as? String, let playlistItemID, playlist != playlistItemID { return }
        let position = Double((command["PositionTicks"] as? Int64) ?? Int64((command["PositionTicks"] as? Double) ?? 0)) / 10_000_000
        let when = (command["When"] as? String).flatMap(Self.date) ?? serverNow
        let localWhen = when.addingTimeInterval(-offset)
        commandTask?.cancel()
        commandTask = Task { [weak self] in
            let wait = localWhen.timeIntervalSinceNow
            if wait > 0.01, wait < 10 { try? await Task.sleep(for: .seconds(wait)) }
            guard !Task.isCancelled, let self else { return }
            switch name {
            case "Unpause":
                // late commands land where the group already is.
                let late = max(0, -localWhen.timeIntervalSinceNow)
                let target = position + late
                if abs(player.syncPosition - target) > 0.5 { player.syncSeek(target) }
                player.syncPlay()
                self.anchor = (position, localWhen)
                self.groupState = "Playing"
            case "Pause":
                player.syncPause()
                if abs(player.syncPosition - position) > 0.3 { player.syncSeek(position) }
                self.anchor = nil
                self.groupState = "Paused"
            case "Seek":
                player.syncPause()
                player.syncSeek(position)
                self.anchor = nil
                // report ready again once the new spot has loaded.
                self.readySentFor = nil
            case "Stop":
                player.syncPause()
                self.anchor = nil
            default:
                break
            }
            self.resetRate()
        }
    }

    // MARK: Clock

    private var serverNow: Date { Date().addingTimeInterval(offset) }

    /// NTP-style: the best of a few round trips to /GetUtcTime.
    private func syncClock() async {
        var best: (rtt: Double, offset: Double)?
        for _ in 0..<5 {
            let sent = Date()
            guard let (status, data) = await send("/GetUtcTime", method: "GET", timeout: 5), status == 200,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let received = (json["RequestReceptionTime"] as? String).flatMap(Self.date),
                  let transmitted = (json["ResponseTransmissionTime"] as? String).flatMap(Self.date) else { continue }
            let back = Date()
            let roundTrip = back.timeIntervalSince(sent) - transmitted.timeIntervalSince(received)
            let shift = (received.timeIntervalSince(sent) + transmitted.timeIntervalSince(back)) / 2
            if best == nil || roundTrip < best!.rtt { best = (roundTrip, shift) }
        }
        if let best {
            offset = best.offset
            rtt = max(0.001, best.rtt)
        }
    }

    // MARK: Helpers

    private func notice(_ text: String) {
        notices.append(text)
        if notices.count > 4 { notices.removeFirst(notices.count - 4) }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            self?.notices.removeAll { $0 == text }
        }
    }

    private static func parseGroup(_ json: [String: Any]) -> Group? {
        guard let id = json["GroupId"] as? String else { return nil }
        return Group(id: id,
                     name: json["GroupName"] as? String ?? "Watch party",
                     participants: json["Participants"] as? [String] ?? [],
                     state: json["State"] as? String ?? "Idle")
    }

    private static func serverMessage(_ data: Data) -> String? {
        let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return text.isEmpty || text.count > 160 ? nil : text
    }

    static func ticks(_ seconds: Double) -> Int64 { Int64(max(0, seconds) * 10_000_000) }

    /// Jellyfin sends seven fractional digits, more than ISO8601DateFormatter reads.
    static func date(_ text: String) -> Date? {
        var value = text
        if let dot = value.firstIndex(of: ".") {
            let after = value[value.index(after: dot)...]
            let digits = after.prefix { $0.isNumber }
            let zone = after.dropFirst(digits.count)
            value = String(value[..<dot]) + "." + String(digits.prefix(3)).padding(toLength: 3, withPad: "0", startingAt: 0) + (zone.isEmpty ? "Z" : String(zone))
        } else if !value.hasSuffix("Z"), !value.contains("+") {
            value += "Z"
        }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: value) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: value)
    }

    static func iso(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }
}
