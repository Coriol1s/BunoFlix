#if os(iOS)
import NavigatorKit
import NuvioKit
import SwiftUI

/// Nuvio mode's Addons tab: the account that keeps devices in step, the
/// addons in the order they are asked, and plugins.
struct NuvioAddonsScreen: View {
    @Environment(HapticsService.self) private var haptics
    @Environment(\.openURL) private var openURL
    @State private var nuvio = NuvioStore.shared
    @State private var link = ""
    @State private var adding = false
    @State private var addProblem: String?
    @State private var repository = ""
    @State private var addingRepository = false
    @State private var repositoryProblem: String?
    @State private var account = NuvioAccountActions()

    var body: some View {
        Form {
            Section {
                HStack {
                    Text("Addons")
                        .navigatorFont(.largeTitle)
                        .foregroundStyle(Palette.foreground)
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    AccountPill()
                }
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
            }
            NuvioAccountSection(actions: account)
            addonsSection
            pluginsSection
        }
        .groupedList()
        .modifier(NuvioAccountDialogs(actions: account))
        .scrollDismissesKeyboard(.immediately)
        .toolbar(.hidden, for: .navigationBar)
        .refreshable {
            await nuvio.refreshAddons()
            await nuvio.syncNow()
        }
        .accessibilityIdentifier("nuvio-addons")
    }

    // MARK: Addons

    private var addonsSection: some View {
        Section {
            linkField("Addon link", text: $link, busy: adding, action: add)
            if let addProblem { ListFooter(addProblem, isError: true) }
            ForEach(nuvio.addons) { addon in row(addon) }
                .onMove { nuvio.moveAddons(from: $0, to: $1) }
                .onDelete { places in
                    let gone = places.map { nuvio.addons[$0].id }
                    haptics.play(.remove)
                    gone.forEach { nuvio.removeAddon($0) }
                }
        } header: {
            ListHeader("Addons")
        } footer: {
            ListFooter(nuvio.addons.isEmpty
                ? "Paste the link of any Stremio addon. Some addons give you the link after you set them up on their own page."
                : "Touch and hold to change the order. The first addon's rows come first on Home.")
        }
        .groupedRows()
    }

