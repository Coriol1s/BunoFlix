import Foundation
import JellyfinAPI
@testable import NavigatorKit
import Testing

/// Opt-in, authenticated metadata/HEAD probe only. Never downloads the media
/// body or prints a signed URL or access token.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["NAVIGATOR_DOWNLOAD_PROBE_SERVER"] != nil))
struct DownloadServerProbeTests {
    @Test func resolvesAnAuthorizedOriginalFile() async throws {
        let env = ProcessInfo.processInfo.environment
        let server = try #require(env["NAVIGATOR_DOWNLOAD_PROBE_SERVER"])
        let username = try #require(env["NAVIGATOR_DOWNLOAD_PROBE_USERNAME"])
        let password = try #require(env["NAVIGATOR_DOWNLOAD_PROBE_PASSWORD"])
        let info = JellyfinService.ClientInfo(name: "Navigator", version: "0.1.0", deviceName: "Download probe")
        let session = try await JellyfinService.signIn(
            address: server, username: username, password: password,
            deviceID: UUID().uuidString, clientInfo: info
        )
        let service = JellyfinService(session: session, clientInfo: info)
        do {
            let items = try await service.loadRecent(.movie)
            let item = try #require(items.first)
            let versions = try await service.loadMediaSources(for: item)
            let candidates = versions.sources.filter { ($0.sizeBytes ?? 0) > 0 }.sorted {
                ($0.sizeBytes ?? 0) < ($1.sizeBytes ?? 0)
            }
            var resolved: JellyfinDownloadPlan?
            for source in candidates.prefix(3) {
                if let plan = try? await service.downloadPlan(for: item, mediaSourceID: source.id) {
                    resolved = plan
                    break
                }
            }
            try #require(resolved != nil)
            // No diagnostic may expose the signed URL or authentication header.
            if let resolved {
                let size = resolved.expectedBytes ?? 0
                let validRemote = resolved.delivery != .authorizedRemote ||
                    (resolved.request.url?.scheme == "https" && resolved.request.value(forHTTPHeaderField: "Authorization") == nil)
                #expect(validRemote)
                #expect(size > 0)
                print("Authorized original-file plan resolved; delivery: \(resolved.delivery.rawValue); bytes: \(size)")
            }
            await service.signOut()
        } catch {
            await service.signOut()
            // Avoid printing errors containing an authenticated URL.
            throw ProbeFailure()
        }
    }

    private struct ProbeFailure: Error {}
}
