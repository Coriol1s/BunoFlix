import Foundation

// Seerr (Jellyseerr, Overseerr) request rules, from lib/seerr.ts and
// lib/server/seerr/api.ts. The status codes and the state mapping must stay
// the same as the web app's.

/// Seerr's media availability codes. Overseerr used 6 for deleted; Seerr
/// moved that to 7 and uses 6 for blocklisted.
public enum SeerrMediaStatus {
    public static let unknown = 1
    public static let pending = 2
    public static let processing = 3
    public static let partial = 4
    public static let available = 5
    public static let blocklisted = 6
    public static let deleted = 7
}

/// Seerr's request codes.
public enum SeerrRequestStatus {
    public static let pending = 1
    public static let approved = 2
    public static let declined = 3
    public static let failed = 4
    public static let completed = 5
}

/// The permission bits that decide whether the Request pill shows.
public enum SeerrPermission {
    public static let admin = 2
    public static let request = 32
    public static let requestMovie = 262_144
    public static let requestTV = 524_288
}

public enum SeerrMediaType: String, Sendable {
    case movie
    case tv
}

/// What the title page shows, from most to least done.
public enum SeerrState: String, Sendable, Equatable {
    /// Everything is on the server.
    case available
    /// Some seasons are on the server, more can be requested.
    case partial
    /// Approved. `SeerrProgress` says whether it is downloading, not out yet or not found.
    case processing
    /// Waiting for an admin to approve.
    case pending
    /// An admin declined the last request.
    case declined
    /// The download service rejected it.
    case failed
    /// An admin blocked this title.
    case blocked
    /// Nobody asked yet.
    case requestable
}

/// One request on a title, as far as the state rules read it.
public struct SeerrRequestInfo: Sendable, Equatable {
    public var id: Int
    public var status: Int?
    public var is4K: Bool
    /// The season numbers a show request covers. Nil when the request lists none.
    public var seasons: [Int]?

    public init(id: Int = 0, status: Int?, is4K: Bool = false, seasons: [Int]? = nil) {
        self.id = id
        self.status = status
        self.is4K = is4K
        self.seasons = seasons
    }
}

public struct SeerrSeason: Sendable, Equatable, Identifiable {
    public var seasonNumber: Int
    public var name: String
    public var episodeCount: Int
    /// Never `partial` or `blocked`: a season is either on the server or not.
    public var state: SeerrState
    /// The first episode's date, "2026-12-22".
    public var airDate: String?

    public var id: Int { seasonNumber }

    public init(seasonNumber: Int, name: String, episodeCount: Int, state: SeerrState, airDate: String? = nil) {
        self.airDate = airDate
        self.seasonNumber = seasonNumber
        self.name = name
        self.episodeCount = episodeCount
        self.state = state
    }

    /// Whether a new request can include this season.
    public var isOpen: Bool { state == .requestable || state == .declined || state == .failed }
}

/// Availability and request state of one title on the connected server.
public struct SeerrTitleStatus: Sendable, Equatable {
    public var state: SeerrState
    /// False when this Seerr user may not request this kind of title.
    public var canRequest: Bool
    /// Regular seasons only, for shows. Specials stay out, like Seerr's own season picker.
    public var seasons: [SeerrSeason]?
    /// Opens the title in Seerr's own web app.
    public var url: String
    public var tmdbID = 0
    public var tvdbID: Int?
    /// The movie's or show's first date, "2026-12-22".
    public var releaseDate: String?
    /// Seerr's own, slightly late, view of the download queue.
    public var isDownloading = false
    public var downloadingSeasons: Set<Int> = []

    public init(state: SeerrState, canRequest: Bool, seasons: [SeerrSeason]? = nil, url: String) {
        self.state = state
        self.canRequest = canRequest
        self.seasons = seasons
        self.url = url
    }

    /// The seasons a new request can still include.
    public var openSeasons: [SeerrSeason] { seasons?.filter(\.isOpen) ?? [] }

    /// The state the Request pill shows. A show whose missing seasons are
    /// all requested already reads as requested, not as "request more".
    public func displayState(for type: SeerrMediaType) -> SeerrState {
        guard type == .tv, let seasons, openSeasons.isEmpty, seerrStateRequestable(state) else { return state }
        let states = Set(seasons.map(\.state))
        return states.contains(.processing) ? .processing : states.contains(.pending) ? .pending : state
    }

    /// Whether the pill can send a request.
    public func isRequestable(for type: SeerrMediaType) -> Bool {
        canRequest && seerrStateRequestable(displayState(for: type)) && (type == .movie || !openSeasons.isEmpty)
    }
}