    private func row(_ addon: InstalledAddon) -> some View {
        Toggle(isOn: Binding(get: { addon.enabled }, set: { on in
            haptics.play(.selection)
            nuvio.setAddon(addon.id, enabled: on)
        })) {
            HStack(spacing: Spacing.m) {
                AsyncImage(url: addon.manifest?.logo) { image in
                    image.resizable().scaledToFit()
                } placeholder: {
                    Image(systemName: "puzzlepiece.extension.fill")
                        .foregroundStyle(Palette.mutedForeground)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Palette.muted)
                }
                .frame(width: 36, height: 36)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(addon.title).lineLimit(1)
                    Text(addon.problem ?? Self.offers(addon.manifest))
                        .font(TypeRole.rowDetail.font)
                        .foregroundStyle(addon.problem == nil ? Palette.mutedForeground : Palette.destructive)
                        .lineLimit(2)
                }
            }
        }
        .contextMenu {
            if addon.manifest?.configurable == true, let page = addon.address.configure {
                Button("Set up", systemImage: "slider.horizontal.3") { openURL(page) }
            }
            Button("Copy link", systemImage: "doc.on.doc") { UIPasteboard.general.string = addon.address.manifest }
            Button("Remove", systemImage: "trash", role: .destructive) { nuvio.removeAddon(addon.id) }
        }
        .accessibilityIdentifier("addon-\(addon.manifest?.id ?? addon.id)")
    }

    private static func offers(_ manifest: AddonManifest?) -> String {
        guard let manifest else { return "Waiting for the addon" }
        var parts: [String] = []
        if !manifest.catalogs.isEmpty { parts.append("\(manifest.catalogs.count) catalog\(manifest.catalogs.count == 1 ? "" : "s")") }
        if manifest.offersStreams { parts.append("streams") }
        if manifest.offersSubtitles { parts.append("subtitles") }
        let text = parts.isEmpty ? manifest.description : parts.joined(separator: ", ")
        return text.prefix(1).uppercased() + text.dropFirst()
    }

    private func linkField(_ prompt: String, text: Binding<String>, busy: Bool, action: @escaping () -> Void) -> some View {
        HStack(spacing: Spacing.m) {
            TextField(prompt, text: text, prompt: Text("https://…/manifest.json"))
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.done)
                .onSubmit(action)
            if busy {
                ProgressView()
            } else if text.wrappedValue.isEmpty {
                PasteButton(payloadType: String.self) { found in
                    guard let first = found.first else { return }
                    Task { @MainActor in text.wrappedValue = first.trimmingCharacters(in: .whitespacesAndNewlines) }
                }
                .labelStyle(.titleOnly)
                .buttonBorderShape(.capsule)
                .controlSize(.small)
            } else {
                Button("Add", action: action).fontWeight(.semibold)
            }
        }
    }

    private func add() {
        guard !adding, !link.bunoTrim.isEmpty else { return }
        adding = true
        addProblem = nil
        Task {
            defer { adding = false }
            do {
                try await nuvio.addAddon(link)
                link = ""
                haptics.play(.success)
            } catch {
                addProblem = error.localizedDescription
                haptics.play(.failure)
            }
        }
    }

    // MARK: Plugins

    private var pluginsSection: some View {
        Section {
            Toggle("Use plugins", isOn: Binding(get: { nuvio.pluginsEnabled }, set: { on in
                nuvio.pluginsEnabled = on
                if on { Task { await nuvio.refreshPlugins() } }
            }))
            .accessibilityIdentifier("nuvio-plugins")
            if nuvio.pluginsEnabled {
                linkField("Plugin link", text: $repository, busy: addingRepository, action: addRepository)
                if let repositoryProblem { ListFooter(repositoryProblem, isError: true) }
                ForEach(nuvio.plugins) { plugin in pluginRow(plugin) }
                    .onDelete { places in
                        let gone = places.map { nuvio.plugins[$0].id }
                        haptics.play(.remove)
                        gone.forEach { nuvio.removePlugin($0) }
                    }
            }
        } header: {
            ListHeader("Plugins")
        } footer: {
            ListFooter("Plugins are small programs from other people that look for streams. They run on this device for up to a minute each, without access to your sign-ins. Add only ones you trust.")
        }
        .groupedRows()
    }

    private func pluginRow(_ plugin: InstalledPlugin) -> some View {
        DisclosureGroup {
            ForEach(plugin.scrapers) { scraper in
                Toggle(isOn: Binding(get: { nuvio.isScraperOn(scraper) }, set: { nuvio.setScraper(scraper, enabled: $0) })) {
                    SubtitleRow(title: scraper.name,
                                subtitle: Self.kinds(scraper))
                }
                .disabled(!scraper.available)
            }
        } label: {
            SubtitleRow(title: plugin.name,
                        subtitle: plugin.problem ?? "\(plugin.scrapers.count { nuvio.isScraperOn($0) }) of \(plugin.scrapers.count) on")
        }
    }

    private static func kinds(_ scraper: InstalledPlugin.Scraper) -> String {
        guard scraper.available else { return "Not available here" }
        let movies = scraper.types.contains("movie"), shows = scraper.types.contains { $0 != "movie" }
        return movies && shows ? "Movies and TV shows" : movies ? "Movies" : "TV shows"
    }

    private func addRepository() {
        guard !addingRepository, !repository.bunoTrim.isEmpty else { return }
        addingRepository = true
        repositoryProblem = nil
        Task {
            defer { addingRepository = false }
            do {
                try await nuvio.addPlugin(repository)
                repository = ""
                haptics.play(.success)
            } catch {
                repositoryProblem = error.localizedDescription
                haptics.play(.failure)
            }
        }
    }
}

/// What the account section asks for. The page shows it, because a sheet
/// or alert can't hang on a section's rows.
@MainActor
@Observable
final class NuvioAccountActions {
    var signingIn = false
    var asksSignOut = false
    var locked: NuvioProfile?
    var problem: String?
}

private struct NuvioAccountDialogs: ViewModifier {
    @Bindable var actions: NuvioAccountActions
    @Environment(HapticsService.self) private var haptics
    @State private var nuvio = NuvioStore.shared
    @State private var pin = ""

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $actions.signingIn) { NuvioSignInView() }
            .confirmationDialog("Sign out of Nuvio?", isPresented: $actions.asksSignOut, titleVisibility: .visible) {
                Button("Sign out", role: .destructive) { Task { await nuvio.signOut() } }
            } message: {
                Text("Your addons and history stay on this device. Nothing is deleted from the account.")
            }
            .alert(actions.locked.map { "PIN for \($0.name)" } ?? "",
                   isPresented: Binding(get: { actions.locked != nil }, set: { if !$0 { actions.locked = nil } }),
                   presenting: actions.locked) { profile in
                SecureField("PIN", text: $pin).keyboardType(.numberPad)
                Button("Open") { unlock(profile) }
                Button("Cancel", role: .cancel) { pin = "" }
            }
    }

    private func unlock(_ profile: NuvioProfile) {
        let typed = pin
        pin = ""
        Task {
            do {
                guard try await nuvio.verifyPIN(typed, for: profile) else {
                    actions.problem = "That PIN isn't right."
                    haptics.play(.failure)
                    return
                }
                await nuvio.open(profile, of: nuvio.profiles)
            } catch { actions.problem = error.localizedDescription }
        }
    }
}

