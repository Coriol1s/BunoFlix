#if os(iOS)
import NavigatorKit
import PhotosUI
import SwiftUI
import UIKit

// The title page's admin tools, as in the Flutter app: Identify, Edit
// metadata, Change artwork and Delete. Jellyfin checks the account's rights
// on every call; the menu only hides what the account cannot do.

struct BunoAdminError: LocalizedError {
    let errorDescription: String?
}

@MainActor
struct BunoAdminAPI {
    let jellyfin: BunoJellyfin

    @discardableResult
    func send(_ path: String, _ query: [String: String] = [:], method: String = "GET", json: Any? = nil) async throws -> Data {
        // applying a match makes the server fetch everything again before it answers.
        guard let request = jellyfin.request(path, query, method: method, json: json, timeout: 120) else {
            throw BunoAdminError(errorDescription: "The server address isn't valid.")
        }
        return try await run(request)
    }

    func upload(_ path: String, jpeg: Data) async throws {
        guard var request = jellyfin.request(path, method: "POST", timeout: 120) else {
            throw BunoAdminError(errorDescription: "The server address isn't valid.")
        }
        request.setValue("image/jpeg", forHTTPHeaderField: "Content-Type")
        request.httpBody = jpeg.base64EncodedData()
        _ = try await run(request)
    }

    private func run(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        switch status {
        case 200..<300: return data
        case 401, 403: throw BunoAdminError(errorDescription: "Your Jellyfin account isn't allowed to do that.")
        case 404: throw BunoAdminError(errorDescription: "The server no longer has this item.")
        default: throw BunoAdminError(errorDescription: "The server answered with an error (\(status)).")
        }
    }

    func item(_ id: String) async throws -> JSONObject {
        let data = try await send("/Users/\(jellyfin.session.userID)/Items/\(id)", ["fields": "CanDelete"])
        guard let object = BunoJSON.object(data) else { throw BunoAdminError(errorDescription: "The server's answer couldn't be read.") }
        return object
    }

    struct Rights: Equatable {
        var admin = false
        var delete = false
        var any: Bool { admin || delete }
    }

    /// What this account may do with an item.
    func rights(for id: String) async -> Rights {
        async let me = jellyfin.get("/Users/Me")
        async let target = jellyfin.get("/Users/\(jellyfin.session.userID)/Items/\(id)", ["fields": "CanDelete"])
        let policy = BunoJSON.object(await me)?[obj: "Policy"] ?? [:]
        let found = BunoJSON.object(await target) ?? [:]
        return Rights(admin: BunoJSON.bool(policy["IsAdministrator"]) ?? false, delete: BunoJSON.bool(found["CanDelete"]) ?? false)
    }

    func delete(_ id: String) async throws {
        try await send("/Items/\(id)", method: "DELETE")
    }
}

/// The item an admin tool works on: the title, or one of its episodes.
struct BunoAdminTarget: Identifiable, Hashable {
    enum Tool: Hashable { case identify, edit, artwork }
    let itemID: String
    let name: String
    let kind: MediaKind
    var tool: Tool = .edit
    var id: String { "\(itemID)-\(tool)" }
}

/// What an episode card's menu offers an admin.
struct BunoEpisodeAdmin {
    /// Nil when the account may only delete.
    var edit: (() -> Void)?
    var artwork: (() -> Void)?
    var delete: (() -> Void)?
}

/// The sheet for one tool.
struct BunoAdminSheet: View {
    let target: BunoAdminTarget
    let jellyfin: BunoJellyfin
    /// Runs after the server took a change.
    let changed: (BunoAdminTarget.Tool) -> Void

    var body: some View {
        NavigationStack {
            switch target.tool {
            case .identify: BunoIdentifyView(target: target, api: BunoAdminAPI(jellyfin: jellyfin)) { changed(.identify) }
            case .edit: BunoMetadataEditor(target: target, api: BunoAdminAPI(jellyfin: jellyfin)) { changed(.edit) }
            case .artwork: BunoArtworkPicker(target: target, api: BunoAdminAPI(jellyfin: jellyfin)) { changed(.artwork) }
            }
        }
    }
}

// MARK: - Identify

private struct BunoIdentifyView: View {
    let target: BunoAdminTarget
    let api: BunoAdminAPI
    let changed: () -> Void

