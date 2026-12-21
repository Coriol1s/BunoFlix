import Foundation
import NavigatorKit

/// The title a logo belongs to, so light mode can look for a plain version.
struct PlainLogoTitle: Hashable, Sendable {
    let kind: CatalogKind
    let imdbID: String
    var tmdbID: Int?

    init?(kind: CatalogKind, imdbID: String?, tmdbID: Int? = nil) {
        guard let imdbID, imdbID.hasPrefix("tt") else { return nil }
        self.kind = kind
        self.imdbID = imdbID
        self.tmdbID = tmdbID
    }

    var key: String { "\(kind.rawValue):\(imdbID)" }
}

/// Finds a one-color version of a title's logo on TMDB, for light mode.
///
/// A colored logo (gold, red, a gradient) loses its highlights on the white
/// wash, and each one would need its own fix. Most titles also have an all
/// white or all black logo on TMDB. Light mode draws that one instead, in
/// near-black ink, so every logo in the carousel reads the same way.
///
/// - One TMDB request lists a title's logos, best voted first.
/// - Up to `checkLimit` tiny thumbnails are measured at once. The best
///   voted plain one wins.
/// - The answer, found or not, is kept per title in memory and on the device,
///   so each title is looked up once. A failed request is not kept.
/// - Without a TMDB token, nothing is looked up.
@MainActor
final class PlainLogos {
    static let shared = PlainLogos()

    /// Thumbnails measured per title. The plain logo is usually in the top
    /// few votes, and each check is one small PNG.
    static let checkLimit = 6
    private static let storeKey = "plain-logos.v1"
    private static let storeLimit = 600

    /// A stored answer: a TMDB file path, or "" for "this title has none".
    private var answers: [String: String]
    private var inFlight: [String: Task<URL?, Never>] = [:]
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        answers = defaults.dictionary(forKey: Self.storeKey) as? [String: String] ?? [:]
    }

    /// The plain logo already found for a title, without a request.
    func cached(_ title: PlainLogoTitle) -> URL? {
        answers[title.key].flatMap(Self.displayURL)
    }

    /// True when the title was looked up before, found or not.
    func isKnown(_ title: PlainLogoTitle) -> Bool {
        answers[title.key] != nil
    }

    /// The title's plain logo, or nil when it has none or TMDB is not set up.
    func url(for title: PlainLogoTitle, token: String?) async -> URL? {
        if let answer = answers[title.key] { return Self.displayURL(answer) }
        guard let token else { return nil }
        if let task = inFlight[title.key] { return await task.value }
        let task = Task { await self.find(title, token: token) }
        inFlight[title.key] = task
        let url = await task.value
        inFlight[title.key] = nil
        return url
    }

    /// Finds and downloads the plain logos of titles about to show, a few at
    /// a time in the given order, so each one draws on its first view.
    func prefetch(_ titles: [PlainLogoTitle], token: String?) async {
        guard token != nil else { return }
        var start = titles.startIndex
        while start < titles.endIndex, !Task.isCancelled {
            let batch = titles[start..<min(start + Self.prefetchWidth, titles.endIndex)]
            let tasks = batch.map { title in
                Task {
                    guard let url = await self.url(for: title, token: token) else { return }
                    // Downloads, decodes and measures it.
                    _ = await ImagePipeline.shared.wordmark(for: url)
                }
            }
            for task in tasks { await task.value }
            start = batch.endIndex
        }
    }

    /// Titles looked up at once by `prefetch`.
    private static let prefetchWidth = 3

    private func find(_ title: PlainLogoTitle, token: String) async -> URL? {
        let client = TMDBClient(token: token)
        guard let paths = try? await client.logoPaths(kind: title.kind, imdbID: title.imdbID, tmdbID: title.tmdbID) else { return nil }
        // All thumbnails at once, at the smallest size that still measures
        // color reliably (92 px wide). The best voted plain one wins, as soon
        // as every better voted one is known not to be plain.
        let candidates = Array(paths.prefix(Self.checkLimit))
        let checks = candidates.map { path in
            // nil when the thumbnail did not load.
            Task { () -> Bool? in
                guard let thumbnail = TMDBClient.imageURL(path: path, size: "w92") else { return false }
                return await ImagePipeline.shared.wordmark(for: thumbnail).map(Wordmark.isPlain)
            }
        }
        var answer = ""
        var complete = true
        for (path, check) in zip(candidates, checks) {
            switch await check.value {
            case true?:
                answer = path
            case false?:
                continue
            case nil:
                complete = false
                continue
            }
            break
        }
        // A "none" from a failed download is not kept, so it is tried again.
        guard !answer.isEmpty || complete else { return nil }
        remember(answer, for: title)
        return Self.displayURL(answer)
    }

    private func remember(_ answer: String, for title: PlainLogoTitle) {
        if answers.count >= Self.storeLimit { answers.removeAll() }
        answers[title.key] = answer
        defaults.set(answers, forKey: Self.storeKey)
    }

    private static func displayURL(_ path: String) -> URL? {
        path.isEmpty ? nil : TMDBClient.imageURL(path: path, size: "w500")
    }
}
