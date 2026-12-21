import CoreGraphics
import Foundation

/// Layout numbers for the title page (movie and series). Ports of
/// `mobile/lib/detail-presentation.ts`, `collapsible-header.ts`,
/// `cast-credits.ts` and `episode-card.ts`, measured in points from the
/// window size, never the device.
public enum TitleLayout {
    /// Roomy title pages start at 720 points of usable width.
    public static func isRoomy(width: Double) -> Bool { width >= 720 }

    /// A roomy window that is also tall (an iPad in either orientation, not a
    /// phone turned sideways). It puts the compact title and Back control on
    /// the leading edge, as the mobile iPad layout does.
    public static func isTablet(width: Double, height: Double) -> Bool {
        width >= 720 && height >= 600
    }

    /// The page's side margin: 16 points on a phone, 32 from 720, and
    /// wider on a big iPad (`wideGutter`), where 32 pushed content into the
    /// corner.
    public static func gutter(width: Double) -> Double {
        if let wide = wideGutter(width: width) { return wide }
        return isRoomy(width: width) ? 32 : 16
    }

    /// The side margin of a big window: 40 points from 1000 points wide (an
    /// 11-inch iPad in landscape, a 13-inch in portrait) and 48 from 1280 (a
    /// 13-inch in landscape). Nil on narrower windows, which keep their
    /// own bands. Every page reads it, so titles, rails, grids and the top
    /// controls share one leading edge.
    public static func wideGutter(width: Double) -> Double? {
        if width >= 1280 { return 48 }
        if width >= 1000 { return 40 }
        return nil
    }

    /// The backdrop height above the identity (wordmark) gap. Tall compact
    /// windows get more artwork.
    public static func artworkHeight(width: Double, height: Double, roomy: Bool) -> Double {
        if roomy { return min(520, max(260, min(height * 0.55, width * 0.52))) }
        let compact = min(400, max(288, width * 0.96))
        if height <= width { return compact }
        return max(compact, min(480, width * 1.16, height * 0.54))
    }

    /// On tall roomy windows the fade runs past the wordmark without moving it.
    public static func artworkOverlap(roomy: Bool, height: Double) -> Double {
        roomy && height >= 600 ? 48 : 0
    }

    /// Space between the wordmark and the facts below it.
    public static func identityGap(roomy: Bool) -> Double { roomy ? 30 : 26 }

    /// The collapsed header's logo slot. It clears the 48-point Back control
    /// and its 12-point gap on both sides so the logo stays centered. The
    /// height follows the logo's shape (`Wordmark.opticalHeight`): a 4:1
    /// mark is 38 points tall on phones, a square stacked mark grows to the
    /// 44-point Back control, and a very long mark shrinks to fit the width.
    public static func compactWordmark(safeWidth: Double, gutter: Double, roomy: Bool, aspect: Double?, bounds: WordmarkBounds?, leadingTablet: Bool) -> (inset: Double, width: Double, height: Double) {
        let inset = gutter + 60
        let maxWidth: Double = leadingTablet ? 280 : roomy ? 360 : 300
        let width = max(1, min(safeWidth - 2 * inset, maxWidth))
        let reference: Double = leadingTablet ? 30 : 38
        let maximum: Double = leadingTablet ? 36 : 44
        guard let optical = Wordmark.opticalAspect(aspect: aspect, bounds: bounds) else {
            return (inset, width, reference)
        }
        return (inset, width, Wordmark.opticalHeight(aspect: optical, reference: reference, minimum: 20, maximum: maximum))
    }

    /// The width of the content column (facts, actions, synopsis).
    public static func contentMaxWidth(roomy: Bool) -> Double? { roomy ? 680 : nil }

    /// The width of the Play row.
    public static func actionsMaxWidth(roomy: Bool) -> Double? { roomy ? 460 : nil }
}

