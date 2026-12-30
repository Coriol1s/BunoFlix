import NavigatorKit
import NuvioKit
import SwiftUI

// parity: settings.liquid-glass
@main
struct NavigatorApp: App {
    @UIApplicationDelegateAdaptor(NavigatorAppDelegate.self) private var appDelegate
    @State private var model: AppModel
    @State private var settings: AppSettings
    @State private var haptics: HapticsService
    @State private var playback: PlaybackController
    @State private var router: AppRouter
    @State private var seerr = SeerrAccount()

    init() {
        // Artwork is fetched once per size and reused across launches.
        URLCache.shared = URLCache(memoryCapacity: 64 << 20, diskCapacity: 512 << 20)
        let info = JellyfinService.ClientInfo(
            name: "BunoFlix",
            version: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.0",
            deviceName: UIDevice.current.name
        )
        BunoRows.install()
        NuvioCatalog.install()
        let settings = AppSettings()
        let playback = PlaybackController()
        #if DEBUG
        // The synthetic download-lab app must not read or change the real
        // account's Keychain entry, even on a simulator that shares it.
        let keychain = DownloadLab.isEnabled ? KeychainStore(service: "app.navigator.apple.session.download-fixture") : KeychainStore()
        let model = AppModel(keychain: keychain, clientInfo: info)
        #else
        let model = AppModel(clientInfo: info)
        #endif
        model.nuvioMode = AppModeStore.shared.mode == .nuvio
        _model = State(initialValue: model)
        _settings = State(initialValue: settings)
        let haptics = HapticsService(settings: settings)
        _haptics = State(initialValue: haptics)
        PlayerHaptics.service = haptics
        _playback = State(initialValue: playback)
        _router = State(initialValue: AppRouter(playback: playback))
        #if os(iOS)
        BarAppearance.apply()
        #endif
        #if DEBUG && os(iOS)
        if DownloadDemo.isEnabled { DownloadManager.shared.showPreview(DownloadDemo.samples) }
        #endif
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .environment(model.metadataSettings)
                .environment(model.playbackPreferences)
                .environment(settings)
                .environment(haptics)
                .environment(playback)
                .environment(router)
                .environment(seerr)
                #if os(iOS)
                .environment(DownloadManager.shared)
                #endif
                .preferredColorScheme(settings.appearance.colorScheme)
        }
    }
}

#if DEBUG
/// The lab accepts only the synthetic loopback server, using its own
/// Keychain entry. A normal Navigator bundle cannot enable this path.
private enum DownloadLab {
    static var isEnabled: Bool {
        Bundle.main.bundleIdentifier == "app.navigator.apple.downloadlab" &&
            UserDefaults.standard.bool(forKey: "NavigatorDownloadFixture")
    }

    @MainActor
    static func signInIfNeeded(_ model: AppModel) async {
        guard isEnabled, model.service == nil,
              let address = UserDefaults.standard.string(forKey: "NavigatorDownloadFixtureURL"),
              let url = URLComponents(string: address),
              url.scheme == "http", url.host == "127.0.0.1",
              url.port != nil, url.user == nil, url.password == nil,
              url.query == nil, url.fragment == nil else { return }
        try? await model.signIn(address: address, username: "fixture", password: "")
    }
}
#endif

extension AppearancePreference {
    /// `nil` follows the system.
    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

extension AccentPreference {
    var swiftUIColor: Color {
        switch self {
        case .blue: .blue
        case .monochrome: Palette.foreground
        case .purple: .purple
        case .indigo: .indigo
        case .teal: .teal
        case .green: .green
        case .orange: .orange
        case .red: .red
        case .pink: .pink
        }
    }
}

/// What the player opens: an item and, optionally, one of its versions
/// and the catalog artwork to show while it loads.
struct PlaybackRequest: Identifiable, Hashable {
    let item: MediaItem
    let mediaSourceID: String?
    var artwork: PlayerArtwork?
    var downloadID: UUID? = nil
    var startSeconds: Double? = nil
    /// The moments Ask Buno found for a scene, best first.
    var sceneMatches: [BunoSceneMoment] = []
    /// Set for a live channel; `item` then only carries its ID and name.
    var live: LiveMatch?
    /// Set when an addon's or plugin's source plays; `item` then carries the
    /// title's names and numbers.
    var nuvio: NuvioPlayback?

    var id: String {
        if let nuvio { return "nuvio/\(nuvio.title.key)/\(nuvio.stream?.id ?? "")" }
        if let downloadID { return "download/\(downloadID.uuidString)" }
        return "\(item.id)/\(mediaSourceID ?? "")"
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @Environment(PlaybackController.self) private var playback
    @Environment(AppRouter.self) private var router
    @Environment(SeerrAccount.self) private var seerr
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.scenePhase) private var scenePhase
    @State private var wasSignedIn = false
    #if os(iOS)
    @State private var modes = AppModeStore.shared
    #endif

