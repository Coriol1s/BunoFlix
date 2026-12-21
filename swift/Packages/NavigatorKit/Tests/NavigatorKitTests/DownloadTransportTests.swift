import Foundation
@testable import NavigatorKit
import Testing

struct DownloadTransportTests {
    private static let account = DownloadAccount(server: URL(string: "https://library.example.test/jellyfin")!, userID: "A")
    private static let source = "22222222222222222222222222222222"

    private static func plan(account: DownloadAccount = account, source: String = source, size: Int64? = 64,
                             container: String = "mkv", delivery: DownloadDelivery = .serverFile) -> JellyfinDownloadPlan {
        var request = URLRequest(url: delivery == .serverFile
                                 ? account.server.appending(path: "Items/\(source)/Download")
                                 : URL(string: "https://media.example.test/video.mkv?signature=signed-value-never-save")!)
        if delivery == .serverFile {
            request.setValue("Token test-credential-never-save", forHTTPHeaderField: "Authorization")
        }
        return JellyfinDownloadPlan(
            account: account,
            item: MediaItem(id: "item", kind: .movie, name: "Downloaded movie",
                            playbackPositionTicks: 42 * PlaybackTicks.perSecond,
                            poster: ImageRef(itemID: "poster", kind: .primary, tag: "tag")),
            mediaSourceID: source,
            container: container,
            technicalLine: "HEVC",
            expectedBytes: size,
            durationSeconds: 600,
            streams: [.init(index: 0, kind: .video, codec: "hevc")],
            chapters: [.init(name: "Chapter", startSeconds: 10,
                             imageURL: URL(string: "https://library.example.test/secret?ApiKey=secret-never-save"))],
            request: request,
            delivery: delivery
        )
    }

    @Test func taskDescriptionsHaveStrictIdentity() {
        let attempt = DownloadAttempt(id: UUID(), generation: UUID())
        #expect(DownloadAttempt(attempt.description) == attempt)
        #expect(DownloadAttempt(attempt.id.uuidString) == nil)
        #expect(DownloadAttempt(attempt.description + ":unexpected") == nil)
        #expect(DownloadAttempt(nil) == nil)
    }

