import SwiftUI

/// The columns of a poster grid: Search, Downloads and the library all
/// lay posters out with it, so a poster is the same size on every grid.
/// Three columns on a phone, more as the window widens.
struct PosterGridLayout: Equatable {
    let metrics: LayoutMetrics
    /// The text size as a multiple of the default; large text widens the
    /// minimum column, up to 1.5 times.
    let textScale: CGFloat
    /// Room kept clear inside the trailing gutter, such as the library's
    /// letter index. The gutter and gap still follow the whole window.
    var trailingReserve: CGFloat = 0

    var gutter: CGFloat {
        if LayoutMetrics.isTV { return metrics.gutter }
        if let wide = metrics.wideGutter { return wide }
        if metrics.width >= 640 { return Spacing.xxl }
        return Spacing.l
    }

    /// 16 points between posters on every width, the gutter's size.
    // twice the 8-point gap between a poster and its title, so each title
    // reads as its own poster's and not the next row's.
    var gap: CGFloat { Spacing.l }
    /// The width between the gutters, less any trailing reserve.
    var width: CGFloat { max(1, metrics.width - gutter * 2 - trailingReserve) }

    // 96 on a phone, so a 360-point-wide phone keeps three columns with the wider gap.
    var columns: Int { columns(minimum: LayoutMetrics.isTV ? 220 : metrics.width >= 1024 ? 144 : metrics.width >= 640 ? 136 : 96) }

    var cardWidth: CGFloat { cardWidth(columns: columns) }

    /// Columns at least `minimum` points wide (before large text), at most
    /// three on a phone.
    func columns(minimum: CGFloat, phoneLimit: Int = 3) -> Int {
        let fit = Int((width + gap) / (minimum * min(max(textScale, 1), 1.5) + gap))
        return max(1, metrics.width < 640 ? min(phoneLimit, fit) : fit)
    }

    func cardWidth(columns: Int) -> CGFloat {
        (width - CGFloat(columns - 1) * gap) / CGFloat(max(1, columns))
    }
}
