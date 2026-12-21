import Foundation

/// Rules for the viewer's subtitle timing and audio delay, shared by both
/// engines and the drawer. Ported from the web player's
/// `lib/media/subtitle-timing.ts` and `components/subtitle-timing-popover.tsx`.
///
/// Positive values are later: subtitles appear after their line, or audio
/// plays after the picture. Negative values are earlier.
public enum PlayerSyncMath {
    /// The largest offset either way, in seconds, as on the web.
    public static let limit = 30.0
    /// One press of minus or plus.
    public static let step = 0.1
    /// A press held past `fastAfter` moves in these steps instead.
    public static let largeStep = 1.0
    /// How long a held press repeats small steps before it speeds up.
    public static let fastAfter: Duration = .seconds(1.5)

    /// Clamps to the limit and rounds to a tenth, so repeated steps never
    /// collect floating point error, and folds -0 into 0.
    public static func normalize(_ seconds: Double) -> Double {
        guard seconds.isFinite else { return 0 }
        let clamped = min(limit, max(-limit, seconds))
        let rounded = (clamped * 10).rounded() / 10
        return rounded == 0 ? 0 : rounded
    }

    /// The offset after one step in `direction` (-1 earlier, 1 later).
    public static func stepped(_ seconds: Double, direction: Int, large: Bool = false) -> Double {
        let size = large ? largeStep : step
        let next = normalize(seconds) + Double(direction.signum()) * size
        // a large step lands on whole seconds, so holding from +0.3 reads +1, +2, not +1.3, +2.3
        return normalize(large ? (direction > 0 ? next.rounded(.down) : next.rounded(.up)) : next)
    }

    /// Whether a step in `direction` would change anything.
    public static func canStep(_ seconds: Double, direction: Int) -> Bool {
        direction < 0 ? normalize(seconds) > -limit : normalize(seconds) < limit
    }

    /// The value as the drawer shows it, with tabular figures in mind:
    /// `+0.5 s`, `0.0 s`, `−1.2 s`. The minus is the typographic one.
    public static func label(_ seconds: Double) -> String {
        let value = normalize(seconds)
        let digits = String(format: "%.1f", abs(value))
        if value > 0 { return "+\(digits) s" }
        if value < 0 { return "\u{2212}\(digits) s" }
        return "\(digits) s"
    }

    /// The spoken value, for VoiceOver.
    public static func spokenValue(_ seconds: Double, audio: Bool) -> String {
        let value = normalize(seconds)
        guard value != 0 else { return "Original timing" }
        let amount = String(format: "%.1f", abs(value))
        let subject = audio ? "Audio plays" : "Subtitles appear"
        return "\(subject) \(amount) seconds \(value < 0 ? "earlier" : "later")"
    }

    /// How far behind and ahead of the playhead AetherEngine must keep
    /// subtitle cues for this offset. Zero both ways when there is no
    /// offset: a forward reach starts a second reader that downloads a
    /// remote file again, so it is asked for only when the viewer shows
    /// subtitles earlier. One extra second covers the drain tick.
    public static func cueReach(for seconds: Double) -> (delay: Double, advance: Double) {
        let value = normalize(seconds)
        if value > 0 { return (value + 1, 0) }
        if value < 0 { return (0, -value + 1) }
        return (0, 0)
    }
}
