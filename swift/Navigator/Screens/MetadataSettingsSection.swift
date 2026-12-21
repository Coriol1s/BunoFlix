import NavigatorKit
import SwiftUI

// parity: settings.metadata-sources
/// The metadata source, as a list of options with a checkmark, and a row per
/// API key that opens `MetadataCredentialView`.
struct MetadataSettingsSection: View {
    @Environment(HapticsService.self) private var haptics
    @State private var pending: MetadataProvider?
    @State private var error: String?

    let settings: MetadataSettings

    var body: some View {
        switch settings.status {
        case .loading:
            Section {
                HStack(spacing: Spacing.s) {
                    ProgressView()
                    Text("Loading metadata settings")
                        .foregroundStyle(Palette.mutedForeground)
                }
            } header: {
                ListHeader("Metadata source")
            }
            .groupedRows()
        case .unavailable:
            Section {
                Button("Try again") { settings.restore() }
                    .accessibilityIdentifier("metadata-retry")
            } header: {
                ListHeader("Metadata source")
            } footer: {
                ListFooter("Could not open secure storage for metadata settings.", isError: true)
            }
            .groupedRows()
        case .ready:
            sources
            keys
        }
    }

    private var sources: some View {
        Section {
            ForEach(MetadataProvider.allCases, id: \.self) { provider in
                sourceRow(provider)
            }
        } header: {
            ListHeader("Metadata source")
        } footer: {
            if let error {
                ListFooter(error, isError: true)
            } else {
                ListFooter(settings.preferences.provider.selectionMessage)
            }
        }
        .groupedRows()
        .accessibilityIdentifier("metadata-settings")
    }

    @ViewBuilder
    private func sourceRow(_ provider: MetadataProvider) -> some View {
        if provider == .tmdb && settings.preferences.tmdbToken == nil {
            // Without a token, TMDB cannot be selected. The row opens the
            // token page instead, so the fix is one tap away.
            NavigationLink(value: RoutePush(route: .metadataCredential(id: MetadataCredential.tmdb.rawValue))) {
                SubtitleRow(title: provider.title, subtitle: "Needs a TMDB token")
            }
            .accessibilityHint("Opens the TMDB token page")
            .accessibilityIdentifier("metadata-source-\(provider.rawValue)")
        } else {
            selectableSourceRow(provider)
        }
    }

    private func selectableSourceRow(_ provider: MetadataProvider) -> some View {
        let selected = settings.preferences.provider == provider
        return Button {
            select(provider)
        } label: {
            HStack(spacing: Spacing.m) {
                Text(provider.title)
                    .foregroundStyle(Palette.foreground)
                Spacer(minLength: Spacing.s)
                if pending == provider {
                    ProgressView()
                } else if selected {
                    LucideIcon(.check, size: 20, strokeWidth: 2.5)
                        .foregroundStyle(Palette.primary)
                }
            }
            .contentShape(Rectangle())
        }
        .disabled(settings.isSaving)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("metadata-source-\(provider.rawValue)")
    }

    private var keys: some View {
        Section {
            ForEach(MetadataCredential.allCases) { credential in
                NavigationLink(value: RoutePush(route: .metadataCredential(id: credential.rawValue))) {
                    LabeledContent(credential.title) {
                        Text(credential.value(in: settings.preferences) == nil ? "Not set" : "Saved")
                    }
                }
                .accessibilityIdentifier("metadata-\(credential.rawValue)")
            }
        } header: {
            ListHeader("API keys")
        } footer: {
            ListFooter("TMDB adds catalogs, title details and artwork. MDBList adds Rotten Tomatoes scores. Keys stay on this device.")
        }
        .groupedRows()
    }

    private func select(_ provider: MetadataProvider) {
        guard settings.preferences.provider != provider, !settings.isSaving else { return }
        haptics.play(.selection)
        var updated = settings.preferences
        updated.provider = provider
        pending = provider
        error = nil
        Task {
            defer { pending = nil }
            do {
                try await settings.save(updated)
            } catch {
                self.error = error.localizedDescription
                AccessibilityNotification.Announcement(error.localizedDescription).post()
            }
        }
    }
}

/// One API key, pushed from Settings: a secure field with Save in the
/// navigation bar, and Remove in red once a key is saved. Saving or
/// removing returns to Settings.
struct MetadataCredentialView: View {
    @Environment(AppModel.self) private var model
    @Environment(HapticsService.self) private var haptics
    @Environment(\.dismiss) private var dismiss
    @State private var draft = ""
    @State private var error: String?
    @FocusState private var editing: Bool

