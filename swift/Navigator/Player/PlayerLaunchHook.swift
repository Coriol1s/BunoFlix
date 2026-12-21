import NavigatorKit
import NavigatorPlayer
import SwiftUI

// parity: dev.launch-hooks
/// Debug builds only: opens the player for an item named in the launch
/// arguments once a session is signed in, so UI tests and Maestro can reach
/// titles that are not on Home.
///
///     -NavigatorPlayItemID <item id> [-NavigatorPlayMediaSourceID <source id>]
///     -NavigatorFakeSegments "intro:5-40,credits:-60"
///     -NavigatorPlayStart <seconds | end-<seconds>>
///
/// A show plays the episode its Play button would. `NavigatorFakeSegments`
/// gives every item the player opens these Jellyfin segments, because the
/// demo server has none: a negative time counts from the end, and one time
/// runs to the end. `NavigatorPlayStart` starts the requested item there
/// instead of its resume point (`end-75` counts from the end), because the
/// demo account is shared and keeps other people's progress. Release builds
/// ignore the arguments.
struct PlayerLaunchHook: ViewModifier {
    @Environment(AppModel.self) private var model
    @Environment(PlaybackController.self) private var playback
    @State private var handled = false

    func body(content: Content) -> some View {
        #if DEBUG
        content.onChange(of: model.phase, initial: true) { _, phase in
            let defaults = UserDefaults.standard
            guard !handled, phase == .signedIn, let service = model.service,
                  let id = defaults.string(forKey: "NavigatorPlayItemID"), !id.isEmpty
            else { return }
            // Once per launch, and not tied to the view: Home loading
            // redraws the root, which would cancel a view task.
            handled = true
            let sourceID = defaults.string(forKey: "NavigatorPlayMediaSourceID")
            Task {
                guard let item = try? await service.loadItem(id: id),
                      let target = try? await service.playTarget(for: item)
                else { return }
                playback.play(target, mediaSourceID: sourceID)
            }
        }
        #else
        content
        #endif
    }
}

extension PlayerLaunchHook {
    /// Debug builds only: the `-NavigatorFakeSegments` segments for an item
    /// of this runtime, as Jellyfin segments. Nil without the argument and
    /// in release builds.
    static func fakeSegments(duration: Double) -> [SkipSegment]? {
        #if DEBUG
        guard let spec = UserDefaults.standard.string(forKey: "NavigatorFakeSegments"), !spec.isEmpty else { return nil }
        return PlayerContinuationMath.fakeSegments(spec, duration: duration).compactMap { fake in
            let kind: SkipSegment.Kind? = switch fake.kind {
            case "outro": .credits
            case "ad": .commercial
            default: SkipSegment.Kind(rawValue: fake.kind)
            }
            return kind.map { SkipSegment(kind: $0, start: fake.start, end: fake.end, source: .jellyfin) }
        }
        #else
        return nil
        #endif
    }

    /// Debug builds only: the `-NavigatorPlayStart` position for the item
    /// `-NavigatorPlayItemID` names. Nil for other items and in release builds.
    static func startOverride(itemID: String, duration: Double?) -> Double? {
        #if DEBUG
        let defaults = UserDefaults.standard
        guard defaults.string(forKey: "NavigatorPlayItemID") == itemID,
              var text = defaults.string(forKey: "NavigatorPlayStart") else { return nil }
        // A launch argument value cannot start with "-", so "end-75" is
        // accepted for 75 seconds before the end.
        if text.hasPrefix("end") { text.removeFirst(3) }
        guard let value = Double(text) else { return nil }
        guard value < 0 else { return value }
        guard let duration, duration > 0 else { return nil }
        return max(0, duration + value)
        #else
        return nil
        #endif
    }
}
