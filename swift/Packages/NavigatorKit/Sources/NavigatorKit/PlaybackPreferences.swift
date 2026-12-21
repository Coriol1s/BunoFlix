import Foundation
import Observation

/// A copy of the playback preferences that can cross actors, for the
/// segment loader and the player.
public struct PlaybackPreferenceValues: Hashable, Sendable {
    /// Intro, recap and credits ask. Previews and commercials are off.
    public static let defaultActions: [SkipSegment.Kind: SkipSegmentAction] = [
        .intro: .ask, .recap: .ask, .credits: .ask, .preview: .off, .commercial: .off,
    ]
    /// Online providers available in settings.
    public static let onlineSources: [SkipSegment.Source] = [.theIntroDB, .skipDB, .introDB]
    /// The priority of online providers before the viewer changes it.
    /// SkipDB matches the release, so it leads.
    public static let defaultOnlineSourceOrder: [SkipSegment.Source] = [.skipDB, .theIntroDB, .introDB]

    /// Keeps known online providers once each, in the given order, then adds
    /// any missing ones in the default order.
    public static func normalizedOrder(_ order: [SkipSegment.Source]) -> [SkipSegment.Source] {
        var result: [SkipSegment.Source] = []
        for source in order + defaultOnlineSourceOrder where onlineSources.contains(source) && !result.contains(source) {
            result.append(source)
        }
        return result
    }

    public var actions: [SkipSegment.Kind: SkipSegmentAction]
    public var stillWatching: StillWatchingPreset
    /// The master switch for online skip timings. On by default.
    public var onlineSkipTimingsEnabled: Bool
    /// Providers left on. Used only when the master switch is on.
    public var enabledOnlineSources: Set<SkipSegment.Source>
    /// Online providers from first to last choice. When two providers have
    /// timings of the same quality for a kind, the earlier one wins.
    public var onlineSourceOrder: [SkipSegment.Source]

    // MARK: Streaming quality
    public var streamingQuality: StreamingQuality
    public var preferTrickplay: Bool

    public init(actions: [SkipSegment.Kind: SkipSegmentAction] = defaultActions,
                stillWatching: StillWatchingPreset = .default,
                onlineSkipTimingsEnabled: Bool = true,
                enabledOnlineSources: Set<SkipSegment.Source> = Set(onlineSources),
                onlineSourceOrder: [SkipSegment.Source] = defaultOnlineSourceOrder,
                streamingQuality: StreamingQuality = .original,
                preferTrickplay: Bool = true) {
        self.actions = actions
        self.stillWatching = stillWatching
        self.onlineSkipTimingsEnabled = onlineSkipTimingsEnabled
        self.enabledOnlineSources = enabledOnlineSources
        self.onlineSourceOrder = Self.normalizedOrder(onlineSourceOrder)
        self.streamingQuality = streamingQuality
        self.preferTrickplay = preferTrickplay
    }

    public func action(for kind: SkipSegment.Kind) -> SkipSegmentAction {
        actions[kind] ?? Self.defaultActions[kind] ?? .off
    }

    /// Kinds the viewer has not turned off.
    public var wantedKinds: Set<SkipSegment.Kind> {
        Set(SkipSegment.Kind.allCases.filter { action(for: $0) != .off })
    }

    /// The online sources to ask: none when the master switch is off.
    public var activeOnlineSources: Set<SkipSegment.Source> {
        onlineSkipTimingsEnabled ? enabledOnlineSources.intersection(Self.onlineSources) : []
    }
}

/// Playback preferences, saved in `UserDefaults`: what to do with each
/// kind of segment, the still watching check and online skip timings. The
/// server's autoplay setting lives on the server; see
/// `JellyfinService.nextEpisodeAutoplay()`.
@MainActor
@Observable
public final class PlaybackPreferences {
    public enum Key {
        public static func action(_ kind: SkipSegment.Kind) -> String { "navigator.playback.skip.\(kind.rawValue)" }
        public static let stillWatching = "navigator.playback.stillWatching"
        public static let onlineSkipTimingsEnabled = "navigator.playback.onlineSkipTimings.enabled"
        public static let onlineSkipTimingSources = "navigator.playback.onlineSkipTimings.sources"
        public static let onlineSkipTimingOrder = "navigator.playback.onlineSkipTimings.order"
        public static let streamingQuality = "navigator.playback.streamingQuality"
        public static let prefetchPlayback = "navigator.playback.prefetch"
        public static let preferTrickplay = "navigator.playback.preferTrickplay"
    }

    /// The action for each kind. Set one with `setAction(_:for:)`.
    public private(set) var actions: [SkipSegment.Kind: SkipSegmentAction]

    /// After how many episodes the player asks "Still watching?".
    public var stillWatching: StillWatchingPreset {
        didSet { defaults.set(stillWatching.rawValue, forKey: Key.stillWatching) }
    }

    /// Online skip timings are on by default. Providers receive public
    /// media IDs and, for episodes, season and episode numbers. Some
    /// providers also receive the runtime.
    public var onlineSkipTimingsEnabled: Bool {
        didSet { defaults.set(onlineSkipTimingsEnabled, forKey: Key.onlineSkipTimingsEnabled) }
    }

