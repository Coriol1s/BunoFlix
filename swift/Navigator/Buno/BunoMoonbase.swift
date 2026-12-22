import Foundation
import Observation

/// Moonbase (`/Moonfin/*`) detection and Watch Party (`/Moonfin/WatchParty/*`)
/// client with long-poll event streaming, clock-offset sync, chat, reactions,
/// and host controls.
@MainActor
@Observable
final class BunoMoonbase {
    static let shared = BunoMoonbase()

    // MARK: Ping state
    var installed = false
    var version = ""
    var settingsSyncEnabled = false
    var seerrEnabled = false
    var pingChecked = false
    /// What the last check found, in words.
    var status = "Not checked yet"

    // MARK: Models

    struct Member: Identifiable, Equatable, Sendable {
        var id: String { profileId }
        let profileId: String
        let displayName: String
        let isHost: Bool
        let isSelf: Bool
        let connected: Bool
        let status: String
    }

    struct Room: Identifiable, Equatable, Sendable {
        var id: String { roomId }
        let roomId: String
        let code: String
        let invitePath: String
        let inviteURL: String
        let phase: String
        let playbackState: String
        let selectedContentId: String?
        let contentTitle: String?
        let contentType: String?
        let seriesName: String?
        let season: Int?
        let episode: Int?
        let hasPin: Bool
        let guestControlPolicy: String
        let isPaused: Bool
        let anchorPositionSeconds: Double
        let selfRole: String
        let selfCanControlTransport: Bool
        let selfMemberId: String
        let hostName: String
        let memberCount: Int
        let members: [Member]
        let chatEnabled: Bool
        let reactionsEnabled: Bool

        var isHost: Bool {
            selfRole == "host" || members.first(where: \.isSelf)?.isHost == true
        }

        var canControl: Bool {
            isHost || selfCanControlTransport || guestControlPolicy == "everyone"
        }
    }

    struct ChatMessage: Identifiable, Equatable, Sendable {
        let id: String
        let memberId: String
        let displayName: String
        let text: String
        let sentAt: String
    }

    struct FloatingReaction: Identifiable, Equatable, Sendable {
        let id: UUID
        let reaction: String
        let emoji: String
        let displayName: String
    }

    struct TransportCommand: Equatable, Sendable {
        let commandId: String
        let generation: Int
        let action: String
        let positionSeconds: Double
        let executeAt: Double?
        let playbackState: String
        let byDisplayName: String
    }

    static let reactions: [(id: String, emoji: String)] = [
        ("love", "❤️"),
        ("haha", "😂"),
        ("wow", "😮"),
        ("sad", "😢"),
        ("fire", "🔥"),
        ("popcorn", "🍿"),
    ]

    static func emoji(for reaction: String) -> String {
        reactions.first(where: { $0.id == reaction })?.emoji ?? "🎉"
    }

    // MARK: Party state
    var rooms: [Room] = []
    var activeRoom: Room?
    var roomToken: String?
    var chat: [ChatMessage] = []
    var floatingReactions: [FloatingReaction] = []
    var notices: [String] = []
    var lastError: String?
    var busy = false
    /// Server epoch seconds minus local epoch seconds.
    var clockOffset: Double = 0

    /// Called by `PlayerModel` whenever a `transport_command` arrives.
    @ObservationIgnored var onTransportCommand: ((TransportCommand) -> Void)?
    @ObservationIgnored var jellyfin: BunoJellyfin?
    @ObservationIgnored private var cursor = 0
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var sessionId = UUID().uuidString

    private init() {}

    // MARK: Ping

    /// The plugin answers signed-in accounts only, so the check carries the session.
    func ping(jellyfin: BunoJellyfin) async {
        self.jellyfin = jellyfin
        guard let request = jellyfin.request("/Moonfin/Ping", timeout: 8) else { return }
        let res = await BunoHTTP.send(request)
        pingChecked = true
        guard let res else {
            // the server is out of reach, which says nothing about the plugin: keep what is known.
            status = "Can't reach the server"
            return
        }
        guard res.status == 200, let j = BunoJSON.object(res.data) else {
            installed = false
            version = ""
            switch res.status {
            case 401, 403: status = "The server refused this account"
            case 404: status = "Not installed on this server"
            default: status = "Error \(res.status) from the server"
            }
            return
        }
        installed = BunoJSON.bool(j["installed"]) ?? true
        status = installed ? "Connected" : "Turned off"
        version = j.str("version") ?? ""
        settingsSyncEnabled = BunoJSON.bool(j["settingsSyncEnabled"]) ?? false
        seerrEnabled = BunoJSON.bool(j["seerrEnabled"]) ?? BunoJSON.bool(j["jellyseerrEnabled"]) ?? false
    }