    var body: some View {
        @Bindable var playback = playback
        Group {
            switch model.phase {
            case .launching:
                Palette.background.ignoresSafeArea()
            case .signedOut, .signedIn:
                #if os(tvOS)
                if model.phase == .signedOut {
                    SignInView()
                } else {
                    MainTabView()
                }
                #else
                if modes.isChoosing {
                    AppModeChooser().transition(.opacity)
                } else if modes.mode == .nuvio {
                    NuvioTabView().transition(.opacity)
                } else {
                    MainTabView().transition(.opacity)
                }
                #endif
            }
        }
        .background(Palette.background)
        #if os(iOS)
        // the launch mark opens into the app once there is content behind it.
        .overlay { SplashReveal(ready: model.phase != .launching) }
        #endif
        .font(TypeRole.body.font)
        .tint(Palette.primary)
        .onChange(of: settings.accent, initial: true) { _, accent in
            if AccentTheme.shared.accent != accent { AccentTheme.shared.accent = accent }
        }
        .environment(\.usesLiquidGlass, LiquidGlassPolicy.usesNativeGlass(
            systemSupportsGlass: LiquidGlass.isSupported,
            reduceTransparency: reduceTransparency,
            enabledInSettings: settings.liquidGlassEnabled
        ))
        .task {
            model.restore()
            BunoNetwork.shared.restoreIfNeeded(model: model)
            if model.phase == .signedIn { wasSignedIn = true }
            #if DEBUG
            await DownloadLab.signInIfNeeded(model)
            #endif
            #if os(iOS)
            DownloadManager.shared.activate(account: model.service?.downloadAccount)
            DownloadProgressSync.shared.flush(service: model.service, manager: DownloadManager.shared)
            #endif
            BunoSyncPlay.shared.configure(service: model.service, playback: router.playback)
            await BunoNetwork.shared.start(model: model, seerr: seerr)
            #if os(iOS)
            BunoArrQueue.shared.start()
            #endif
        }
        #if os(iOS)
        .onChange(of: model.service?.downloadAccount) { previous, account in
            DownloadManager.shared.activate(account: account)
            DownloadProgressSync.shared.flush(service: model.service, manager: DownloadManager.shared)
            if previous != account, playback.request?.downloadID != nil {
                playback.request = nil
            }
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            if phase != .inactive { BunoNetwork.shared.sceneChanged(active: phase == .active) }
            if phase == .active {
                Task { await NuvioTabView.wake() }
                DownloadProgressSync.shared.flush(service: model.service, manager: DownloadManager.shared)
            }
        }
        #endif
        .onChange(of: model.phase) { _, phase in
            if phase == .signedIn {
                wasSignedIn = true
                BunoNetwork.shared.backupSession(model.service?.session)
                BunoSyncPlay.shared.configure(service: model.service, playback: router.playback)
                Task { await BunoNetwork.shared.start(model: model, seerr: seerr) }
                return
            }
            guard phase == .signedOut else { return }
            if wasSignedIn {
                wasSignedIn = false
                BunoNetwork.shared.clearSessionBackup()
            }
            #if os(tvOS)
            router.reset()
            #else
            // stays on the current tab and returns to its root, which
            // offers sign-in; the pushed settings page closes with the rest.
            for tab in AppTab.allCases { router.popToRoot(tab) }
            #endif
        }
        .onOpenURL { url in
            handleOpenURL(url)
        }
        .modifier(PlayerLaunchHook())
        #if os(iOS)
        .sheet(item: $playback.sources, onDismiss: { playback.sourcesClosed() }) { request in
            NuvioSourcesView(request: request)
        }
        #endif
        .fullScreenCover(item: $playback.request, onDismiss: { playback.playerClosed() }) { request in
            PlayerScreen(request: request)
        }
    }

    private func handleOpenURL(_ url: URL) {
        guard let scheme = url.scheme?.lowercased(), ["moonfin", "bunoflix"].contains(scheme),
              url.host()?.lowercased() == "party",
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let code = components.queryItems?.first(where: { $0.name == "code" })?.value?.bunoTrim,
              !code.isEmpty else { return }
        Task {
            guard let jf = model.buno else { return }
            BunoMoonbase.shared.jellyfin = jf
            let ok = await BunoMoonbase.shared.joinRoom(code: code)
            if ok, let contentID = BunoMoonbase.shared.activeRoom?.selectedContentId,
               let item = try? await model.service?.loadItem(id: contentID) {
                playback.play(item)
            }
        }
    }
}
