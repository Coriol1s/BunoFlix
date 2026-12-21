import Foundation
import JellyfinAPI
@testable import NavigatorKit
import Testing

struct TrackLanguageTests {
    @Test(arguments: [
        ("eng", "en"), ("en-US", "en"), (" ger ", "de"), ("deu", "de"), ("fre", "fr"), ("fra", "fr"),
        ("chi", "zh"), ("zho", "zh"), ("zh-Hant-TW", "zh"), ("pob", "pt"), ("pt_BR", "pt"),
        ("jpn", "ja"), ("nor", "nb"), ("no", "nb"), ("tib", "bo"), ("bod", "bo"),
    ])
    func canonicalLanguage(_ raw: String, _ expected: String) {
        #expect(TrackLanguage.normalize(raw) == expected)
    }

    @Test func invalidAndUndefinedLanguagesDoNotMatch() {
        for value in [nil, "", "und", "und-US", "unknown", "mul", "zxx", "123", "English"] {
            #expect(TrackLanguage.normalize(value) == nil)
            #expect(!TrackLanguage.matches(value, nil))
        }
    }

    @Test func serverCodesAreISO6392() {
        #expect(TrackLanguage.serverCode("en") == "eng")
        #expect(TrackLanguage.serverCode("ger") == "deu")
        #expect(TrackLanguage.serverCode("fre") == "fra")
        #expect(TrackLanguage.serverCode("zh-Hans") == "zho")
        #expect(TrackLanguage.serverCode(nil) == nil)
    }
}

struct TrackMappingTests {
    @Test func interleavedServerIndicesAndReorderedEngineOptions() {
        let server: [PlaybackStream] = [
            .init(index: 4, kind: .audio, codec: "ac3", language: "eng", isDefault: true),
            .init(index: 8, kind: .audio, codec: "eac3", language: "deu"),
            .init(index: 9, kind: .audio, codec: "aac", language: "eng"),
            .init(index: 0, kind: .audio, codec: "aac", language: "fra", isExternal: true),
        ]
        let engine: [TrackOption] = [
            .init(id: 1, language: "ger", codec: "e-ac-3"),
            .init(id: 2, language: "en", codec: "aac"),
            .init(id: 3, language: "en-US", codec: "ac3", isDefault: true),
        ]
        let mapped = TrackSelection.map(engine, to: server)
        #expect(mapped.map(\.serverIndex) == [8, 9, 4])
        #expect(Set(mapped.compactMap(\.serverIndex)).count == 3)
    }

    @Test func sameLanguageTracksUseTitleCodecFlagsAndOrder() {
        let server: [PlaybackStream] = [
            .init(index: 1, kind: .subtitle, codec: "subrip", language: "eng", title: "English SDH"),
            .init(index: 3, kind: .subtitle, codec: "subrip", language: "eng", isForced: true),
            .init(index: 5, kind: .subtitle, codec: "pgssub", language: "eng", isDefault: true),
            .init(index: 9, kind: .subtitle, codec: "subrip", language: "eng"),
        ]
        let engine: [TrackOption] = [
            .init(id: 0, language: "en", codec: "srt", isForced: true),
            .init(id: 1, language: "en", codec: "pgs", isDefault: true),
            .init(id: 2, language: "en", codec: "srt", title: "English SDH"),
            .init(id: 3, language: "en", codec: "srt"),
        ]
        #expect(TrackSelection.map(engine, to: server).map(\.serverIndex) == [3, 5, 1, 9])
    }

    @Test func unknownMetadataFallsBackToOrderWithinKind() {
        let streams: [PlaybackStream] = [
            .init(index: 23, kind: .audio, language: "deu"),
            .init(index: 9, kind: .audio, language: "eng"),
        ]
        let options: [TrackOption] = [.init(id: 0), .init(id: 1)]
        let mapped = TrackSelection.map(options, to: streams)
        #expect(mapped.map(\.serverIndex) == [9, 23])
        #expect(mapped.map(\.language) == ["eng", "deu"])
    }

