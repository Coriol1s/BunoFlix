import NavigatorKit
import PhotosUI
import SwiftUI
import UIKit

/// BunoFlix: pick a profile picture from the Moonbase avatar pack (185
/// people and animals, Moonfin 3.2) or upload your own photo. Either way it
/// becomes the Jellyfin user's own picture, so every Jellyfin app shows it.
struct BunoAvatarView: View {
    @Environment(AppModel.self) private var model
    @Environment(HapticsService.self) private var haptics
    @Environment(\.dismiss) private var dismiss

    private struct Avatar: Identifiable, Decodable {
        let id: String
        let group: String?
        let label: String?
    }
    private struct Pack: Decodable { let avatars: [Avatar] }

    @State private var avatars: [Avatar] = []
    @State private var loading = true
    @State private var saving: String?
    @State private var message: String?
    @State private var photo: PhotosPickerItem?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                PhotosPicker(selection: $photo, matching: .images) {
                    Label("Upload a photo", systemImage: "photo.on.rectangle")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)

                if let message {
                    Text(message).font(.footnote).foregroundStyle(.secondary)
                }

                if loading {
                    ProgressView().frame(maxWidth: .infinity)
                } else if avatars.isEmpty {
                    Text("The avatar pack comes with the Moonbase plugin 3.2 or later on your server. You can still upload a photo.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(groups, id: \.self) { group in
                        Text(group.capitalized).font(.headline)
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 72), spacing: 12)], spacing: 12) {
                            ForEach(avatars.filter { ($0.group ?? "more") == group }) { avatar in
                                Button { apply(avatar) } label: { thumb(avatar) }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel(avatar.label ?? "Avatar")
                                    .disabled(saving != nil)
                            }
                        }
                    }
                }
            }
            .padding()
        }
        .navigationTitle("Profile picture")
        .task { await load() }
        .onChange(of: photo) { _, item in
            guard let item else { return }
            Task {
                guard let data = try? await item.loadTransferable(type: Data.self) else { return }
                await upload(data, label: "photo")
            }
        }
    }

    private var groups: [String] {
        var seen = Set<String>()
        return avatars.compactMap { seen.insert($0.group ?? "more").inserted ? ($0.group ?? "more") : nil }
    }

    private func thumb(_ avatar: Avatar) -> some View {
        AsyncImage(url: url("/Moonfin/Avatars/\(avatar.id)/Thumb")) { image in
            image.resizable().scaledToFill()
        } placeholder: {
            Color.secondary.opacity(0.15)
        }
        .frame(width: 72, height: 72)
        .clipShape(Circle())
        .overlay {
            if saving == avatar.id { ProgressView() }
        }
    }

    private func url(_ path: String) -> URL? {
        guard let server = model.service?.session.server.absoluteString else { return nil }
        return URL(string: server.replacingOccurrences(of: #"/+$"#, with: "", options: .regularExpression) + path)
    }

    private func makeRequest(_ path: String, method: String = "GET") -> URLRequest? {
        guard let service = model.service, let target = url(path) else { return nil }
        var request = URLRequest(url: target, timeoutInterval: 30)
        request.httpMethod = method
        request.setValue(service.authorizationHeader, forHTTPHeaderField: "Authorization")
        return request
    }

    private func load() async {
        defer { loading = false }
        guard let request = makeRequest("/Moonfin/Avatars"),
              let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let pack = try? JSONDecoder().decode(Pack.self, from: data) else { return }
        avatars = pack.avatars
    }

    private func apply(_ avatar: Avatar) {
        saving = avatar.id
        Task {
            defer { saving = nil }
            guard let request = makeRequest("/Moonfin/Avatars/\(avatar.id)"),
                  let (data, _) = try? await URLSession.shared.data(for: request) else {
                message = "Couldn't download that avatar."
                return
            }
            await upload(data, label: avatar.label ?? "avatar")
        }
    }

    /// Re-encodes as JPEG (the pack is WebP) and posts it as the user's picture.
    private func upload(_ data: Data, label: String) async {
        guard let service = model.service, let image = UIImage(data: data) else {
            message = "That image couldn't be read."
            return
        }
        let side: CGFloat = 512
        let scale = side / min(image.size.width, image.size.height)
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let square = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { _ in
            image.draw(in: CGRect(x: (side - size.width) / 2, y: (side - size.height) / 2, width: size.width, height: size.height))
        }
        guard let jpeg = square.jpegData(compressionQuality: 0.88) else { return }
        let body = jpeg.base64EncodedData()
        // newer servers take /UserImage; older ones the per-user path.
        for path in ["/UserImage?userId=\(service.session.userID)", "/Users/\(service.session.userID)/Images/Primary"] {
            guard var request = makeRequest(path, method: "POST") else { continue }
            request.setValue("image/jpeg", forHTTPHeaderField: "Content-Type")
            request.httpBody = body
            if let (_, response) = try? await URLSession.shared.data(for: request),
               let status = (response as? HTTPURLResponse)?.statusCode, (200..<300).contains(status) {
                haptics.play(.selection)
                model.refreshAccount()
                message = "Profile picture updated."
                return
            }
        }
        message = "Your server didn't accept the picture. Check that your account can change its own picture."
    }
}