/// The Nuvio account: sign in, the profile in use, and the last sync.
struct NuvioAccountSection: View {
    let actions: NuvioAccountActions
    @Environment(HapticsService.self) private var haptics
    @State private var nuvio = NuvioStore.shared

    var body: some View {
        Section {
            if let profile = nuvio.profile {
                Menu {
                    ForEach(nuvio.profiles) { other in
                        Button { pick(other) } label: {
                            if other.index == profile.index { Label(other.name, systemImage: "checkmark") }
                            else if other.hasPIN { Label(other.name, systemImage: "lock.fill") }
                            else { Text(other.name) }
                        }
                    }
                } label: {
                    HStack(spacing: Spacing.m) {
                        NuvioProfileMark(profile: profile, size: 40)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(profile.name).foregroundStyle(Palette.foreground)
                            Text(status)
                                .font(TypeRole.rowDetail.font)
                                .foregroundStyle(isBroken ? Palette.destructive : Palette.mutedForeground)
                        }
                        Spacer()
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(Palette.mutedForeground)
                    }
                    .contentShape(Rectangle())
                }
                if nuvio.isSignedIn {
                    Button("Sync now") { Task { await nuvio.syncNow() } }
                        .disabled(nuvio.sync == .syncing)
                } else {
                    Button("Sign in again") { actions.signingIn = true }
                }
                Button("Sign out of Nuvio", role: .destructive) { actions.asksSignOut = true }
            } else {
                Button("Sign in to Nuvio") {
                    haptics.play(.selection)
                    actions.signingIn = true
                }
                .accessibilityIdentifier("nuvio-sign-in")
            }
            if let problem = actions.problem { ListFooter(problem, isError: true) }
        } header: {
            ListHeader("Nuvio account")
        } footer: {
            ListFooter(nuvio.profile == nil
                ? "Optional. An account keeps your addons, library and where you left off the same on every device."
                : "Addons, plugins, library, watched marks and positions sync with this profile.")
        }
        .groupedRows()
    }

    private var isBroken: Bool { if case .failed = nuvio.sync { true } else { false } }
    private var status: String {
        switch nuvio.sync {
        case .syncing: "Syncing…"
        case let .done(date): "Synced \(date.formatted(date: .omitted, time: .shortened))"
        case let .failed(text): text
        case .idle: nuvio.server.isCustom ? nuvio.server.url : "Nuvio cloud"
        }
    }

    private func pick(_ profile: NuvioProfile) {
        guard profile.index != nuvio.profile?.index else { return }
        actions.problem = nil
        haptics.play(.selection)
        if profile.hasPIN { actions.locked = profile } else { Task { await nuvio.open(profile, of: nuvio.profiles) } }
    }
}

/// A profile's initial on its own color.
struct NuvioProfileMark: View {
    let profile: NuvioProfile
    let size: CGFloat