    private struct Result: Identifiable {
        let id: Int
        let raw: JSONObject
        var name: String { raw.str("Name") ?? "Unknown" }
        var year: String? { raw.str("ProductionYear") }
        var image: URL? { raw.str("ImageUrl").flatMap { URL(string: $0) } }
        var facts: String { [year, raw.str("SearchProviderName")].compactMap { $0 }.joined(separator: " · ") }
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(HapticsService.self) private var haptics
    @State private var name = ""
    @State private var year = ""
    @State private var ids: [String: String] = [:]
    @State private var current: [String: String] = [:]
    @State private var path: String?
    @State private var results: [Result] = []
    @State private var searched = false
    @State private var busy = false
    @State private var message: String?
    @State private var chosen: Result?

    private let providers = ["Imdb", "Tmdb", "Tvdb"]

    var body: some View {
        Form {
            Section {
                TextField("Name", text: $name)
                TextField("Year", text: $year).keyboardType(.numberPad)
                ForEach(providers, id: \.self) { key in
                    LabeledContent(key == "Imdb" ? "IMDb ID" : "\(key.uppercased()) ID") {
                        TextField(current[key] ?? "None", text: Binding(get: { ids[key] ?? "" }, set: { ids[key] = $0 }))
                            .multilineTextAlignment(.trailing)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                }
                Button {
                    Task { await search() }
                } label: {
                    HStack {
                        Text(busy ? "Working…" : "Search")
                        Spacer()
                        if busy { ProgressView() }
                    }
                }
                .disabled(busy || (name.bunoTrim.isEmpty && ids.values.allSatisfy { $0.bunoTrim.isEmpty }))
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Text("An ID finds the exact title. The grey IDs are the ones it has now.")
                    if let path { Text(path).textSelection(.enabled) }
                    if let message { Text(message).foregroundStyle(.red) }
                }
            }
            if !results.isEmpty {
                Section("Matches") {
                    ForEach(results) { result in
                        Button { chosen = result } label: { row(result) }
                            .buttonStyle(.plain)
                            .disabled(busy)
                    }
                }
            } else if searched, !busy {
                Section { Text("No matches. Try fewer details, or an ID.").foregroundStyle(.secondary) }
            }
        }
        .navigationTitle("Identify")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        .task { await load() }
        .confirmationDialog(chosen.map { "Use \($0.name)\($0.year.map { " (\($0))" } ?? "")?" } ?? "", isPresented: Binding(
            get: { chosen != nil }, set: { if !$0 { chosen = nil } }
        ), titleVisibility: .visible, presenting: chosen) { result in
            Button("Use, and replace artwork") { Task { await apply(result, artwork: true) } }
            Button("Use, and keep artwork") { Task { await apply(result, artwork: false) } }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("The server replaces this title's details with the match.")
        }
        .interactiveDismissDisabled(busy)
    }

    private func row(_ result: Result) -> some View {
        HStack(alignment: .top, spacing: 12) {
            AsyncImage(url: result.image) { $0.resizable().scaledToFill() } placeholder: { Color.secondary.opacity(0.15) }
                .frame(width: 54, height: 81)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 4) {
                Text(result.name).font(.headline)
                Text(result.facts).font(.subheadline).foregroundStyle(.secondary)
                if let overview = result.raw.str("Overview") {
                    Text(overview).font(.footnote).foregroundStyle(.secondary).lineLimit(3)
                }
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
    }

    private func load() async {
        guard name.isEmpty, let item = try? await api.item(target.itemID) else {
            if name.isEmpty { name = target.name }
            return
        }
        name = item.str("Name") ?? target.name
        year = item.str("ProductionYear") ?? ""
        path = item.str("Path")
        for (key, value) in item[obj: "ProviderIds"] ?? [:] { current[key] = BunoJSON.string(value) }
        if BunoJSON.bool(item["LockData"]) == true { message = "This title is locked. Unlock it in Edit metadata first." }
    }

    private func search() async {
        busy = true
        message = nil
        defer { busy = false }
        var given: [String: String] = [:]
        for (key, value) in ids {
            let trimmed = value.bunoTrim
            guard !trimmed.isEmpty else { continue }
            // IMDb IDs start with tt, which a pasted number often lacks.
            given[key] = key == "Imdb" && trimmed.allSatisfy(\.isNumber) ? "tt\(trimmed)" : trimmed
        }
        do {
            var found = try await query(name: name.bunoTrim, ids: given)
            // an ID that disagrees with the typed name finds nothing, so try each alone.
            if found.isEmpty, !given.isEmpty { found = try await query(name: "", ids: given) }
            if found.isEmpty, !given.isEmpty, !name.bunoTrim.isEmpty { found = try await query(name: name.bunoTrim, ids: [:]) }
            results = found.enumerated().map { Result(id: $0.offset, raw: $0.element) }
            searched = true
        } catch {
            message = error.localizedDescription
        }
    }

    private func query(name: String, ids: [String: String]) async throws -> [JSONObject] {
        var info: JSONObject = ["Name": name]
        if let year = Int(year.bunoTrim) { info["Year"] = year }
        if !ids.isEmpty { info["ProviderIds"] = ids }
        let type = target.kind == .movie ? "Movie" : "Series"
        let data = try await api.send("/Items/RemoteSearch/\(type)", method: "POST",
                                      json: ["SearchInfo": info, "ItemId": target.itemID, "IncludeDisabledProviders": false] as JSONObject)
        return (BunoJSON.array(data) ?? []).compactMap { $0 as? JSONObject }
    }

    private func apply(_ result: Result, artwork: Bool) async {
        busy = true
        message = nil
        defer { busy = false }
        do {
            try await api.send("/Items/RemoteSearch/Apply/\(target.itemID)", ["replaceAllImages": artwork ? "true" : "false"],
                               method: "POST", json: result.raw)
            haptics.play(.success)
            changed()
            dismiss()
        } catch {
            haptics.play(.failure)
            message = error.localizedDescription
        }
    }
}

// MARK: - Edit metadata

private struct BunoMetadataEditor: View {
    let target: BunoAdminTarget
    let api: BunoAdminAPI
    let changed: () -> Void

