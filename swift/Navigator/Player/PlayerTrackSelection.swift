import Foundation
import NavigatorKit
import NavigatorPlayer

// parity: player.remembered-tracks
/// One engine load's initial selection and the indices to send back to Jellyfin.
@MainActor
final class PlayerTrackSelection {
    struct Report: Equatable {
        var audio: Int?
        var subtitle: Int?
    }

    private struct Pending {
        let id: Int?
        let until: TimeInterval

        init(_ id: Int?) {
            self.id = id
            until = ProcessInfo.processInfo.systemUptime + 5
        }

        func waiting(for actual: Int?) -> Bool {
            id != actual && ProcessInfo.processInfo.systemUptime < until
        }
    }

    private var preferences = TrackPreferences()
    private var store: TrackPreferenceStore?
    private var seriesID: String?
    private var remembered = RememberedTracks()
    private var audioPicked = false
    private var subtitlesPicked = false
    private var audioMapping: (tracks: [PlayerTrack], options: [TrackOption])?
    private var subtitleMapping: (tracks: [PlayerTrack], options: [TrackOption])?
    private var pendingAudio: Pending?
    private var pendingSubtitle: Pending?
    var ready = false
    var lastReport: Report?

    func reset(account: StoredSession?, seriesID: String?, fresh: TrackPreferences?, carry: RememberedTracks? = nil) {
        store = account.map { TrackPreferenceStore(session: $0) }
        if let fresh { store?.cache(fresh) }
        preferences = fresh ?? store?.preferences ?? TrackPreferences()
        self.seriesID = seriesID
        remembered = store?.remembered(seriesID: seriesID) ?? RememberedTracks()
        if let carry {
            remembered.audio = carry.audio ?? remembered.audio
            remembered.subtitle = carry.subtitle ?? remembered.subtitle
        }
        audioPicked = false
        subtitlesPicked = false
        audioMapping = nil
        subtitleMapping = nil
        pendingAudio = nil
        pendingSubtitle = nil
        ready = false
        lastReport = nil
    }

    private func mapped(_ engine: any PlayerEngine, _ session: PlaybackSession, kind: PlaybackStream.Kind) -> [TrackOption] {
        let tracks = kind == .audio ? engine.audioTracks : engine.subtitleTracks
        let cached = kind == .audio ? audioMapping : subtitleMapping
        if let cached, cached.tracks == tracks { return cached.options }
        let streams = kind == .audio ? session.audioStreams : session.subtitleStreams
        let sourceIndex = kind == .audio ? session.trackDefaults?.audioIndex : session.trackDefaults?.subtitleIndex
        let options = TrackSelection.map(tracks.map(\.selectionOption), to: streams,
                                         transcodedIndex: session.method == .directPlay ? nil : sourceIndex)
        if kind == .audio { audioMapping = (tracks, options) }
        else { subtitleMapping = (tracks, options) }
        return options
    }

    func apply(engine: any PlayerEngine, session: PlaybackSession) {
        guard ready, !engine.failed, !audioPicked || !subtitlesPicked else { return }
        let audio = mapped(engine, session, kind: .audio)
        if !audioPicked, !audio.isEmpty {
            audioPicked = true
            if let choice = TrackSelection.audio(in: audio, preferences: preferences, server: session.trackDefaults, remembered: remembered.audio),
               choice.id != engine.selectedAudioTrackID {
                pendingAudio = Pending(choice.id)
                engine.selectAudioTrack(choice.id)
            }
        }
        // aether may rebuild its pipeline for an audio change. wait for that
        // pick to land before selecting subtitles, including smart mode.
        guard !subtitlesPicked, !engine.subtitleTracks.isEmpty,
              audioPicked || session.audioStreams.isEmpty || engine.client == .avPlayer,
              pendingAudio?.waiting(for: engine.selectedAudioTrackID) != true,
              pendingAudio == nil || engine.status != .loading else { return }
        subtitlesPicked = true
        let subtitles = mapped(engine, session, kind: .subtitle)
        let selected = mapped(engine, session, kind: .audio).first { $0.id == engine.selectedAudioTrackID }
            ?? session.audioStreams.first(where: { $0.index == session.trackDefaults?.audioIndex }).map {
                TrackOption(id: $0.index, language: $0.language, serverIndex: $0.index)
            }
        let choice = TrackSelection.subtitle(in: subtitles, audio: selected, preferences: preferences,
                                             server: session.trackDefaults, remembered: remembered.subtitle)
        if choice?.id != engine.selectedSubtitleTrackID {
            pendingSubtitle = Pending(choice?.id)
            engine.selectSubtitleTrack(choice?.id)
        }
    }

