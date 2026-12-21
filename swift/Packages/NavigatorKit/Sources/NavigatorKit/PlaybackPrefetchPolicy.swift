import Foundation

/// Which playback lookup a prefetch made, and when Play may reuse it.
///
/// Ported from the desktop's title warmup (`lib/media/title-playback-warmup.ts`):
/// a lookup made while a title's page is open is reused by Play for five
/// minutes, then dropped, because the resume point and the server's links
/// age.
public struct PlaybackPrefetchKey: Hashable, Sendable {
    /// The server and user, so a lookup never crosses accounts.
    public let account: String
    public let itemID: String
    /// Nil asks for the server's default version, as Play does.
    public let sourceID: String?

    public init(account: String, itemID: String, sourceID: String?) {
        self.account = account
        self.itemID = itemID
        self.sourceID = sourceID
    }
}

public enum PlaybackPrefetchPolicy {
    /// How long a finished lookup stays usable.
    // same as desktop's TITLE_WARMUP_TTL.
    public static let lifetime: TimeInterval = 5 * 60
    /// How long a title page must stay open before its lookup starts.
    // desktop waits 1.2 s; a quick pass through a page costs nothing.
    public static let titleDwell: Duration = .milliseconds(1200)
    /// How long the stream list must stay up before its first streams warm.
    public static let streamDwell: Duration = .milliseconds(400)
    /// How many streams at the top of the list warm on the stream page.
    public static let streamCount = 2
    /// The opening bytes warmed per stream.
    // aetherengine's default budget; covers the header and cues of a large
    // matroska remux.
    public static let warmBytes = 8 << 20
    /// How long Play waits for a warm still downloading before it opens
    /// the file itself.
    // the engine adopts only a finished warm. a cold open pays the debrid
    // link's 2 to 3 s first byte again, so a warm that already has its
    // connection usually finishes sooner. past this, it is likely stuck.
    public static let warmJoinLimit: Duration = .seconds(3)

    public static func isFresh(created: Date, now: Date) -> Bool {
        now.timeIntervalSince(created) < lifetime
    }

    /// The stored lookup that serves `request`: its own key, or, for a
    /// chosen version, a default lookup that resolved to that same version.
    /// Expired entries never match.
    public static func match(_ request: PlaybackPrefetchKey,
                             in stored: [PlaybackPrefetchKey: (created: Date, resolvedSourceID: String?)],
                             now: Date) -> PlaybackPrefetchKey? {
        if let entry = stored[request], isFresh(created: entry.created, now: now) { return request }
        guard let source = request.sourceID else { return nil }
        let fallback = PlaybackPrefetchKey(account: request.account, itemID: request.itemID, sourceID: nil)
        if let entry = stored[fallback], isFresh(created: entry.created, now: now), entry.resolvedSourceID == source {
            return fallback
        }
        return nil
    }
}