    // MARK: Helpers

    private func headers() -> [String: String] {
        var h = jellyfin?.headers ?? ["Accept": "application/json"]
        if let roomToken, !roomToken.isEmpty {
            h["X-Moonfin-Room-Token"] = roomToken
        }
        return h
    }

    private func wpSend(_ path: String, method: String = "GET", query: [String: String] = [:],
                        json: Any? = nil, timeout: TimeInterval = 15) async -> BunoHTTP.Response? {
        guard let jf = jellyfin, let url = BunoHTTP.url(jf.base, "/Moonfin/WatchParty\(path)", query) else { return nil }
        return await BunoHTTP.send(BunoHTTP.request(url, method: method, headers: headers(), json: json, timeout: timeout))
    }

    func syncClock() async {
        let localBefore = Date().timeIntervalSince1970
        guard let res = await wpSend("/Time", timeout: 6), res.status == 200,
              let j = BunoJSON.object(res.data) else { return }
        let localAfter = Date().timeIntervalSince1970
        let localMid = (localBefore + localAfter) / 2
        if let server = parseTimestamp(j["server_time"]) {
            clockOffset = server - localMid
        }
    }

    // MARK: Rooms

    func refreshRooms() async {
        guard let res = await wpSend("/Rooms"), res.status == 200,
              let j = BunoJSON.object(res.data) else { return }
        rooms = j[arr: "rooms"].compactMap { ($0 as? JSONObject).flatMap(Self.parseRoom) }
    }

    @discardableResult
    func createRoom(contentID: String?, pin: String? = nil, policy: String = "everyone") async -> Bool {
        busy = true
        lastError = nil
        defer { busy = false }
        var body: JSONObject = ["guest_control_policy": policy]
        if let contentID, !contentID.isEmpty { body["content_id"] = contentID }
        if let pin, !pin.bunoTrim.isEmpty { body["pin"] = pin.bunoTrim }
        guard let res = await wpSend("/Rooms", method: "POST", json: body) else {
            lastError = "Could not reach Moonbase."
            return false
        }
        guard (200..<300).contains(res.status), let j = BunoJSON.object(res.data),
              let roomObj = j[obj: "room"], let room = Self.parseRoom(roomObj) else {
            lastError = Self.extractError(res.data) ?? "Could not create party (\(res.status))."
            return false
        }
        enter(room: room, token: j.str("token"))
        return true
    }

    @discardableResult
    func joinRoom(code: String? = nil, roomID: String? = nil, pin: String? = nil) async -> Bool {
        busy = true
        lastError = nil
        defer { busy = false }
        var body: JSONObject = [:]
        if let code, !code.bunoTrim.isEmpty { body["code"] = code.bunoTrim.uppercased() }
        if let roomID, !roomID.bunoTrim.isEmpty { body["room_id"] = roomID.bunoTrim }
        if let pin, !pin.bunoTrim.isEmpty { body["pin"] = pin.bunoTrim }
        guard !body.isEmpty else {
            lastError = "Enter a room code."
            return false
        }
        guard let res = await wpSend("/Join", method: "POST", json: body) else {
            lastError = "Could not reach Moonbase."
            return false
        }
        guard (200..<300).contains(res.status), let j = BunoJSON.object(res.data),
              let roomObj = j[obj: "room"], let room = Self.parseRoom(roomObj) else {
            lastError = Self.friendlyJoinError(Self.extractError(res.data) ?? "")
                ?? "Could not join party (\(res.status))."
            return false
        }
        enter(room: room, token: j.str("token"))
        return true
    }

    func leaveRoom() async {
        guard let id = activeRoom?.roomId else {
            cleanup()
            return
        }
        _ = await wpSend("/Rooms/\(id)/leave", method: "POST")
        cleanup()
    }

    func closeRoom() async {
        guard let id = activeRoom?.roomId else { return }
        _ = await wpSend("/Rooms/\(id)/close", method: "POST")
        cleanup()
    }

    func stage(contentID: String) async {
        guard let id = activeRoom?.roomId else { return }
        _ = await wpSend("/Rooms/\(id)/stage", method: "POST", json: ["content_id": contentID])
    }

    func hostStart(positionSeconds: Double) async {
        guard let id = activeRoom?.roomId else { return }
        _ = await wpSend("/Rooms/\(id)/start", method: "POST", json: ["position_seconds": positionSeconds])
    }

    func hostStop() async {
        guard let id = activeRoom?.roomId else { return }
        _ = await wpSend("/Rooms/\(id)/stop", method: "POST")
    }