    func selectAudio(_ id: Int, engine: any PlayerEngine, session: PlaybackSession) {
        guard let option = mapped(engine, session, kind: .audio).first(where: { $0.id == id }) else { return }
        audioPicked = true
        pendingAudio = Pending(id)
        store?.remember(RememberedTrackChoice(track: option), kind: .audio, seriesID: seriesID)
        engine.selectAudioTrack(id)
    }

    func selectSubtitle(_ id: Int?, engine: any PlayerEngine, session: PlaybackSession) {
        let choice: RememberedTrackChoice?
        if let id {
            guard let option = mapped(engine, session, kind: .subtitle).first(where: { $0.id == id }) else { return }
            choice = RememberedTrackChoice(track: option)
        } else {
            choice = .off
        }
        subtitlesPicked = true
        pendingSubtitle = Pending(id)
        store?.remember(choice, kind: .subtitle, seriesID: seriesID)
        engine.selectSubtitleTrack(id)
    }

    /// The server index of the main subtitle track, so the second track's
    /// list can leave it out.
    func selectedSubtitleServerIndex(engine: any PlayerEngine, session: PlaybackSession) -> Int? {
        guard let id = engine.selectedSubtitleTrackID else { return nil }
        return mapped(engine, session, kind: .subtitle).first { $0.id == id }?.serverIndex
    }

    /// The tracks playing now, as languages, so a reload of the same item
    /// (such as a quality change) can pick them again.
    func current(engine: any PlayerEngine, session: PlaybackSession) -> RememberedTracks {
        let audio = mapped(engine, session, kind: .audio).first { $0.id == engine.selectedAudioTrackID }
        let subtitle: RememberedTrackChoice? = if let id = engine.selectedSubtitleTrackID {
            mapped(engine, session, kind: .subtitle).first { $0.id == id }.flatMap { RememberedTrackChoice(track: $0) }
        } else {
            engine.subtitleTracks.isEmpty ? nil : .off
        }
        return RememberedTracks(audio: audio.flatMap { RememberedTrackChoice(track: $0) }, subtitle: subtitle)
    }

    func report(engine: any PlayerEngine, session: PlaybackSession) -> Report {
        guard ready, engine.status != .loading else { return Report() }
        if pendingAudio?.waiting(for: engine.selectedAudioTrackID) == false { pendingAudio = nil }
        if pendingSubtitle?.waiting(for: engine.selectedSubtitleTrackID) == false { pendingSubtitle = nil }
        let audio = mapped(engine, session, kind: .audio)
        let subtitles = mapped(engine, session, kind: .subtitle)
        let audioIndex: Int? = if audioPicked, pendingAudio?.waiting(for: engine.selectedAudioTrackID) != true {
            audio.first { $0.id == engine.selectedAudioTrackID }?.serverIndex
                // a single muxed HLS audio stream may have no media selection group.
                ?? (session.method != .directPlay && audio.isEmpty ? session.trackDefaults?.audioIndex : nil)
        } else if audio.isEmpty, session.method != .directPlay {
            session.trackDefaults?.audioIndex
        } else {
            nil
        }
        let subtitleIndex: Int? = if pendingSubtitle?.waiting(for: engine.selectedSubtitleTrackID) == true ||
            (!subtitlesPicked && !subtitles.isEmpty) || pendingAudio?.waiting(for: engine.selectedAudioTrackID) == true {
            nil
        } else if let selected = engine.selectedSubtitleTrackID {
            subtitles.first { $0.id == selected }?.serverIndex
        } else if (subtitlesPicked && !subtitles.isEmpty) || session.subtitleStreams.isEmpty {
            -1 // jellyfin's explicit "off", not an absent report.
        } else {
            // no exposed track (e.g. unsupported embedded subtitles or burn-in).
            nil
        }
        return Report(audio: audioIndex, subtitle: subtitleIndex)
    }
}