    var body: some View {
        Text(profile.name.prefix(1).uppercased())
            .font(.system(size: size * 0.44, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(Color(hex: UInt32(profile.colorHex.drop { $0 == "#" }.prefix(6), radix: 16) ?? 0x1E88E5),
                        in: RoundedRectangle(cornerRadius: size * 0.2, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// Signs in with a code typed on nuvio.tv, then asks which profile to use.
/// No password passes through this app.
struct NuvioSignInView: View {
    @Environment(HapticsService.self) private var haptics
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var nuvio = NuvioStore.shared
    @State private var code: NuvioCloud.DeviceCode?
    @State private var cloud: NuvioCloud?
    @State private var profiles: [NuvioProfile] = []
    @State private var locked: NuvioProfile?
    @State private var pin = ""
    @State private var problem: String?
    @State private var usesOwnServer = false
    @State private var address = ""
    /// Goes up to ask for a new code.
    @State private var attempt = 0
    @State private var opening = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: Spacing.xxl) {
                    if !profiles.isEmpty { profilePicker } else { codeStep }
                    if let problem {
                        Text(problem)
                            .font(.subheadline)
                            .foregroundStyle(Palette.destructive)
                    }
                }
                .multilineTextAlignment(.center)
                .padding(Spacing.xxl)
                .frame(maxWidth: 520)
                .frame(maxWidth: .infinity)
            }
            .background(Palette.background)
            .navigationTitle(profiles.isEmpty ? "Sign in to Nuvio" : "Choose a profile")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        .task(id: attempt) { await signIn() }
        .alert(locked.map { "PIN for \($0.name)" } ?? "", isPresented: Binding(get: { locked != nil }, set: { if !$0 { locked = nil } }),
               presenting: locked) { profile in
            SecureField("PIN", text: $pin).keyboardType(.numberPad)
            Button("Open") { unlock(profile, pin) }
            Button("Cancel", role: .cancel) {}
        }
    }

    @ViewBuilder private var codeStep: some View {
        if let code {
            Text("Open the page, sign in to your Nuvio account there and enter this code.")
                .foregroundStyle(Palette.mutedForeground)
            Text(code.code)
                .font(.system(size: 44, weight: .bold, design: .monospaced))
                .foregroundStyle(Palette.foreground)
                .textSelection(.enabled)
                .accessibilityLabel(code.code.map(String.init).joined(separator: " "))
            Button("Open \(code.page.host() ?? "Nuvio")") {
                UIPasteboard.general.string = code.code
                openURL(code.page)
            }
            .navigatorButton(.primary)
            HStack(spacing: Spacing.s) {
                ProgressView()
                Text("Waiting for you to approve it").foregroundStyle(Palette.mutedForeground)
            }
            .font(.subheadline)
        } else if problem == nil, !usesOwnServer || attempt > 0 {
            ProgressView().padding(.vertical, Spacing.xxxl)
        }
        if problem != nil { Button("Try again") { attempt += 1 }.navigatorButton(.secondary) }

        VStack(spacing: Spacing.m) {
            Toggle("Use my own Nuvio server", isOn: $usesOwnServer)
            if usesOwnServer {
                TextField("Server address", text: $address, prompt: Text("nuvio.example.com"))
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .multilineTextAlignment(.leading)
                    .padding(Spacing.m)
                    .background(Palette.muted, in: RoundedRectangle(cornerRadius: Radius.card))
                Button("Get a code from it") { attempt += 1 }
                    .navigatorButton(.secondary)
                    .disabled(address.bunoTrim.isEmpty)
            }
        }
        .font(.subheadline)
        .onChange(of: usesOwnServer) { _, own in
            if !own { attempt += 1 }
        }
    }

    private var profilePicker: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), spacing: Spacing.xl)], spacing: Spacing.xl) {
            ForEach(profiles) { profile in
                Button { choose(profile) } label: {
                    VStack(spacing: Spacing.m) {
                        NuvioProfileMark(profile: profile, size: 96)
                        HStack(spacing: 4) {
                            if profile.hasPIN { Image(systemName: "lock.fill").font(.caption) }
                            Text(profile.name).lineLimit(1)
                        }
                        .foregroundStyle(Palette.foreground)
                    }
                }
                .cardButton()
                .disabled(opening)
            }
        }
    }

    private func signIn() async {
        guard profiles.isEmpty else { return }
        code = nil
        problem = nil
        do {
            let server = usesOwnServer && !address.bunoTrim.isEmpty ? try await NuvioCloud.discover(address) : NuvioServer.official
            let (cloud, code) = try await nuvio.startSignIn(server: server, device: "BunoFlix on \(UIDevice.current.name)")
            self.cloud = cloud
            self.code = code
            let found = try await nuvio.finishSignIn(cloud, code)
            haptics.play(.success)
            profiles = found
            if found.count == 1, let only = found.first, !only.hasPIN { choose(only) }
        } catch {
            guard !Task.isCancelled else { return }
            code = nil
            problem = error.localizedDescription
        }
    }

    private func choose(_ profile: NuvioProfile) {
        problem = nil
        if profile.hasPIN {
            pin = ""
            locked = profile
        } else { open(profile) }
    }

    private func unlock(_ profile: NuvioProfile, _ pin: String) {
        Task {
            do {
                if try await nuvio.verifyPIN(pin, for: profile, on: cloud) { open(profile) } else {
                    problem = "That PIN isn't right."
                    haptics.play(.failure)
                }
            } catch { problem = error.localizedDescription }
        }
    }

    private func open(_ profile: NuvioProfile) {
        guard !opening else { return }
        opening = true
        Task {
            // the sheet closes at once; the first sync goes on behind it.
            let opened = Task { await nuvio.open(profile, of: profiles, on: cloud) }
            dismiss()
            await opened.value
        }
    }
}
#endif