    /// All providers are on by default. The master switch controls
    /// whether the loader uses them.
    public private(set) var enabledOnlineSources: Set<SkipSegment.Source>

    /// Online providers from first to last choice. Set it with
    /// `moveOnlineSources(fromOffsets:toOffset:)` or `setOnlineSourceOrder(_:)`.
    public private(set) var onlineSourceOrder: [SkipSegment.Source]

    // MARK: Streaming quality
    public var streamingQuality: StreamingQuality {
        didSet { defaults.set(streamingQuality.rawValue, forKey: Key.streamingQuality) }
    }

    /// Starts a title's playback lookup and its first bytes while its
    /// page is open, so Play starts sooner. On by default.
    // on by default like desktop's playbackPrefetch; the app still skips
    // it in low data mode.
    public var prefetchPlayback: Bool {
        didSet { defaults.set(prefetchPlayback, forKey: Key.prefetchPlayback) }
    }

    public var preferTrickplay: Bool {
        didSet { defaults.set(preferTrickplay, forKey: Key.preferTrickplay) }
    }

    @ObservationIgnored private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        streamingQuality = StreamingQuality(rawValue: defaults.integer(forKey: Key.streamingQuality)) ?? .original
        var actions = PlaybackPreferenceValues.defaultActions
        for kind in SkipSegment.Kind.allCases {
            if let saved = defaults.string(forKey: Key.action(kind)).flatMap(SkipSegmentAction.init(rawValue:)) {
                actions[kind] = saved
            }
        }
        self.actions = actions
        stillWatching = defaults.string(forKey: Key.stillWatching).flatMap(StillWatchingPreset.init(rawValue:)) ?? .default
        onlineSkipTimingsEnabled = defaults.object(forKey: Key.onlineSkipTimingsEnabled) as? Bool ?? true
        prefetchPlayback = defaults.object(forKey: Key.prefetchPlayback) as? Bool ?? true
        preferTrickplay = defaults.object(forKey: Key.preferTrickplay) as? Bool ?? true
        if let saved = defaults.stringArray(forKey: Key.onlineSkipTimingSources) {
            enabledOnlineSources = Set(saved.compactMap(SkipSegment.Source.init(rawValue:)))
                .intersection(PlaybackPreferenceValues.onlineSources)
        } else {
            enabledOnlineSources = Set(PlaybackPreferenceValues.onlineSources)
        }
        onlineSourceOrder = PlaybackPreferenceValues.normalizedOrder(
            (defaults.stringArray(forKey: Key.onlineSkipTimingOrder) ?? []).compactMap(SkipSegment.Source.init(rawValue:))
        )
    }

    public func action(for kind: SkipSegment.Kind) -> SkipSegmentAction {
        actions[kind] ?? PlaybackPreferenceValues.defaultActions[kind] ?? .off
    }

    public func setAction(_ action: SkipSegmentAction, for kind: SkipSegment.Kind) {
        actions[kind] = action
        defaults.set(action.rawValue, forKey: Key.action(kind))
    }

    public func isEnabled(_ source: SkipSegment.Source) -> Bool {
        enabledOnlineSources.contains(source)
    }

    /// Turns one online provider on or off. Jellyfin is always on.
    public func setEnabled(_ enabled: Bool, for source: SkipSegment.Source) {
        guard PlaybackPreferenceValues.onlineSources.contains(source) else { return }
        if enabled { enabledOnlineSources.insert(source) } else { enabledOnlineSources.remove(source) }
        let saved = PlaybackPreferenceValues.onlineSources.filter(enabledOnlineSources.contains).map(\.rawValue)
        defaults.set(saved, forKey: Key.onlineSkipTimingSources)
    }

    /// Saves a new provider priority. Unknown and repeated sources are
    /// dropped, and missing ones go last.
    public func setOnlineSourceOrder(_ order: [SkipSegment.Source]) {
        onlineSourceOrder = PlaybackPreferenceValues.normalizedOrder(order)
        defaults.set(onlineSourceOrder.map(\.rawValue), forKey: Key.onlineSkipTimingOrder)
    }

    /// Moves one provider up or down by `offset` places, for the
    /// accessibility actions.
    public func moveOnlineSource(_ source: SkipSegment.Source, by offset: Int) {
        guard let index = onlineSourceOrder.firstIndex(of: source) else { return }
        let target = min(max(index + offset, 0), onlineSourceOrder.count - 1)
        guard target != index else { return }
        var order = onlineSourceOrder
        order.remove(at: index)
        order.insert(source, at: target)
        setOnlineSourceOrder(order)
    }

    /// A copy for the segment loader and the player.
    public var values: PlaybackPreferenceValues {
        PlaybackPreferenceValues(actions: actions, stillWatching: stillWatching,
                                 onlineSkipTimingsEnabled: onlineSkipTimingsEnabled,
                                 enabledOnlineSources: enabledOnlineSources,
                                 onlineSourceOrder: onlineSourceOrder, streamingQuality: streamingQuality,
                                 preferTrickplay: preferTrickplay)
    }
}