    @Test func contradictoryLanguageDoesNotReportWrongStream() {
        let streams: [PlaybackStream] = [.init(index: 2, kind: .audio, language: "spa")]
        #expect(TrackSelection.map([.init(id: 2, language: "jpn")], to: streams).first?.serverIndex == nil)
    }

    @Test func externalTracksUseExactSidecarIdsEvenWhenMetadataMatches() {
        let streams: [PlaybackStream] = [
            .init(index: 0, kind: .subtitle, codec: "subrip", language: "eng", isExternal: true),
            .init(index: 1, kind: .subtitle, codec: "ass", language: "eng", isExternal: true),
            .init(index: 3, kind: .subtitle, codec: "subrip", language: "eng"),
        ]
        let options: [TrackOption] = [
            .init(id: 0, language: "en", codec: "srt"),
            .init(id: 100_001, language: "en", codec: "webvtt", isExternal: true, serverIndex: 1),
            .init(id: 100_000, language: "en", codec: "webvtt", isExternal: true, serverIndex: 0),
        ]
        #expect(TrackSelection.map(options, to: streams).map(\.serverIndex) == [3, 1, 0])
    }

    @Test func unknownSidecarIndexDoesNotMapToAnEmbeddedTrack() {
        let stream = PlaybackStream(index: 1, kind: .subtitle, codec: "subrip", language: "eng")
        let option = TrackOption(id: 10_001, language: "en", codec: "srt", isExternal: true, serverIndex: 1)
        #expect(TrackSelection.map([option], to: [stream])[0].serverIndex == nil)
    }

    @Test func aSelectedTranscodedRenditionHasItsOriginalServerIndex() {
        let streams: [PlaybackStream] = [
            .init(index: 0, kind: .audio, codec: "flac", language: "eng"),
            .init(index: 8, kind: .audio, codec: "truehd", language: "deu"),
        ]
        #expect(TrackSelection.map([.init(id: 0, codec: "aac")], to: streams, transcodedIndex: 8)[0].serverIndex == 8)
        #expect(TrackSelection.map([.init(id: 0, language: "en", codec: "aac")], to: streams, transcodedIndex: 8)[0].serverIndex == 0)
        #expect(TrackSelection.map([.init(id: 0, codec: "aac")], to: streams)[0].serverIndex == nil)
    }
}

struct TrackPickTests {
    let english = TrackOption(id: 1, language: "eng", isDefault: true, serverIndex: 9)
    let german = TrackOption(id: 2, language: "ger", serverIndex: 21)
    let japanese = TrackOption(id: 3, language: "jpn", serverIndex: 10)
    let full = TrackOption(id: 4, language: "en", serverIndex: 41)
    let forced = TrackOption(id: 5, language: "eng", isForced: true, serverIndex: 45)
    let foreignForced = TrackOption(id: 6, language: "fra", isForced: true, serverIndex: 46)
    let unspecifiedForced = TrackOption(id: 7, language: "und", isForced: true)
    let defaultSubtitle = TrackOption(id: 8, language: "de", isDefault: true)
    let external = TrackOption(id: 9, language: "en", isExternal: true)

    @Test func audioFileDefaultPreferredLanguageAndMissingLanguage() {
        let tracks = [japanese, english, german]
        #expect(TrackSelection.audio(in: tracks, preferences: TrackPreferences(), server: nil, remembered: nil) == english)
        let preference = TrackPreferences(audioLanguage: "de", playDefaultAudio: false)
        #expect(TrackSelection.audio(in: tracks, preferences: preference, server: nil, remembered: nil) == german)
        #expect(TrackSelection.audio(in: [japanese, english], preferences: preference, server: nil, remembered: nil) == english)
    }

