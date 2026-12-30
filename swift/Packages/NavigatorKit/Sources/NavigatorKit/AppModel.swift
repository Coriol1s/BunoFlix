import Foundation
import Observation

/// App-wide state: the session and Home content. Views read it from the
/// environment; it owns all network work.
@MainActor
@Observable
public final class AppModel {
    public enum Phase: Equatable {
        case launching
        case signedOut
        case signedIn
    }

    public enum HomeState: Equatable {
        case idle
        case loading
        case loaded(HomeContent)
        case failed(String)
    }

    public private(set) var phase: Phase = .launching
    public private(set) var homeState: HomeState = .idle
    public private(set) var service: JellyfinService?
    /// The signed-in user's name and picture tag, read once per session.
    /// Nil while it loads, when signed out, or when the server did not answer.
    public private(set) var account: AccountProfile?
    /// Goes up each time the player closes and its last progress report is
    /// sent, so open title pages can reload what Play continues.
    public private(set) var watchProgressRevision = 0

    public let metadataSettings = MetadataSettings()
    /// Skip segment actions, online skip timings and the still watching check.
    public let playbackPreferences = PlaybackPreferences()

    /// Signed in, Home's discovery rows show only titles in the library
    /// (the mobile store build's Home). Off, they show every title, and the
    /// ones the library lacks open the provider's title page.
    public var homeLibraryOnly: Bool {
        didSet {
            guard homeLibraryOnly != oldValue else { return }
            defaults.set(homeLibraryOnly, forKey: Self.homeLibraryOnlyKey)
            if service != nil { reloadHome() }
        }
    }

    public static let homeLibraryOnlyKey = "navigator.home.libraryOnly"
    /// The Home on screen: the library's, or Nuvio mode's.
    public var homeStore: HomeStore { nuvioMode ? nuvioHome : libraryHome }
    private var libraryHome = HomeStore()
    private var nuvioHome = HomeStore(isNuvio: true)
    /// BunoFlix: the app shows Nuvio mode. Both Homes stay, so switching
    /// back and forth keeps what each had.
    public var nuvioMode = false

    private let keychain: KeychainStore
    private let clientInfo: JellyfinService.ClientInfo
    private let defaults: UserDefaults

    public init(keychain: KeychainStore = KeychainStore(), clientInfo: JellyfinService.ClientInfo, defaults: UserDefaults = .standard) {
        self.keychain = keychain
        self.clientInfo = clientInfo
        self.defaults = defaults
        homeLibraryOnly = defaults.object(forKey: Self.homeLibraryOnlyKey) as? Bool ?? true
        // A new provider or token changes the titles, so Home loads them again
        // under the new revision instead of showing the old provider's cache.
        metadataSettings.onTitleRevisionChange = { [weak self] in
            self?.reloadHome()
            self?.reloadNuvioHome()
        }
    }

    /// A stable per-install device ID. Jellyfin uses it to manage sessions.
    var deviceID: String {
        if let id = defaults.string(forKey: "navigator.deviceID") { return id }
        let id = UUID().uuidString
        defaults.set(id, forKey: "navigator.deviceID")
        return id
    }

    public func restore() {
        guard phase == .launching else { return }
        metadataSettings.restore()
        reloadNuvioHome()
        if let session = try? keychain.load() {
            service = JellyfinService(session: session, clientInfo: clientInfo)
            libraryHome = makeHomeStore(library: service)
            phase = .signedIn
            loadAccount()
        } else {
            libraryHome = makeHomeStore(library: nil)
            phase = .signedOut
        }
    }

    /// Home reads titles through the selected provider and caches them under
    /// its title revision, as mobile keys its queries.
    private func makeHomeStore(library: JellyfinService?) -> HomeStore {
        HomeStore(library: library, metadata: metadataSettings.client,
                  titleRevision: metadataSettings.titleRevision,
                  includeNextUp: UserDefaults.standard.bool(forKey: "bunoflix.home.nextUp"), libraryOnly: homeLibraryOnly)
    }

    /// BunoFlix: rebuilds Home after a setting that changes what it loads.
    public func reloadHomeRows() { reloadHome() }

    /// Starts Nuvio mode's Home over, as for another profile.
    public func reloadNuvioHome() {
        nuvioHome.retire()
        nuvioHome = HomeStore(metadata: metadataSettings.client, titleRevision: metadataSettings.titleRevision, isNuvio: true)
    }