/// A saved Seerr connection. The cookie or key in `secret` goes in the
/// Keychain with the rest.
public struct SeerrSession: Codable, Sendable, Equatable {
    public enum Method: String, Codable, Sendable {
        case account
        case key
    }

    public var server: String
    public var method: Method
    /// The `connect.sid` value for an account, or the API key.
    public var secret: String
    public var userId: Int
    public var userName: String
    public var permissions: Int

    public init(server: String, method: Method, secret: String, userId: Int, userName: String, permissions: Int) {
        self.server = server
        self.method = method
        self.secret = secret
        self.userId = userId
        self.userName = userName
        self.permissions = permissions
    }
}

/// A failed Seerr call, with the sentence to show.
public struct SeerrError: LocalizedError, Equatable, Sendable {
    public var message: String
    /// The HTTP status, or 0 when none came back.
    public var status: Int
    /// Seerr no longer accepts the saved sign-in.
    public var isExpired: Bool

    public init(_ message: String, status: Int = 0, isExpired: Bool = false) {
        self.message = message
        self.status = status
        self.isExpired = isExpired
    }

    public var errorDescription: String? { message }
}

// MARK: State rules

/// The state a non-4K request list reports, newest request first.
private func requestState(_ requests: [SeerrRequestInfo], season: Int?) -> SeerrState? {
    // 4K requests are Seerr's separate 4K library, which Navigator does not ask for
    let relevant = requests.filter { request in
        guard !request.is4K else { return false }
        guard let season, let seasons = request.seasons else { return true }
        return seasons.contains(season)
    }
    for request in relevant {
        if request.status == SeerrRequestStatus.pending { return .pending }
        if request.status == SeerrRequestStatus.approved { return .processing }
    }
    return switch relevant.first?.status {
    case SeerrRequestStatus.declined: .declined
    case SeerrRequestStatus.failed: .failed
    default: nil
    }
}

/// Maps Seerr's media status and request list (newest first) onto one
/// state. Requests win over unknown so a fresh request shows as pending
/// before Seerr updates the media row. `season` reads one season of a show.
public func seerrState(_ status: Int?, requests: [SeerrRequestInfo] = [], season: Int? = nil) -> SeerrState {
    if status == SeerrMediaStatus.available { return .available }
    if status == SeerrMediaStatus.blocklisted { return .blocked }
    let fromRequests = requestState(requests, season: season)
    switch status {
    case SeerrMediaStatus.processing: return fromRequests == .pending ? .pending : .processing
    case SeerrMediaStatus.pending: return fromRequests ?? .pending
    case SeerrMediaStatus.partial: return season == nil ? .partial : fromRequests ?? .requestable
    default: return fromRequests ?? .requestable
    }
}

public func seerrCanRequest(permissions: Int, type: SeerrMediaType) -> Bool {
    func has(_ bit: Int) -> Bool { permissions & bit == bit }
    return has(SeerrPermission.admin) || has(SeerrPermission.request)
        || has(type == .movie ? SeerrPermission.requestMovie : SeerrPermission.requestTV)
}

/// True when the Request pill can send a new request for this state.
public func seerrStateRequestable(_ state: SeerrState) -> Bool {
    state == .requestable || state == .partial || state == .declined || state == .failed
}

// MARK: Server address

/// Accepts `192.168.1.20:5055`, `https://requests.example.com/` and the
/// same with `/api/v1`. A bare host gets http, as Seerr serves on the home
/// network. Keeps a reverse-proxy path and drops the query and a trailing slash.
public func normalizeSeerrServer(_ input: String) throws -> String {
    let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, trimmed.count <= 2048 else { throw SeerrError("Enter your Seerr server address.") }
    let hasScheme = trimmed.range(of: #"^[a-z][a-z\d+.-]*://"#, options: [.regularExpression, .caseInsensitive]) != nil
    guard var components = URLComponents(string: hasScheme ? trimmed : "http://\(trimmed)"),
          let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https",
          let host = components.host, !host.isEmpty else {
        throw SeerrError("Enter a valid server address, such as 192.168.1.20:5055.")
    }
    components.scheme = scheme
    components.query = nil
    components.fragment = nil
    components.user = nil
    components.password = nil
    var path = components.path
    if let api = path.range(of: #"/api/v1(/.*)?$"#, options: [.regularExpression, .caseInsensitive]) {
        path.removeSubrange(api)
    }
    while path.hasSuffix("/") { path.removeLast() }
    components.path = path
    guard let text = components.string else { throw SeerrError("Enter a valid server address, such as 192.168.1.20:5055.") }
    return text
}
