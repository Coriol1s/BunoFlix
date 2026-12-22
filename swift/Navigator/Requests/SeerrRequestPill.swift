#if os(iOS)
import NavigatorKit
import SwiftUI

// parity: browse.requests
/// The Request pill in a title page's action row, in the secondary pill
/// style. It says how far an earlier request got and is disabled once
/// there is nothing to send. A movie sends in one tap; a show opens the
/// season sheet. A library show with seasons left to ask for gets it in
/// the season header instead, as "Request seasons".
struct SeerrRequestPill: View {
    let model: SeerrTitleModel
    let type: SeerrMediaType
    /// The title, for the TMDB lookup.
    let title: CatalogTitle
    /// "Request seasons" in the episode rail's season header, for a library
    /// show missing seasons, instead of the "Request" pill in the action row.
    var seasonHeader = false

    @Environment(SeerrAccount.self) private var account: SeerrAccount?
    @Environment(MetadataSettings.self) private var metadataSettings: MetadataSettings?
    @Environment(HapticsService.self) private var haptics
    @State private var picking = false
    /// BunoFlix: the full request sheet, with seasons, episodes, 4K, server, profile and folder.
    @State private var requestItem: SeerrMediaItem?

    private var metadata: MetadataClient { metadataSettings?.client ?? MetadataClient() }

    var body: some View {
        if let status = model.status, model.isVisible {
            let state = status.displayState(for: type)
            let requestable = status.isRequestable(for: type)
            let progress = BunoAvailability.shared.progress(status, type: type)
            let label = progress?.label ?? state.pillLabel
            let sending = model.isSending && !picking
            // a stack, not a group, so the sheet stays attached when the header action goes away
            ZStack {
                if seasonHeader {
                    // beside the season menu, where the seasons are: a plus in the play row read as "add to list".
                    // plain text like a section header's "See all", so it stays quieter than the season title
                    if requestable {
                        Button {
                            haptics.play(.impact)
                            start(status)
                        } label: {
                            HStack(spacing: Spacing.xs) {
                                LucideIcon(.plus, size: 16, strokeWidth: 2.25)
                                Text("Request seasons")
                                    .lineLimit(1)
                            }
                            .navigatorFont(.control)
                            .foregroundStyle(Palette.mutedForeground)
                            .frame(minHeight: ControlMetrics.minHeight)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(HeaderActionPressStyle())
                        .fixedSize()
                        .accessibilityLabel("Request more seasons of \(title.name) on Seerr")
                    }
                } else {
                    Button {
                        haptics.play(.impact)
                        start(status)
                    } label: {
                        HStack(spacing: Spacing.s) {
                            if sending {
                                ProgressView()
                            } else {
                                LucideIcon(progress?.icon ?? state.pillIcon, size: ControlMetrics.iconSize, strokeWidth: ControlMetrics.actionIconStroke)
                            }
                            Text(sending ? "Requesting…" : label)
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .pillButton(.secondary)
                    .accessibilityLabel(requestable ? "\(label) \(title.name) on Seerr" : "\(title.name): \(label.lowercased()) on Seerr")
                    .accessibilityValue(sending ? "In progress" : "")
                }
            }
            .disabled(!requestable || model.isSending)
            .accessibilityIdentifier("title-request")
            .task(id: state) {
                if state == .processing { await BunoAvailability.shared.load() }
            }
            #if os(iOS)
            .sheet(item: $requestItem, onDismiss: {
                Task { await model.refresh(account: account, metadata: metadata, title: title, type: type) }
            }) { item in
                BunoRequestSheet(item: item)
            }
            #endif
            .sheet(isPresented: $picking, onDismiss: { model.errorMessage = nil }) {
                SeerrSeasonSheet(model: model, name: title.name) { seasons in
                    await send(seasons)
                }
            }
            // a show's errors show in its sheet
            .alert("Could not request", isPresented: Binding(
                get: { !picking && model.errorMessage != nil },
                set: { if !$0 { model.errorMessage = nil } }
            )) {
                Button("OK", role: .cancel) { model.errorMessage = nil }
            } message: {
                Text(model.errorMessage ?? "")
            }
        }
    }

    private func start(_ status: SeerrTitleStatus) {
        model.errorMessage = nil
        #if os(iOS)
        Task {
            if let id = await model.resolveTMDBID(for: title, metadata: metadata) {
                requestItem = SeerrMediaItem(tmdbID: id, type: type, title: title.name, year: title.year,
                                             poster: title.poster, backdrop: title.backdrop,
                                             state: status.displayState(for: type))
            } else if type == .movie {
                _ = await send([])
            } else {
                picking = true
            }
        }
        return
        #endif
        if type == .movie {
            Task { _ = await send([]) }
        } else {
            picking = true
        }
    }

    private func send(_ seasons: [Int]) async -> Bool {
        let sent = await model.send(account: account, title: title, metadata: metadata, type: type, seasons: seasons)
        if sent {
            haptics.play(.success)
            AccessibilityNotification.Announcement("Requested \(title.name)").post()
        } else {
            haptics.play(.failure)
        }
        return sent
    }
}

/// A text action's press: it dims, as the synopsis "More" does, since a
/// scale on bare text reads as a jitter.
private struct HeaderActionPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.7 : 1)
    }
}

extension SeerrState {
    /// The pill's words, as on the web app.
    var pillLabel: String {
        switch self {
        case .available: "Available"
        case .processing: "Approved"
        case .pending: "Requested"
        case .blocked: "Blocked"
        // a declined or failed request is just another chance to ask, so it reads like a fresh one
        case .requestable, .partial, .declined, .failed: "Request"
        }
    }

