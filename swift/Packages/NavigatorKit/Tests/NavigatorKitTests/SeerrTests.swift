@testable import NavigatorKit
import Testing

struct SeerrTests {
    @Test func anApprovedRequestSaysWhatIsHappening() {
        let today = "2026-12-22"
        #expect(SeerrProgress.byDate("2027-01-10", today: today) == .unreleased)
        #expect(SeerrProgress.byDate("2026-12-22", today: today) == .unavailable)
        #expect(SeerrProgress.byDate(nil, today: today) == .unreleased)
        #expect(ArrMovieState(hasFile: false, status: "inCinemas").progress == .unreleased)
        #expect(ArrMovieState(hasFile: false, status: "released").progress == .unavailable)
        // aired episodes are missing
        #expect(ArrSeasonState(monitored: true, files: 2, aired: 4, total: 8).progress(airDate: nil, today: today) == .unavailable)
        // up to date, the rest has not aired
        #expect(ArrSeasonState(monitored: true, files: 4, aired: 4, total: 8).progress(airDate: nil, today: today) == .unreleased)
        #expect(ArrSeasonState(monitored: true, files: 0, aired: 0, total: 8).progress(airDate: "2027-02-01", today: today) == .unreleased)
        #expect(ArrSeasonState(monitored: true, files: 8, aired: 8, total: 8).progress(airDate: nil, today: today) == .ready)
        #expect(SeerrProgress.combined([.unreleased, .downloading, .unavailable]) == .downloading)
    }

    private func request(_ id: Int, _ status: Int, is4K: Bool = false, seasons: [Int]? = nil) -> SeerrRequestInfo {
        SeerrRequestInfo(id: id, status: status, is4K: is4K, seasons: seasons)
    }

    @Test func availableMediaReadsAsAvailable() {
        #expect(seerrState(SeerrMediaStatus.available) == .available)
        // a finished request does not matter once the media is there
        #expect(seerrState(SeerrMediaStatus.available, requests: [request(1, SeerrRequestStatus.pending)]) == .available)
    }

    @Test func blocklistedMediaReadsAsBlocked() {
        #expect(seerrState(SeerrMediaStatus.blocklisted) == .blocked)
        // Overseerr's deleted code is not a block
        #expect(seerrState(SeerrMediaStatus.deleted) == .requestable)
    }

    @Test func aPendingRequestWinsOverAnOlderDeclinedOne() {
        let requests = [request(2, SeerrRequestStatus.pending), request(1, SeerrRequestStatus.declined)]
        #expect(seerrState(SeerrMediaStatus.unknown, requests: requests) == .pending)
        #expect(seerrState(SeerrMediaStatus.pending, requests: requests) == .pending)
        // processing media with a new pending request is waiting for approval again
        #expect(seerrState(SeerrMediaStatus.processing, requests: requests) == .pending)
    }

    @Test func anApprovedRequestReadsAsProcessing() {
        #expect(seerrState(SeerrMediaStatus.processing, requests: [request(1, SeerrRequestStatus.approved)]) == .processing)
        #expect(seerrState(SeerrMediaStatus.unknown, requests: [request(1, SeerrRequestStatus.approved)]) == .processing)
        #expect(seerrState(SeerrMediaStatus.pending) == .pending)
    }

    @Test func aDeclinedLastRequestReadsAsDeclined() {
        #expect(seerrState(SeerrMediaStatus.unknown, requests: [request(1, SeerrRequestStatus.declined)]) == .declined)
        #expect(seerrState(SeerrMediaStatus.unknown, requests: [request(1, SeerrRequestStatus.failed)]) == .failed)
        // only the newest request decides between declined and requestable
        #expect(seerrState(SeerrMediaStatus.unknown, requests: [request(2, SeerrRequestStatus.completed), request(1, SeerrRequestStatus.declined)]) == .requestable)
    }