    /// What the server's update call reads. It writes the whole item, so all
    /// of these go back, changed or not.
    private static let kept = [
        "Id", "Name", "OriginalTitle", "OriginalLanguage", "ForcedSortName", "CommunityRating", "CriticRating", "IndexNumber",
        "AirsBeforeSeasonNumber", "AirsAfterSeasonNumber", "AirsBeforeEpisodeNumber", "ParentIndexNumber", "DisplayOrder",
        "Album", "AlbumArtists", "ArtistItems", "SeriesName", "Overview", "Status", "AirDays", "AirTime", "Genres", "Tags",
        "Studios", "PremiereDate", "DateCreated", "EndDate", "ProductionYear", "Height", "AspectRatio", "Video3DFormat",
        "OfficialRating", "CustomRating", "People", "LockData", "LockedFields", "ProviderIds", "PreferredMetadataLanguage",
        "PreferredMetadataCountryCode", "ProductionLocations", "RunTimeTicks", "Taglines",
    ]

    @Environment(\.dismiss) private var dismiss
    @Environment(HapticsService.self) private var haptics
    @State private var item: JSONObject?
    @State private var text: [String: String] = [:]
    @State private var original: [String: String] = [:]
    @State private var locked = false
    @State private var wasLocked = false
    @State private var saving = false
    @State private var message: String?

    var body: some View {
        Form {
            if item != nil {
                Section("Title") {
                    field("Name", "Name")
                    if target.kind != .episode { field("OriginalTitle", "Original title") }
                    field("ForcedSortName", "Sort title")
                    if target.kind != .episode { field("Tagline", "Tagline") }
                }
                Section("Synopsis") {
                    TextField("Synopsis", text: binding("Overview"), axis: .vertical).lineLimit(4...14)
                }
                Section("Details") {
                    if target.kind == .episode {
                        field("ParentIndexNumber", "Season", .numberPad)
                        field("IndexNumber", "Episode", .numberPad)
                    }
                    field("ProductionYear", "Year", .numberPad)
                    field("PremiereDate", target.kind == .movie ? "Release date" : "First aired", .numbersAndPunctuation, prompt: "2026-12-31")
                    field("OfficialRating", "Certificate")
                    field("CommunityRating", "Rating out of 10", .decimalPad)
                    if target.kind == .series {
                        Picker("Status", selection: binding("Status")) {
                            Text("Not set").tag("")
                            Text("Continuing").tag("Continuing")
                            Text("Ended").tag("Ended")
                            Text("Unreleased").tag("Unreleased")
                        }
                    }
                }
                Section {
                    field("Genres", "Genres")
                    field("Tags", "Tags")
                    field("Studios", "Studios")
                } header: {
                    Text("Lists")
                } footer: {
                    Text("Separate names with commas.")
                }
                Section("IDs") {
                    field("Imdb", "IMDb", plain: true)
                    field("Tmdb", "TMDB", plain: true)
                    field("Tvdb", "TVDB", plain: true)
                }
                Section {
                    Toggle("Lock this title", isOn: $locked)
                } footer: {
                    Text("A locked title keeps your changes when the server refreshes its details.")
                }
            } else if message == nil {
                ProgressView().frame(maxWidth: .infinity)
            }
            if let message { Section { Text(message).foregroundStyle(.red) } }
        }
        .navigationTitle("Edit metadata")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                if saving {
                    ProgressView()
                } else {
                    Button("Save") { Task { await save() } }
                        .disabled(item == nil || (text == original && locked == wasLocked) || (text["Name"] ?? "").bunoTrim.isEmpty)
                }
            }
        }
        .task { await load() }
        .interactiveDismissDisabled(saving || text != original)
    }

