import Foundation

/// Loads small player resources, such as artwork and WebVTT sidecars.
/// Downloaded resources never go through the network session.
enum PlayerResourceData {
    @concurrent
    static func load(_ url: URL) async -> Data? {
        if url.isFileURL {
            return try? Data(contentsOf: url, options: .mappedIfSafe)
        }
        guard let (data, response) = try? await URLSession.shared.data(from: url),
              (response as? HTTPURLResponse)?.statusCode ?? 200 < 400 else { return nil }
        return data
    }
}
