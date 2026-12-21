import Foundation

/// BunoFlix player settings carried over from the Flutter app. Plain
/// UserDefaults reads, so the engines and the app both see them without an
/// actor hop. Settings > Playback writes them with @AppStorage under the
/// same keys.
public enum BunoPlayerPrefs {
    public enum Key {
        public static let skipBack = "bunoflix.player.skipBack"
        public static let skipForward = "bunoflix.player.skipForward"
        public static let controlsHide = "bunoflix.player.controlsHide"
        public static let resumeRewind = "bunoflix.player.resumeRewind"
        public static let unpauseRewind = "bunoflix.player.unpauseRewind"
        public static let defaultFit = "bunoflix.player.defaultFit"
        public static let chapterMarkers = "bunoflix.player.chapterMarkers"
        public static let timeDisplay = "bunoflix.player.timeDisplay"
        public static let pauseOverview = "bunoflix.player.pauseOverview"
        public static let doubleTapSeek = "bunoflix.player.doubleTapSeek"
        public static let rememberSpeed = "bunoflix.player.rememberSpeed"
        public static let lastSpeed = "bunoflix.player.lastSpeed"
        public static let preferSDH = "bunoflix.subs.preferSDH"
        public static let preferText = "bunoflix.subs.preferText"
        public static let preferExternal = "bunoflix.subs.preferExternal"
        public static let preferDefaultAudio = "bunoflix.audio.preferDefault"
        public static let fallbackAudio = "bunoflix.audio.fallbackLanguage"
        public static let fallbackSubtitle = "bunoflix.subs.fallbackLanguage"
        public static let syncCorrection = "bunoflix.party.syncCorrection"
        public static let speedToSync = "bunoflix.party.speedToSync"
        public static let skipToSync = "bunoflix.party.skipToSync"
        public static let partyEnabled = "bunoflix.party.enabled"
    }

    public static let skipChoices: [Double] = [5, 10, 15, 30, 45, 60, 90]
    public static let rewindChoices: [Double] = [0, 3, 5, 10, 15, 30]
    public static let hideChoices: [Double] = [2, 3, 5, 8, 12]

    /// Seconds-valued settings fall back when unset (0 is a real "off" for rewinds).
    private static func seconds(_ key: String, _ fallback: Double) -> Double {
        guard UserDefaults.standard.object(forKey: key) != nil else { return fallback }
        return UserDefaults.standard.double(forKey: key)
    }
    private static func flag(_ key: String, _ fallback: Bool) -> Bool {
        guard UserDefaults.standard.object(forKey: key) != nil else { return fallback }
        return UserDefaults.standard.bool(forKey: key)
    }
    private static func text(_ key: String) -> String { UserDefaults.standard.string(forKey: key) ?? "" }

    public static var skipBack: Double { max(1, seconds(Key.skipBack, 10)) }
    public static var skipForward: Double { max(1, seconds(Key.skipForward, 10)) }
    public static var controlsHide: Double { max(1, seconds(Key.controlsHide, 5)) }
    public static var resumeRewind: Double { seconds(Key.resumeRewind, 0) }
    public static var unpauseRewind: Double { seconds(Key.unpauseRewind, 0) }
    public static var chapterMarkers: Bool { flag(Key.chapterMarkers, true) }
    public static var pauseOverview: Bool { flag(Key.pauseOverview, false) }
    public static var doubleTapSeek: Bool { flag(Key.doubleTapSeek, true) }
    public static var rememberSpeed: Bool { flag(Key.rememberSpeed, false) }
    public static var lastSpeed: Double { seconds(Key.lastSpeed, 1) }
    public static var preferSDH: Bool { flag(Key.preferSDH, false) }
    public static var preferText: Bool { flag(Key.preferText, true) }
    public static var preferExternal: Bool { flag(Key.preferExternal, false) }
    public static var preferDefaultAudio: Bool { flag(Key.preferDefaultAudio, false) }
    public static var fallbackAudio: String { text(Key.fallbackAudio) }
    public static var fallbackSubtitle: String { text(Key.fallbackSubtitle) }
    public static var syncCorrection: Bool { flag(Key.syncCorrection, true) }
    public static var speedToSync: Bool { flag(Key.speedToSync, true) }
    public static var skipToSync: Bool { flag(Key.skipToSync, true) }
    public static var partyEnabled: Bool { flag(Key.partyEnabled, true) }

    /// "fit", "fill" or "stretch".
    public static var defaultFit: PlayerVideoFit {
        switch text(Key.defaultFit) {
        case "fill": .fill
        case "stretch": .stretch
        default: .fit
        }
    }

    public enum TimeDisplay: String, CaseIterable, Sendable {
        case remaining, total, endsAt
        public var title: String {
            switch self {
            case .remaining: "Time remaining"
            case .total: "Total duration"
            case .endsAt: "Ends at"
            }
        }
    }
    public static var timeDisplay: TimeDisplay { TimeDisplay(rawValue: text(Key.timeDisplay)) ?? .remaining }
}
