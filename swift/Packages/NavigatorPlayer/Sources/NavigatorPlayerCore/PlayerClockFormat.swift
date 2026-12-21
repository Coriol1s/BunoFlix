import Foundation

/// Clock labels for the player, ported from `mobile/lib/player-presentation.ts`.
public enum PlayerClockFormat {
    /// A position in the same shape as the video's duration, so a label keeps
    /// one length for the whole video: `0:01:38` in a 2-hour film, `01:38` in
    /// a 45-minute episode and `1:38` in a 3-minute clip.
    public static func clock(_ seconds: Double, duration: Double) -> String {
        let value = seconds.isFinite ? max(0, Int(seconds.rounded(.down))) : 0
        let total = duration.isFinite ? max(0, Int(duration.rounded(.down))) : 0
        // Never drop a field when a position runs past a stale duration.
        let shape = max(value, total)
        let minutes = value / 60
        let rest = pad(value % 60, 2)
        let shapeHours = shape / 3600
        if shapeHours > 0 {
            let hours = pad(value / 3600, String(shapeHours).count)
            return "\(hours):\(pad(minutes % 60, 2)):\(rest)"
        }
        return "\(pad(minutes, String(shape / 60).count)):\(rest)"
    }

    /// `-12:04`, the time left in the shape of the duration.
    public static func remaining(_ currentTime: Double, duration: Double) -> String {
        guard duration.isFinite, duration > 0 else { return "-0:00" }
        let current = currentTime.isFinite ? max(0, currentTime) : 0
        return "-" + clock(duration - current, duration: duration)
    }

    /// `1:02:03` or `4:05`, the chapter and drawer time format.
    public static func playbackTime(_ seconds: Double) -> String {
        let value = seconds.isFinite ? max(0, Int(seconds.rounded(.down))) : 0
        let hours = value / 3600
        let minutes = (value / 60) % 60
        let rest = pad(value % 60, 2)
        return hours > 0 ? "\(hours):\(pad(minutes, 2)):\(rest)" : "\(minutes):\(rest)"
    }

    /// Spoken form for VoiceOver: `1 hour, 2 minutes, 3 seconds`.
    public static func spoken(_ seconds: Double) -> String {
        let value = seconds.isFinite ? max(0, Int(seconds.rounded(.down))) : 0
        var components = DateComponents()
        components.hour = value / 3600
        components.minute = (value / 60) % 60
        components.second = value % 60
        let formatter = DateComponentsFormatter()
        formatter.unitsStyle = .full
        formatter.allowedUnits = value >= 3600 ? [.hour, .minute, .second] : [.minute, .second]
        formatter.zeroFormattingBehavior = .dropLeading
        return formatter.string(from: components) ?? playbackTime(seconds)
    }

    private static func pad(_ value: Int, _ width: Int) -> String {
        let text = String(value)
        return text.count >= width ? text : String(repeating: "0", count: width - text.count) + text
    }

    // Advance widths at the 13-point time size, read from Sunghyun Sans
    // SemiBold with tabular figures, so every digit is the same width.
    static let digitWidth = 8.34
    static let colonWidth = 3.54
    static let minusWidth = 5.76
    // Absorbs rounding so a label never wraps inside its fixed column.
    static let labelAllowance = 2.0

    static func labelWidth(_ label: String, fontScale: Double) -> Double {
        let width = label.reduce(0.0) { sum, character in
            sum + (character == ":" ? colonWidth : character == "-" ? minusWidth : digitWidth)
        }
        return ((width + labelAllowance) * fontScale).rounded(.up)
    }

    /// Fixed widths for the inline time columns beside the timeline. Each
    /// column fits its own label exactly, so neither changes width during
    /// playback or when the trailing label switches to the total duration.
    public static func columnWidths(duration: Double, fontScale: Double = 1) -> (elapsed: Double, trailing: Double) {
        (labelWidth(clock(0, duration: duration), fontScale: fontScale),
         labelWidth(remaining(0, duration: duration), fontScale: fontScale))
    }
}