    @Test func requestMustAddressSelectedOriginalWithoutQueryCredentials() {
        let plan = Self.plan()
        #expect(DownloadValidation.isOriginalRequest(plan.request, account: plan.account, sourceID: plan.mediaSourceID))
        #expect(!DownloadValidation.isOriginalRequest(plan.request, account: plan.account, sourceID: "another"))
        var request = plan.request
        request.httpMethod = "POST"
        #expect(!DownloadValidation.isOriginalRequest(request, account: plan.account, sourceID: plan.mediaSourceID))
        request = plan.request
        request.setValue("bytes=0-10", forHTTPHeaderField: "Range")
        #expect(!DownloadValidation.isOriginalRequest(request, account: plan.account, sourceID: plan.mediaSourceID))
        request = plan.request
        request.url = plan.request.url?.appending(queryItems: [.init(name: "api_key", value: "key")])
        #expect(!DownloadValidation.isOriginalRequest(request, account: plan.account, sourceID: plan.mediaSourceID))
        #expect(!DownloadValidation.isOriginalRequest(plan.request,
            account: .init(server: URL(string: "https://different.example.test")!, userID: "A"),
            sourceID: plan.mediaSourceID))
    }

    @Test func remoteDeliveryRequiresCredentialFreeHTTPSGET() throws {
        let plan = Self.plan(delivery: .authorizedRemote)
        #expect(DownloadValidation.isValidRequest(plan.request, account: plan.account, sourceID: plan.mediaSourceID,
                                                  delivery: .authorizedRemote))
        #expect(!DownloadValidation.isValidRequest(plan.request, account: plan.account, sourceID: plan.mediaSourceID,
                                                   delivery: .serverFile))
        for url in ["http://media.example.test/video.mkv",
                    "https://name:password@media.example.test/video.mkv",
                    "https://media.example.test/video.mkv#fragment",
                    "file:///tmp/video.mkv"] {
            var invalid = plan.request
            invalid.url = URL(string: url)
            #expect(!DownloadValidation.isAuthorizedRemoteRequest(invalid))
        }
        for header in ["Authorization", "Cookie", "Proxy-Authorization", "X-Emby-Token", "X-MediaBrowser-Token"] {
            var invalid = plan.request
            invalid.setValue("do-not-forward", forHTTPHeaderField: header)
            #expect(!DownloadValidation.isAuthorizedRemoteRequest(invalid))
            #expect(!DownloadValidation.isAuthorizedRemoteRequest(invalid, allowRange: true))
        }
        var withRange = plan.request
        withRange.setValue("bytes=32-", forHTTPHeaderField: "Range")
        #expect(!DownloadValidation.isAuthorizedRemoteRequest(withRange))
        #expect(DownloadValidation.isAuthorizedRemoteRequest(withRange, allowRange: true))
        var withBody = plan.request
        withBody.httpBody = Data([0, 1, 2])
        #expect(!DownloadValidation.isAuthorizedRemoteRequest(withBody))
        var post = plan.request
        post.httpMethod = "POST"
        #expect(!DownloadValidation.isAuthorizedRemoteRequest(post))
    }

    @Test func remoteFinalResponseMustBeHTTPSAndComplete() throws {
        let plan = Self.plan(delivery: .authorizedRemote)
        let finalURL = try #require(URL(string: "https://cdn.example.test/media.mkv"))
        #expect(DownloadValidation.isValidResponseURL(finalURL, account: plan.account, delivery: .authorizedRemote))
        #expect(!DownloadValidation.isValidResponseURL(finalURL, account: plan.account, delivery: .serverFile))
        #expect(!DownloadValidation.isValidResponseURL(
            try #require(URL(string: "http://cdn.example.test/media.mkv")), account: plan.account, delivery: .authorizedRemote))
        let response = try #require(HTTPURLResponse(url: finalURL, statusCode: 200, httpVersion: "HTTP/1.1",
                                                    headerFields: ["Content-Type": "video/x-matroska", "Content-Length": "64"]))
        try DownloadValidation.validate(response: response, fileSize: 64, expectedBytes: 64, delivery: .authorizedRemote)
        #expect(throws: DownloadError.wrongSize) {
            try DownloadValidation.validate(response: response, fileSize: 63, expectedBytes: 64, delivery: .authorizedRemote)
        }
        #expect(throws: DownloadError.invalidResponse) {
            try DownloadValidation.validate(response: response, fileSize: 64, expectedBytes: nil, delivery: .authorizedRemote)
        }
        let playlist = try #require(HTTPURLResponse(url: finalURL, statusCode: 200, httpVersion: "HTTP/1.1",
                                                   headerFields: ["Content-Type": "application/vnd.apple.mpegurl", "Content-Length": "64"]))
        #expect(throws: DownloadError.invalidResponse) {
            try DownloadValidation.validate(response: playlist, fileSize: 64, expectedBytes: 64, delivery: .authorizedRemote)
        }
    }

    @MainActor
    @Test func remoteManifestOmitsSignedURLAndChangesInvalidateResumeIdentity() throws {
        let plan = Self.plan(delivery: .authorizedRemote)
        var record = DownloadRecord(plan: plan)
        record.credentialDigest = DownloadManager.credentialDigest(plan.request)
        let original = try #require(record.credentialDigest)
        let bytes = try JSONEncoder().encode(record)
        let json = try #require(String(data: bytes, encoding: .utf8))
        #expect(!json.contains("signed-value-never-save"))
        #expect(!json.contains("media.example.test"))
        let reopened = try JSONDecoder().decode(DownloadRecord.self, from: bytes)
        #expect(reopened.delivery == .authorizedRemote)
        #expect(reopened.credentialDigest == original)

        var refreshed = plan.request
        refreshed.url = URL(string: "https://media.example.test/video.mkv?signature=refreshed")
        #expect(DownloadManager.credentialDigest(refreshed) != original)

        let oldRecord = DownloadRecord(plan: Self.plan())
        let oldBytes = try JSONEncoder().encode(oldRecord)
        var oldJSON = try #require(JSONSerialization.jsonObject(with: oldBytes) as? [String: Any])
        oldJSON.removeValue(forKey: "delivery")
        let oldManifest = try JSONSerialization.data(withJSONObject: oldJSON)
        #expect(try JSONDecoder().decode(DownloadRecord.self, from: oldManifest).delivery == .serverFile)
    }

    @MainActor
    @Test func remoteDownloadCannotStartWithoutKnownFullSize() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let manager = DownloadManager(directory: directory, configuration: .ephemeral)
        manager.activate(account: Self.account)
        let unknown = Self.plan(size: nil, delivery: .authorizedRemote)
        #expect(throws: DownloadError.invalidRequest) {
            try manager.enqueue(unknown)
        }
        #expect(manager.records.isEmpty)
    }

    @Test func filePublicationRequiresFullLengthAndSuccessfulHTTPVideoResponse() throws {
        let url = Self.account.server
        func response(_ status: Int, _ headers: [String: String] = [:]) throws -> HTTPURLResponse {
            try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers))
        }
        let complete = try response(200, ["Content-Type": "video/x-matroska", "Content-Length": "64"])
        try DownloadValidation.validate(response: complete, fileSize: 64, expectedBytes: 64)
        #expect(throws: DownloadError.wrongSize) {
            try DownloadValidation.validate(response: complete, fileSize: 63, expectedBytes: 64)
        }
        #expect(throws: DownloadError.wrongSize) {
            try DownloadValidation.validate(response: complete, fileSize: 63, expectedBytes: nil)
        }
        #expect(throws: DownloadError.emptyFile) {
            try DownloadValidation.validate(response: complete, fileSize: 0, expectedBytes: nil)
        }
        let resumed = try response(206, ["Content-Range": "bytes 32-63/64", "Content-Length": "32"])
        try DownloadValidation.validate(response: resumed, fileSize: 64, expectedBytes: 64)
        #expect(throws: DownloadError.wrongSize) {
            try DownloadValidation.validate(response: resumed, fileSize: 32, expectedBytes: nil)
        }
        let bad = try response(206, ["Content-Range": "bytes 32-63/*"])
        #expect(throws: DownloadError.wrongSize) {
            try DownloadValidation.validate(response: bad, fileSize: 64, expectedBytes: 64)
        }
        let incompleteRange = try response(206, ["Content-Range": "bytes 32-62/64"])
        #expect(throws: DownloadError.wrongSize) {
            try DownloadValidation.validate(response: incompleteRange, fileSize: 64, expectedBytes: 64)
        }
        let denied = try response(403)
        #expect(throws: DownloadError.unauthorized) {
            try DownloadValidation.validate(response: denied, fileSize: 64, expectedBytes: 64)
        }
        let html = try response(200, ["Content-Type": "text/html"])
        #expect(throws: DownloadError.invalidResponse) {
            try DownloadValidation.validate(response: html, fileSize: 64, expectedBytes: 64)
        }
        let serverError = try response(503)
        #expect(throws: DownloadError.serverStatus(503)) {
            try DownloadValidation.validate(response: serverError, fileSize: 64, expectedBytes: 64)
        }
    }

    @Test func manifestContainsNoRequestCredentialsOrRemoteArtworkAndUsesSafePaths() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = DownloadStorage(root: directory)
        try store.prepare()
        let record = DownloadRecord(plan: Self.plan(container: "../unsafe"))
        try store.prepareRecord(record.id)
        try store.save([record])
        #expect(try store.load() == [record])
        let json = try String(contentsOf: directory.appending(path: "manifest-v1.json"), encoding: .utf8)
        #expect(!json.contains("test-credential-never-save"))
        #expect(!json.contains("secret-never-save"))
        #expect(record.item.poster == nil)
        #expect(record.chapters.first?.imageURL == nil)
        #expect(store.mediaURL(record).lastPathComponent == "media.video")
        #expect(store.mediaURL(record).deletingLastPathComponent() == store.folder(for: record.id))
        try store.storeResume(Data("opaque".utf8), for: record)
        #expect(store.loadResume(record) == Data("opaque".utf8))
        #expect(!(try String(contentsOf: directory.appending(path: "manifest-v1.json"), encoding: .utf8)).contains("opaque"))
        try store.storeResume(nil, for: record)
        #expect(store.loadResume(record) == nil)
    }

    @MainActor
    @Test func readyFilesRecoverAcrossRelaunchRemainAccountPrivateAndPersistProgress() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = DownloadStorage(root: directory)
        try store.prepare()
        var record = DownloadRecord(plan: Self.plan())
        // A crash after moving a verified file but before manifest commit.
        record.state = .transferring
        record.attempt = UUID()
        try store.prepareRecord(record.id)
        try Data(repeating: 42, count: 64).write(to: store.mediaURL(record))
        record.posterAvailable = true
        try Data("poster".utf8).write(to: store.posterURL(record))
        record.subtitles = [.init(streamIndex: 2, language: "en", title: "English", codec: "webvtt",
                                  isForced: false, isDefault: true)]
        try Data("WEBVTT\n".utf8).write(to: store.subtitleURL(record, index: 2))
        try store.save([record])

        let manager = DownloadManager(directory: directory, configuration: .ephemeral)
        #expect(manager.records.isEmpty)
        #expect(manager.localURL(for: record.id) == nil)
        manager.activate(account: record.account)
        #expect(manager.records.first?.state == .ready)
        #expect(manager.localURL(for: record.id)?.isFileURL == true)
        #expect(manager.artworkURL(for: record.id)?.isFileURL == true)
        let playback = try #require(manager.localPlaybackSession(for: record.id))
        #expect(playback.url.isFileURL)
        #expect(playback.httpHeaders.isEmpty)
        #expect(playback.playSessionID == nil)
        #expect(playback.startSeconds == 42)
        #expect(playback.chapters.allSatisfy { $0.imageURL == nil })
        #expect(playback.externalSubtitles.first?.url.isFileURL == true)
        manager.saveProgress(id: record.id, position: 123, played: false)
        #expect(manager.localPlaybackSession(for: record.id)?.startSeconds == 123)
        let update = try #require(manager.pendingProgressRecords.first?.lastPlayedAt)
        manager.saveProgress(id: record.id, position: 124, played: false)
        manager.markProgressSynced(id: record.id, playedAt: update)
        #expect(manager.pendingProgressRecords.count == 1)
        let latest = try #require(manager.pendingProgressRecords.first?.lastPlayedAt)
        manager.markProgressSynced(id: record.id, playedAt: latest)
        #expect(manager.pendingProgressRecords.isEmpty)
        #expect(try store.load().first?.positionSeconds == 124)

        manager.activate(account: .init(server: record.account.server, userID: "B"))
        #expect(manager.records.isEmpty)
        #expect(manager.localURL(for: record.id) == nil)
        manager.remove(record.id)
        #expect(FileManager.default.fileExists(atPath: store.mediaURL(record).path))
        manager.activate(account: record.account)
        #expect(manager.records.first?.state == .ready)
        manager.remove(record.id)
        #expect(manager.records.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: store.folder(for: record.id).path))
        #expect(try store.load().isEmpty)
    }

    @MainActor
    @Test func missingReadyFileIsNotPlayableAndUnreadableManifestIsNotOverwritten() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = DownloadStorage(root: directory)
        try store.prepare()
        var record = DownloadRecord(plan: Self.plan())
        record.state = .ready
        record.receivedBytes = 64
        try store.save([record])
        let manager = DownloadManager(directory: directory, configuration: .ephemeral)
        manager.activate(account: record.account)
        #expect(manager.records.first?.state == .failed)
        #expect(manager.localURL(for: record.id) == nil)

        let brokenDirectory = directory.appending(path: "broken")
        try FileManager.default.createDirectory(at: brokenDirectory, withIntermediateDirectories: true)
        let manifestURL = brokenDirectory.appending(path: "manifest-v1.json")
        let corrupt = Data("broken manifest".utf8)
        try corrupt.write(to: manifestURL)
        let broken = DownloadManager(directory: brokenDirectory, configuration: .ephemeral)
        broken.activate(account: record.account)
        #expect(throws: DownloadError.unavailableStorage) {
            try broken.enqueue(Self.plan())
        }
        #expect(try Data(contentsOf: manifestURL) == corrupt)
    }

    @MainActor
    @Test func recoveredQueuedJobCanResumeAndUnreferencedFolderIsRemoved() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = DownloadStorage(root: directory)
        try store.prepare()
        let record = DownloadRecord(plan: Self.plan())
        try store.prepareRecord(record.id)
        try store.save([record])

        let orphan = UUID()
        try store.prepareRecord(orphan)
        let other = directory.appending(path: "unrelated")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)

        let manager = DownloadManager(directory: directory, configuration: .ephemeral)
        manager.activate(account: record.account)
        #expect(manager.records.first?.state == .waiting)
        #expect(manager.canResume(record.id))
        #expect(!FileManager.default.fileExists(atPath: store.folder(for: orphan).path))
        #expect(FileManager.default.fileExists(atPath: other.path))
        #expect(FileManager.default.fileExists(atPath: store.folder(for: record.id).path))
    }

    @MainActor
    @Test func coldSignInCancelsUnmatchedRestoredJobs() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = DownloadStorage(root: directory)
        try store.prepare()
        var record = DownloadRecord(plan: Self.plan())
        record.state = .transferring
        record.attempt = UUID()
        try store.save([record])
        let manager = DownloadManager(directory: directory, configuration: .ephemeral)
        manager.activate(account: .init(server: record.account.server, userID: "B"))
        #expect(manager.records.isEmpty)
        #expect(try store.load().first?.state == .paused)
        manager.activate(account: record.account)
        #expect(manager.records.first?.state == .paused)
    }

    @Test func artworkSidecarValidationAllowsPublicHTTPSAndRejectsOffOriginCredentials() throws {
        let server = Self.account.server

        // Same-origin Jellyfin artwork with Authorization is allowed.
        var jellyfinArtwork = URLRequest(url: server.appending(path: "Items/1/Images/Primary"))
        jellyfinArtwork.setValue("Token secret", forHTTPHeaderField: "Authorization")
        #expect(DownloadManager.isAllowedArtworkRequest(jellyfinArtwork, server: server))

        // Off-origin credential-free HTTPS artwork (TMDB / Metahub) is allowed.
        var tmdbPoster = URLRequest(url: try #require(URL(string: "https://image.tmdb.org/t/p/w500/poster.jpg")))
        tmdbPoster.httpShouldHandleCookies = false
        #expect(DownloadManager.isAllowedArtworkRequest(tmdbPoster, server: server))

        // Off-origin artwork with any credential header is rejected.
        for header in ["Authorization", "authorization", "Cookie", "Proxy-Authorization", "X-Emby-Token", "X-MediaBrowser-Token"] {
            var leaked = tmdbPoster
            leaked.setValue("Token secret", forHTTPHeaderField: header)
            #expect(!DownloadManager.isAllowedArtworkRequest(leaked, server: server))
        }

        // Off-origin HTTP, userinfo, fragment or non-GET are rejected.
        for bad in [
            "http://image.tmdb.org/t/p/w500/poster.jpg",
            "https://user:pass@image.tmdb.org/t/p/w500/poster.jpg",
            "https://image.tmdb.org/t/p/w500/poster.jpg#frag",
        ] {
            let req = URLRequest(url: try #require(URL(string: bad)))
            #expect(!DownloadManager.isAllowedArtworkRequest(req, server: server))
        }
        var post = tmdbPoster
        post.httpMethod = "POST"
        #expect(!DownloadManager.isAllowedArtworkRequest(post, server: server))
    }

    @MainActor
    @Test func fetchSidecarsDownloadsPublicHTTPSArtworkAndRejectsOffOriginCredentialsAndSubtitles() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        SidecarFixtureProtocol.reset()
        defer { SidecarFixtureProtocol.reset() }

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SidecarFixtureProtocol.self]
        let manager = DownloadManager(directory: directory, configuration: config)
        manager.activate(account: Self.account)

        let mediaRequest = Self.plan().request
        var publicPoster = URLRequest(url: try #require(URL(string: "https://image.tmdb.org/t/p/w500/poster.jpg")))
        publicPoster.httpShouldHandleCookies = false
        var leakedBackdrop = URLRequest(url: try #require(URL(string: "https://image.tmdb.org/t/p/original/backdrop.jpg")))
        leakedBackdrop.setValue("Token secret", forHTTPHeaderField: "Authorization")
        let insecureLogo = URLRequest(url: try #require(URL(string: "http://image.tmdb.org/t/p/w500/logo.png")))

        var offOriginSubtitle = URLRequest(url: try #require(URL(string: "https://subtitles.example.test/sub.vtt")))
        offOriginSubtitle.httpShouldHandleCookies = false
        var sameOriginSubtitle = URLRequest(url: Self.account.server.appending(path: "Videos/item/\(Self.source)/Subtitles/2/Stream.vtt"))
        sameOriginSubtitle.setValue("Token test-credential-never-save", forHTTPHeaderField: "Authorization")

        let plan = JellyfinDownloadPlan(
            account: Self.account,
            item: MediaItem(id: "item-sidecar", kind: .movie, name: "Sidecar Test"),
            mediaSourceID: Self.source,
            container: "mkv",
            technicalLine: "HEVC",
            expectedBytes: 64,
            durationSeconds: 600,
            streams: [.init(index: 0, kind: .video, codec: "hevc")],
            chapters: [],
            request: mediaRequest,
            artworkRequests: [
                .poster: publicPoster,
                .backdrop: leakedBackdrop,
                .logo: insecureLogo,
            ],
            subtitleRequests: [
                DownloadSubtitlePlan(streamIndex: 1, language: "eng", title: "Off-origin", codec: "webvtt",
                                     isForced: false, isDefault: false, request: offOriginSubtitle),
                DownloadSubtitlePlan(streamIndex: 2, language: "eng", title: "Same-origin", codec: "webvtt",
                                     isForced: false, isDefault: true, request: sameOriginSubtitle),
            ],
            delivery: .serverFile
        )

        try manager.enqueue(plan)
        let recordID = try #require(manager.records.first?.id)

        // Wait for media + sidecar tasks to settle.
        let deadline = ContinuousClock.now + .seconds(5)
        while ContinuousClock.now < deadline {
            if manager.records.first?.state == .ready,
               manager.artworkURL(for: recordID, kind: .poster) != nil,
               manager.localPlaybackSession(for: recordID)?.externalSubtitles.count == 1 {
                break
            }
            try await Task.sleep(for: .milliseconds(25))
        }

        #expect(manager.artworkURL(for: recordID, kind: .poster)?.isFileURL == true)
        #expect(manager.artworkURL(for: recordID, kind: .backdrop) == nil)
        #expect(manager.artworkURL(for: recordID, kind: .logo) == nil)
        let savedSubtitles = manager.localPlaybackSession(for: recordID)?.externalSubtitles ?? []
        #expect(savedSubtitles.map(\.streamIndex) == [2])

        let requestedURLs = SidecarFixtureProtocol.requestedURLs()
        #expect(requestedURLs.contains("https://image.tmdb.org/t/p/w500/poster.jpg"))
        #expect(!requestedURLs.contains("https://image.tmdb.org/t/p/original/backdrop.jpg"))
        #expect(!requestedURLs.contains("http://image.tmdb.org/t/p/w500/logo.png"))
        #expect(!requestedURLs.contains("https://subtitles.example.test/sub.vtt"))
    }

    private final class SidecarFixtureProtocol: URLProtocol, @unchecked Sendable {
        private static let lock = NSLock()
        private nonisolated(unsafe) static var seen: [String] = []

        static func reset() {
            lock.withLock { seen.removeAll() }
        }

        static func requestedURLs() -> [String] {
            lock.withLock { seen }
        }

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func stopLoading() {}

        override func startLoading() {
            guard let url = request.url else {
                client?.urlProtocol(self, didFailWithError: URLError(.badURL))
                return
            }
            Self.lock.withLock { Self.seen.append(url.absoluteString) }
            let body: Data
            let mime: String
            if url.path().hasSuffix("/Download") {
                body = Data(repeating: 0x42, count: 64)
                mime = "video/x-matroska"
            } else if url.path().hasSuffix(".vtt") {
                body = Data("WEBVTT\n\n00:00:00.000 --> 00:00:01.000\nHello\n".utf8)
                mime = "text/vtt"
            } else {
                // Minimal valid PNG signature + payload.
                body = Data([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0x00, 0x00])
                mime = "image/png"
            }
            let response = HTTPURLResponse(
                url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": mime, "Content-Length": "\(body.count)"]
            )!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: body)
            client?.urlProtocolDidFinishLoading(self)
        }
    }
}
