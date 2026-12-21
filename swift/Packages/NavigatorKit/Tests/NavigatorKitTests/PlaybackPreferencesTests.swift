import Foundation
@testable import NavigatorKit
import Testing

@MainActor
struct PlaybackPreferencesTests {
    func defaults() -> UserDefaults {
        let name = "navigator.tests.playback.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    @Test func defaultsMatchThePlan() {
        let preferences = PlaybackPreferences(defaults: defaults())
        #expect(preferences.action(for: .intro) == .ask)
        #expect(preferences.action(for: .recap) == .ask)
        #expect(preferences.action(for: .credits) == .ask)
        #expect(preferences.action(for: .preview) == .off)
        #expect(preferences.action(for: .commercial) == .off)
        #expect(preferences.stillWatching == .threeEpisodes)
        #expect(preferences.onlineSkipTimingsEnabled)
        #expect(preferences.preferTrickplay)
        #expect(preferences.values.activeOnlineSources == [.theIntroDB, .skipDB, .introDB])
        #expect(preferences.values == PlaybackPreferenceValues())
        #expect(preferences.values.wantedKinds == [.intro, .recap, .credits])
        #expect(preferences.onlineSourceOrder == [.skipDB, .theIntroDB, .introDB])
    }

    @Test func providerOrderSavesAndRestores() {
        let store = defaults()
        let preferences = PlaybackPreferences(defaults: store)
        preferences.moveOnlineSource(.introDB, by: -2)
        #expect(preferences.onlineSourceOrder == [.introDB, .skipDB, .theIntroDB])
        preferences.moveOnlineSource(.skipDB, by: 5)
        #expect(preferences.onlineSourceOrder == [.introDB, .theIntroDB, .skipDB])
        #expect(store.stringArray(forKey: "navigator.playback.onlineSkipTimings.order") == ["introDB", "theIntroDB", "skipDB"])

        let restored = PlaybackPreferences(defaults: store)
        #expect(restored.onlineSourceOrder == [.introDB, .theIntroDB, .skipDB])
        #expect(restored.values.onlineSourceOrder == [.introDB, .theIntroDB, .skipDB])
    }

    @Test func staleProviderOrderIsRepaired() {
        let store = defaults()
        store.set(["introDB", "jellyfin", "nonsense", "introDB"], forKey: "navigator.playback.onlineSkipTimings.order")
        let preferences = PlaybackPreferences(defaults: store)
        #expect(preferences.onlineSourceOrder == [.introDB, .skipDB, .theIntroDB])
        preferences.setOnlineSourceOrder([.theIntroDB, .jellyfin])
        #expect(preferences.onlineSourceOrder == [.theIntroDB, .skipDB, .introDB])
    }

    @Test func savesAndRestores() {
        let store = defaults()
        let preferences = PlaybackPreferences(defaults: store)
        preferences.setAction(.skip, for: .intro)
        preferences.setAction(.off, for: .credits)
        preferences.stillWatching = .fiveEpisodes
        preferences.onlineSkipTimingsEnabled = false
        preferences.setEnabled(false, for: .skipDB)
        preferences.setEnabled(false, for: .jellyfin)
        preferences.preferTrickplay = false
        #expect(store.string(forKey: "navigator.playback.skip.intro") == "skip")

        let restored = PlaybackPreferences(defaults: store)
        #expect(restored.action(for: .intro) == .skip)
        #expect(restored.action(for: .credits) == .off)
        #expect(restored.stillWatching == .fiveEpisodes)
        #expect(!restored.onlineSkipTimingsEnabled)
        #expect(!restored.preferTrickplay)
        #expect(!restored.values.preferTrickplay)
        #expect(restored.values.activeOnlineSources.isEmpty)
        #expect(restored.enabledOnlineSources == [.theIntroDB, .introDB])
        restored.onlineSkipTimingsEnabled = true
        #expect(restored.values.activeOnlineSources == [.theIntroDB, .introDB])
        #expect(restored.values.wantedKinds == [.intro, .recap])
    }
}

// MARK: Still watching

struct StillWatchingTests {
    let start = Date(timeIntervalSince1970: 1_800_000_000)

    @Test(arguments: [
        (StillWatchingPreset.twoEpisodes, 2, 60),
        (.threeEpisodes, 3, 90),
        (.fiveEpisodes, 5, 150),
    ])
    func presetThresholds(preset: StillWatchingPreset, episodes: Int, minutes: Int) {
        #expect(preset.episodeLimit == episodes)
        #expect(preset.minuteLimit == minutes)
        var check = StillWatching(preset: preset, now: start)
        for _ in 1..<episodes { check.recordAutoAdvance() }
        #expect(!check.shouldPrompt(at: start.addingTimeInterval(60)))
        check.recordAutoAdvance()
        #expect(check.shouldPrompt(at: start.addingTimeInterval(60)))

        let idle = StillWatching(preset: preset, now: start)
        #expect(!idle.shouldPrompt(at: start.addingTimeInterval(Double(minutes) * 60 - 1)))
        #expect(idle.shouldPrompt(at: start.addingTimeInterval(Double(minutes) * 60)))
    }

    @Test func inputResetsAndOffNeverPrompts() {
        var check = StillWatching(now: start)
        #expect(check.preset == .threeEpisodes)
        check.recordAutoAdvance()
        check.recordAutoAdvance()
        check.recordAutoAdvance()
        #expect(check.shouldPrompt(at: start))
        let later = start.addingTimeInterval(80 * 60)
        check.recordInput(at: later)
        #expect(check.autoAdvancedCount == 0)
        #expect(!check.shouldPrompt(at: later.addingTimeInterval(89 * 60)))

        var off = StillWatching(preset: .off, now: start)
        for _ in 0..<20 { off.recordAutoAdvance() }
        #expect(!off.shouldPrompt(at: start.addingTimeInterval(1_000 * 60)))
    }
}
