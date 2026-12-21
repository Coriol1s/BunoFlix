import Foundation

public enum ServerAddress {
    /// The URLs to try for what the user typed, in order. A bare host tries
    /// HTTPS, then HTTP, then HTTP on Jellyfin's default port 8096, as the
    /// mobile app does. A typed scheme or port is used as given. An address
    /// copied from the browser loses its fragment, its query and the web
    /// client's `/web` path first, and the full path is tried last.
    public static func candidates(for input: String) -> [URL] {
        // the browser's address bar shows the web client's route, such as
        // http://nas:8096/web/#/home.html, but the api lives above /web.
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if let cut = text.firstIndex(where: { $0 == "#" || $0 == "?" }) { text = String(text[..<cut]) }
        trimSlashes(&text)
        let server = withoutWebClient(text)
        // a reverse proxy can also put the server under a folder named web.
        var seen = Set<URL>()
        return (urls(for: server) + urls(for: text)).filter { seen.insert($0).inserted }
    }

    private static func urls(for text: String) -> [URL] {
        guard !text.isEmpty else { return [] }

        if text.contains("://") {
            return URL(string: text).flatMap { $0.host() == nil ? nil : [$0] } ?? []
        }

        let hasPort = text.split(separator: "/", maxSplits: 1).first?.contains(":") ?? false
        var urls = ["https://\(text)", "http://\(text)"]
        if !hasPort {
            let parts = text.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
            let path = parts.count > 1 ? "/" + parts[1] : ""
            urls.append("http://\(parts[0]):8096\(path)")
        }
        return urls.compactMap { URL(string: $0) }.filter { $0.host() != nil }
    }

    /// The address up to the last `/web` folder in its path, so a sub-path
    /// server such as /jellyfin/web/index.html keeps /jellyfin.
    private static func withoutWebClient(_ text: String) -> String {
        let authority = text.range(of: "://")?.upperBound ?? text.startIndex
        guard let slash = text[authority...].firstIndex(of: "/") else { return text }
        let segments = text[slash...].split(separator: "/", omittingEmptySubsequences: false)
        guard let web = segments.lastIndex(where: { $0.lowercased() == "web" }) else { return text }
        var kept = String(text[..<slash]) + segments[..<web].joined(separator: "/")
        trimSlashes(&kept)
        return kept
    }

    private static func trimSlashes(_ text: inout String) {
        while text.hasSuffix("/") { text.removeLast() }
    }
}
