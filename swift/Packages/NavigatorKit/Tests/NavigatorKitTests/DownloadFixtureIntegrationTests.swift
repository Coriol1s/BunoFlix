import CryptoKit
import Foundation
import JellyfinAPI
@testable import NavigatorKit
import Testing

/// Real HTTP and Foundation transfer callbacks against the local synthetic server.
/// Run apple/scripts/download-fixture.py first, then set NAVIGATOR_DOWNLOAD_FIXTURE.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["NAVIGATOR_DOWNLOAD_FIXTURE"] != nil))
@MainActor
struct DownloadFixtureIntegrationTests {
    private let primary = "22222222222222222222222222222222"
    private let alternate = "33333333333333333333333333333333"

    @Test func selectedVersionPausesResumesAndReopensWithoutNetwork() async throws {
        let address = try #require(ProcessInfo.processInfo.environment["NAVIGATOR_DOWNLOAD_FIXTURE"])
        let fixtureURL = try #require(URL(string: address))
        try #require(fixtureURL.host() == "127.0.0.1" || fixtureURL.host() == "localhost")
        let session = try await JellyfinService.signIn(
            address: address, username: "fixture", password: "", deviceID: "navigator-download-test",
            clientInfo: .init(name: "Navigator", version: "test", deviceName: "download fixture")
        )
        let service = JellyfinService(session: session, clientInfo: .init(
            name: "Navigator", version: "test", deviceName: "download fixture"
        ))
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }

        let item = try await service.loadItem(id: primary)
        let plan = try await service.downloadPlan(for: item, mediaSourceID: alternate)
        #expect(plan.mediaSourceID == alternate)
        #expect(plan.request.url?.path == "/Items/\(alternate)/Download")
        let expectedSize = try #require(plan.expectedBytes)

        // A strong server validator with the synthetic fixture's known hash.
        var head = plan.request
        head.httpMethod = "HEAD"
        let (_, response) = try await URLSession.shared.data(for: head)
        let http = try #require(response as? HTTPURLResponse)
        #expect(http.statusCode == 200)
        let expectedHash = try #require(http.value(forHTTPHeaderField: "ETag")).trimmingCharacters(in: CharacterSet(charactersIn: "\""))

        let manager = DownloadManager(directory: root, configuration: .ephemeral)
        manager.activate(account: service.downloadAccount)
        try manager.enqueue(plan)
        let id = try #require(manager.records.first?.id)
        try await wait("transfer started") {
            (manager.records.first?.receivedBytes ?? 0) >= 64 * 1024
        }
        #expect(manager.localURL(for: id) == nil)
        manager.pause(id)
        try await wait("transfer paused") { manager.records.first?.state == .paused }
        // Let the native cancellation callback deliver its opaque resume data.
        try await Task.sleep(for: .milliseconds(400))
        let record = try #require(manager.records.first)
        let request = try await service.downloadRequest(for: record)
        try manager.resume(id, request: request)
        try await wait("download ready", timeout: .seconds(45)) {
            manager.records.first?.state == .ready
        }
        try await wait("offline artwork and subtitle") {
            manager.artworkURL(for: id) != nil &&
                manager.localPlaybackSession(for: id)?.externalSubtitles.count == 1
        }

        let file = try #require(manager.localURL(for: id))
        let data = try Data(contentsOf: file, options: .mappedIfSafe)
        #expect(Int64(data.count) == expectedSize)
        let actualHash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        #expect(actualHash == expectedHash)

        let subtitle = try #require(manager.localPlaybackSession(for: id)?.externalSubtitles.first)
        #expect(subtitle.url.isFileURL)
        #expect(try String(contentsOf: subtitle.url, encoding: .utf8).contains("Offline subtitle fixture"))
        manager.saveProgress(id: id, position: 7, played: false)

        // Reopen from disk without asking Jellyfin for a playback session.
        manager.activate(account: nil)
        #expect(manager.records.isEmpty)
        #expect(manager.localURL(for: id) == nil)
        let reopened = DownloadManager(directory: root, configuration: .ephemeral)
        reopened.activate(account: service.downloadAccount)
        let playback = try #require(reopened.localPlaybackSession(for: id))
        #expect(playback.url.isFileURL)
        #expect(playback.httpHeaders.isEmpty)
        #expect(playback.playSessionID == nil)
        #expect(playback.startSeconds == 7)
        #expect(playback.mediaSourceID == alternate)
        #expect(reopened.artworkURL(for: id)?.isFileURL == true)

        // Reconcile a local position, then verify that a newer remote
        // playback is not overwritten by an older offline update.
        let pending = try #require(reopened.pendingProgressRecords.first)
        let playedAt = try #require(pending.lastPlayedAt)
        try await service.syncDownloadProgress(pending)
        reopened.markProgressSynced(id: id, playedAt: playedAt)
        #expect(reopened.pendingProgressRecords.isEmpty)
        #expect(try await service.loadItem(id: primary).playbackPositionTicks == PlaybackTicks.ticks(7))

        reopened.saveProgress(id: id, position: 8, played: false)
        let newer = Date().addingTimeInterval(60)
        _ = try await service.client.send(Paths.updateItemUserData(
            itemID: primary, userID: service.session.userID,
            .init(lastPlayedDate: newer, playbackPositionTicks: PlaybackTicks.ticks(11))
        ))
        try await service.syncDownloadProgress(try #require(reopened.pendingProgressRecords.first))
        #expect(try await service.loadItem(id: primary).playbackPositionTicks == PlaybackTicks.ticks(11))
        // Reset the synthetic fixture so the test can run again.
        _ = try await service.client.send(Paths.updateItemUserData(
            itemID: primary, userID: service.session.userID,
            .init(lastPlayedDate: .distantPast, playbackPositionTicks: 0)
        ))
        reopened.remove(id)
        #expect(reopened.records.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    private func wait(_ description: String, timeout: Duration = .seconds(10),
                      until predicate: @escaping @MainActor () -> Bool) async throws {
        let deadline = ContinuousClock.now + timeout
        while !predicate() {
            guard ContinuousClock.now < deadline else {
                Issue.record("Timed out waiting for \(description)")
                throw FixtureTimeout()
            }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    private struct FixtureTimeout: Error { }
}
