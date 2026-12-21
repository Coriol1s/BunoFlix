import Foundation

/// Layout numbers for the stream (version) page. Ports of
/// `mobile/lib/stream-screen.ts`, `stream-tablet-layout.ts` and
/// `stream-page-motion.ts`, from the window size, never the device.
public enum StreamLayout {
    /// The single-column page: a centered column at most 760 points wide.
    public struct Column: Equatable, Sendable {
        public let gutter: Double
        public let contentWidth: Double
        /// Leading and trailing padding that centers the column in the safe width.
        public let sidePadding: Double
        public let artworkHeight: Double
        public let toolbar: ArtworkToolbar
    }

    public static func column(safeWidth: Double, height: Double, topInset: Double, hasArtwork: Bool, fontScale: Double = 1, tablet: Bool) -> Column {
        let width = max(1, safeWidth)
        let gutter: Double = width >= 720 ? 32 : 16
        let contentWidth = min(760, max(1, width - gutter * 2))
        let toolbar = ArtworkToolbar(topInset: topInset, fontScale: fontScale, gutter: gutter, tablet: tablet)
        let artworkHeight = hasArtwork
            ? max(toolbar.height + (height < 500 ? 80 : 120), min(320, width * 0.62, height * 0.45))
            : toolbar.height + 96
        return Column(gutter: gutter, contentWidth: contentWidth, sidePadding: (width - contentWidth) / 2,
                      artworkHeight: artworkHeight, toolbar: toolbar)
    }

    /// The movie wordmark slot, which fits the shorter stream header.
    public static func movieWordmark(contentWidth: Double, roomy: Bool, windowHeight: Double, aspect: Double?, bounds: WordmarkBounds?) -> CGSize {
        let optical = Wordmark.opticalAspect(aspect: aspect, bounds: bounds)
        let wide = (optical ?? 0) >= 3
        let maxWidth = max(1, min(contentWidth * (wide ? 0.92 : 0.88), roomy ? (wide ? 400 : 360) : (wide ? 380 : 300)))
        let maxHeight: Double = windowHeight < 500 ? 64 : roomy ? (wide ? 112 : 100) : (wide ? 96 : 84)
        guard let optical else { return CGSize(width: maxWidth, height: maxHeight) }
        let height = min(maxHeight, maxWidth / optical)
        return CGSize(width: height * optical, height: height)
    }

    /// The iPad split: a fixed identity column and the results column.
    public struct TabletColumns: Equatable, Sendable {
        public let leftWidth: Double
        public let rightWidth: Double
        public let gap: Double
        public let inset: Double
    }

    /// Two columns on a roomy, tall window (an iPad, not a phone turned
    /// sideways); nil for the single column.
    public static func tabletColumns(safeWidth: Double, availableHeight: Double, fontScale: Double = 1, tablet: Bool) -> TabletColumns? {
        let scale = max(1, fontScale)
        guard tablet, availableHeight >= 280 * scale, safeWidth >= 720 * scale else { return nil }
        // the widest windows have spare width, so the gap grows past the
        // outer margin and the two columns read as separate groups
        let gap: Double = safeWidth >= 1200 ? 88 : safeWidth >= 1000 ? 56 : safeWidth >= 834 ? 40 : 24
        let available = safeWidth - 64 - gap
        let left = min(400, available - 380, max(236, (available * 0.4).rounded()))
        let right = min(760, available - left)
        return TabletColumns(leftWidth: left, rightWidth: right, gap: gap, inset: (safeWidth - left - right - gap) / 2)
    }

    /// Synopsis lines that fit under the iPad identity. Movies keep at most six.
    public static func tabletSynopsisLines(availableHeight: Double, titleHeight: Double, fontScale: Double, movie: Bool, showsFallbackLabel: Bool) -> Int {
        let scale = max(1, fontScale)
        let spacing = 16 + (showsFallbackLabel ? 16 + 20 * scale : 0)
        let lines = max(0, Int(((availableHeight - titleHeight - spacing) / (23 * scale)).rounded(.down)))
        return movie ? min(6, lines) : lines
    }

    /// Show results and Clear side by side when both labels fit.
    public static func filterActions(contentWidth: Double, fontScale: Double) -> (inline: Bool, clearWidth: Double) {
        let scale = max(1, fontScale)
        return (fontScale <= 1.2 && contentWidth >= 340 * scale, (88 * scale).rounded(.up))
    }
}

/// Stream format artwork keys, as `stream-format-logo.tsx` names them.
public enum StreamFormat {
    /// The artwork for a badge or filter option, if there is one: an asset
    /// suffix such as "dolby-vision", or "dd" and "dd+" for the drawn
    /// Dolby Digital mark.
    public static func logoKey(_ format: String) -> String? {
        let normalized = format.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: "-")
        let aliases = ["blu-ray": "bluray", "dolby-atmos": "atmos", "hdr10+": "hdr10plus", "dts:x": "dts-x"]
        let key = aliases[normalized] ?? normalized
        let logos: Set<String> = ["bluray", "dvd", "dolby-vision", "hdr10plus", "atmos", "truehd", "dts-x", "imax", "av1", "dd", "dd+"]
        return logos.contains(key) ? key : nil
    }

    /// Point size of each logo at the default text size (compact badges use 80%).
    public static func logoSize(_ key: String) -> CGSize? {
        switch key {
        case "bluray": CGSize(width: 37, height: 20)
        case "dvd": CGSize(width: 36, height: 16)
        case "dolby-vision", "atmos": CGSize(width: 52, height: 52 * 138 / 372.0)
        case "hdr10plus": CGSize(width: 63, height: 14)
        case "truehd": CGSize(width: 74, height: 18)
        case "dts-x": CGSize(width: 49, height: 16)
        case "imax": CGSize(width: 68, height: 68 * 95 / 500.0)
        case "av1": CGSize(width: 32, height: 18)
        default: nil
        }
    }
}