/// The floating header over title artwork: Back on the leading edge and the
/// compact title that fades in once the large wordmark scrolls under it.
public struct ArtworkToolbar: Equatable, Sendable {
    public let paddingTop: Double
    public let paddingBottom: Double
    public let height: Double
    public let backGutter: Double

    /// The iPadOS floating tab bar: 8 points below the status bar, 44 tall.
    public static let tabBarTopGap: Double = 8
    public static let tabBarHeight: Double = 44
    /// Half the width of the three-tab floating bar (about 270 points),
    /// with room for larger text.
    public static let tabBarHalfWidth: Double = 150

    /// `tablet` moves Back toward the leading edge and lowers the controls,
    /// as the mobile iPad header does.
    ///
    /// `windowTopInset` is the window's own top inset (the status bar). When
    /// the page's `topInset` is larger, the floating tab bar sits at the top,
    /// and Back moves up into the tab bar's row, as a navigation bar does on
    /// iPadOS. Back then lines up with the content gutter.
    ///
    /// `tabBarOnTop` says the window shows the floating tab bar (a regular
    /// width iPad). A page pushed in a tab whose root shows a navigation bar
    /// reports only the status bar as its top inset, so the inset alone
    /// misses the tab bar there.
    public init(topInset: Double, fontScale: Double, gutter: Double, tablet: Bool, windowTopInset: Double? = nil, tabBarOnTop: Bool = false) {
        let controlHeight = max(48, 42 * fontScale)
        if Self.sharesTabBarRow(topInset: topInset, windowTopInset: windowTopInset, tablet: tablet, tabBarOnTop: tabBarOnTop), let windowTopInset {
            paddingTop = Self.tabBarTop(windowTopInset: windowTopInset) + (Self.tabBarHeight - controlHeight) / 2
            paddingBottom = 16
            height = paddingTop + controlHeight + paddingBottom
            backGutter = gutter
            return
        }
        // Room under the status bar, so the compact logo has air above it
        // once the page scrolls. The bottom padding gives the same points
        // back, so the header keeps its height.
        let topGap: Double = tablet ? 8 : 6
        paddingTop = topInset + topGap
        paddingBottom = 24 - topGap
        height = paddingTop + controlHeight + paddingBottom
        backGutter = tablet ? min(gutter, 16) : gutter
    }

    /// The floating tab bar's top edge from the top of the window. iPadOS
    /// 26 reports a 24-point status bar and puts the bar 8 points under it;
    /// iPadOS 27 reports 32 points and puts the bar right at that edge.
    /// Both land at 32, so the bar sits 8 points under a short status bar
    /// and no lower than the reported edge.
    public static func tabBarTop(windowTopInset: Double) -> Double {
        min(windowTopInset + tabBarTopGap, max(windowTopInset, 32))
    }

    /// Whether Back shares the row of the iPad floating tab bar.
    public static func sharesTabBarRow(topInset: Double, windowTopInset: Double?, tablet: Bool, tabBarOnTop: Bool = false) -> Bool {
        guard tablet, let windowTopInset else { return false }
        return tabBarOnTop || topInset > windowTopInset + tabBarHeight / 2
    }

    /// How far the toolbar surface and the compact title have faded in, each
    /// from 0 to 1, for a scroll offset and the large title's frame in the
    /// scroll content. Both follow the scroll position, so they reverse
    /// exactly when scrolling back.
    public static func progress(scrollY: Double, titleTop: Double, titleHeight: Double, toolbarHeight: Double) -> (surface: Double, title: Double) {
        let offset = max(0, scrollY)
        let contact = max(0, titleTop - toolbarHeight)
        let surfaceStart = max(0, contact - 24)
        let surfaceEnd = max(surfaceStart + 24, contact + 12)
        let titleEnd = max(contact + 24, titleTop + titleHeight - toolbarHeight)
        return (
            max(0, min(1, (offset - surfaceStart) / (surfaceEnd - surfaceStart))),
            max(0, min(1, (offset - contact) / (titleEnd - contact)))
        )
    }
}

