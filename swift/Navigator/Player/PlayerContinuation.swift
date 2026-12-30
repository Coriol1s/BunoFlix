import Foundation
import NavigatorKit
import NavigatorPlayer
import SwiftUI

// State shared by the skip pill, the Up Next card and the move to the next
// episode. Plan: apple/docs/skip-and-next-episode.md, section 3.

/// One stay in the player, across the episodes it moves through. The
/// screen keeps it while each `PlayerModel` plays one item.
@MainActor
final class PlayerRun {
    // parity: player.still-watching
    /// Counts automatic advances and the time since the last input.
    var stillWatching: StillWatching
    /// The server's "Play next episode automatically" setting, read once per
    /// stay: Settings cannot change it while the player is open.
    var autoplay: Bool?

    init(preset: StillWatchingPreset) {
        stillWatching = StillWatching(preset: preset)
    }
}

/// The next episode, with whatever was loaded for it ahead of time.
struct PreparedEpisode {
    let item: MediaItem
    /// The version to play, or nil for the server's default.
    var mediaSourceID: String?
    /// The version that was playing, to match by name or technical line.
    var match: PlayerContinuationMath.Version?
    /// True once `mediaSourceID` has been matched against `match`.
    var versionResolved = false
    /// A session asked for with AetherEngine's device profile.
    var session: PlaybackSession?
    var segments: [SkipSegment]?
    /// Set when the next episode comes from an addon or plugin.
    var nuvio: NuvioPlayback?
}

/// What the Up Next card shows.
enum UpNextPhase: Equatable {
    case hidden
    /// From the card time: a countdown when autoplay is on.
    case offered
    /// "Watch credits" or "Cancel". Seeking back before the card time
    /// brings it back.
    case dismissed
    /// The file ended: a 5 s countdown runs once more.
    case ended
    /// The still watching check: no countdown.
    case stillWatching
    /// The next episode is opening.
    case advancing

    var showsCard: Bool {
        switch self {
        case .offered, .ended, .stillWatching: true
        case .hidden, .dismissed, .advancing: false
        }
    }
}

/// A countdown that can pause. `remaining` is the time left at `anchor`.
struct PlayerCountdown: Equatable {
    var total: Double
    var remaining: Double
    var anchor: Date
    var running: Bool

    func remaining(at date: Date) -> Double {
        running ? remaining - date.timeIntervalSince(anchor) : remaining
    }

    func fraction(at date: Date) -> Double {
        PlayerContinuationMath.countdownFraction(remaining: remaining(at: date), total: total)
    }

    /// The same countdown, rebased at `date`, running or not.
    func setting(running: Bool, at date: Date) -> PlayerCountdown {
        PlayerCountdown(total: total, remaining: max(0, remaining(at: date)), anchor: date, running: running)
    }
}

/// The skip pill's content: a segment to skip, or one to take back.
struct SkipPrompt: Equatable {
    var segment: SkipSegment
    var undo: Bool
}

extension SkipSegment.Kind {
    /// The pill label, in sentence case.
    var skipLabel: String {
        switch self {
        case .intro: "Skip intro"
        case .recap: "Skip recap"
        case .credits: "Skip credits"
        case .preview: "Skip preview"
        case .commercial: "Skip ad"
        }
    }

    /// The pill's identifier suffix.
    var identifier: String {
        switch self {
        case .commercial: "ad"
        default: rawValue
        }
    }

    /// Spoken after an auto-skip, such as "Intro skipped".
    var skippedAnnouncement: String {
        switch self {
        case .intro: "Intro skipped"
        case .recap: "Recap skipped"
        case .credits: "Credits skipped"
        case .preview: "Preview skipped"
        case .commercial: "Ad skipped"
        }
    }
}

extension MediaItem {
    /// "S1 E3 · Title", or the name alone.
    var upNextLine: String {
        guard let code = episodeCode else { return name }
        return "\(code) · \(name)"
    }
}

@MainActor
enum PlayerAccessibility {
    /// VoiceOver is on. The player then never moves on or hides anything by
    /// itself (WCAG 2.2.1).
    static var voiceOverRunning: Bool {
        #if os(iOS) || os(tvOS)
        UIAccessibility.isVoiceOverRunning
        #else
        false
        #endif
    }
}
