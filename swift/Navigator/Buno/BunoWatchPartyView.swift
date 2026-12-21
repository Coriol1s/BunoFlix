import NavigatorKit
import SwiftUI

/// Glass Watch Party panel shown inside the player's right drawer.
struct BunoWatchPartyView: View {
    let model: PlayerModel
    @Environment(AppModel.self) private var appModel
    @Environment(HapticsService.self) private var haptics
    @Bindable private var moon = BunoMoonbase.shared

    @State private var joinCode = ""
    @State private var pin = ""
    @State private var chatDraft = ""
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let room = moon.activeRoom {
                activeParty(room)
            } else {
                lobby
            }
            if let err = moon.lastError, !err.isEmpty {
                Text(err)
                    .font(.caption)
                    .foregroundStyle(.red.opacity(0.95))
                    .padding(.horizontal, 10)
            }
        }
        .padding(.horizontal, 4)
        .task {
            if let jf = appModel.buno {
                moon.jellyfin = jf
                if !moon.pingChecked { await moon.ping(jellyfin: jf) }
                if moon.installed { await moon.refreshRooms() }
            }
        }
    }

    // MARK: Lobby

    private var lobby: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !moon.installed, moon.pingChecked {
                Text("Moonbase watch parties were not detected on this Jellyfin server.")
                    .playerFont(.drawerEmpty)
                    .foregroundStyle(.white.opacity(0.7))
                    .padding(.horizontal, 10)
            } else {
                Button {
                    haptics.play(.impact)
                    Task {
                        let ok = await moon.createRoom(contentID: model.item.id, pin: pin.isEmpty ? nil : pin)
                        if ok { model.syncPartyState(isReady: model.firstFrame) }
                    }
                } label: {
                    HStack {
                        Image(systemName: "plus.circle.fill")
                        Text("Start party for this title")
                        Spacer()
                        if moon.busy { ProgressView().controlSize(.small).tint(.white) }
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(Color.white, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(moon.busy)
                .padding(.horizontal, 6)

                VStack(alignment: .leading, spacing: 8) {
                    Text("JOIN BY CODE")
                        .playerFont(.drawerSection)
                        .foregroundStyle(.white.opacity(0.58))
                    HStack(spacing: 6) {
                        TextField("Code", text: $joinCode)
                            .textFieldStyle(.plain)
                            #if os(iOS)
                            .textInputAutocapitalization(.characters)
                            .autocorrectionDisabled()
                            #endif
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .background(.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                        TextField("PIN", text: $pin)
                            .textFieldStyle(.plain)
                            #if os(iOS)
                            .keyboardType(.numberPad)
                            #endif
                            .foregroundStyle(.white)
                            .frame(width: 64)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .background(.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                    }
                    Button("Join party") {
                        haptics.play(.selection)
                        Task { _ = await moon.joinRoom(code: joinCode, pin: pin.isEmpty ? nil : pin) }
                    }
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .background(.white.opacity(0.18), in: RoundedRectangle(cornerRadius: 10))
                    .buttonStyle(.plain)
                    .disabled(moon.busy || joinCode.bunoTrim.isEmpty)
                }
                .padding(.horizontal, 6)

                if !moon.rooms.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("OPEN PARTIES")
                            .playerFont(.drawerSection)
                            .foregroundStyle(.white.opacity(0.58))
                            .padding(.horizontal, 6)
                        ForEach(moon.rooms) { room in
                            Button {
                                haptics.play(.selection)
                                Task { _ = await moon.joinRoom(roomID: room.roomId, pin: pin.isEmpty ? nil : pin) }
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(room.contentTitle ?? room.hostName)
                                            .font(.subheadline.weight(.medium))
                                            .foregroundStyle(.white)
                                            .lineLimit(1)
                                        Text("\(room.hostName) · \(room.memberCount) watching")
                                            .font(.caption)
                                            .foregroundStyle(.white.opacity(0.65))
                                    }
                                    Spacer()
                                    if room.hasPin { Image(systemName: "lock.fill").font(.caption).foregroundStyle(.white.opacity(0.7)) }
                                }
                                .padding(10)
                                .background(.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
                            }
                            .buttonStyle(.plain)
                            .padding(.horizontal, 6)
                        }
                    }
                }
            }
        }
    }

    // MARK: Active party

    private func activeParty(_ room: BunoMoonbase.Room) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(room.code.isEmpty ? "Watch Party" : "Code: \(room.code)")
                        .font(.headline.monospaced())
                        .foregroundStyle(.white)
                    Text("\(room.members.count) in room · \(room.playbackState.capitalized)")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.68))
                }
                Spacer()
                #if os(iOS)
                Button {
                    UIPasteboard.general.string = moon.inviteLink
                    copied = true
                    haptics.play(.selection)
                } label: {
                    Image(systemName: copied ? "checkmark" : "link")
                        .font(.subheadline)
                        .foregroundStyle(.white)
                        .padding(8)
                        .background(.white.opacity(0.16), in: Circle())
                }
                .buttonStyle(.plain)
                #endif
            }
            .padding(.horizontal, 6)

            // Members
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(room.members) { m in
                        HStack(spacing: 4) {
                            Circle()
                                .fill(m.connected ? Color.green : Color.gray)
                                .frame(width: 6, height: 6)
                            Text(m.isHost ? "\(m.displayName) ★" : m.displayName)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.white)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(.white.opacity(0.12), in: Capsule())
                    }
                }
                .padding(.horizontal, 6)
            }

            // Host controls
            if room.isHost {
                HStack(spacing: 6) {
                    Button(room.phase == "playing" ? "Stop" : "Start sync") {
                        haptics.play(.impact)
                        Task {
                            if room.phase == "playing" {
                                await moon.hostStop()
                            } else {
                                await moon.hostStart(positionSeconds: model.effectiveTime)
                            }
                        }
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(.white, in: Capsule())
                    .buttonStyle(.plain)

                    Menu {
                        Button("Everyone controls") { Task { await moon.setPolicy("everyone") } }
                        Button("Guests can pause") { Task { await moon.setPolicy("guests_can_pause") } }
                        Button("Host only") { Task { await moon.setPolicy("host_only") } }
                    } label: {
                        Label("Policy", systemImage: "slider.horizontal.3")
                            .font(.caption)
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(.white.opacity(0.16), in: Capsule())
                    }
                }
                .padding(.horizontal, 6)
            }

            // Reactions
            if room.reactionsEnabled {
                HStack(spacing: 6) {
                    ForEach(BunoMoonbase.reactions, id: \.id) { r in
                        Button {
                            haptics.play(.selection)
                            Task { await moon.sendReaction(r.id) }
                        } label: {
                            Text(r.emoji)
                                .font(.title3)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                                .background(.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 6)
            }

            // Chat
            if room.chatEnabled {
                VStack(alignment: .leading, spacing: 6) {
                    Text("CHAT")
                        .playerFont(.drawerSection)
                        .foregroundStyle(.white.opacity(0.58))
                    ForEach(moon.chat.suffix(40)) { msg in
                        VStack(alignment: .leading, spacing: 1) {
                            Text(msg.displayName)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.white.opacity(0.65))
                            Text(msg.text)
                                .font(.caption)
                                .foregroundStyle(.white)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                    }
                    if moon.chat.isEmpty {
                        Text("Say hi to the party…")
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.45))
                            .padding(.horizontal, 8)
                    }
                    HStack(spacing: 6) {
                        TextField("Message…", text: $chatDraft)
                            .textFieldStyle(.plain)
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(.white.opacity(0.12), in: Capsule())
                            .onSubmit(sendChat)
                        Button(action: sendChat) {
                            Image(systemName: "arrow.up.circle.fill")
                                .font(.title2)
                                .foregroundStyle(.white)
                        }
                        .buttonStyle(.plain)
                        .disabled(chatDraft.bunoTrim.isEmpty)
                    }
                }
                .padding(.horizontal, 6)
            }

            // Leave / close
            HStack(spacing: 8) {
                Button("Leave") {
                    haptics.play(.remove)
                    Task { await moon.leaveRoom() }
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .background(.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 10))
                .buttonStyle(.plain)

                if room.isHost {
                    Button("Close room") {
                        haptics.play(.remove)
                        Task { await moon.closeRoom() }
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.red)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .background(.red.opacity(0.18), in: RoundedRectangle(cornerRadius: 10))
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 6)
        }
    }

    private func sendChat() {
        let text = chatDraft
        chatDraft = ""
        Task { await moon.sendChat(text) }
    }
}