/// Cast rail cells. Every cell reserves three lines of copy so the rail
/// keeps one height whatever the names and roles are.
public struct CastRailLayout: Equatable, Sendable {
    public let width: Double
    public let avatarSize: Double
    public let avatarGap: Double = 8
    public let textGap: Double = 2
    public let lineHeight: Double = 19
    public let copyHeight: Double
    public let itemGap: Double = 16
    public var height: Double { avatarSize + avatarGap + copyHeight }

    public init(fontScale: Double, roomy: Bool) {
        let scale = max(1, fontScale)
        avatarSize = roomy ? 112 : 96
        width = ((avatarSize + 16) * min(scale, 1.6)).rounded(.up)
        copyHeight = (3 * 19 * scale).rounded(.up) + 2
    }

    /// The role gets the lines the name leaves free, at least one.
    public static func roleLineLimit(nameLines: Int) -> Int {
        3 - max(1, min(2, nameLines))
    }
}

/// Episode card sizes: a useful preview of the next card on phones, more
/// cards on tablets, and a fixed copy area for the title, three lines of
/// synopsis and the facts.
public struct EpisodeCardLayout: Equatable, Sendable {
    public let width: Double
    /// Where the copy starts: the artwork band above it.
    public let artworkHeight: Double
    /// The sharp 16:9 still at the top of the card.
    public let imageHeight: Double
    public let copyHeight: Double
    public let titleLines: Int
    public static let gap: Double = 12

    public init(availableWidth: Double, fontScale: Double) {
        let roomy = availableWidth >= 720
        let preferred = roomy
            ? min(272, max(216, (availableWidth * 0.20).rounded()))
            : min(264, max(216, (availableWidth * 0.64).rounded()))
        width = max(1, min(preferred, availableWidth - 32))
        artworkHeight = max(1, (width * 0.46).rounded())
        imageHeight = max(1, (width * 9 / 16).rounded())
        let scale = max(1, fontScale)
        titleLines = scale > 1.2 ? 2 : 1
        let metadataLines = scale > 1.2 ? 2 : 1
        copyHeight = ((15 + Double(titleLines) * 20 + 3 * 18 + Double(metadataLines) * 18) * scale).rounded(.up) + 26
    }

    public var height: Double { artworkHeight + copyHeight }
}

/// The frosted glass under an episode still (`mobile/lib/episode-glass.ts`).
/// The still keeps its 16:9 frame at the top of the card; its last row is
/// extended down the card, blurred in six masked passes and veiled with a
/// neutral charcoal tint that keeps the copy readable.
public enum EpisodeGlass {
    public struct Layer: Equatable, Sendable {
        public let sigma: Double
        public let start: Double
        public let end: Double
        public let saturation: Double
    }

    /// Stops in the approved demo's coordinate space (a 226-point card).
    public static let layers: [Layer] = [
        Layer(sigma: 1.8, start: 0.44, end: 0.52, saturation: 1.06),
        Layer(sigma: 4, start: 0.49, end: 0.58, saturation: 1.08),
        Layer(sigma: 8, start: 0.55, end: 0.66, saturation: 1.08),
        Layer(sigma: 14, start: 0.62, end: 0.76, saturation: 1.08),
        Layer(sigma: 22, start: 0.70, end: 0.86, saturation: 1.06),
        Layer(sigma: 32, start: 0.79, end: 0.96, saturation: 1.05),
    ]

    /// The width the demo's stops were measured on.
    public static let referenceWidth: Double = 226
    static let referenceImageEnd = (393.0 * 9 / 16) / 368

    /// Maps a demo position onto a card whose still ends at `imageEnd`.
    public static func position(_ position: Double, imageEnd: Double) -> Double {
        position <= referenceImageEnd
            ? position / referenceImageEnd * imageEnd
            : imageEnd + (position - referenceImageEnd) / (1 - referenceImageEnd) * (1 - imageEnd)
    }

