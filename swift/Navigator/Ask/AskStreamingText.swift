#if os(iOS)
import SwiftUI

/// A reply that writes itself in: each new piece of streamed text fades up
/// from a light blur, as Apple Intelligence draws its answers, while the
/// words already on screen stay still. Reduce Motion keeps a plain fade.
@available(iOS 26, *)
struct AskStreamingText: View {
    let text: String

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.askRevealTicks) private var ticks
    /// When each piece of the text arrived: characters before `end` came in
    /// at `time`. One entry per streamed snapshot.
    @State private var arrivals: [StreamArrival] = []
    /// Flips once the last piece has finished, so the timeline stops
    /// drawing every frame when nothing moves.
    @State private var settled = true

    static let fade = 0.45

    var body: some View {
        TimelineView(.animation(paused: settled)) { context in
            Text(text)
                .textRenderer(StreamFadeRenderer(
                    arrivals: arrivals,
                    now: context.date.timeIntervalSinceReferenceDate,
                    moves: !reduceMotion
                ))
        }
        .onChange(of: text, initial: true) { old, new in
            record(new, replacing: !new.hasPrefix(old))
        }
        .task(id: arrivals.last?.time) {
            // let the newest piece finish, then stop the timeline
            try? await Task.sleep(for: .seconds(Self.fade + 0.05))
            if !Task.isCancelled { settled = true }
        }
    }

    private func record(_ text: String, replacing: Bool) {
        let end = text.utf16.count
        let now = Date.now.timeIntervalSinceReferenceDate
        let pieces = arrivals.count
        // a replaced reply (an error after a partial answer) starts over
        if replacing { arrivals.removeAll() }
        guard end > (arrivals.last?.end ?? 0) else { return }
        arrivals.append(StreamArrival(end: end, time: now))
        settled = false
        // each new piece lifts in with a tick; a replaced reply that starts
        // over is not a new piece
        if arrivals.count > pieces { ticks?.reveal() }
    }
}

struct StreamArrival: Equatable {
    let end: Int
    let time: TimeInterval
}

/// Draws each glyph with the progress of the piece it arrived in.
@available(iOS 26, *)
private struct StreamFadeRenderer: TextRenderer {
    let arrivals: [StreamArrival]
    let now: TimeInterval
    let moves: Bool

    func draw(layout: Text.Layout, in ctx: inout GraphicsContext) {
        // character indices count from the text's first glyph
        guard let origin = layout.first?.first?.first?.characterIndices.first else { return }
        for line in layout {
            for run in line {
                for glyph in run {
                    let offset = glyph.characterIndices.first.map { origin.distance(to: $0) } ?? 0
                    let progress = progress(at: offset)
                    if progress >= 1 {
                        ctx.draw(glyph)
                        continue
                    }
                    var copy = ctx
                    // ease out: quick to show, slow to settle
                    let eased = 1 - pow(1 - progress, 3)
                    copy.opacity = eased
                    if moves {
                        copy.addFilter(.blur(radius: (1 - eased) * 4))
                        copy.translateBy(x: 0, y: (1 - eased) * 3)
                    }
                    copy.draw(glyph)
                }
            }
        }
    }

    private func progress(at offset: Int) -> Double {
        // the first piece whose end is past this character
        guard let arrival = arrivals.first(where: { offset < $0.end }) else { return 1 }
        return min(max((now - arrival.time) / AskStreamingText.fade, 0), 1)
    }
}
#endif
