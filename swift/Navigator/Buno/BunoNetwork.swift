import Foundation
import NavigatorKit
import Network

/// VPN/Funnel failover, LiveContainer session backup/restore, and automatic
/// Seerr API-key connection from synced `BunoConfig`.
@MainActor
final class BunoNetwork {
    static let shared = BunoNetwork()

    private static let sessionBackupKey = "jellyfinSession"
    private var monitor: NWPathMonitor?
    private weak var appModel: AppModel?
    private weak var seerrAccount: SeerrAccount?
    private var started = false

    private init() {}

    /// Restores a backed-up Jellyfin session when LiveContainer's Keychain
    /// comes back empty on launch.
    func restoreIfNeeded(model: AppModel) {
        if let active = model.service?.session {
            backupSession(active)
            return
        }
        guard model.phase == .signedOut else { return }
        let raw = BunoKeychain.read(Self.sessionBackupKey)
        if !raw.isEmpty,
           let session = try? JSONDecoder().decode(StoredSession.self, from: Data(raw.utf8)) {
            model.restoreSession(session)
            return
        }
        let cfg = BunoConfig.shared
        guard !cfg.autoUser.bunoTrim.isEmpty, !cfg.jellyfinCandidates.isEmpty else { return }
        Task { @MainActor [weak self] in
            await self?.autoSignIn(model: model)
        }
    }

    func autoSignIn(model: AppModel) async {
        guard model.phase == .signedOut else { return }
        let cfg = BunoConfig.shared
        let user = cfg.autoUser.bunoTrim
        let pass = cfg.autoPass
        let candidates = cfg.jellyfinCandidates
        guard !user.isEmpty, !candidates.isEmpty else { return }
        let addr = await Self.firstReachable(candidates, path: "/System/Info/Public", timeout: 4) ?? candidates.first!
        try? await model.signIn(address: addr, username: user, password: pass)
        backupSession(model.service?.session)
    }

    func backupSession(_ session: StoredSession?) {
        guard let session, let data = try? JSONEncoder().encode(session) else { return }
        BunoKeychain.write(Self.sessionBackupKey, String(decoding: data, as: UTF8.self))
    }

    func clearSessionBackup() {
        BunoKeychain.write(Self.sessionBackupKey, "")
    }

    /// Starts path monitoring, runs Jellyfin VPN/Funnel failover, pulls
    /// `BunoConfig`, syncs keys into Navigator metadata & Seerr.
    func start(model: AppModel, seerr: SeerrAccount) async {
        appModel = model
        seerrAccount = seerr
        if let jf = model.buno {
            BunoConfig.shared.jellyfin = jf
            BunoTaste.shared.jellyfin = jf
            BunoRanker.shared.jellyfin = jf
            BunoMoonbase.shared.jellyfin = jf
            backupSession(model.service?.session)
            await BunoConfig.shared.pull()
            await checkFailover(model: model)
            await BunoMoonbase.shared.ping(jellyfin: jf)
            await syncMetadataKey(model: model)
        }
        await autoConnectSeerr(seerr: seerr)
        startMonitorIfNeeded()
    }

    private func syncMetadataKey(model: AppModel) async {
        let key = BunoConfig.shared.tmdbKey.bunoTrim
        guard !key.isEmpty,
              model.metadataSettings.status == .ready,
              model.metadataSettings.preferences.tmdbToken == nil else { return }
        let cur = model.metadataSettings.preferences
        let updated = MetadataPreferences(provider: cur.provider, tmdbToken: key, mdbListKey: cur.mdbListKey)
        try? await model.metadataSettings.save(updated)
    }

    func checkFailover(model: AppModel) async {
        let candidates = BunoConfig.shared.jellyfinCandidates
        guard candidates.count >= 1, model.service != nil else { return }
        guard let winner = await Self.firstReachable(candidates, path: "/System/Info/Public", timeout: 4),
              let url = URL(string: winner) else { return }
        if model.service?.session.server != url {
            model.updateServerURL(url)
            backupSession(model.service?.session)
        }
    }

    func autoConnectSeerr(seerr: SeerrAccount) async {
        guard seerr.session == nil else { return }
        let key = BunoConfig.shared.seerrApiKey.bunoTrim
        let candidates = BunoConfig.shared.seerrCandidates
        guard !key.isEmpty, !candidates.isEmpty else { return }
        guard let winner = await Self.firstReachable(candidates, path: "/api/v1/status", timeout: 5) else { return }
        try? await seerr.connect(.key(server: winner, apiKey: key))
    }

    private func startMonitorIfNeeded() {
        guard !started else { return }
        started = true
        let mon = NWPathMonitor()
        mon.pathUpdateHandler = { [weak self] path in
            guard path.status == .satisfied else { return }
            Task { @MainActor [weak self] in
                guard let self, let model = self.appModel else { return }
                await self.checkFailover(model: model)
                if let seerr = self.seerrAccount { await self.autoConnectSeerr(seerr: seerr) }
            }
        }
        mon.start(queue: DispatchQueue(label: "com.coriolis.bunoflix.net"))
        monitor = mon
    }

    /// Probes candidate base URLs concurrently and returns the first that
    /// responds with HTTP 200..<500.
    static func firstReachable(_ candidates: [String], path: String, timeout: TimeInterval = 4) async -> String? {
        let clean = candidates.map(BunoConfig.trimURL).filter { !$0.isEmpty }
        guard !clean.isEmpty else { return nil }
        return await withTaskGroup(of: (String, Bool).self) { group in
            for base in clean {
                guard let url = BunoHTTP.url(base, path) else { continue }
                let req = BunoHTTP.request(url, timeout: timeout)
                group.addTask {
                    let res = await BunoHTTP.send(req)
                    let ok = res.map { (200..<500).contains($0.status) } ?? false
                    return (base, ok)
                }
            }
            for await (base, ok) in group where ok {
                group.cancelAll()
                return base
            }
            return nil
        }
    }

    /// Measures reachability and latency in milliseconds for the health screen.
    static func probeLatency(_ base: String, path: String, headers: [String: String] = [:], timeout: TimeInterval = 5) async -> (ok: Bool, status: Int, ms: Int) {
        let trimmed = BunoConfig.trimURL(base)
        guard !trimmed.isEmpty, let url = BunoHTTP.url(trimmed, path) else { return (false, 0, 0) }
        let start = Date()
        let res = await BunoHTTP.send(BunoHTTP.request(url, headers: headers, timeout: timeout))
        let ms = Int(Date().timeIntervalSince(start) * 1000)
        guard let res else { return (false, 0, ms) }
        return ((200..<500).contains(res.status), res.status, ms)
    }
}