    @Test func partialMediaReadsAsPartialForTheTitle() {
        #expect(seerrState(SeerrMediaStatus.partial) == .partial)
        #expect(seerrState(SeerrMediaStatus.partial, requests: [request(1, SeerrRequestStatus.pending, seasons: [3])]) == .partial)
    }

    @Test func aPartialSeasonWithNoRequestIsRequestable() {
        #expect(seerrState(SeerrMediaStatus.partial, season: 3) == .requestable)
        // a request for another season does not count
        let other = [request(1, SeerrRequestStatus.pending, seasons: [2])]
        #expect(seerrState(SeerrMediaStatus.partial, requests: other, season: 3) == .requestable)
        #expect(seerrState(SeerrMediaStatus.partial, requests: other, season: 2) == .pending)
        // a request that lists no seasons covers all of them
        #expect(seerrState(SeerrMediaStatus.partial, requests: [request(1, SeerrRequestStatus.approved)], season: 3) == .processing)
    }

    @Test func ultraHdRequestsAreIgnored() {
        let requests = [request(2, SeerrRequestStatus.pending, is4K: true), request(1, SeerrRequestStatus.approved, is4K: true)]
        #expect(seerrState(SeerrMediaStatus.unknown, requests: requests) == .requestable)
    }

    @Test func unknownMediaWithNoRequestsIsRequestable() {
        #expect(seerrState(nil) == .requestable)
        #expect(seerrState(SeerrMediaStatus.unknown) == .requestable)
        #expect(seerrStateRequestable(.requestable) && seerrStateRequestable(.partial))
        #expect(seerrStateRequestable(.declined) && seerrStateRequestable(.failed))
        #expect(!seerrStateRequestable(.pending) && !seerrStateRequestable(.processing))
        #expect(!seerrStateRequestable(.available) && !seerrStateRequestable(.blocked))
    }

    @Test func adminsAndRequestersCanRequest() {
        #expect(seerrCanRequest(permissions: SeerrPermission.admin, type: .tv))
        #expect(seerrCanRequest(permissions: SeerrPermission.request, type: .movie))
        #expect(seerrCanRequest(permissions: SeerrPermission.request, type: .tv))
        #expect(seerrCanRequest(permissions: SeerrPermission.requestMovie, type: .movie))
        #expect(!seerrCanRequest(permissions: 0, type: .movie))
    }

    @Test func movieOnlyRequestersCannotRequestShows() {
        #expect(!seerrCanRequest(permissions: SeerrPermission.requestMovie, type: .tv))
        #expect(seerrCanRequest(permissions: SeerrPermission.requestTV, type: .tv))
        #expect(!seerrCanRequest(permissions: SeerrPermission.requestTV, type: .movie))
    }

    @Test func normalizingDropsTheApiPathAndTrailingSlash() throws {
        #expect(try normalizeSeerrServer("https://requests.example.com/") == "https://requests.example.com")
        #expect(try normalizeSeerrServer("https://requests.example.com/api/v1") == "https://requests.example.com")
        #expect(try normalizeSeerrServer("  https://requests.example.com/api/v1/status?x=1#top ") == "https://requests.example.com")
        // a reverse proxy folder stays
        #expect(try normalizeSeerrServer("https://example.com/seerr/api/v1/") == "https://example.com/seerr")
        #expect(try normalizeSeerrServer("HTTPS://Example.com:8443/seerr/") == "https://Example.com:8443/seerr")
        #expect(throws: SeerrError.self) { try normalizeSeerrServer("   ") }
        #expect(throws: SeerrError.self) { try normalizeSeerrServer("ftp://example.com") }
    }

    @Test func aBareHostGetsHttp() throws {
        #expect(try normalizeSeerrServer("192.168.1.20:5055") == "http://192.168.1.20:5055")
        #expect(try normalizeSeerrServer("localhost:5055/") == "http://localhost:5055")
        #expect(try normalizeSeerrServer("requests.example.com") == "http://requests.example.com")
    }
}
