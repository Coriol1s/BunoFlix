import Foundation

/// When the player asks "Still watching?". The limits are jellyfin-web's
/// presets: short 2 episodes or 60 minutes, default 3 or 90, long 5 or 150.
public enum StillWatchingPreset: String, CaseIterable, Codable, Sendable {
    case off
    case twoEpisodes
    case threeEpisodes
    case fiveEpisodes

    public static let `default`: Self = .threeEpisodes

    /// Episodes that may advance on their own in a row. Nil when off.
    public var episodeLimit: Int? {
        switch self {
        case .off: nil
        case .twoEpisodes: 2
        case .threeEpisodes: 3
        case .fiveEpisodes: 5
        }
    }

    /// Minutes without input before the check. Nil when off.
    public var minuteLimit: Int? {
        switch self {
        case .off: nil
        case .twoEpisodes: 60
        case .threeEpisodes: 90
        case .fiveEpisodes: 150
        }
    }

    public var title: String {
        switch self {
        case .off: "Off"
        case .twoEpisodes: "After 2 episodes"
        case .threeEpisodes: "After 3 episodes"
        case .fiveEpisodes: "After 5 episodes"
        }
    }
}

/// Counts episodes that advanced on their own and the time since the last
/// touch, remote or keyboard input. The player checks `shouldPrompt` before
/// each automatic advance and shows "Still watching?" instead when it is
/// true. Any input resets both counts.
public struct StillWatching: Hashable, Sendable {
    public var preset: StillWatchingPreset
    public private(set) var autoAdvancedCount = 0
    public private(set) var lastInput: Date

    public init(preset: StillWatchingPreset = .default, now: Date = .now) {
        self.preset = preset
        lastInput = now
    }

    /// The viewer touched the screen, used the remote or the keyboard, or
    /// chose to continue.
    public mutating func recordInput(at now: Date = .now) {
        autoAdvancedCount = 0
        lastInput = now
    }

    /// The player moved to the next episode without input.
    public mutating func recordAutoAdvance() {
        autoAdvancedCount += 1
    }

    /// True when the next automatic advance should ask first.
    public func shouldPrompt(at now: Date = .now) -> Bool {
        guard let episodes = preset.episodeLimit, let minutes = preset.minuteLimit else { return false }
        return autoAdvancedCount >= episodes || now.timeIntervalSince(lastInput) >= Double(minutes) * 60
    }
}
