import NavigatorKit
import SwiftUI

// parity: settings.appearance
/// Settings: a grouped list as in the iOS Settings app, pushed from the
/// account button (a tab of its own on Apple TV). The Jellyfin account
/// comes first, then general preferences, playback, downloads (on
/// iOS), metadata, About,
/// and Sign out at the end, as on an Apple Account page.
struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @Environment(HapticsService.self) private var haptics
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var showsSignIn = false
    #if os(iOS)
    @State private var showsSeerrConnect = false
    #endif

    var body: some View {
        @Bindable var settings = settings
        Form {
            #if os(iOS)
            ListPageTitleRow()
            AppModeSection()
            #endif
            JellyfinSection(showsSignIn: $showsSignIn)

            #if os(iOS)
            SeerrSettingsSection(showsConnect: $showsSeerrConnect)
            #endif

            Section {
                Picker("Appearance", selection: $settings.appearance) {
                    ForEach(AppearancePreference.allCases, id: \.self) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.menu)
                .accessibilityIdentifier("settings-appearance")
                Picker("Accent colour", selection: $settings.accent) {
                    ForEach(AccentPreference.allCases, id: \.self) { accent in
                        Text(accent.title).tag(accent)
                    }
                }
                .pickerStyle(.menu)
                .accessibilityIdentifier("settings-accent")
                #if !os(tvOS)
                Toggle("Haptic feedback", isOn: $settings.hapticsEnabled)
                    .accessibilityIdentifier("settings-haptics")
                #endif
            } header: {
                ListHeader("General")
            } footer: {
                #if !os(tvOS)
                ListFooter("Haptic feedback plays a light tap when you select an item or press a button.")
                #endif
            }
            .groupedRows()
            .onChange(of: settings.appearance) { haptics.play(.selection) }

            #if os(iOS)
            // Hide the toggle on devices without the Ask Buno action.
            if AskAvailability.current != .unsupported {
                Section {
                    Toggle("Ask Buno", isOn: $settings.askNavigatorEnabled)
                        .accessibilityIdentifier("settings-ask-navigator")
                } footer: {
                    ListFooter("Adds Ask Buno to the tab bar. It runs on this device with Apple Intelligence.")
                }
                .groupedRows()
            }
            #endif

            Section {
                NavigationLink {
                    BunoSettingsView()
                } label: {
                    Label("Recommendations & Keys", systemImage: "sparkles")
                }
                .accessibilityIdentifier("settings-bunoflix")
                NavigationLink {
                    BunoPersonalToolsView()
                } label: {
                    Label("Personal Tools", systemImage: "wrench.and.screwdriver")
                }
                .accessibilityIdentifier("settings-bunoflix-tools")
            } header: {
                ListHeader("BunoFlix")
            } footer: {
                ListFooter("Taste sync, TMDB, SubDL, Gemini, Trakt, Simkl, ranking levers, server failover, Radarr/Sonarr, qBittorrent, Dispatcharr, Trakt calendar, and watch order.")
            }
            .groupedRows()

            BunoHomeSettingsSection()
            BunoLibrarySettingsSection()

            PlaybackSettingsSection()
            #if os(iOS)
            NuvioPlaybackSection()
            #endif

            #if os(iOS)
            DownloadsSettingsSection()
            BunoDownloadNetworkSection()
            #endif

            MetadataSettingsSection(settings: model.metadataSettings)

            #if os(iOS)
            HideNuvioSection()
            #endif

            AboutSection()

            if model.service?.session != nil {
                SignOutSection()
            }
        }
        .groupedList()
        #if os(iOS)
        // the title page's back and a large title on the list's own edge.
        .listPageHeader("Settings", large: true)
        #else
        .navigationTitle("Settings")
        #endif
        .sheet(isPresented: $showsSignIn) {
            #if os(iOS)
            SignInView(presentation: sizeClass == .regular ? .dialog : .sheet)
            #else
            SignInView()
            #endif
        }
        #if os(iOS)
        .sheet(isPresented: $showsSeerrConnect) {
            SeerrConnectView()
        }
        #endif
        .onChange(of: model.service != nil) { _, signedIn in
            if signedIn { showsSignIn = false }
        }
        .accessibilityIdentifier("settings")
    }
}

// parity: home.library-only
/// The Jellyfin account: the server and user, and the Home catalog choice.
/// Signed out, one row opens the sign-in sheet.
private struct JellyfinSection: View {
    @Environment(AppModel.self) private var model
    @Environment(HapticsService.self) private var haptics
    @Binding var showsSignIn: Bool
    /// Whether the server has Quick Connect turned on, so this account can
    /// authorize another device.
    @State private var quickConnectEnabled = false