    private func reloadHome() {
        libraryHome.retire()
        libraryHome = makeHomeStore(library: service)
    }

    public func signIn(address: String, username: String, password: String) async throws {
        let session = try await JellyfinService.signIn(address: address, username: username, password: password, deviceID: deviceID, clientInfo: clientInfo)
        try adopt(session)
    }

    // MARK: Quick Connect

    /// The Jellyfin server behind what the user typed.
    public func resolveServer(address: String) async throws -> ResolvedServer {
        try await JellyfinService.resolveServer(address: address, deviceID: deviceID, clientInfo: clientInfo)
    }

    /// True when the server offers Quick Connect sign-in.
    public func isQuickConnectEnabled(on server: ResolvedServer) async -> Bool {
        await JellyfinService.isQuickConnectEnabled(on: server, deviceID: deviceID, clientInfo: clientInfo)
    }

    /// Gets a new code to show the user.
    public func initiateQuickConnect(on server: ResolvedServer) async throws -> QuickConnectCode {
        try await JellyfinService.initiateQuickConnect(on: server, deviceID: deviceID, clientInfo: clientInfo)
    }

    /// Waits until a signed-in device approves the code, then signs in and
    /// saves the session to the Keychain, as password sign-in does. Cancel
    /// the calling task to stop polling.
    public func signIn(with code: QuickConnectCode, on server: ResolvedServer, polling: QuickConnectPolling = .standard) async throws {
        let deviceID = deviceID
        let clientInfo = clientInfo
        try await polling.waitForApproval {
            try await JellyfinService.quickConnectState(code, on: server, deviceID: deviceID, clientInfo: clientInfo)
        }
        try Task.checkCancellation()
        let session = try await JellyfinService.authenticateWithQuickConnect(code, on: server, deviceID: deviceID, clientInfo: clientInfo)
        try Task.checkCancellation()
        try adopt(session)
    }

    /// Saves a new session and opens it.
    private func adopt(_ session: StoredSession) throws {
        try keychain.save(session)
        service = JellyfinService(session: session, clientInfo: clientInfo)
        libraryHome = makeHomeStore(library: service)
        homeState = .idle
        phase = .signedIn
        loadAccount()
    }

    /// BunoFlix: restores a backed-up session when LiveContainer's Keychain
    /// returns empty on launch.
    public func restoreSession(_ session: StoredSession) {
        guard phase == .signedOut else { return }
        try? adopt(session)
    }

    /// BunoFlix: switches the active Jellyfin server URL (e.g. VPN <-> Funnel
    /// failover) without signing the user out.
    public func updateServerURL(_ url: URL) {
        func norm(_ u: URL) -> String { u.absoluteString.lowercased().replacingOccurrences(of: #"/+$"#, with: "", options: .regularExpression) }
        guard var session = service?.session, norm(session.server) != norm(url) else { return }
        session.server = url
        try? keychain.save(session)
        service = JellyfinService(session: session, clientInfo: clientInfo)
        reloadHome()
    }

    /// Reads the user's picture tag once for this session. A failure keeps
    /// the letter avatar; the next launch tries again.
    /// BunoFlix: reads the profile again after the picture changes.
    public func refreshAccount() { loadAccount() }

    private func loadAccount() {
        guard let service else { return }
        account = nil
        Task {
            guard let profile = try? await service.loadAccountProfile(), self.service === service else { return }
            account = profile
        }
    }

    public func signOut() async {
        try? await signOutReportingFailure()
    }

    /// Signs out, or throws without signing out when the stored session
    /// cannot be removed, so Settings can say so.
    public func signOutReportingFailure() async throws {
        let current = service
        try keychain.delete()
        let previousHome = libraryHome
        service = nil
        account = nil
        libraryHome = makeHomeStore(library: nil)
        homeState = .idle
        phase = .signedOut
        await previousHome.clear()
        await current?.signOut()
    }

    /// Call after the player's final progress report reaches the server.
    public func watchProgressChanged() {
        watchProgressRevision += 1
    }

    public func loadHome(force: Bool = false) async {
        guard let service else { return }
        if case .loaded = homeState, !force { return }
        if case .idle = homeState { homeState = .loading }
        do {
            let content = try await service.loadHome()
            guard self.service === service else { return }
            homeState = .loaded(content)
        } catch is CancellationError {
            return
        } catch {
            guard self.service === service else { return }
            if case .loaded = homeState { return }
            homeState = .failed(error.localizedDescription)
        }
    }
}
