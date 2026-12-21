import NavigatorKit
import NavigatorPlayer
import SwiftUI

// parity: player.loading-view
/// Shown until the first frame: the title's backdrop, its wordmark breathing
/// under a light sheen, and one indeterminate bar under it. Ported from
/// `PlayerLoadingArtwork` in `mobile/components/playback/player-overlay.tsx`
/// and the web's `PlayerLoadingWordmark`.
///
/// The three loops share one clock that starts when the screen appears:
/// the bar sweeps every 1.3 s, the logo breathes every 2.6 s (two sweeps),
/// and the sheen crosses the logo as each breath peaks.
struct PlayerLoadingView: View {
    let metadata: PlayerMetadata
    /// False once the first frame shows. The loops pause after the view
    /// has faded out, because the view stays in the tree (at zero opacity)
    /// through playback.
    var active = true

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var logo: UIImage?
    @State private var analysis: WordmarkAnalysis?
    /// The logo's ink has been measured, or cannot be.
    @State private var measured: Bool
    @State private var logoFailed = false
    @State private var revealed = false
    @State private var showsBar = false
    /// Trails `active`, so the loops keep their stride while the view fades
    /// instead of freezing mid-sweep as the picture appears.
    @State private var running: Bool
    // one start for every loop, so they stay in step.
    @State private var start = Date.now

    init(metadata: PlayerMetadata, active: Bool = true) {
        self.metadata = metadata
        self.active = active
        _running = State(initialValue: active)
        // A wordmark the title page already drew shows on the first frame.
        let cached = metadata.logo.flatMap { ImagePipeline.shared.cached($0) }
        let cachedAnalysis = metadata.logo.flatMap { ImagePipeline.shared.cachedWordmark($0) }
        _logo = State(initialValue: cached)
        _analysis = State(initialValue: cachedAnalysis)
        _measured = State(initialValue: cachedAnalysis != nil)
    }

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let slot = PlayerLayoutMetrics.loadingWordmarkSlot(width: size.width, height: size.height)
            let shortSide = min(size.width, size.height)
            ZStack {
                Color.black
                if !backdrops.isEmpty {
                    // every candidate in turn, and no film icon: a missing
                    // backdrop leaves black behind the wordmark.
                    ArtworkImage(sources: backdrops, placeholder: .black, symbol: false)
                        .frame(width: size.width, height: size.height)
                        .clipped()
                        .opacity(0.72)
                }
                Color.black.opacity(0.28)
                VStack(spacing: 28) {
                    wordmark(slot: CGSize(width: slot.width, height: slot.height), shortSide: shortSide)
                        // the sheen draws only where the logo has ink.
                        .overlay {
                            if !reduceMotion {
                                Sheen(start: start, active: running).blendMode(.sourceAtop)
                            }
                        }
                        .compositingGroup()
                        .modifier(Breathe(start: start, active: running, reduceMotion: reduceMotion))
                        // Fades in from 97% once there is something to show.
                        .opacity(revealed ? 1 : 0)
                        .scaleEffect(revealed || reduceMotion ? 1 : 0.97)
                    LoadingBar(width: min(max(shortSide * 0.3, 112), 160), start: start,
                               reduceMotion: reduceMotion, active: running)
                        .opacity(showsBar ? 1 : 0)
                }
            }
            .frame(width: size.width, height: size.height)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Loading video")
        .accessibilityAddTraits(.updatesFrequently)
        .accessibilityIdentifier("player-loading")
        .onAppear { if hasWordmark { reveal() } }
        .onChange(of: hasWordmark) { _, ready in if ready { reveal() } }
        // A load that ends quickly never flashes the bar.
        .task {
            try? await Task.sleep(for: .milliseconds(400))
            withAnimation(.easeOut(duration: 0.3)) { showsBar = true }
        }
        .task(id: active) {
            guard !active else {
                running = true
                return
            }
            // Longer than the player's fade out.
            guard (try? await Task.sleep(for: .milliseconds(500))) != nil else { return }
            running = false
        }
        .task(id: metadata.logo) {
            guard let url = metadata.logo else { return }
            if logo == nil {
                let loaded = await ImagePipeline.shared.image(for: url)
                logo = loaded
                logoFailed = loaded == nil
            }
            // measure the ink before showing, so the logo never jumps size.
            if logo != nil, analysis == nil {
                analysis = await ImagePipeline.shared.wordmark(for: url)
            }
            measured = true
        }
    }

    private var backdrops: [URL] {
        var seen = Set<URL>()
        return [metadata.artwork, metadata.fallbackArtwork].compactMap { $0 }.filter { seen.insert($0).inserted }
    }

    /// The logo is decoded and measured, or the title text stands in for it.
    private var hasWordmark: Bool { (logo != nil && measured) || metadata.logo == nil || logoFailed }

    private func reveal() {
        guard !revealed else { return }
        withAnimation(.easeOut(duration: 0.24)) { revealed = true }
    }

    @ViewBuilder private func wordmark(slot: CGSize, shortSide: CGFloat) -> some View {
        if let logo, measured {
            let aspect = analysis?.aspect ?? (logo.size.height > 0 ? logo.size.width / logo.size.height : 1)
            let bounds = analysis?.bounds ?? .full
            // sized and placed by the visible ink, like the title page. many
            // logos carry wide transparent margins that made them look small.
            let box = Wordmark.playerLoadingSize(slot: slot, shortSide: shortSide, aspect: aspect, bounds: bounds)
            let frame = Wordmark.fit(slot: box, aspect: aspect, bounds: bounds)
            Color.clear
                .frame(width: box.width, height: box.height)
                .overlay(alignment: .topLeading) {
                    Image(uiImage: logo)
                        .resizable()
                        .interpolation(.high)
                        // a near-black logo draws white over the dark backdrop.
                        .modifier(WordmarkTreatment(treatment: Wordmark.treatment(analysis, light: false)))
                        .frame(width: frame.width, height: frame.height)
                        .offset(x: frame.minX, y: frame.minY)
                }
        } else if metadata.logo == nil || logoFailed {
            Text(metadata.title)
                .playerFont(.loadingTitle)
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .padding(.horizontal, 24)
        } else {
            Color.clear.frame(width: slot.width * 0.6, height: min(shortSide * 0.18, 112))
        }
    }
}

