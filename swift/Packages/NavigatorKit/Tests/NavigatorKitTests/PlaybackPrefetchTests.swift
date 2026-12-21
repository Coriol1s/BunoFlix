import Foundation
@testable import NavigatorKit
import Testing

struct PlaybackPrefetchTests {
    private let now = Date(timeIntervalSinceReferenceDate: 1_000_000)
    private func key(_ source: String?, item: String = "movie", account: String = "server|user") -> PlaybackPrefetchKey {
        PlaybackPrefetchKey(account: account, itemID: item, sourceID: source)
    }

    @Test func playTakesTheTitlePageLookup() {
        let stored = [key(nil): (created: now, resolvedSourceID: Optional("first"))]
        #expect(PlaybackPrefetchPolicy.match(key(nil), in: stored, now: now.addingTimeInterval(30)) == key(nil))
    }

    @Test func aChosenStreamTakesItsOwnLookupOrADefaultThatResolvedToIt() {
        let stored = [
            key(nil): (created: now, resolvedSourceID: Optional("first")),
            key("second"): (created: now, resolvedSourceID: Optional("second")),
        ]
        #expect(PlaybackPrefetchPolicy.match(key("second"), in: stored, now: now) == key("second"))
        // the default lookup already holds the first stream's session.
        #expect(PlaybackPrefetchPolicy.match(key("first"), in: stored, now: now) == key(nil))
        // a stream nobody looked up gets nothing.
        #expect(PlaybackPrefetchPolicy.match(key("third"), in: stored, now: now) == nil)
    }

    @Test func aDefaultLookupStillInFlightServesOnlyPlay() {
        // not resolved yet, so its version is unknown.
        let stored = [key(nil): (created: now, resolvedSourceID: String?.none)]
        #expect(PlaybackPrefetchPolicy.match(key(nil), in: stored, now: now) == key(nil))
        #expect(PlaybackPrefetchPolicy.match(key("first"), in: stored, now: now) == nil)
    }

    @Test func lookupsExpireAfterFiveMinutes() {
        let stored = [key(nil): (created: now, resolvedSourceID: Optional("first"))]
        #expect(PlaybackPrefetchPolicy.match(key(nil), in: stored, now: now.addingTimeInterval(299)) != nil)
        #expect(PlaybackPrefetchPolicy.match(key(nil), in: stored, now: now.addingTimeInterval(300)) == nil)
        #expect(PlaybackPrefetchPolicy.match(key("first"), in: stored, now: now.addingTimeInterval(301)) == nil)
    }

    @Test func lookupsNeverCrossAccountsOrItems() {
        let stored = [key(nil): (created: now, resolvedSourceID: Optional("first"))]
        #expect(PlaybackPrefetchPolicy.match(key(nil, account: "other|user"), in: stored, now: now) == nil)
        #expect(PlaybackPrefetchPolicy.match(key(nil, item: "episode"), in: stored, now: now) == nil)
    }

    @MainActor
    @Test func prefetchIsOnByDefaultAndSaves() {
        let name = "navigator.tests.prefetch.\(UUID().uuidString)"
        let store = UserDefaults(suiteName: name)!
        store.removePersistentDomain(forName: name)
        let preferences = PlaybackPreferences(defaults: store)
        #expect(preferences.prefetchPlayback)
        preferences.prefetchPlayback = false
        #expect(!PlaybackPreferences(defaults: store).prefetchPlayback)
    }
}
