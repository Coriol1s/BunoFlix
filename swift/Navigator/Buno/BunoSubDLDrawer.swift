import NavigatorKit
import SwiftUI

/// Inline SubDL subtitle search & upload section inside the player's
/// Audio & Subtitles drawer.
struct BunoSubDLDrawerSection: View {
    let model: PlayerModel
    @Environment(AppModel.self) private var appModel
    @Environment(HapticsService.self) private var haptics

    @State private var expanded = false
    @State private var searching = false
    @State private var uploadingID: String?
    @State private var results: [BunoSubDL.Result] = []
    @State private var status = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("SubDL")
                .playerFont(.drawerSection)
                .foregroundStyle(.white.opacity(0.58))
                .padding(.horizontal, 10)
                .accessibilityAddTraits(.isHeader)

            Button {
                haptics.play(.selection)
                expanded = true
                Task { await search() }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.subheadline)
                    Text(searching ? "Searching SubDL…" : "Download from SubDL")
                        .font(.subheadline.weight(.medium))
                    Spacer()
                    if searching { ProgressView().controlSize(.small).tint(.white) }
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .buttonStyle(.plain)
            .disabled(searching)
            .padding(.horizontal, 6)

            if !status.isEmpty {
                Text(status)
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.7))
                    .padding(.horizontal, 10)
            }

            if expanded {
                ForEach(results.prefix(20)) { sub in
                    Button {
                        haptics.play(.selection)
                        Task { await downloadAndUpload(sub) }
                    } label: {
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(sub.releaseName.isEmpty ? sub.name : sub.releaseName)
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.white)
                                    .lineLimit(2)
                                HStack(spacing: 6) {
                                    Text(sub.language.uppercased())
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(.white.opacity(0.75))
                                    if sub.hearingImpaired {
                                        Text("HI")
                                            .font(.caption2.weight(.bold))
                                            .foregroundStyle(.black)
                                            .padding(.horizontal, 4)
                                            .padding(.vertical, 1)
                                            .background(.white.opacity(0.85), in: RoundedRectangle(cornerRadius: 4))
                                    }
                                    if sub.downloads > 0 {
                                        Text("\(sub.downloads) dl")
                                            .font(.caption2)
                                            .foregroundStyle(.white.opacity(0.55))
                                    }
                                }
                            }
                            Spacer()
                            if uploadingID == sub.id {
                                ProgressView().controlSize(.small).tint(.white)
                            } else {
                                Image(systemName: "arrow.down.circle")
                                    .foregroundStyle(.white.opacity(0.85))
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .disabled(uploadingID != nil)
                    .padding(.horizontal, 6)
                }
            }
        }
    }

    private func search() async {
        guard !BunoSubDL.apiKey.isEmpty else {
            status = "Add a SubDL API key in Settings › BunoFlix."
            return
        }
        searching = true
        status = ""
        defer { searching = false }
        let item = model.item
        let isEpisode = item.kind == .episode
        let showName = isEpisode ? (item.seriesName ?? item.name) : item.name
        let found = await BunoSubDL.search(
            name: showName,
            year: item.year,
            isEpisode: isEpisode,
            season: item.seasonNumber,
            episode: item.episodeNumber
        )
        results = found
        if found.isEmpty { status = "No matching SubDL subtitles found." }
    }

    private func downloadAndUpload(_ sub: BunoSubDL.Result) async {
        guard let jf = appModel.buno else {
            status = "Sign in to Jellyfin first."
            return
        }
        uploadingID = sub.id
        status = "Downloading…"
        defer { uploadingID = nil }
        let ep: (Int, Int)? = {
            if let s = model.item.seasonNumber, let e = model.item.episodeNumber { return (s, e) }
            return nil
        }()
        guard let file = await BunoSubDL.download(result: sub, preferredEpisode: ep) else {
            status = "Could not extract subtitle from SubDL zip."
            haptics.play(.failure)
            return
        }
        status = "Uploading to Jellyfin…"
        let ok = await BunoSubDL.upload(to: jf, itemID: model.item.id, language: sub.language, ext: file.ext, data: file.data)
        if ok {
            status = "Uploaded! Reloading tracks…"
            haptics.play(.impact)
            model.reloadTracksAfterSubtitleUpload()
        } else {
            status = "Jellyfin rejected the subtitle upload."
            haptics.play(.failure)
        }
    }
}