/// The shared loop length for the logo: two bar sweeps.
// keep at 2 × LoadingBar.period so the loops stay in step.
private let breathPeriod = 2.6

/// A slow breathe that does not follow stream progress: opacity 0.72 to
/// 0.95 and scale 0.985 to 1.015 and back every 2.6 seconds, eased in and
/// out; opacity 0.8 to 0.95 every 4.8 seconds with Reduce Motion. It
/// follows the clock instead of a repeating animation, so the
/// presentation's own transaction cannot stop it, and it pauses with the
/// loading view.
private struct Breathe: ViewModifier {
    let start: Date
    let active: Bool
    let reduceMotion: Bool

    func body(content: Content) -> some View {
        let period = reduceMotion ? 4.8 : breathPeriod
        TimelineView(.animation(paused: !active)) { context in
            let time = max(0, context.date.timeIntervalSince(start))
            // 1 at the start, so the logo fades in at its brightest, then
            // 0 halfway through each loop and 1 again at its end.
            let wave = (1 + cos(time / period * 2 * .pi)) / 2
            content
                .opacity(reduceMotion ? 0.8 + 0.15 * wave : 0.72 + 0.23 * wave)
                .scaleEffect(reduceMotion ? 1 : 0.985 + 0.03 * wave)
        }
    }
}

/// The web's `sweep`: a 110-degree band of white at 55% crosses the
/// wordmark, fading in to 0.65 and back out, then rests. It crosses once
/// per breath, centered on the brightest moment.
private struct Sheen: View {
    let start: Date
    let active: Bool

    /// The share of the loop spent crossing; the rest is still.
    static let travelShare = 0.65

    var body: some View {
        TimelineView(.animation(paused: !active)) { context in
            let time = max(0, context.date.timeIntervalSince(start))
            // shifted so the middle of each crossing lands on a breath peak.
            // the first, partial crossing is skipped: it would start mid-logo.
            let shifted = time / breathPeriod + Self.travelShare / 2
            let phase = shifted < 1 ? 1 : shifted.truncatingRemainder(dividingBy: 1)
            GeometryReader { proxy in
                let travel = min(phase / Self.travelShare, 1)
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0.35),
                        .init(color: .white.opacity(0.55), location: 0.5),
                        .init(color: .clear, location: 0.65),
                    ],
                    startPoint: UnitPoint(x: 0, y: 0.32),
                    endPoint: UnitPoint(x: 1, y: 0.68)
                )
                .opacity(Self.opacity(phase))
                .offset(x: (travel * 2 - 1) * proxy.size.width)
            }
        }
        .allowsHitTesting(false)
    }

    /// 0 to 0.65 over the first 15%, back to 0 by 65%, then 0.
    static func opacity(_ phase: Double) -> Double {
        if phase < 0.15 { return 0.65 * phase / 0.15 }
        if phase < travelShare { return 0.65 * (1 - (phase - 0.15) / 0.5) }
        return 0
    }
}

/// A 3-point track with one segment that travels left to right every 1.3
/// seconds and never stops. Its front leads on an ease-out and its back
/// follows on an ease-in, so the segment stretches across the middle and
/// shrinks into each end: a steady flow with no dwell at the edges, which
/// would read as a stall. With Reduce Motion the track's fill pulses
/// instead. Clock-driven, so it pauses with the loading view.
private struct LoadingBar: View {
    let width: CGFloat
    let start: Date
    let reduceMotion: Bool
    var active = true

    static let period = 1.3
    /// The front pulls away early and eases into the far end.
    static let head = UnitCurve.bezier(startControlPoint: UnitPoint(x: 0.25, y: 0.1), endControlPoint: UnitPoint(x: 0.25, y: 1))
    /// The back holds, then catches up. The pair mirror each other, so the
    /// segment peaks at 60% of the track halfway through and a sliver shows
    /// near each end instead of an empty track.
    static let tail = UnitCurve.bezier(startControlPoint: UnitPoint(x: 0.75, y: 0), endControlPoint: UnitPoint(x: 0.75, y: 0.9))

    var body: some View {
        TimelineView(.animation(paused: !active)) { context in
            let time = max(0, context.date.timeIntervalSince(start))
            Capsule()
                .fill(Color.white.opacity(0.2))
                .frame(width: width, height: 3)
                .overlay(alignment: .leading) {
                    if reduceMotion {
                        let wave = (1 - cos(time.truncatingRemainder(dividingBy: 2.4) / 2.4 * 2 * .pi)) / 2
                        Capsule().fill(Color.white.opacity(0.6)).opacity(0.35 + 0.5 * wave)
                    } else {
                        let phase = time.truncatingRemainder(dividingBy: Self.period) / Self.period
                        let front = Self.head.value(at: phase) * width
                        let back = Self.tail.value(at: phase) * width
                        Capsule()
                            .fill(Color.white.opacity(0.9))
                            .frame(width: max(0, front - back))
                            .offset(x: back)
                    }
                }
                .clipShape(Capsule())
        }
    }
}