    private func binding(_ key: String) -> Binding<String> {
        Binding(get: { text[key] ?? "" }, set: { text[key] = $0 })
    }

    private func field(_ key: String, _ label: String, _ keyboard: UIKeyboardType = .default, prompt: String = "Not set",
                       plain: Bool = false) -> some View {
        LabeledContent(label) {
            TextField(prompt, text: binding(key))
                .multilineTextAlignment(.trailing)
                .keyboardType(keyboard)
                .textInputAutocapitalization(plain ? .never : .sentences)
                .autocorrectionDisabled()
        }
    }

    private func load() async {
        guard item == nil else { return }
        do {
            let loaded = try await api.item(target.itemID)
            var values: [String: String] = [:]
            for key in ["Name", "OriginalTitle", "ForcedSortName", "Overview", "ProductionYear", "OfficialRating", "CommunityRating",
                        "Status", "ParentIndexNumber", "IndexNumber"] {
                values[key] = loaded.str(key) ?? ""
            }
            values["PremiereDate"] = String((loaded.str("PremiereDate") ?? "").prefix(10))
            values["Tagline"] = loaded[arr: "Taglines"].compactMap { $0 as? String }.first ?? ""
            values["Genres"] = loaded[arr: "Genres"].compactMap { $0 as? String }.joined(separator: ", ")
            values["Tags"] = loaded[arr: "Tags"].compactMap { $0 as? String }.joined(separator: ", ")
            values["Studios"] = loaded[arr: "Studios"].compactMap { ($0 as? JSONObject)?.str("Name") }.joined(separator: ", ")
            let ids = loaded[obj: "ProviderIds"] ?? [:]
            for key in ["Imdb", "Tmdb", "Tvdb"] { values[key] = ids.str(key) ?? "" }
            locked = BunoJSON.bool(loaded["LockData"]) ?? false
            wasLocked = locked
            text = values
            original = values
            item = loaded
        } catch {
            message = error.localizedDescription
        }
    }

    private func save() async {
        guard var edited = item else { return }
        message = nil
        func value(_ key: String) -> String? {
            let now = (text[key] ?? "").bunoTrim
            return now == (original[key] ?? "") ? nil : now
        }
        func list(_ text: String) -> [String] { text.split(separator: ",").map { String($0).bunoTrim }.filter { !$0.isEmpty } }

        for key in ["Name", "OriginalTitle", "ForcedSortName", "Overview", "OfficialRating", "Status"] {
            if let new = value(key) { edited[key] = new.isEmpty ? (NSNull() as Any) : (new as Any) }
        }
        for key in ["ProductionYear", "ParentIndexNumber", "IndexNumber"] {
            guard let new = value(key) else { continue }
            if new.isEmpty { edited[key] = NSNull() }
            else if let number = Int(new) { edited[key] = number }
            else { message = "\(new) isn't a whole number."; return }
        }
        if let new = value("CommunityRating") {
            if new.isEmpty { edited["CommunityRating"] = NSNull() }
            else if let number = Double(new.replacingOccurrences(of: ",", with: ".")), (0...10).contains(number) { edited["CommunityRating"] = number }
            else { message = "The rating must be between 0 and 10."; return }
        }
        if let new = value("PremiereDate") {
            if new.isEmpty { edited["PremiereDate"] = NSNull() }
            else if new.range(of: #"^\d{4}-(0[1-9]|1[0-2])-(0[1-9]|[12]\d|3[01])$"#, options: .regularExpression) != nil {
                edited["PremiereDate"] = "\(new)T00:00:00.0000000Z"
            } else { message = "Write the date as 2026-12-31."; return }
        }
        if let new = value("Tagline") { edited["Taglines"] = new.isEmpty ? [String]() : [new] }
        if let new = value("Genres") { edited["Genres"] = list(new) }
        if let new = value("Tags") { edited["Tags"] = list(new) }
        if let new = value("Studios") { edited["Studios"] = list(new).map { ["Name": $0] } }
        var ids = edited[obj: "ProviderIds"] ?? [:]
        for key in ["Imdb", "Tmdb", "Tvdb"] {
            if let new = value(key) { ids[key] = new.isEmpty ? nil : new }
        }
        edited["ProviderIds"] = ids
        edited["LockData"] = locked
        // the server fails on a missing list, so send an empty one.
        for key in ["Genres", "Tags", "Studios", "People", "LockedFields", "Taglines", "ProductionLocations"] where !(edited[key] is [Any]) {
            edited[key] = [Any]()
        }

        saving = true
        defer { saving = false }
        do {
            try await api.send("/Items/\(target.itemID)", method: "POST", json: edited.filter { Self.kept.contains($0.key) })
            haptics.play(.success)
            BunoServerCopy.shared.mark(target.itemID, "Metadata")
            changed()
            dismiss()
        } catch {
            haptics.play(.failure)
            message = error.localizedDescription
        }
    }
}