    var body: some View {
        if let session = model.service?.session {
            Section {
                account(session)
                if quickConnectEnabled {
                    NavigationLink(value: RoutePush(route: .authorizeDevice)) {
                        Text("Authorize a device")
                    }
                    .accessibilityHint("Approves a Quick Connect code from another device.")
                    .accessibilityIdentifier("settings-authorize-device")
                }
                Toggle("Only library titles on Home", isOn: Binding(
                    get: { model.homeLibraryOnly },
                    set: { model.homeLibraryOnly = $0 }
                ))
                .accessibilityIdentifier("settings-home-library-only")
            } header: {
                ListHeader("Jellyfin")
            } footer: {
                ListFooter(model.homeLibraryOnly
                    ? "Home catalogs show only titles in your library."
                    : "Home shows full catalogs. Titles that are not in your library open their details.")
            }
            .groupedRows()
            .task(id: session.accessToken) {
                quickConnectEnabled = await model.service?.isQuickConnectEnabled() ?? false
            }
        } else {
            Section {
                Button {
                    haptics.play(.selection)
                    showsSignIn = true
                } label: {
                    HStack(spacing: Spacing.m) {
                        mark
                        Text("Sign in to Jellyfin")
                    }
                }
                .accessibilityIdentifier("jellyfin-sign-in")
            } header: {
                ListHeader("Jellyfin")
            } footer: {
                ListFooter("Sign in to play movies and shows from your own Jellyfin server.")
            }
            .groupedRows()
        }
    }

    /// The signed-in account at the top of Settings: the profile picture
    /// (or its letter), the user name and the server.
    private func account(_ session: StoredSession) -> some View {
        let server = session.serverName ?? session.server.host() ?? "Jellyfin"
        let name = model.account?.name ?? session.userName
        return HStack(spacing: Spacing.m) {
            AccountAvatar(size: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                    .lineLimit(1)
                    .accessibilityIdentifier("jellyfin-account")
                Text(server == session.server.host() ? server : "\(server) · \(session.server.host() ?? session.server.absoluteString)")
                    .font(TypeRole.rowDetail.font)
                    .foregroundStyle(Palette.mutedForeground)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .accessibilityIdentifier("jellyfin-server-name")
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Signed in as \(name) on \(server)")
    }

    /// The Jellyfin mark on a rounded tile, the size of a Settings row icon.
    private var mark: some View {
        JellyfinMark(size: 20)
            .foregroundStyle(Palette.background)
            .frame(width: 30, height: 30)
            .background(Palette.foreground, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
    }
}

/// Licenses, the app version and the TMDB attribution.
private struct AboutSection: View {
    var body: some View {
        Section {
            NavigationLink(value: RoutePush(route: .licenses)) {
                Text("Open source licenses")
            }
            .accessibilityIdentifier("open-licenses")
            LabeledContent("Version", value: Self.version)
                .accessibilityIdentifier("settings-app-info")
        } header: {
            ListHeader("About")
        } footer: {
            VStack(alignment: .leading, spacing: Spacing.s) {
                Image("TMDBLogo")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 68, height: 20, alignment: .leading)
                    .accessibilityLabel("TMDB")
                ListFooter("Movie and TV data by TMDB. Streaming availability by JustWatch (US). This product uses the TMDB API but is not endorsed or certified by TMDB.")
            }
            .padding(.top, Spacing.xs)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("settings-attribution")
        }
        .groupedRows()
    }

    // parity: settings.version
    /// "0.1.0 (12)", from the bundle.
    static let version: String = {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "0.1.0"
        guard let build = info?["CFBundleVersion"] as? String, build != short else { return short }
        return "\(short) (\(build))"
    }()
}

// parity: account.sign-out
/// Sign out, alone at the end of the list in red, as on an Apple Account page.
private struct SignOutSection: View {
    @Environment(AppModel.self) private var model
    @Environment(SeerrAccount.self) private var seerr: SeerrAccount?
    @Environment(HapticsService.self) private var haptics
    @State private var working = false
    @State private var error: String?

    var body: some View {
        Section {
            Button(role: .destructive) {
                guard !working else { return }
                haptics.play(.selection)
                working = true
                error = nil
                Task {
                    defer { working = false }
                    do {
                        try await model.signOutReportingFailure()
                        // the web app ends the seerr connection with the navigator session, so the next person on a shared device can't request as this one
                        try? seerr?.disconnect()
                        // signing out removes the account's session from this device
                        haptics.play(.remove)
                    } catch {
                        haptics.play(.failure)
                        self.error = "Could not sign out on this device. Try again."
                        AccessibilityNotification.Announcement("Could not sign out").post()
                    }
                }
            } label: {
                HStack(spacing: Spacing.s) {
                    if working { ProgressView() }
                    Text("Sign out")
                }
                .frame(maxWidth: .infinity)
            }
            .disabled(working)
            .accessibilityLabel("Sign out of \(serverName)")
            .accessibilityValue(working ? "In progress" : "")
            .accessibilityIdentifier("jellyfin-sign-out")
        } footer: {
            if let error {
                ListFooter(error, isError: true)
                    .accessibilityIdentifier("jellyfin-sign-out-error")
            }
        }
        .groupedRows()
    }

    private var serverName: String {
        guard let session = model.service?.session else { return "Jellyfin" }
        return session.serverName ?? session.server.host() ?? "Jellyfin"
    }
}
