#if os(iOS)
import NavigatorKit
import SwiftUI

/// One channel group, or every channel.
struct LiveGroupScreen: View {
    let id: String
    let name: String

    @Environment(AppModel.self) private var app
    @Environment(PlaybackController.self) private var playback
    @Environment(HapticsService.self) private var haptics
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var hub = SportsHub.shared

    private var channels: [LiveMatch] {
        id == LiveGroup.everyID ? hub.every : hub.groups.first { $0.id == id }?.channels ?? []
    }

    var body: some View {
        GeometryReader { proxy in
            let metrics = LayoutMetrics(size: proxy.size)
            let grid = [GridItem(.adaptive(minimum: sizeClass == .regular ? 230 : 150), spacing: 14, alignment: .top)]
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if channels.isEmpty {
                        ContentUnavailableView("No channels here", systemImage: "tv",
                                               description: Text("This group has nothing Jellyfin can play right now."))
                            .frame(maxWidth: .infinity, minHeight: 320)
                    } else {
                        Text(channels.count == 1 ? "1 channel" : "\(channels.count) channels")
                            .font(.subheadline)
                            .foregroundStyle(Palette.mutedForeground)
                        LazyVGrid(columns: grid, alignment: .leading, spacing: 18) {
                            ForEach(channels) { match in
                                MatchCard(match: match) {
                                    haptics.play(.impact)
                                    playback.playLive(match, artwork: match.image.flatMap { app.service?.imageURL($0, maxWidth: 1280) })
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, metrics.gutter)
                .padding(.top, 8)
                .padding(.bottom, 120)
            }
            .refreshable { await hub.load(app.service) }
        }
        .background(Palette.background)
        .modifier(CollectionHeader(name: name, regular: sizeClass == .regular))
        .accessibilityIdentifier("live-group-screen")
    }
}

/// A group on the Sports tab.
struct LiveGroupTile: View {
    let name: String
    let count: Int
    var every = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: every ? "square.grid.2x2.fill" : Self.symbol(name))
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(Palette.primary)
                    .frame(width: 40, height: 40)
                    .background(Palette.primary.opacity(0.16), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                VStack(alignment: .leading, spacing: 1) {
                    Text(name).font(.subheadline.weight(.semibold)).foregroundStyle(Palette.foreground).lineLimit(2)
                        .multilineTextAlignment(.leading)
                    Text(count == 1 ? "1 channel" : "\(count) channels").font(.caption).foregroundStyle(Palette.mutedForeground)
                }
                Spacer(minLength: 0)
            }
            .padding(12)
            .frame(maxWidth: .infinity, minHeight: 66, alignment: .leading)
            .background(Palette.muted, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }

    static func symbol(_ name: String) -> String {
        switch LiveSportsBoard.sport(named: name) {
        case "Cricket": return "figure.cricket"
        case "Football": return "soccerball"
        case "Tennis": return "tennisball.fill"
        case "Kabaddi", "Fighting": return "figure.wrestling"
        case "Hockey": return "figure.hockey"
        case "Basketball": return "basketball.fill"
        case "Motorsport": return "flag.checkered"
        case "Badminton": return "figure.badminton"
        case "Golf": return "figure.golf"
        case "Rugby": return "figure.rugby"
        case "Baseball": return "baseball.fill"
        case "Volleyball": return "volleyball.fill"
        case "Table tennis": return "figure.table.tennis"
        default: break
        }
        let words = name.lowercased()
        for (word, symbol) in [("sport", "sportscourt.fill"), ("news", "newspaper.fill"), ("movie", "film.fill"), ("film", "film.fill"),
                               ("music", "music.note"), ("kid", "figure.and.child.holdinghands"), ("cartoon", "figure.and.child.holdinghands"),
                               ("radio", "radio.fill")] where words.contains(word) {
            return symbol
        }
        return "tv.fill"
    }
}
#endif
