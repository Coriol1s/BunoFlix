#if os(iOS)
// the library tab is iphone and ipad only; apple tv browses from home and search.
import NavigatorKit
import SwiftUI

/// The A to Z index on the grid's trailing edge. Touching or dragging a
/// letter jumps straight to it, with a tick on each new letter and a large
/// letter beside the finger. Letters with no titles are a lighter tint, and
/// a drag over one snaps to the nearest letter that has titles. Until the
/// counts arrive every letter is the plain secondary color, and a touch
/// jumps once its letter is counted. VoiceOver reads one adjustable element
/// whose value is the current letter.
///
/// A custom index, not the system's `indexTitles(for:)`: that belongs to
/// `UICollectionView` and `UITableView`, and the grid is a SwiftUI lazy grid.
struct LibraryLetterScrubber: View {
    /// Nil until the counts arrive.
    let index: LibraryLetterIndex?
    let order: LibrarySortOrder
    /// The letter of the first title on screen, once counted.
    let current: String?
    let jump: (String) -> Void

    /// How far from the trailing edge the letters reach: their centre plus
    /// half a letter. The grid keeps a column gap clear inside it.
    static let lane: CGFloat = 26

    @Environment(HapticsService.self) private var haptics
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dragging: String?
    @State private var fingerY: CGFloat = 0

    /// The order the letters run down the screen: Z first when descending.
    private var letters: [String] {
        order == .ascending ? LibraryLetterIndex.letters : LibraryLetterIndex.letters.reversed()
    }

    var body: some View {
        GeometryReader { proxy in
            // at most 18 points a letter, smaller on a short window, so all 27 fit.
            let pitch = max(8, min(18, (proxy.size.height - Spacing.l * 2) / CGFloat(letters.count)))
            let height = pitch * CGFloat(letters.count)
            ZStack(alignment: .trailing) {
                column(pitch: pitch)
                    .frame(height: height)
                if let dragging {
                    callout(dragging)
                        .offset(x: -48, y: min(max(fingerY - height / 2, -height / 2 + 36), height / 2 - 36))
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.96)))
                        .allowsHitTesting(false)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .trailing)
            .animation(Motion.easeOut(0.15), value: dragging == nil)
        }
        .frame(width: 140)
    }

    private func column(pitch: CGFloat) -> some View {
        VStack(spacing: 0) {
            ForEach(letters, id: \.self) { letter in
                Text(letter)
                    // a fixed size: the column must fit the window at any text size. one weight for
                    // every letter, so only color tells them apart.
                    .font(.custom(NavigatorFace.medium.rawValue, fixedSize: min(11, pitch * 0.72)))
                    .foregroundStyle(color(letter))
                    .frame(width: 20, height: pitch)
            }
        }
        // only the tints change when the counts land, in a short crossfade.
        .animation(reduceMotion ? nil : Motion.easeOut(0.2), value: index)
        // a wider strip than the letters, so the thumb finds it.
        .padding(.horizontal, 6)
        .frame(width: 32)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .local)
                .onChanged { value in
                    fingerY = value.location.y
                    let touched = min(letters.count - 1, max(0, Int(value.location.y / pitch)))
                    // a letter with no titles snaps to the nearest one that has some.
                    guard let position = nearestWithTitles(to: touched) else { return }
                    select(letters[position])
                }
                .onEnded { _ in dragging = nil }
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Title index")
        .accessibilityValue(current.map { $0 == "#" ? "Number" : $0 } ?? "")
        .accessibilityHint("Swipe up or down to jump to another letter")
        .accessibilityAdjustableAction { direction in
            step(direction == .increment ? 1 : -1)
        }
        .accessibilityIdentifier("library-letter-index")
    }

    /// The foreground for the current letter, then the secondary text
    /// color, then a lighter tint of it for letters with no titles: a small
    /// step, so the column reads as one strip. the app marks selection with
    /// the foreground (the tab bar tint, the inverse chip), not the accent.
    private func color(_ letter: String) -> Color {
        if letter == (dragging ?? current) { return Palette.foreground }
        return hasTitles(letter) ? Palette.mutedForeground : Palette.mutedForeground.opacity(0.55)
    }

    /// Every letter counts as having titles until the counts arrive.
    private func hasTitles(_ letter: String) -> Bool {
        index?.hasTitles(letter) ?? true
    }

    /// The position of the letter with titles closest to `position`, the
    /// earlier one on a tie. Nil when no letter has titles.
    private func nearestWithTitles(to position: Int) -> Int? {
        for distance in 0..<letters.count {
            for candidate in [position - distance, position + distance]
            where letters.indices.contains(candidate) && hasTitles(letters[candidate]) {
                return candidate
            }
        }
        return nil
    }

    private func callout(_ letter: String) -> some View {
        Text(letter)
            .font(.custom(NavigatorFace.semibold.rawValue, fixedSize: 34))
            // the current letter in the foreground, as in the column.
            .foregroundStyle(Palette.popoverForeground)
            .frame(width: 64, height: 64)
            // an opaque popover, not glass: bright or busy art behind glass would wash the letter out.
            .background(Palette.popover, in: RoundedRectangle(cornerRadius: Radius.surface, style: .continuous))
            .shadow(color: .black.opacity(0.18), radius: 8, y: 2)
            .accessibilityHidden(true)
    }

    private func select(_ letter: String) {
        guard letter != dragging else { return }
        dragging = letter
        haptics.play(.railDot)
        jump(letter)
    }

    /// VoiceOver's swipe: the next or previous letter that has titles.
    private func step(_ direction: Int) {
        guard let current, var position = letters.firstIndex(of: current) else { return }
        repeat {
            position += direction
        } while letters.indices.contains(position) && !hasTitles(letters[position])
        guard letters.indices.contains(position) else { return }
        let letter = letters[position]
        jump(letter)
        AccessibilityNotification.Announcement(letter == "#" ? "Number" : letter).post()
    }
}
#endif