    @Test func serverDefaultUsesStreamIndexNotEngineId() {
        let tracks = [japanese, english, german]
        let server = ServerTrackDefaults(audioIndex: 10, subtitleIndex: nil)
        #expect(TrackSelection.audio(in: tracks, preferences: TrackPreferences(), server: server, remembered: nil) == japanese)
    }

    @Test func accountLanguageOverrulesAServerDefaultInAnotherLanguage() {
        // an add-on release: six russian dubs flagged default, english last
        let russian = TrackOption(id: 11, language: "rus", isDefault: true, serverIndex: 1)
        let englishLast = TrackOption(id: 17, language: "eng", serverIndex: 7)
        let server = ServerTrackDefaults(audioIndex: 1, subtitleIndex: nil)
        let english = TrackPreferences(audioLanguage: "eng", playDefaultAudio: false)
        #expect(TrackSelection.audio(in: [russian, englishLast], preferences: english, server: server, remembered: nil) == englishLast)
        // "play the default track" keeps the server's pick
        #expect(TrackSelection.audio(in: [russian, englishLast], preferences: TrackPreferences(audioLanguage: "eng"), server: server, remembered: nil) == russian)
        // a file without the language keeps the server's pick
        #expect(TrackSelection.audio(in: [russian], preferences: english, server: server, remembered: nil) == russian)
    }