    /// The still's share of the card height, bounded and rounded so cached
    /// glass and the sharp still meet at the same edge.
    public static func imageEnd(imageHeight: Double, cardHeight: Double) -> Double {
        max(0.12, min(0.98, (imageHeight / max(1, cardHeight) * 1000).rounded() / 1000))
    }

    /// Veil stops over the whole card: (location, alpha relative to the peak).
    public static func veilStops(imageEnd: Double) -> [(location: Double, alpha: Double)] {
        let stops: [Double] = [0, 0.43, 0.50, 0.56, 0.61, 0.68, 0.78, 0.96, 1]
        let alphas: [Double] = [0, 0, 0.18, 0.31, 0.41, 0.50, 0.58, 0.62, 0.62]
        return zip(stops, alphas).map { (position($0, imageEnd: imageEnd), $1 / 0.62) }
    }

    /// The veil color and peak opacity for the still's brightest lower row.
    /// Ordinary and dark stills get Apple's neutral charcoal glass (62% of
    /// rgb 60, 60, 63); bright or unsampled stills deepen toward 72% of
    /// rgb 36, 36, 40 so #dedede text keeps 4.5:1 contrast.
    public static func veil(lowerPeak: Double?) -> (red: Double, green: Double, blue: Double, alpha: Double) {
        guard let peak = lowerPeak, peak.isFinite else { return (36, 36, 40, 0.72) }
        if peak <= 0.78 { return (60, 60, 63, 0.62) }
        let t = min(1, (peak - 0.78) / 0.22)
        return ((60 + (36 - 60) * t).rounded(), (60 + (36 - 60) * t).rounded(), (63 + (40 - 63) * t).rounded(), 0.62 + 0.10 * t)
    }

    /// The perceived brightness (sRGB luma of linear values) of the
    /// brightest row in the lower part of the still. `rows` are 16 averaged
    /// RGB rows from the top of the still to its bottom, each from 0 to 1.
    public static func lowerPeak(rows: [[Double]], contentStart: Double) -> Double? {
        guard !rows.isEmpty else { return nil }
        func linear(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        func srgb(_ v: Double) -> Double { v <= 0.0031308 ? v * 12.92 : 1.055 * pow(v, 1 / 2.4) - 0.055 }
        let first = max(0, Int(((contentStart - 0.12) * Double(rows.count)).rounded(.down)))
        let lower = rows.dropFirst(min(first, rows.count - 1)).filter { $0.count >= 3 }
        let peak = lower.map { srgb(0.2126 * linear($0[0]) + 0.7152 * linear($0[1]) + 0.0722 * linear($0[2])) }.max()
        return peak.flatMap { $0.isFinite ? $0 : nil }
    }
}

/// Text for title facts and actions, as the mobile app formats them.
public enum TitleFormat {
    private static let dateStyle: Date.FormatStyle = {
        var style = Date.FormatStyle(date: .abbreviated, time: .omitted, locale: Locale(identifier: "en_US"), timeZone: TimeZone(identifier: "UTC")!)
        style.timeZone = TimeZone(identifier: "UTC")!
        return style
    }()

    /// `45m`, `2h` or `2h 32m`, and the spoken form for VoiceOver
    /// (`2 hours 32 minutes`).
    public static func duration(minutes: Int) -> (text: String, spoken: String) {
        let total = max(0, minutes)
        let hours = total / 60
        let rest = total % 60
        let text = hours > 0 ? (rest > 0 ? "\(hours)h \(rest)m" : "\(hours)h") : "\(rest)m"
        func unit(_ count: Int, _ word: String) -> String { "\(count) \(word)\(count == 1 ? "" : "s")" }
        let spoken = [hours > 0 ? unit(hours, "hour") : nil, rest > 0 || hours == 0 ? unit(rest, "minute") : nil]
            .compactMap { $0 }
            .joined(separator: " ")
        return (text, spoken)
    }

