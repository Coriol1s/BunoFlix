import NavigatorKit
import SwiftUI

/// The watch party, in the player's right drawer, drawn with the drawer's own
/// rows and section headers. Runs on Jellyfin SyncPlay (`BunoSyncPlay`).
struct BunoWatchPartyView: View {
    let model: PlayerModel
    @Environment(AppModel.self) private var appModel
    @Environment(HapticsService.self) private var haptics
    @State private var party = BunoSyncPlay.shared
    @State private var loading = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let group = party.group {
                active(group)
            } else {
                lobby
            }
            if let error = party.lastError, !error.isEmpty {
                note(error, tint: Color(red: 1, green: 0.55, blue: 0.5))
            }
        }
        .task {
            party.configure(service: appModel.service, playback: nil)
            party.player = model
            if !party.inGroup {
                loading = true
                await party.refreshGroups()
                loading = false
            }
        }
    }

    // MARK: Not in a party

    @ViewBuilder private var lobby: some View {
        section("Start") {
            DrawerRow(label: "Start a watch party", detail: "Everyone watches \(model.metadata.title) in sync",
                      leading: .icon(.plus), selected: false, identifier: "party-start") {
                haptics.play(.impact)
                Task { await party.startParty(itemID: model.item.id, position: model.effectiveTime) }
            }
        }
        section("Open parties") {
            if loading || party.busy {
                HStack { ProgressView().tint(.white); Spacer() }.padding(10)
            } else if party.groups.isEmpty {
                note("No parties are open on your server. Start one, then anyone on the server can join from their player or any Jellyfin app with SyncPlay.")
            } else {
                ForEach(party.groups) { group in
                    DrawerRow(label: group.name, detail: Self.people(group.participants),
                              selected: false, identifier: "party-join-\(group.id)") {
                        haptics.play(.impact)
                        Task { await party.join(group.id) }
                    }
                }
            }
            DrawerRow(label: "Refresh", leading: .icon(.replay), selected: false, identifier: "party-refresh") {
                Task {
                    loading = true
                    await party.refreshGroups()
                    loading = false
                }
            }
        }
    }

    // MARK: In a party

    @ViewBuilder private func active(_ group: BunoSyncPlay.Group) -> some View {
        section(group.name) {
            note(party.statusText)
            ForEach(party.notices, id: \.self) { note($0) }
        }
        section("Watching (\(group.participants.count))") {
            ForEach(Array(group.participants.enumerated()), id: \.offset) { _, name in
                DrawerRow(label: name, detail: name == appModel.service?.session.userName ? "You" : nil,
                          selected: false) {}
                    .allowsHitTesting(false)
            }
        }
        section("Party") {
            DrawerRow(label: "Leave party", leading: .icon(.close), selected: false, identifier: "party-leave") {
                haptics.play(.remove)
                Task { await party.leave() }
            }
        }
    }

    // MARK: Pieces

    private func section(_ title: String, @ViewBuilder rows: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .playerFont(.drawerSection)
                .foregroundStyle(.white.opacity(0.58))
                .padding(.horizontal, 10)
                .accessibilityAddTraits(.isHeader)
            VStack(spacing: 2) { rows() }
        }
    }

    private func note(_ text: String, tint: Color = .white.opacity(0.7)) -> some View {
        Text(text)
            .playerFont(.drawerEmpty)
            .foregroundStyle(tint)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
    }

    private static func people(_ names: [String]) -> String {
        switch names.count {
        case 0: "Empty"
        case 1...3: names.joined(separator: ", ")
        default: names.prefix(2).joined(separator: ", ") + " and \(names.count - 2) more"
        }
    }
}