    @Test func alwaysShowsSubtitlesWhenTheServerPicksNone() {
        let pref = TrackPreferences(subtitleLanguage: "eng", subtitleMode: .always)
        let russianSubtitle = TrackOption(id: 12, language: "rus", isDefault: true, serverIndex: 30)
        #expect(TrackSelection.subtitle(in: [russianSubtitle, full], audio: english, preferences: pref,
                                        server: .init(audioIndex: 9, subtitleIndex: nil), remembered: nil) == full)
        #expect(TrackSelection.subtitle(in: [russianSubtitle, full], audio: english, preferences: pref,
                                        server: .init(audioIndex: 9, subtitleIndex: 30), remembered: nil) == full)
        // default mode still follows the server's none
        #expect(TrackSelection.subtitle(in: [russianSubtitle, full], audio: english, preferences: TrackPreferences(),
                                        server: .init(audioIndex: 9, subtitleIndex: nil), remembered: nil) == nil)
    }

    @Test func seriesChoiceOverridesStalePreloadedServerDefault() {
        let server = ServerTrackDefaults(audioIndex: 9, subtitleIndex: 41)
        let choice = RememberedTrackChoice.language("deu", forced: false)
        #expect(TrackSelection.audio(in: [english, german], preferences: TrackPreferences(), server: server, remembered: choice) == german)
        #expect(TrackSelection.audio(in: [english, japanese], preferences: TrackPreferences(), server: server, remembered: choice) == english)
        #expect(TrackSelection.audio(in: [english, german], preferences: TrackPreferences(rememberAudio: false), server: server, remembered: choice) == english)
    }

    @Test func defaultModeUsesFlaggedSubtitlesAndNoneAlwaysTurnsOff() {
        let tracks = [full, forced, defaultSubtitle]
        #expect(TrackSelection.subtitle(in: tracks, audio: japanese, preferences: TrackPreferences(), server: nil, remembered: nil) == defaultSubtitle)
        #expect(TrackSelection.subtitle(in: [full], audio: japanese, preferences: TrackPreferences(), server: nil, remembered: nil) == nil)
        #expect(TrackSelection.subtitle(in: [external], audio: japanese, preferences: TrackPreferences(), server: nil, remembered: nil) == external)
        let prefs = TrackPreferences(subtitleMode: .none)
        #expect(TrackSelection.subtitle(in: tracks, audio: japanese, preferences: prefs, server: nil, remembered: .language("en", forced: false)) == nil)
    }

    @Test func smartShowsPreferredLanguageOnlyWhenAudioDiffers() {
        let pref = TrackPreferences(subtitleLanguage: "eng", subtitleMode: .smart)
        let tracks = [foreignForced, forced, full]
        #expect(TrackSelection.subtitle(in: tracks, audio: japanese, preferences: pref, server: nil, remembered: nil) == full)
        #expect(TrackSelection.subtitle(in: tracks, audio: english, preferences: pref, server: nil, remembered: nil) == nil)
        #expect(TrackSelection.subtitle(in: [foreignForced], audio: japanese, preferences: pref, server: nil, remembered: nil) == nil)
        #expect(TrackSelection.subtitle(in: tracks, audio: english, preferences: pref, server: .init(audioIndex: 9, subtitleIndex: 45), remembered: nil) == nil)
        // a series override changed the audio after playback info was generated.
        #expect(TrackSelection.subtitle(in: tracks, audio: japanese, preferences: pref, server: .init(audioIndex: 9, subtitleIndex: -1), remembered: nil) == full)
    }

    @Test func forcedOnlyNeverChoosesFullSubtitles() {
        let pref = TrackPreferences(subtitleLanguage: "eng", subtitleMode: .onlyForced)
        #expect(TrackSelection.subtitle(in: [full, forced], audio: japanese, preferences: pref, server: nil, remembered: nil) == forced)
        #expect(TrackSelection.subtitle(in: [full, foreignForced], audio: japanese, preferences: pref, server: nil, remembered: nil) == nil)
        #expect(TrackSelection.subtitle(in: [full, foreignForced, unspecifiedForced], audio: japanese, preferences: pref, server: nil, remembered: nil) == unspecifiedForced)
        #expect(TrackSelection.subtitle(in: [full, forced], audio: english, preferences: pref, server: .init(audioIndex: 9, subtitleIndex: 41), remembered: nil) == forced)
    }

    @Test func alwaysPrefersFullSubtitlesButCanFallBackToForced() {
        let pref = TrackPreferences(subtitleLanguage: "en", subtitleMode: .always)
        #expect(TrackSelection.subtitle(in: [forced, full], audio: english, preferences: pref, server: nil, remembered: nil) == full)
        #expect(TrackSelection.subtitle(in: [forced, foreignForced], audio: english, preferences: pref, server: nil, remembered: nil) == forced)
        #expect(TrackSelection.subtitle(in: [foreignForced], audio: english, preferences: pref, server: nil, remembered: nil) == nil)
    }

    @Test func serverSubtitleIndexAndExplicitOffAreRespected() {
        let pref = TrackPreferences(subtitleLanguage: "en", subtitleMode: .always)
        let tracks = [forced, full]
        #expect(TrackSelection.subtitle(in: tracks, audio: english, preferences: pref, server: .init(audioIndex: 9, subtitleIndex: 45), remembered: nil) == forced)
        #expect(TrackSelection.subtitle(in: tracks, audio: english, preferences: pref, server: .init(audioIndex: 9, subtitleIndex: -1), remembered: nil) == nil)
        // no index is not an off: jellyfin always names one under "always"
        // when the language exists; other servers leave it out
        #expect(TrackSelection.subtitle(in: tracks, audio: english, preferences: pref, server: .init(audioIndex: 9, subtitleIndex: nil), remembered: nil) == full)
        #expect(TrackSelection.subtitle(in: tracks, audio: english, preferences: pref, server: .init(audioIndex: 9, subtitleIndex: 100), remembered: nil) == full)
        let unmappedAudio = TrackOption(id: 12, language: "jpn")
        #expect(TrackSelection.subtitle(in: tracks, audio: unmappedAudio, preferences: pref, server: .init(audioIndex: nil, subtitleIndex: nil), remembered: nil) == full)
    }

    @Test func rememberedSubtitleLanguageAndOffSurviveDifferentIndices() {
        let tracks = [full, forced, foreignForced]
        let pref = TrackPreferences(subtitleLanguage: "en", subtitleMode: .always)
        #expect(TrackSelection.subtitle(in: tracks, audio: japanese, preferences: pref, server: nil, remembered: .off) == nil)
        #expect(TrackSelection.subtitle(in: tracks, audio: japanese, preferences: pref, server: nil, remembered: .language("fre", forced: true)) == foreignForced)
        var noRemember = pref
        noRemember.rememberSubtitles = false
        #expect(TrackSelection.subtitle(in: tracks, audio: japanese, preferences: noRemember, server: nil, remembered: .off) == full)
    }
}