    var pillIcon: Lucide {
        switch self {
        case .pending: .clock
        case .processing: .clock
        case .available: .check
        case .blocked: .circleSlash
        case .partial, .declined, .failed, .requestable: .plus
        }
    }
}

extension SeerrProgress {
    var label: String {
        switch self {
        case .downloading: "Downloading"
        case .unreleased: "Unreleased"
        case .unavailable: "Unavailable"
        case .ready: "Available"
        }
    }

    var icon: Lucide {
        switch self {
        case .downloading: .download
        case .unreleased: .clock
        case .unavailable: .searchX
        case .ready: .check
        }
    }
}

/// The seasons of a show, to choose what to request. Seasons nobody asked
/// for are a checklist and start checked; seasons on the server or already
/// asked for sit below with their state. Like the Filters sheet: no Cancel
/// beside the grabber's swipe, only Close, and a Request checkmark at the top trailing
/// edge.
struct SeerrSeasonSheet: View {
    let model: SeerrTitleModel
    let name: String
    /// Sends the request and says whether it went through.
    let send: ([Int]) async -> Bool

    @Environment(\.dismiss) private var dismiss
    @Environment(HapticsService.self) private var haptics
    @State private var chosen: Set<Int>

    init(model: SeerrTitleModel, name: String, send: @escaping ([Int]) async -> Bool) {
        self.model = model
        self.name = name
        self.send = send
        _chosen = State(initialValue: Set(model.status?.openSeasons.map(\.seasonNumber) ?? []))
    }

    private var seasons: [SeerrSeason] { model.status?.seasons ?? [] }
    private var open: [SeerrSeason] { seasons.filter(\.isOpen) }
    private var settled: [SeerrSeason] { seasons.filter { !$0.isOpen } }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ForEach(open) { season in
                        row(season)
                    }
                } header: {
                    ListHeader("Seasons to request")
                } footer: {
                    if let message = model.errorMessage {
                        ListFooter(message, isError: true)
                            .accessibilityIdentifier("seerr-seasons-error")
                    }
                }
                .groupedRows()
                if !settled.isEmpty {
                    Section {
                        ForEach(settled) { season in
                            HStack(spacing: Spacing.m) {
                                Text(season.name)
                                    .foregroundStyle(Palette.foreground)
                                Spacer(minLength: 0)
                                Text(model.status.flatMap { BunoAvailability.shared.progress(season, of: $0)?.label } ?? season.detail)
                                    .font(TypeRole.rowDetail.font)
                                    .foregroundStyle(Palette.mutedForeground)
                            }
                            .lineLimit(1)
                            .accessibilityElement(children: .combine)
                            .accessibilityIdentifier("seerr-season-\(season.seasonNumber)")
                        }
                    } header: {
                        ListHeader("Available or requested")
                    }
                    .groupedRows()
                }
            }
            .groupedList()
            .navigationTitle(name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    // the system close, as the Seerr and sign-in sheets have; a swipe down does the same
                    SheetCloseButton { dismiss() }
                        .disabled(model.isSending)
                        .accessibilityIdentifier("seerr-seasons-close")
                }
                ToolbarItem(placement: .confirmationAction) {
                    submitButton
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        // a sheet in flight keeps its choices until the request finishes
        .interactiveDismissDisabled(model.isSending)
    }

    /// One open season: a checklist row, checked while it will be sent.
    private func row(_ season: SeerrSeason) -> some View {
        let isOn = chosen.contains(season.seasonNumber)
        return Button {
            haptics.play(.selection)
            if isOn { chosen.remove(season.seasonNumber) } else { chosen.insert(season.seasonNumber) }
        } label: {
            HStack(spacing: Spacing.m) {
                if season.detail.isEmpty {
                    Text(season.name).foregroundStyle(Palette.foreground)
                } else {
                    SubtitleRow(title: season.name, subtitle: season.detail)
                }
                Spacer(minLength: 0)
                LucideIcon(.check, size: ControlMetrics.iconSize, strokeWidth: ControlMetrics.actionIconStroke)
                    .foregroundStyle(Palette.primary)
                    .opacity(isOn ? 1 : 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(model.isSending)
        .accessibilityAddTraits(isOn ? .isSelected : [])
        .accessibilityIdentifier("seerr-season-\(season.seasonNumber)")
    }

    @ViewBuilder private var submitButton: some View {
        let action = {
            Task {
                if await send(chosen.sorted()) { dismiss() }
            }
        }
        Group {
            if model.isSending {
                ProgressView()
                    .accessibilityLabel("Requesting")
            } else {
                // a round check the size of the close x, so the name sits in the optical center
                SheetConfirmButton(title: "Request", spoken: buttonLabel) { _ = action() }
            }
        }
        .disabled(chosen.isEmpty)
        .accessibilityIdentifier("seerr-seasons-submit")
    }

    /// What the confirm button sends, for VoiceOver: "Request all" when
    /// every open season is checked, else the count.
    private var buttonLabel: String {
        if chosen.count == open.count && open.count > 1 { return "Request all seasons" }
        return chosen.count == 1 ? "Request 1 season" : "Request \(chosen.count) seasons"
    }
}

private extension SeerrSeason {
    /// The state in words, or the episode count for a season nobody asked for.
    var detail: String {
        switch state {
        case .available: "Available"
        case .processing: "Approved"
        case .pending: "Requested"
        case .declined: "Declined"
        case .failed: "Failed"
        default: episodeCount > 0 ? "\(episodeCount) episode\(episodeCount == 1 ? "" : "s")" : ""
        }
    }
}
#endif
