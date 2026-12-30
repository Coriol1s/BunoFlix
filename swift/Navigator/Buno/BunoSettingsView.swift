import NavigatorKit
import SwiftUI

/// Grouped iOS Settings screen for BunoFlix recommendations, API keys,
/// Trakt/Simkl device sign-in, row toggles, tuning levers, diagnostics, and
/// home-server addresses. Syncs with Jellyfin DisplayPreferences so both
/// Flutter and Swift BunoFlix share one configuration.
struct BunoSettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(HapticsService.self) private var haptics
    @Bindable private var config = BunoConfig.shared

    @State private var syncMessage = ""
    @State private var syncBusy = false

    @State private var subdlTestMessage = ""
    @State private var subdlTesting = false
    @State private var geminiTestMessage = ""
    @State private var geminiTesting = false
    @State private var qbitTestMessage = ""
    @State private var qbitTesting = false
    @State private var dispatcharrTestMessage = ""
    @State private var dispatcharrTesting = false
    @State private var tasteMessage = ""
    @State private var tasteTesting = false
    @State private var modelTraining = false
    /// The settings as the page opened, to apply what changed on the way out.
    @State private var opened: (rows: String, tmdb: String, seerr: String)?

    @State private var traktCode: String?
    @State private var traktURL: String?
    @State private var traktStatus = ""
    @State private var traktTask: Task<Void, Never>?

    @State private var simklCode: String?
    @State private var simklURL: String?
    @State private var simklStatus = ""
    @State private var simklTask: Task<Void, Never>?

    @State private var showReport = false
    @State private var clearedTaste = false
    @State private var showImport = false
    @State private var importText = ""

    var body: some View {
        Form {
            syncSection
            autoSignInSection
            tasteSection
            modelSection
            apiKeysSection
            geminiSection
            traktSection
            simklSection
            rowsSection
            tuningSection
            serversSection
            qbitSection
            dispatcharrSection
            diagnosticsSection
        }
        .groupedList()
        #if os(iOS)
        .listPageHeader("BunoFlix", large: true)
        #else
        .navigationTitle("BunoFlix")
        #endif
        .onAppear {
            if let jf = model.buno {
                config.jellyfin = jf
                BunoTaste.shared.jellyfin = jf
                BunoRanker.shared.jellyfin = jf
            }
            syncMessage = config.lastSync
            if opened == nil { opened = (config.rowsFingerprint, config.tmdbKey, config.seerrFingerprint) }
        }
        .onDisappear {
            applyChanges()
            traktTask?.cancel()
            simklTask?.cancel()
        }
        .sheet(isPresented: $showImport) {
            NavigationStack {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Paste exported BunoFlix config JSON below.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    TextEditor(text: $importText)
                        .font(.system(.caption, design: .monospaced))
                        .padding(8)
                        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.secondary.opacity(0.3)))
                }
                .padding()
                .navigationTitle("Import Backup")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { showImport = false }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Import") {
                            if let obj = BunoJSON.object(Data(importText.utf8)) {
                                config.apply(obj)
                                config.save(fromSync: false)
                                syncMessage = "Imported backup JSON."
                                BunoRanker.shared.clearCache()
                                model.homeStore.refreshExtraSections()
                                haptics.play(.impact)
                                showImport = false
                            } else {
                                syncMessage = "Invalid JSON backup."
                                haptics.play(.failure)
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: Sections

    private var syncSection: some View {
        Section {
            Toggle("Sync API keys & tokens", isOn: saved($config.syncSecrets))
            Button {
                guard !syncBusy else { return }
                syncBusy = true
                haptics.play(.selection)
                Task {
                    defer { syncBusy = false }
                    if let jf = model.buno { config.jellyfin = jf }
                    syncMessage = await config.pull()
                    BunoRanker.shared.clearCache()
                    model.homeStore.refreshExtraSections()
                }
            } label: {
                HStack {
                    Text("Pull from Jellyfin")
                    Spacer()
                    if syncBusy { ProgressView().controlSize(.small) }
                }
            }
            .disabled(syncBusy || model.service == nil)

            Button {
                guard !syncBusy else { return }
                syncBusy = true
                haptics.play(.selection)
                Task {
                    defer { syncBusy = false }
                    if let jf = model.buno { config.jellyfin = jf }
                    config.save(fromSync: false)
                    await config.push()
                    syncMessage = "Settings pushed to your profile."
                    model.homeStore.refreshExtraSections()
                }
            } label: {
                Text("Push to Jellyfin")
            }
            .disabled(syncBusy || model.service == nil)

            #if os(iOS)
            Button("Copy Config Backup (JSON)") {
                UIPasteboard.general.string = BunoJSON.encode(config.toSyncJSON())
                syncMessage = "Config JSON copied to clipboard."
                haptics.play(.selection)
            }
            Button("Import Config Backup (JSON)") {
                importText = UIPasteboard.general.string ?? ""
                showImport = true
            }
            #endif
        } header: {
            ListHeader("Profile Sync & Vault")
        } footer: {
            ListFooter(syncMessage.isEmpty ? "Shares settings with Flutter BunoFlix on your Jellyfin profile, plus Keychain, UserDefaults, and vault file backup." : syncMessage)
        }
        .groupedRows()
    }

    private var autoSignInSection: some View {
        Section {
            plainRow("Username", placeholder: "Jellyfin username", text: saved($config.autoUser))
            keyRow("Password", text: saved($config.autoPass))
        } header: {
            ListHeader("Auto Sign-In")
        } footer: {
            ListFooter("Saved only on this device (never synced). Signs you back in automatically if LiveContainer clears its Keychain.")
        }
        .groupedRows()
    }

    private var apiKeysSection: some View {
        Section {
            keyRow("TMDB key (v3 or v4)", text: saved($config.tmdbKey))
            keyRow("SubDL API key", text: saved($config.subdlKey))
            Button {
                guard !subdlTesting else { return }
                subdlTesting = true
                subdlTestMessage = ""
                haptics.play(.selection)
                Task {
                    defer { subdlTesting = false }
                    subdlTestMessage = await BunoSubDL.test()
                }
            } label: {
                HStack {
                    Text("Test SubDL")
                    Spacer()
                    if subdlTesting { ProgressView().controlSize(.small) }
                }
            }
            if !subdlTestMessage.isEmpty {
                Text(subdlTestMessage)
                    .font(TypeRole.rowDetail.font)
                    .foregroundStyle(Palette.mutedForeground)
            }
        } header: {
            ListHeader("API Keys")
        }
        .groupedRows()
    }

    private var tasteSection: some View {
        Section {
            plainRow("GitHub repository", placeholder: "you/bunoflix-taste", text: saved($config.tasteRepo))
            keyRow("Access token", text: saved($config.tasteToken))
            Button {
                guard !tasteTesting else { return }
                tasteTesting = true
                tasteMessage = ""
                haptics.play(.selection)
                Task {
                    defer { tasteTesting = false }
                    tasteMessage = await BunoTaste.shared.testGit()
                }
            } label: {
                HStack {
                    Text("Test and sync now")
                    Spacer()
                    if tasteTesting { ProgressView().controlSize(.small) }
                }
            }
            .disabled(config.tasteRepo.bunoTrim.isEmpty || config.tasteToken.bunoTrim.isEmpty)
            let status = tasteMessage.isEmpty ? BunoTaste.shared.gitStatus : tasteMessage
            if !status.isEmpty {
                Text(status)
                    .font(TypeRole.rowDetail.font)
                    .foregroundStyle(Palette.mutedForeground)
            }
        } header: {
            ListHeader("Taste sync")
        } footer: {
            ListFooter("Keeps what your devices learn about your taste in a private GitHub repository. Only the taste log goes there, never keys or passwords. The token needs just that repository, with Contents set to Read and write. It stays on this device, so add it on each one.")
        }
        .groupedRows()
    }

    private var modelSection: some View {
        Section {
            Text(BunoTaste.shared.modelSummary)
                .font(TypeRole.rowDetail.font)
                .foregroundStyle(Palette.mutedForeground)
            Button {
                guard !modelTraining else { return }
                modelTraining = true
                haptics.play(.selection)
                Task {
                    defer { modelTraining = false }
                    await BunoTaste.shared.trainIfDue(force: true)
                    BunoRanker.shared.clearCache()
                }
            } label: {
                HStack {
                    Text("Train now")
                    Spacer()
                    if modelTraining { ProgressView().controlSize(.small) }
                }
            }
        } header: {
            ListHeader("Ranking model")
        } footer: {
            ListFooter("Learns on this device from what you finish, drop, open and mark Not Interested, in BunoFlix and Nuvio, on Trakt and on Simkl. It trains again by itself once a day when there is something new, and a new model replaces the old one only when it predicts better.")
        }
        .groupedRows()
    }

    /// Changes take effect as the page closes: the rows are made again, and
    /// the parts using an old key get the new one.
    private func applyChanges() {
        guard let before = opened else { return }
        // kept, not cleared: opening Genres closes this page too, and coming back must still notice its changes.
        opened = (config.rowsFingerprint, config.tmdbKey, config.seerrFingerprint)
        let tmdb = before.tmdb != config.tmdbKey
        let seerr = before.seerr != config.seerrFingerprint
        if before.rows != config.rowsFingerprint {
            BunoRanker.shared.clearCache()
            model.homeStore.refreshExtraSections()
        }
        if tmdb || seerr { Task { await BunoNetwork.shared.settingsChanged(model: model, tmdb: tmdb, seerr: seerr) } }
    }

    private var geminiSection: some View {
        Section {
            keyRow("Gemini API key", text: saved($config.geminiKey))
            Button {
                guard !geminiTesting else { return }
                geminiTesting = true
                geminiTestMessage = ""
                haptics.play(.selection)
                Task {
                    defer { geminiTesting = false }
                    geminiTestMessage = await BunoGemini.test(key: config.geminiKey.bunoTrim)
                }
            } label: {
                HStack {
                    Text("Test Gemini")
                    Spacer()
                    if geminiTesting { ProgressView().controlSize(.small) }
                }
            }
            if !geminiTestMessage.isEmpty {
                Text(geminiTestMessage)
                    .font(TypeRole.rowDetail.font)
                    .foregroundStyle(Palette.mutedForeground)
            }
        } header: {
            ListHeader("Ask Buno Scenes")
        } footer: {
            ListFooter("Optional. Lets Gemini find scenes. Each scene search sends the title, its plot summary, its subtitles and your request to Google, which may use them to improve its products on a free key. Get a key at aistudio.google.com. Without one, scenes are searched on this device.")
        }
        .groupedRows()
    }

    private var traktSection: some View {
        Section {
            plainRow("Client ID", placeholder: "Trakt client ID", text: saved($config.traktClientId))
            keyRow("Client Secret", text: saved($config.traktClientSecret))
            if config.traktSignedIn {
                LabeledContent("Status", value: config.traktUser.isEmpty ? "Signed in" : "@\(config.traktUser)")
                Button(role: .destructive) {
                    config.traktSignOut()
                    BunoRanker.shared.clearCache()
                    traktStatus = "Signed out."
                } label: {
                    Text("Sign out of Trakt")
                }
            } else {
                Button("Sign in with Trakt") { startTrakt() }
                    .disabled(config.traktClientId.bunoTrim.isEmpty)
                if let code = traktCode {
                    deviceCodeView(code: code, url: traktURL ?? "https://trakt.tv/activate")
                }
                if !traktStatus.isEmpty {
                    Text(traktStatus).font(TypeRole.rowDetail.font).foregroundStyle(Palette.mutedForeground)
                }
            }
        } header: {
            ListHeader("Trakt")
        }
        .groupedRows()
    }

    private var simklSection: some View {
        Section {
            plainRow("Client ID", placeholder: "Simkl client ID", text: saved($config.simklClientId))
            if config.simklSignedIn {
                LabeledContent("Status", value: "Signed in")
                Button(role: .destructive) {
                    config.simklSignOut()
                    BunoRanker.shared.clearCache()
                    simklStatus = "Signed out."
                } label: {
                    Text("Sign out of Simkl")
                }
            } else {
                Button("Sign in with Simkl") { startSimkl() }
                    .disabled(config.simklClientId.bunoTrim.isEmpty)
                if let code = simklCode {
                    deviceCodeView(code: code, url: simklURL ?? "https://simkl.com/pin")
                }
                if !simklStatus.isEmpty {
                    Text(simklStatus).font(TypeRole.rowDetail.font).foregroundStyle(Palette.mutedForeground)
                }
            }
        } header: {
            ListHeader("Simkl")
        }
        .groupedRows()
    }

    private var rowsSection: some View {
        Section {
            Toggle("Show movies", isOn: saved($config.showMovies))
            Toggle("Show TV shows", isOn: saved($config.showShows))
            Toggle("Trending", isOn: saved($config.rowTrending))
            Toggle("In the mood", isOn: saved($config.rowMood))
            Toggle("Top 10", isOn: saved($config.rowTop10))
            Toggle("Similar to what you watched", isOn: saved($config.rowSimilar))
            Toggle("Because you watched", isOn: saved($config.rowBecause))
            Toggle("New in boosted language", isOn: saved($config.rowNewHindi))
            Toggle("Hidden gems", isOn: saved($config.rowGems))
            Toggle("Anime airing this week", isOn: saved($config.rowAnimeAiring))
            Toggle("Trending new anime", isOn: saved($config.rowAnimeNew))
            Toggle("Anime for you", isOn: saved($config.rowAnimeForYou))
            Toggle("Trakt watchlist", isOn: saved($config.rowWatchlist))
            Toggle("Use Jellyfin history", isOn: saved($config.useJellyfinHistory))
            Toggle("Shuffle rows", isOn: saved($config.shuffle))
        } header: {
            ListHeader("Home Rows")
        }
        .groupedRows()
    }

    private var tuningSection: some View {
        Section {
            plainRow("Origin country", placeholder: "IN", text: saved($config.originCountry))
            plainRow("Boost languages (CSV)", placeholder: "hi", text: saved($config.boostLangs))
            plainRow("Exclude languages (CSV)", placeholder: "e.g. zh,ru", text: saved($config.excludeLangs))
            plainRow("Trending languages (CSV)", placeholder: "Any", text: saved($config.trendingLangs))
            NavigationLink {
                BunoGenresView()
            } label: {
                LabeledContent("Genres", value: BunoGenres.summary(boost: config.boostGenres, exclude: config.excludeGenres))
            }
            Picker("Sort Trending by", selection: saved($config.trendingSort)) {
                Text("Popular").tag(0)
                Text("Top rated").tag(1)
                Text("Newest").tag(2)
            }
            .pickerStyle(.menu)
            Picker("Trending released within", selection: saved($config.trendingWithinYears)) {
                Text("Any time").tag(0)
                ForEach(Array(Set([1, 2, 3, 5, 10, 20, 30, config.trendingWithinYears])).filter { $0 > 0 }.sorted(), id: \.self) {
                    Text($0 == 1 ? "1 year" : "\($0) years").tag($0)
                }
            }
            .pickerStyle(.menu)
            Picker("Similar titles from", selection: saved($config.recSource)) {
                Text("TMDB recommendations").tag(0)
                Text("TMDB similar").tag(1)
                Text("Both").tag(2)
            }
            .pickerStyle(.menu)
            Picker("Start from", selection: saved($config.seedOrder)) {
                Text("Recently watched").tag(0)
                Text("Random watched").tag(1)
            }
            .pickerStyle(.menu)

            sliderRow("Niche to popular", value: saved($config.popularityWeight), range: -2...2, step: 0.1)

            sliderRow("Language boost", value: saved($config.hindiBoost), range: 0...2, step: 0.1)
            sliderRow("Language share", value: saved($config.hindiShare), range: 0...1, step: 0.05)
            sliderRow("Rating weight", value: saved($config.ratingWeight), range: 0...3, step: 0.1)
            sliderRow("Recency decay", value: saved($config.recencyDecay), range: 0...0.3, step: 0.01)
            sliderRow("Genre boost", value: saved($config.genreBoost), range: 0...2, step: 0.1)
            sliderRow("Min rating", value: saved($config.minRating), range: 0...9, step: 0.5)

            Stepper("Seeds: \(config.seeds)", value: saved($config.seeds), in: 3...30)
            Stepper("Min votes: \(config.minVotes)", value: saved($config.minVotes), in: 0...2000, step: 10)
            Stepper("Oldest year: \(config.oldestYear)", value: saved($config.oldestYear), in: 1920...2026, step: 5)
            Stepper("Row limit: \(config.rowLimit)", value: saved($config.rowLimit), in: 10...60, step: 5)
            Stepper("Min seeds agree: \(config.minSeedsAgree)", value: saved($config.minSeedsAgree), in: 1...5)
            Stepper("Per-seed cap: \(config.perSeedCap)", value: saved($config.perSeedCap), in: 5...40, step: 5)

            Button("Rebuild Home rows now") {
                haptics.play(.impact)
                BunoRanker.shared.clearCache()
                model.homeStore.refreshExtraSections()
            }
        } header: {
            ListHeader("Ranking & Filters")
        }
        .groupedRows()
    }

    private var serversSection: some View {
        Section {
            plainRow("Jellyfin VPN URL", placeholder: "http://100.x.y.z:8096", text: saved($config.jellyfinVpn))
            plainRow("Jellyfin Funnel URL", placeholder: "https://...ts.net", text: saved($config.jellyfinFunnel))
            plainRow("Seerr VPN URL", placeholder: "http://100.x.y.z:5055", text: saved($config.seerrUrl))
            plainRow("Seerr Funnel URL", placeholder: "https://...ts.net", text: saved($config.seerrFunnel))
            keyRow("Seerr API key", text: saved($config.seerrApiKey))
            plainRow("Seerr User ID", placeholder: "Optional", text: saved($config.seerrUserId))
            plainRow("Radarr VPN URL", placeholder: "http://100.x.y.z:7878", text: saved($config.radarrUrl))
            plainRow("Radarr Funnel URL", placeholder: "https://...ts.net", text: saved($config.radarrFunnel))
            keyRow("Radarr API key", text: saved($config.radarrKey))
            plainRow("Sonarr VPN URL", placeholder: "http://100.x.y.z:8989", text: saved($config.sonarrUrl))
            plainRow("Sonarr Funnel URL", placeholder: "https://...ts.net", text: saved($config.sonarrFunnel))
            keyRow("Sonarr API key", text: saved($config.sonarrKey))
        } header: {
            ListHeader("Servers & Arr")
        } footer: {
            ListFooter("When both VPN and Funnel addresses are set, BunoFlix stays on the one in use and moves to the other when it stops answering.")
        }
        .groupedRows()
    }

    private var qbitSection: some View {
        Section {
            plainRow("VPN URL", placeholder: "http://bhopalka-home:8085", text: saved($config.qbitUrl))
            plainRow("Funnel URL", placeholder: "Optional", text: saved($config.qbitFunnel))
            plainRow("User name", placeholder: "admin", text: saved($config.qbitUser))
            keyRow("Password or API key", text: saved($config.qbitPassword))
            Button {
                guard !qbitTesting else { return }
                qbitTesting = true
                qbitTestMessage = ""
                haptics.play(.selection)
                Task {
                    defer { qbitTesting = false }
                    qbitTestMessage = await BunoQbit.shared.test()
                }
            } label: {
                HStack {
                    Text("Test qBittorrent")
                    Spacer()
                    if qbitTesting { ProgressView().controlSize(.small) }
                }
            }
            if !qbitTestMessage.isEmpty {
                Text(qbitTestMessage)
                    .font(TypeRole.rowDetail.font)
                    .foregroundStyle(Palette.mutedForeground)
            }
        } header: {
            ListHeader("qBittorrent")
        } footer: {
            ListFooter("Shows live download progress and speed in Requests. Use the Web UI's user name and password. For an API key (qBittorrent 5.2 or later), leave the user name empty.")
        }
        .groupedRows()
    }

    private var dispatcharrSection: some View {
        Section {
            plainRow("VPN URL", placeholder: "http://bhopalka-home:9191", text: saved($config.dispatcharrUrl))
            keyRow("API key", text: saved($config.dispatcharrKey))
            Button {
                guard !dispatcharrTesting else { return }
                dispatcharrTesting = true
                dispatcharrTestMessage = ""
                haptics.play(.selection)
                Task {
                    defer { dispatcharrTesting = false }
                    dispatcharrTestMessage = await BunoDispatcharr.shared.test()
                }
            } label: {
                HStack {
                    Text("Test Dispatcharr")
                    Spacer()
                    if dispatcharrTesting { ProgressView().controlSize(.small) }
                }
            }
            if !dispatcharrTestMessage.isEmpty {
                Text(dispatcharrTestMessage)
                    .font(TypeRole.rowDetail.font)
                    .foregroundStyle(Palette.mutedForeground)
            }
        } header: {
            ListHeader("Dispatcharr")
        } footer: {
            ListFooter("Shows your channel groups in Sports, in Dispatcharr's order. Use a standard user's API key: the app only reads. Needs Tailscale away from home.")
        }
        .groupedRows()
    }

    private var diagnosticsSection: some View {
        Section {
            Text(BunoTaste.shared.summary)
                .font(TypeRole.rowDetail.font)
                .foregroundStyle(Palette.mutedForeground)
            DisclosureGroup("Similar-row report", isExpanded: $showReport) {
                Text(BunoRanker.shared.lastReport.isEmpty ? "No report yet. Refresh Home to build one." : BunoRanker.shared.lastReport)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(Palette.mutedForeground)
                    .textSelection(.enabled)
            }
            Button(role: .destructive) {
                Task {
                    await BunoTaste.shared.clear()
                    BunoRanker.shared.clearCache()
                    clearedTaste = true
                    haptics.play(.remove)
                }
            } label: {
                Text(clearedTaste ? "Taste log cleared" : "Clear taste log")
            }
        } header: {
            ListHeader("Diagnostics")
        }
        .groupedRows()
    }

    // MARK: Helpers

    private func saved<T>(_ binding: Binding<T>) -> Binding<T> {
        Binding(
            get: { binding.wrappedValue },
            set: { value in
                binding.wrappedValue = value
                config.save()
            }
        )
    }

    private func plainRow(_ title: String, placeholder: String, text: Binding<String>) -> some View {
        HStack {
            Text(title)
            Spacer()
            TextField(placeholder, text: text)
                .multilineTextAlignment(.trailing)
                #if os(iOS)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                #endif
                .foregroundStyle(Palette.mutedForeground)
        }
    }

    private func keyRow(_ title: String, text: Binding<String>) -> some View {
        HStack {
            Text(title)
            Spacer()
            SecureField("Not set", text: text)
                .multilineTextAlignment(.trailing)
                #if os(iOS)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                #endif
                .foregroundStyle(Palette.mutedForeground)
        }
    }

    private func sliderRow(_ title: String, value: Binding<Double>, range: ClosedRange<Double>, step: Double) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                Spacer()
                Text(String(format: "%.2f", value.wrappedValue))
                    .font(TypeRole.rowDetail.font)
                    .foregroundStyle(Palette.mutedForeground)
            }
            #if os(iOS)
            Slider(value: value, in: range, step: step)
            #endif
        }
    }

    @ViewBuilder
    private func deviceCodeView(code: String, url: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Code: \(code)")
                .font(.system(.title3, design: .monospaced).weight(.semibold))
                .textSelection(.enabled)
            HStack(spacing: 12) {
                if let link = URL(string: url) {
                    Link("Open \(url)", destination: link)
                        .font(TypeRole.rowDetail.font)
                }
                #if os(iOS)
                Button("Copy code") {
                    UIPasteboard.general.string = code
                    haptics.play(.selection)
                }
                .font(TypeRole.rowDetail.font)
                #endif
            }
        }
        .padding(.vertical, 4)
    }

    private func startTrakt() {
        traktTask?.cancel()
        traktStatus = "Requesting code…"
        traktTask = Task {
            do {
                let start = try await config.traktStart()
                traktCode = start.str("user_code")
                traktURL = start.str("verification_url")
                traktStatus = "Enter the code at Trakt to approve…"
                let ok = await config.traktPoll(start)
                traktCode = nil
                traktStatus = ok ? "Connected to Trakt." : "Sign-in expired or cancelled."
                if ok {
                    BunoRanker.shared.clearCache()
                    model.homeStore.refreshExtraSections()
                }
            } catch {
                traktStatus = error.localizedDescription
            }
        }
    }

    private func startSimkl() {
        simklTask?.cancel()
        simklStatus = "Requesting code…"
        simklTask = Task {
            do {
                let start = try await config.simklStart()
                simklCode = start.str("user_code")
                simklURL = start.str("verification_url")
                simklStatus = "Enter the code at Simkl to approve…"
                let ok = await config.simklPoll(start)
                simklCode = nil
                simklStatus = ok ? "Connected to Simkl." : "Sign-in expired or cancelled."
                if ok {
                    BunoRanker.shared.clearCache()
                    model.homeStore.refreshExtraSections()
                }
            } catch {
                simklStatus = error.localizedDescription
            }
        }
    }
}