@MainActor
struct TrackPreferenceStoreTests {
    @Test func lastKnownPreferencesAndChoicesAreScopedAndPersisted() throws {
        let suite = "track-preferences-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let account = StoredSession(server: URL(string: "https://server.example")!, serverName: nil, userID: "one",
                                    userName: "One", accessToken: "token-1", deviceID: "device")
        let store = TrackPreferenceStore(session: account, defaults: defaults)
        let prefs = TrackPreferences(audioLanguage: "jpn", playDefaultAudio: false, subtitleLanguage: "eng", subtitleMode: .smart)
        store.cache(prefs)
        store.remember(.language("de", forced: false), kind: .audio, seriesID: "show")
        store.remember(.off, kind: .subtitle, seriesID: "show")
        var renewed = account
        renewed.accessToken = "token-2"
        let reopened = TrackPreferenceStore(session: renewed, defaults: defaults)
        #expect(reopened.preferences == prefs)
        #expect(reopened.remembered(seriesID: "show") == RememberedTracks(audio: .language("de", forced: false), subtitle: .off))
        #expect(reopened.remembered(seriesID: "other") == RememberedTracks())
        var separate = account
        separate.userID = "two"
        #expect(TrackPreferenceStore(session: separate, defaults: defaults).preferences == TrackPreferences())
        #expect(TrackPreferenceStore(session: separate, defaults: defaults).remembered(seriesID: "show") == RememberedTracks())
        separate = account
        separate.server = URL(string: "https://other.example")!
        #expect(TrackPreferenceStore(session: separate, defaults: defaults).remembered(seriesID: "show") == RememberedTracks())
        var disabled = prefs
        disabled.rememberAudio = false
        disabled.rememberSubtitles = false
        store.cache(disabled)
        store.remember(.off, kind: .subtitle, seriesID: "show")
        #expect(reopened.remembered(seriesID: "show") == RememberedTracks())
    }
}

struct TrackConfigurationTests {
    @Test func mapsServerPreferencesAndIndependentRememberFlags() {
        let parsed = JellyfinService.trackPreferences(UserConfiguration(audioLanguagePreference: "fre", isPlayDefaultAudioTrack: false, isRememberAudioSelections: true, isRememberSubtitleSelections: false, subtitleLanguagePreference: "eng", subtitleMode: .smart))
        #expect(parsed == TrackPreferences(audioLanguage: "fre", playDefaultAudio: false, subtitleLanguage: "eng", subtitleMode: .smart, rememberAudio: true, rememberSubtitles: false))
        #expect(TrackPreferenceChange.audioLanguage(nil).applying(to: parsed).playDefaultAudio)
        #expect(TrackPreferenceChange.audioLanguage("jpn").applying(to: parsed).playDefaultAudio == false)
        #expect(TrackPreferenceChange.remember(true).applying(to: parsed).rememberSubtitles)
    }

    @Test func selectingTracksTriggersProgressWithoutWaitingForCadence() {
        var schedule = PlaybackReportSchedule()
        #expect(schedule.update(position: 1, duration: 100, ended: false, paused: false, firstFrame: true, now: 0) == [.start, .progress])
        #expect(schedule.update(position: 1.5, duration: 100, ended: false, paused: false, firstFrame: true, now: 0.5, forceProgress: true) == [.progress])
        #expect(schedule.update(position: 2, duration: 100, ended: false, paused: false, firstFrame: true, now: 1) == [])
    }
}
