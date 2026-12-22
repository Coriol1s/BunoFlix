import Foundation

/// What is really happening with an approved request. Seerr has one code,
/// "processing", for all of these; Radarr and Sonarr tell them apart.
public enum SeerrProgress: String, Sendable, Equatable {
    /// In the download queue now.
    case downloading
    /// Out, but no download has been found.
    case unavailable
    /// Not out yet, or waiting for the next episode.
    case unreleased
    /// On the server; Seerr has not noticed yet.
    case ready

    /// One answer for several seasons: the most pressing wins.
    public static func combined(_ parts: [SeerrProgress]) -> SeerrProgress? {
        for wanted in [SeerrProgress.downloading, .unavailable, .unreleased, .ready] where parts.contains(wanted) { return wanted }
        return nil
    }

    /// Without Radarr or Sonarr only the date can tell. No date means none
    /// has been announced.
    public static func byDate(_ date: String?, today: String = Self.today()) -> SeerrProgress {
        guard let day = date?.prefix(10), day.count == 10 else { return .unreleased }
        return day <= today.prefix(10) ? .unavailable : .unreleased
    }

    public static func today(_ now: Date = Date()) -> String {
        now.formatted(.iso8601.year().month().day())
    }
}

/// One movie as Radarr has it.
public struct ArrMovieState: Sendable, Equatable {
    public var hasFile: Bool
    /// Radarr's own status: tba, announced, inCinemas, released or deleted.
    /// "released" means it is out to watch at home.
    public var status: String

    public init(hasFile: Bool, status: String) {
        self.hasFile = hasFile
        self.status = status
    }

    public var progress: SeerrProgress {
        if hasFile { return .ready }
        return ["tba", "announced", "incinemas"].contains(status.lowercased()) ? .unreleased : .unavailable
    }
}

/// One season as Sonarr has it.
public struct ArrSeasonState: Sendable, Equatable {
    public var monitored: Bool
    /// Episodes on disk.
    public var files: Int
    /// Monitored episodes that have aired, and any on disk.
    public var aired: Int
    /// Every episode, aired or not.
    public var total: Int

    public init(monitored: Bool, files: Int, aired: Int, total: Int) {
        self.monitored = monitored
        self.files = files
        self.aired = aired
        self.total = total
    }

    /// `airDate` is the season's first day, for one Sonarr is not watching.
    public func progress(airDate: String?, today: String = SeerrProgress.today()) -> SeerrProgress {
        if files < aired { return .unavailable }
        if aired > 0 { return total > aired ? .unreleased : .ready }
        return SeerrProgress.byDate(airDate, today: today)
    }
}