    let id: String

    var body: some View {
        if let credential = MetadataCredential(rawValue: id) {
            form(credential)
        } else {
            Text("This setting is not available.")
                .foregroundStyle(Palette.mutedForeground)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Palette.groupedBackground)
        }
    }

    private var settings: MetadataSettings { model.metadataSettings }
    private var value: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func form(_ credential: MetadataCredential) -> some View {
        let saved = credential.value(in: settings.preferences) != nil
        return Form {
            Section {
                SecureField(credential.label, text: $draft, prompt: Text(saved ? "Replace the saved \(credential.noun)" : credential.placeholder))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused($editing)
                    .submitLabel(.done)
                    .onSubmit { commit(credential) }
                    .disabled(settings.isSaving)
                    .accessibilityLabel(credential.label)
                    .accessibilityIdentifier("metadata-\(credential.rawValue)-input")
            } header: {
                ListHeader(credential.label)
            } footer: {
                if let error {
                    ListFooter(error, isError: true)
                } else {
                    ListFooter(saved ? "\(credential.help) Saved on this device." : credential.help)
                }
            }
            .groupedRows()

            if saved {
                Section {
                    Button(credential.removeLabel, role: .destructive) {
                        Task { await update(credential, value: nil) }
                    }
                    .disabled(settings.isSaving)
                    .accessibilityIdentifier("metadata-\(credential.rawValue)-remove")
                }
                .groupedRows()
            }
        }
        .groupedList()
        #if os(iOS)
        .listPageHeader(credential.title)
        #else
        .navigationTitle(credential.title)
        #endif
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                if settings.isSaving {
                    ProgressView()
                } else {
                    Button("Save") { commit(credential) }
                        .disabled(value.isEmpty)
                        .accessibilityIdentifier("metadata-\(credential.rawValue)-save")
                }
            }
        }
        .onAppear { editing = !saved }
    }

    private func commit(_ credential: MetadataCredential) {
        let value = value
        guard !settings.isSaving, !value.isEmpty else { return }
        Task { await update(credential, value: value) }
    }

    private func update(_ credential: MetadataCredential, value: String?) async {
        guard !settings.isSaving else { return }
        var preferences = settings.preferences
        credential.set(value, in: &preferences)
        error = nil
        do {
            try await settings.save(preferences)
            haptics.play(.selection)
            editing = false
            dismiss()
        } catch {
            self.error = error.localizedDescription
            AccessibilityNotification.Announcement(error.localizedDescription).post()
        }
    }
}

enum MetadataCredential: String, CaseIterable, Identifiable {
    case tmdb
    case mdblist

    var id: Self { self }
    var title: String { self == .tmdb ? "TMDB" : "MDBList" }
    var label: String { self == .tmdb ? "API Read Access Token" : "API key" }
    var noun: String { self == .tmdb ? "token" : "key" }
    var placeholder: String { self == .tmdb ? "Paste your token" : "Paste your key" }
    var removeLabel: String { self == .tmdb ? "Remove token" : "Remove key" }

    var help: String {
        switch self {
        case .tmdb: "A TMDB token turns on TMDB catalogs on Home, title details and artwork."
        case .mdblist: "An MDBList key adds Rotten Tomatoes critic scores to movie and TV details."
        }
    }

    func value(in preferences: MetadataPreferences) -> String? {
        switch self {
        case .tmdb: preferences.tmdbToken
        case .mdblist: preferences.mdbListKey
        }
    }

    func set(_ value: String?, in preferences: inout MetadataPreferences) {
        switch self {
        case .tmdb:
            preferences.tmdbToken = value
            // A new token switches Cinemeta to TMDB, as before. Jellyfin stays
            // the source until it is changed in Settings. Removing the token
            // moves TMDB back to Jellyfin.
            if value == nil {
                if preferences.provider == .tmdb { preferences.provider = .jellyfin }
            } else if preferences.provider == .cinemeta {
                preferences.provider = .tmdb
            }
        case .mdblist:
            preferences.mdbListKey = value
        }
    }
}

private extension MetadataProvider {
    var title: String {
        switch self {
        case .jellyfin: "Jellyfin"
        case .tmdb: "TMDB"
        case .cinemeta: "Cinemeta"
        }
    }

    var selectionMessage: String {
        self == .jellyfin ? "Library titles use Jellyfin. Other titles use Cinemeta."
            : "Title details and discovery use \(title)."
    }
}
