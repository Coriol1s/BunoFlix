#if os(iOS)
// the library tab is iphone and ipad only; apple tv browses from home and search.
import NavigatorKit
import SwiftUI

/// Fixed cell sizes for one window width, text size and view. Every row is
/// the same height, so the offset of any title is known before its page
/// arrives, and a letter jump lands exactly.
struct LibraryGridLayout: Equatable {
    let kind: LibraryLayout
    let columns: Int
    let gutter: CGFloat
    /// The trailing margin: the gutter plus any room the letter index needs.
    let trailingInset: CGFloat
    let gap: CGFloat
    let cellWidth: CGFloat
    /// The artwork's size inside the cell.
    let art: CGSize
    let cellHeight: CGFloat
    let rowSpacing: CGFloat
    /// Line heights at the current text size, so captions reserve their
    /// lines whether or not a title wraps.
    let titleLine: CGFloat
    /// 0 for collections, which have no year line.
    let detailLine: CGFloat

    /// The year line and its gap under the title, or nothing with no year line.
    var detailBlock: CGFloat { detailLine > 0 ? Spacing.xxs + detailLine : 0 }

    /// The caption sits this far under the art (posters and landscape).
    static let captionGap: CGFloat = Spacing.s

    /// `letterLane` is how far from the trailing edge the letter index
    /// reaches, or 0 with no index. The cells stop a column gap short of it.
    init(kind: LibraryLayout, metrics: LayoutMetrics, textScale: CGFloat, titleLine: CGFloat, detailLine: CGFloat,
         letterLane: CGFloat = 0) {
        // the index sits in the trailing gutter, with a column gap of clear lane
        // between it and the art. the gutter is too narrow for both, so the
        // cells give up the difference rather than crowd the letters.
        let full = PosterGridLayout(metrics: metrics, textScale: textScale)
        let reserve = letterLane > 0 ? max(0, letterLane + full.gap - full.gutter) : 0
        // the gutter stays the window's, so the grid lines up with the title and chips.
        let grid = PosterGridLayout(metrics: metrics, textScale: textScale, trailingReserve: reserve)
        let detailBlock = detailLine > 0 ? Spacing.xxs + detailLine : 0
        self.kind = kind
        self.titleLine = titleLine
        self.detailLine = detailLine
        gutter = grid.gutter
        trailingInset = grid.gutter + reserve
        gap = grid.gap
        switch kind {
        case .posters:
            columns = grid.columns
            cellWidth = grid.cardWidth
            art = CGSize(width: cellWidth, height: (cellWidth * 1.5).rounded())
            // one title line, cut with an ellipsis as Infuse and Plex do, and the year.
            cellHeight = art.height + Self.captionGap + titleLine + detailBlock
            // the same air between rows as between columns.
            rowSpacing = grid.gap
        case .landscape:
            // two across on a phone, about 240 points each on wider windows.
            columns = grid.columns(minimum: metrics.width >= 640 ? 240 : 150, phoneLimit: 2)
            cellWidth = grid.cardWidth(columns: columns)
            art = CGSize(width: cellWidth, height: (cellWidth * 9 / 16).rounded())
            cellHeight = art.height + Self.captionGap + titleLine + detailBlock
            rowSpacing = grid.gap
        case .list:
            // one column, two on a wide window, so rows never stretch across a whole iPad.
            columns = metrics.width >= 900 ? 2 : 1
            cellWidth = grid.cardWidth(columns: columns)
            // the poster is as tall as the title's two lines, the detail and some air.
            let posterHeight = max(84, (titleLine * 2 + detailLine + Spacing.l).rounded())
            art = CGSize(width: (posterHeight * 2 / 3).rounded(), height: posterHeight)
            cellHeight = posterHeight + Spacing.s * 2
            rowSpacing = 0
        }
    }

    /// From one row's top to the next.
    var rowPitch: CGFloat { cellHeight + rowSpacing }

    /// The rows a screen of `height` shows, for skeletons.
    func rows(filling height: CGFloat) -> Int {
        max(2, Int((height / rowPitch).rounded(.up)) + 1)
    }

    /// The items between `top` and `bottom`, in grid coordinates (0 is the
    /// first row's top), within `total`.
    func items(from top: CGFloat, to bottom: CGFloat, total: Int) -> Range<Int> {
        guard total > 0, bottom > top else { return 0..<0 }
        let firstRow = max(0, Int((top / rowPitch).rounded(.down)))
        let lastRow = max(firstRow, Int((bottom / rowPitch).rounded(.up)))
        let lower = min(total, firstRow * columns)
        let upper = min(total, lastRow * columns)
        return lower..<max(lower, upper)
    }

    /// The first item of the row holding `index`.
    func rowStart(_ index: Int) -> Int {
        (max(0, index) / columns) * columns
    }

    /// The pixel size an art request asks for, snapped to a server tier.
    func artPixelWidth(scale: CGFloat) -> Int {
        ArtworkSize.tier(forPixels: Double(art.width * scale))
    }
}
#endif
