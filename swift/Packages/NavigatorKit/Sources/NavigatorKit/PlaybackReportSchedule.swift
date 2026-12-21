import Foundation

/// Decides when the player reports to the server, on the mobile app's
/// cadence: a start report with the first progress, progress every 15
/// seconds while the clock moves, at once on pause, resume and the end, and a
/// stop report when the player closes.
public struct PlaybackReportSchedule: Sendable, Equatable {
    public enum Event: String, Sendable {
        case start
        case progress
        case stop
    }

    public struct Sample: Sendable, Equatable {
        public var position: Double
        public var duration: Double
        public var ended: Bool
        public var paused: Bool
    }

    /// Seconds between progress reports while playing.
    public static let interval: Double = 15
    /// How far from the resume point the clock may be before it counts as
    /// the resume seek still pending.
    public static let resumeTolerance: Double = 5

    public let resumePosition: Double?
    public private(set) var started = false
    public private(set) var lastSample: Sample?
    private var lastReport: Double?

    public init(resumePosition: Double? = nil) {
        self.resumePosition = resumePosition.flatMap { $0 > 0 && $0.isFinite ? $0 : nil }
    }

    /// The reports Jellyfin expects for a moment in playback.
    public static func events(started: Bool, ended: Bool, closed: Bool) -> [Event] {
        if ended || closed { return started ? [.stop] : [] }
        return started ? [.progress] : [.start, .progress]
    }

    /// Call on every clock tick once the first frame is on screen. `now` is a
    /// monotonic time in seconds. Returns the reports to send now.
    public mutating func update(position: Double, duration: Double, ended: Bool, paused: Bool, firstFrame: Bool, now: Double, forceProgress: Bool = false) -> [Event] {
        guard firstFrame, position > 0, position.isFinite, duration > 0, duration.isFinite else { return [] }
        // A resume seek has not landed yet; reporting now would move the
        // server's resume point back to the start.
        if let resumePosition, lastSample == nil, position < Self.resumeTolerance, abs(position - resumePosition) > Self.resumeTolerance {
            return []
        }
        let previous = lastSample
        let sample = Sample(position: min(position, duration), duration: duration, ended: ended, paused: paused)
        lastSample = sample

        let newlyEnded = ended && previous?.ended != true
        let pauseChanged = previous.map { $0.paused != paused } ?? false
        let due = lastReport.map { now - $0 >= Self.interval } ?? true
        guard due || newlyEnded || ((pauseChanged || forceProgress) && started) else { return [] }

        lastReport = now
        let events = Self.events(started: started, ended: ended, closed: false)
        started = !ended
        return events
    }

    /// The reports to send when the player closes, with the last position.
    public mutating func close() -> (events: [Event], sample: Sample)? {
        guard let sample = lastSample else { return nil }
        let events = Self.events(started: started, ended: sample.ended, closed: true)
        started = false
        return (events, sample)
    }
}