    /// A runtime fact in the hour and minute format. Reads provider labels
    /// in minutes (`152 min`, `45 mins`, `98`); other text, such as a
    /// label already in hours, shows as written.
    public static func runtime(_ label: String?) -> (text: String, spoken: String)? {
        guard let label = label?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty else { return nil }
        guard let match = label.wholeMatch(of: /(?i)(\d+)\s*(?:m|min|mins|minutes)?\.?/), let minutes = Int(match.1) else {
            return (label, label)
        }
        return minutes > 0 ? duration(minutes: minutes) : nil
    }

    /// "Jan 21, 2008".
    public static func releaseDate(_ date: Date) -> String {
        date.formatted(dateStyle)
    }

    /// A day from a provider string such as "2008-01-20" or an ISO date with time.
    public static func day(_ value: String?) -> Date? {
        guard let value, value.count >= 10 else { return nil }
        let prefix = String(value.prefix(10))
        guard prefix.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let parts = prefix.split(separator: "-").compactMap { Int($0) }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }

    /// Title pages show the release year, like Apple TV. A title that is not
    /// out yet shows its full date.
    public static func titleRelease(date: Date?, year: Int?, now: Date = .now) -> String? {
        if let date {
            if date > now { return releaseDate(date) }
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(identifier: "UTC")!
            return String(calendar.component(.year, from: date))
        }
        return year.map(String.init)
    }

    /// A rating out of ten with one decimal, or nil outside (0, 10].
    public static func rating(_ value: Double?) -> String? {
        guard let value, value.isFinite, value > 0, value <= 10 else { return nil }
        return String(format: "%.1f", value)
    }

    /// "S01E02", the episode code on Play and in menus.
    public static func episodeCode(season: Int, episode: Int) -> String {
        String(format: "S%02dE%02d", season, episode)
    }

    /// "1:02:03" or "2:03", the Resume position on movies.
    public static func playbackTime(seconds: Double) -> String {
        let value = seconds.isFinite ? max(0, Int(seconds.rounded(.down))) : 0
        let hours = value / 3600
        let minutes = (value / 60) % 60
        let rest = value % 60
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, rest) : String(format: "%d:%02d", minutes, rest)
    }

    /// "1 Season", "5 Seasons". Specials do not count.
    public static func seasonCount(_ seasons: [Int]) -> String? {
        let count = seasons.filter { $0 > 0 }.count
        guard count > 0 else { return nil }
        return "\(count) \(count == 1 ? "Season" : "Seasons")"
    }
}

public enum EpisodeShuffle {
    /// A random released episode other than the current one, when there is
    /// one. Unknown release dates count as released.
    public static func choose<Episode>(
        from episodes: [Episode],
        current: EpisodeCoordinates?,
        coordinates: (Episode) -> EpisodeCoordinates,
        releaseDate: (Episode) -> Date?,
        now: Date = .now,
        random: (Int) -> Int = { Int.random(in: 0..<$0) }
    ) -> Episode? {
        let available = episodes.filter { releaseDate($0).map { $0 <= now } ?? true }
        guard !available.isEmpty else { return nil }
        let alternatives = available.filter { coordinates($0) != current }
        let choices = alternatives.isEmpty ? available : alternatives
        return choices[min(choices.count - 1, max(0, random(choices.count)))]
    }
}

/// Likes stay on this device, as in the mobile app: the server's like is
/// never written. Keys match mobile's `navigator.liked.<type>.<id>`.
public enum LocalLikes {
    public static func key(kind: MediaKind, id: String) -> String {
        "navigator.liked.\(kind == .series ? "series" : "movie").\(id)"
    }

    public static func isLiked(kind: MediaKind, id: String, defaults: UserDefaults = .standard) -> Bool {
        defaults.string(forKey: key(kind: kind, id: id)) == "1"
    }

    public static func set(_ liked: Bool, kind: MediaKind, id: String, defaults: UserDefaults = .standard) {
        defaults.set(liked ? "1" : "0", forKey: key(kind: kind, id: id))
    }
}