// MARK: - Change artwork

private struct BunoArtworkPicker: View {
    let target: BunoAdminTarget
    let api: BunoAdminAPI
    let changed: () -> Void

    private enum Slot: String, CaseIterable, Identifiable {
        case poster = "Primary", backdrop = "Backdrop", logo = "Logo", thumb = "Thumb", banner = "Banner"
        var id: String { rawValue }
        var ratio: CGFloat {
            switch self {
            case .poster: 2 / 3
            case .backdrop, .thumb: 16 / 9
            case .logo: 2.4
            case .banner: 5.4
            }
        }
    }

    private struct Choice: Identifiable {
        let id: Int
        let url: String
        let thumb: URL?
        let facts: String
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(HapticsService.self) private var haptics
    @State private var slot: Slot = .poster
    @State private var choices: [Choice] = []
    @State private var allLanguages = false
    @State private var loading = true
    @State private var saving: Int?
    @State private var uploading = false
    @State private var message: String?
    @State private var photo: PhotosPickerItem?
    @State private var hasImage = false
    @State private var stamp = 0
    @State private var askRemove = false

    private var busy: Bool { saving != nil || uploading }
    private var slots: [Slot] { target.kind == .episode ? [.poster] : Slot.allCases }
    private var ratio: CGFloat { target.kind == .episode ? 16 / 9 : slot.ratio }

