/// What a control asks for when it fires. Ported from the mobile app's
/// `interaction-policy.ts` so both apps tick at the same moments.
public enum HapticFeedback: Sendable, Equatable {
    case none
    /// A choice changed: a tab, a segment, a menu item, a card tap.
    case selection
    /// A primary action committed: View, Play.
    case impact
    /// The hero carousel settled on another title.
    case carousel
    /// A finger came down on the hero dot rail.
    case railPress
    /// A scrub across the dot rail reached another dot.
    case railDot
    /// Something the person waited on worked: a download finished, sign-in or
    /// Quick Connect went through, Ask Navigator opened a page or started playback.
    case success
    /// A brightness or volume swipe reached the end of its range.
    case endStop
    /// A piece of an Ask Navigator reply or a result card animated in.
    case reveal
    /// A switch or toggle button turned on: a setting, Like, Watched.
    case toggleOn
    /// A switch or toggle button turned off.
    case toggleOff
    /// A long press took hold: a card menu lifted, or the player's 2x hold began.
    case hold
    /// A held or dragged control was let go and its action ran: a scrub, the 2x hold.
    case drop
    /// Something the person started failed: sign-in, playback, a download, a request.
    case failure
    /// Something the person chose to delete went away: a download, a Continue Watching entry.
    case remove
    /// Ask Navigator opened. Its own rising pulse, so the moment feels summoned.
    case summon

    /// The generator to fire on iOS, or nil when nothing should play.
    public func effect(enabled: Bool) -> HapticEffect? {
        guard enabled else { return nil }
        switch self {
        case .none: return nil
        case .selection, .carousel, .railDot: return .selection
        case .railPress: return .softImpact
        case .impact: return .lightImpact
        case .success: return .success
        case .endStop: return .rigidImpact
        case .reveal: return .tick
        case .toggleOn: return .toggleOn
        case .toggleOff: return .toggleOff
        case .hold: return .mediumImpact
        case .drop: return .softImpact
        case .failure: return .error
        case .remove: return .heavyImpact
        case .summon: return .summon
        }
    }
}

/// The iOS feedback generator behind each `HapticFeedback`.
public enum HapticEffect: Sendable, Equatable {
    case selection
    case lightImpact
    case softImpact
    case rigidImpact
    case success
    /// The lightest tick, for small events that can come several times a second.
    case tick
    /// A firmer press than light, for a long press that took hold.
    case mediumImpact
    /// The heaviest press, for a deletion.
    case heavyImpact
    /// The platform's failure pattern (UIKit's error notification).
    case error
    /// The platform's switch-on feedback.
    case toggleOn
    /// The platform's switch-off feedback, softer than on.
    case toggleOff
    /// A short swell that ends in a crisp tap, for summoning Ask Navigator.
    case summon
}

/// Lets a repeated haptic play only when the last one is at least `gap`
/// old. Pieces of a streamed reply can land faster than two ticks can be
/// told apart, so a reveal within the gap of the last tick stays quiet and
/// a fast stream reads as a steady tick, not a buzz.
public struct HapticThrottle: Sendable, Equatable {
    /// About the shortest gap at which two light ticks still read as two.
    public static let revealGap: Duration = .milliseconds(70)

    public let gap: Duration
    private var last: ContinuousClock.Instant?

    public init(gap: Duration = HapticThrottle.revealGap) {
        self.gap = gap
    }

    /// Records a reveal at `now` and returns true when its haptic should play.
    public mutating func allows(at now: ContinuousClock.Instant) -> Bool {
        if let last, now - last < gap { return false }
        last = now
        return true
    }
}

/// Decides when a value dragged across 0...1 has hit one of its ends, so a
/// haptic marks the stop once, the way system sliders do. Pushing on against
/// the end stays quiet; the stop re-arms after the value moves `release` away
/// from it, so jitter at the edge never buzzes twice.
public struct HapticEndStop: Sendable, Equatable {
    public static let release = 0.02

    private var resting = false

    public init() {}

    /// Feeds the next value and returns true when the haptic should play.
    public mutating func reached(_ value: Double) -> Bool {
        let atEnd = value <= 0 || value >= 1
        if atEnd {
            defer { resting = true }
            return !resting
        }
        if value > Self.release && value < 1 - Self.release { resting = false }
        return false
    }
}
