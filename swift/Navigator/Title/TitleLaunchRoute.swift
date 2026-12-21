#if DEBUG
import NavigatorKit
import SwiftUI

/// Debug builds can open a title page from a launch argument, so UI checks
/// reach a title that Home does not show:
///
///     xcrun simctl launch <udid> app.navigator.apple.prototype \
///       -NavigatorOpenTitle series:<item id>
///
/// Also `movie:<item id>` and `episode:<series item id>:<season>:<episode>`.
/// The page loads the rest of the title itself. Release builds ignore it.
enum TitleLaunchRoute {
    static let key = "NavigatorOpenTitle"

    static func route(from argument: String?) -> Route? {
        guard let parts = argument?.split(separator: ":").map(String.init), parts.count >= 2 else { return nil }
        let id = parts[1]
        switch parts[0] {
        case "movie":
            return .movie(MediaItem(id: id, kind: .movie, name: ""))
        case "series":
            return .series(MediaItem(id: id, kind: .series, name: ""))
        case "episode":
            guard parts.count == 4, let season = Int(parts[2]), let episode = Int(parts[3]) else { return nil }
            return .episode(series: MediaItem(id: id, kind: .series, name: ""), season: season, episode: episode)
        default:
            return nil
        }
    }
}

extension View {
    /// Opens the launch argument's title once, on the first appearance.
    func openingLaunchTitle(with router: AppRouter) -> some View {
        task {
            guard let route = TitleLaunchRoute.route(from: UserDefaults.standard.string(forKey: TitleLaunchRoute.key)) else { return }
            UserDefaults.standard.removeObject(forKey: TitleLaunchRoute.key)
            router.open(route)
        }
    }
}
#endif