    private func label(_ slot: Slot) -> String {
        switch slot {
        case .poster: target.kind == .episode ? "Still" : "Poster"
        case .backdrop: "Backdrop"
        case .logo: "Logo"
        case .thumb: "Thumb"
        case .banner: "Banner"
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if slots.count > 1 {
                    Picker("Kind", selection: $slot) {
                        ForEach(slots) { Text(label($0)).tag($0) }
                    }
                    .pickerStyle(.segmented)
                }
                if hasImage {
                    HStack(alignment: .bottom, spacing: 14) {
                        AsyncImage(url: currentURL) { $0.resizable().scaledToFit() } placeholder: { Color.secondary.opacity(0.12) }
                            .frame(maxWidth: 220, maxHeight: 130)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Current").font(.headline)
                            Button("Remove", role: .destructive) { askRemove = true }.disabled(busy)
                        }
                    }
                }
                PhotosPicker(selection: $photo, matching: .images) {
                    Label(uploading ? "Uploading…" : "Use a photo from this device", systemImage: "photo.on.rectangle")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .disabled(busy)
                Toggle("All languages", isOn: $allLanguages)
                if let message { Text(message).font(.footnote).foregroundStyle(.red) }
                if loading {
                    ProgressView().frame(maxWidth: .infinity)
                } else if choices.isEmpty {
                    Text("The server's artwork providers have nothing here.").foregroundStyle(.secondary)
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: ratio < 1 ? 104 : ratio > 3 ? 260 : 160), spacing: 12)], spacing: 14) {
                    ForEach(choices) { choice in
                        Button { Task { await use(choice) } } label: { cell(choice) }
                            .buttonStyle(.plain)
                            .disabled(busy)
                    }
                }
            }
            .padding()
        }
        .navigationTitle("Change artwork")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.disabled(busy) } }
        .task(id: "\(slot.rawValue)-\(allLanguages)") { await load() }
        .onChange(of: photo) { _, picked in
            guard let picked else { return }
            photo = nil
            Task { await upload(picked) }
        }
        .confirmationDialog("Remove this image from the server?", isPresented: $askRemove, titleVisibility: .visible) {
            Button("Remove", role: .destructive) { Task { await remove() } }
            Button("Cancel", role: .cancel) {}
        }
        .interactiveDismissDisabled(busy)
    }

    private func cell(_ choice: Choice) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Color.secondary.opacity(0.12)
                .aspectRatio(ratio, contentMode: .fit)
                .overlay {
                    AsyncImage(url: choice.thumb) { $0.resizable().scaledToFit() } placeholder: { Color.clear }
                }
                .overlay { if saving == choice.id { ProgressView().controlSize(.large) } }
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            Text(choice.facts).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
        }
        .contentShape(Rectangle())
    }

    private var currentURL: URL? {
        BunoHTTP.url(api.jellyfin.base, "/Items/\(target.itemID)/Images/\(slot.rawValue)", ["maxWidth": "600", "v": "\(stamp)-\(slot.rawValue)"])
    }

    private func load() async {
        loading = true
        choices = []
        message = nil
        do {
            await loadCurrent()
            let data = try await api.send("/Items/\(target.itemID)/RemoteImages",
                                          ["type": slot.rawValue, "limit": "80", "includeAllLanguages": allLanguages ? "true" : "false"])
            guard !Task.isCancelled else { return }
            choices = (BunoJSON.object(data)?[arr: "Images"] ?? []).enumerated().compactMap { index, any in
                guard let raw = any as? JSONObject, let url = raw.str("Url") else { return nil }
                let size = raw.int("Width").flatMap { width in raw.int("Height").map { "\(width)×\($0)" } }
                let facts = [size, raw.str("Language")?.uppercased(), raw.str("ProviderName")].compactMap { $0 }
                return Choice(id: index, url: url, thumb: URL(string: raw.str("ThumbnailUrl") ?? url), facts: facts.joined(separator: " · "))
            }
        } catch {
            guard !Task.isCancelled else { return }
            message = error.localizedDescription
        }
        loading = false
    }

    private func loadCurrent() async {
        let item = try? await api.item(target.itemID)
        hasImage = slot == .backdrop ? !(item?[arr: "BackdropImageTags"] ?? []).isEmpty : item?[obj: "ImageTags"]?.str(slot.rawValue) != nil
        stamp = Int(Date().timeIntervalSince1970)
    }

    private func use(_ choice: Choice) async {
        saving = choice.id
        defer { saving = nil }
        await change {
            try await api.send("/Items/\(target.itemID)/RemoteImages/Download", ["type": slot.rawValue, "imageUrl": choice.url], method: "POST")
        }
    }

    private func upload(_ picked: PhotosPickerItem) async {
        uploading = true
        defer { uploading = false }
        guard let data = try? await picked.loadTransferable(type: Data.self), let image = UIImage(data: data),
              let jpeg = image.jpegData(compressionQuality: 0.92) else {
            message = "That image couldn't be read."
            return
        }
        await change { try await api.upload("/Items/\(target.itemID)/Images/\(slot.rawValue)", jpeg: jpeg) }
    }

    private func change(_ work: @MainActor () async throws -> Void) async {
        message = nil
        do {
            try await work()
            // a new backdrop joins the end of the list, and apps show the first.
            if slot == .backdrop, let item = try? await api.item(target.itemID) {
                let last = item[arr: "BackdropImageTags"].count - 1
                if last > 0 {
                    try await api.send("/Items/\(target.itemID)/Images/Backdrop/\(last)/Index", ["newIndex": "0"], method: "POST")
                }
            }
            finished()
        } catch {
            haptics.play(.failure)
            message = error.localizedDescription
        }
        await loadCurrent()
    }

    private func remove() async {
        uploading = true
        defer { uploading = false }
        do {
            try await api.send("/Items/\(target.itemID)/Images/\(slot.rawValue)", slot == .backdrop ? ["imageIndex": "0"] : [:], method: "DELETE")
            finished()
        } catch {
            haptics.play(.failure)
            message = error.localizedDescription
        }
        await loadCurrent()
    }

    private func finished() {
        haptics.play(.success)
        BunoServerCopy.shared.mark(target.itemID, slot.rawValue)
        changed()
    }
}
#endif
