import Foundation

/// Remaining time on a started title, as `mobile/lib/time-left.ts` writes it.
public enum TimeLeft {
    /// `42m left`, `1h left` or `1h 5m left`, and the spoken form for
    /// VoiceOver (`1 hour 5 minutes left`).
    public static func format(minutes: Int) -> (label: String, spoken: String) {
        let duration = TitleFormat.duration(minutes: minutes)
        return ("\(duration.text) left", "\(duration.spoken) left")
    }
}