    func setPolicy(_ policy: String) async {
        guard let id = activeRoom?.roomId else { return }
        _ = await wpSend("/Rooms/\(id)/policy", method: "POST", json: ["guest_control_policy": policy])
    }

    func promote(memberID: String) async {
        guard let id = activeRoom?.roomId else { return }
        _ = await wpSend("/Rooms/\(id)/promote", method: "POST", json: ["member_id": memberID])
    }

    func remove(memberID: String) async {
        guard let id = activeRoom?.roomId else { return }
        _ = await wpSend("/Rooms/\(id)/remove", method: "POST", json: ["member_id": memberID])
    }

    // MARK: Messages

    func sendMessages(_ messages: [JSONObject]) async {
        guard let id = activeRoom?.roomId, !messages.isEmpty else { return }
        let batch = Array(messages.prefix(20))
        _ = await wpSend("/Rooms/\(id)/messages", method: "POST", json: ["messages": batch])
    }

    func sendChat(_ text: String) async {
        let trimmed = text.bunoTrim
        guard !trimmed.isEmpty else { return }
        await sendMessages([["type": "chat", "text": trimmed]])
    }

    func sendReaction(_ reaction: String) async {
        await sendMessages([["type": "reaction", "reaction": reaction]])
    }

    func sendTransportRequest(action: String, positionSeconds: Double) async {
        await sendMessages([[
            "type": "transport_request",
            "action": action,
            "position_seconds": positionSeconds,
        ]])
    }

    func sendStateReport(positionSeconds: Double, isPaused: Bool, isReady: Bool,
                         commandId: String? = nil, status: String = "in_sync") async {
        var msg: JSONObject = [
            "type": "state_report",
            "session_id": sessionId,
            "position_seconds": positionSeconds,
            "is_paused": isPaused,
            "is_ready": isReady,
            "status": status,
        ]
        if let commandId { msg["command_id"] = commandId }
        await sendMessages([msg])
    }

    func attachSession() async {
        await sendMessages([["type": "attach_session", "session_id": sessionId]])
    }

    var inviteLink: String {
        guard let room = activeRoom else { return "" }
        if !room.code.isEmpty { return "moonfin://party?code=\(room.code)" }
        return room.inviteURL
    }

    // MARK: Polling

    private func enter(room: Room, token: String?) {
        activeRoom = room
        roomToken = token
        chat = []
        notices = []
        cursor = 0
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            await self?.syncClock()
            await self?.attachSession()
            await self?.pollLoop(roomID: room.roomId)
        }
    }

    private func cleanup() {
        pollTask?.cancel()
        pollTask = nil
        activeRoom = nil
        roomToken = nil
        chat = []
        floatingReactions = []
        notices = []
        cursor = 0
    }

    private func pollLoop(roomID: String) async {
        while !Task.isCancelled, activeRoom?.roomId == roomID {
            guard let res = await wpSend("/Rooms/\(roomID)/events", query: ["cursor": "\(cursor)", "wait": "25"], timeout: 35) else {
                try? await Task.sleep(for: .seconds(2))
                continue
            }
            if Task.isCancelled || activeRoom?.roomId != roomID { break }
            if res.status == 404 || res.status == 410 {
                notices.append("Party ended.")
                cleanup()
                break
            }
            guard res.status == 200, let j = BunoJSON.object(res.data) else {
                try? await Task.sleep(for: .seconds(2))
                continue
            }
            if let c = j.int("cursor") { cursor = c }
            if BunoJSON.bool(j["reset"]) == true { chat = [] }
            for case let msg as JSONObject in j[arr: "messages"] {
                handleEvent(msg)
            }
        }
    }

    private func handleEvent(_ msg: JSONObject) {
        switch msg.str("type") ?? "" {
        case "snapshot":
            if let r = msg[obj: "room"], let parsed = Self.parseRoom(r) {
                activeRoom = parsed
            }
        case "chat_history":
            var list: [ChatMessage] = []
            for case let item as JSONObject in msg[arr: "messages"] {
                if let c = Self.parseChat(item) { list.append(c) }
            }
            chat = list
        case "chat":
            if let c = Self.parseChat(msg), !chat.contains(where: { $0.id == c.id }) {
                chat.append(c)
                if chat.count > 200 { chat.removeFirst(chat.count - 200) }
            }
        case "reaction":
            let kind = msg.str("reaction") ?? ""
            let name = msg.str("display_name") ?? ""
            let fr = FloatingReaction(id: UUID(), reaction: kind, emoji: Self.emoji(for: kind), displayName: name)
            floatingReactions.append(fr)
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(3.2))
                self?.floatingReactions.removeAll { $0.id == fr.id }
            }
        case "transport_command":
            if let cmdObj = msg[obj: "command"] ?? (msg["action"] != nil ? msg : nil) {
                let cmd = TransportCommand(
                    commandId: cmdObj.str("command_id") ?? UUID().uuidString,
                    generation: cmdObj.int("generation") ?? 0,
                    action: cmdObj.str("action") ?? "pause",
                    positionSeconds: cmdObj.num("position_seconds") ?? 0,
                    executeAt: parseTimestamp(cmdObj["execute_at"]),
                    playbackState: cmdObj.str("playback_state") ?? "",
                    byDisplayName: cmdObj.str("by_display_name") ?? ""
                )
                onTransportCommand?(cmd)
            }
        case "notice":
            if let text = msg.str("text") ?? msg.str("message") {
                notices.append(text)
                if notices.count > 5 { notices.removeFirst() }
            }
        case "removed", "room_closed":
            lastError = msg.str("reason") ?? "The watch party closed."
            cleanup()
        case "error":
            if let err = msg.str("message") ?? msg.str("error") {
                lastError = err
            }
        default:
            break
        }
    }

    // MARK: Parsers

    private func parseTimestamp(_ value: Any?) -> Double? {
        if let n = BunoJSON.double(value) {
            return n > 1_000_000_000_000 ? n / 1000.0 : n
        }
        if let s = value as? String {
            let iso = ISO8601DateFormatter()
            iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let d = iso.date(from: s) { return d.timeIntervalSince1970 }
            iso.formatOptions = [.withInternetDateTime]
            if let d = iso.date(from: s) { return d.timeIntervalSince1970 }
        }
        return nil
    }

    private static func parseRoom(_ j: JSONObject) -> Room? {
        guard let id = j.str("room_id") else { return nil }
        let members: [Member] = j[arr: "members"].compactMap { item in
            guard let m = item as? JSONObject else { return nil }
            let pid = m.str("profile_id") ?? m.str("user_id") ?? UUID().uuidString
            return Member(
                profileId: pid,
                displayName: m.str("display_name") ?? "Guest",
                isHost: BunoJSON.bool(m["is_host"]) ?? false,
                isSelf: BunoJSON.bool(m["is_self"]) ?? false,
                connected: BunoJSON.bool(m["connected"]) ?? true,
                status: m.str("status") ?? ""
            )
        }
        return Room(
            roomId: id,
            code: j.str("code") ?? "",
            invitePath: j.str("invite_path") ?? "",
            inviteURL: j.str("invite_url") ?? "",
            phase: j.str("phase") ?? "lobby",
            playbackState: j.str("playback_state") ?? "paused",
            selectedContentId: j.str("selected_content_id"),
            contentTitle: j.str("content_title"),
            contentType: j.str("content_type"),
            seriesName: j.str("series_name"),
            season: j.int("season"),
            episode: j.int("episode"),
            hasPin: BunoJSON.bool(j["has_pin"]) ?? false,
            guestControlPolicy: j.str("guest_control_policy") ?? "everyone",
            isPaused: BunoJSON.bool(j["is_paused"]) ?? false,
            anchorPositionSeconds: j.num("anchor_position_seconds") ?? j.num("position_seconds") ?? 0,
            selfRole: j.str("self_role") ?? "",
            selfCanControlTransport: BunoJSON.bool(j["self_can_control_transport"]) ?? false,
            selfMemberId: j.str("self_member_id") ?? "",
            hostName: j.str("host_name") ?? members.first(where: \.isHost)?.displayName ?? "",
            memberCount: j.int("member_count") ?? members.count,
            members: members,
            chatEnabled: BunoJSON.bool(j["chat_enabled"]) ?? true,
            reactionsEnabled: BunoJSON.bool(j["reactions_enabled"]) ?? true
        )
    }

    private static func parseChat(_ j: JSONObject) -> ChatMessage? {
        guard let text = j.str("text") else { return nil }
        return ChatMessage(
            id: j.str("id") ?? UUID().uuidString,
            memberId: j.str("member_id") ?? "",
            displayName: j.str("display_name") ?? "Guest",
            text: text,
            sentAt: j.str("sent_at") ?? ""
        )
    }

    private static func extractError(_ data: Data?) -> String? {
        guard let j = BunoJSON.object(data) else { return nil }
        return j.str("error") ?? j.str("message") ?? j.str("code")
    }

    private static func friendlyJoinError(_ code: String) -> String? {
        switch code {
        case "pin_required": "This party requires a PIN."
        case "wrong_pin": "Wrong PIN."
        case "full": "This party is full."
        case "no_access": "You don't have access to that title."
        case "not_found": "Party not found."
        case "too_many_attempts": "Too many PIN attempts. Wait a moment."
        default: code.isEmpty ? nil : code
        }
    }
}
