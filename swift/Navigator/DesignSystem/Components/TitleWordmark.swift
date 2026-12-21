import NavigatorKit
import SwiftUI
import UIKit

/// A title's logo, fitted to a reserved slot by its visible ink rather than
/// its transparent canvas (`mobile/components/media/title-wordmark.tsx`).
///
/// - The slot keeps its size while the logo loads, so nothing below it moves.
/// - A logo that was not in memory when the view appeared fades in over
///   300 ms, even on a disk hit. Reduce Motion skips the fade.
/// - In light mode, over the white wash, a pale colorless logo (white, gray,
///   cream) draws inverted in near-black ink. A colored logo gives way to the
///   title's plain (all white or all black) TMDB logo when `plainTitle` is
///   set and one exists (`PlainLogos`), so every logo reads as the same ink.
///   With no plain logo, the colored one draws as it is.
/// - In dark mode, or on an always-dark card, a near-black colorless logo
///   draws inverted in white, so it does not vanish into the dark. See
///   `Wordmark.treatment(_:light:)` and `Wordmark.wantsPlainVariant(_:)`.
/// - The title text shows only when there is no logo or every load failed.
///   With `waitsForLogo`, a missing URL shows nothing until the caller knows
///   no logo is coming, so the text never flashes before a late logo.
/// - VoiceOver reads it as one heading with the title's name.
struct TitleWordmark: View {
    let url: URL?
    let title: String
    /// The title the logo belongs to, so light mode can use its plain logo.
    var plainTitle: PlainLogoTitle?
    /// True while `plainTitle` is nil but may still arrive (the details are
    /// loading). A colored logo stays hidden until then in light mode.
    var waitsForPlainTitle = false
    /// True while a logo URL may still arrive (the details are loading).
    var waitsForLogo = false
    let slot: CGSize
    /// Where the visible ink sits in the slot. `.bottomLeading` on wide
    /// layouts, `.bottom` when centered.
    var alignment: UnitPoint = .bottom
    /// The widest the whole image may draw, usually the copy column. Thin
    /// edge details past the slot stay on screen.
    var canvasWidth: CGFloat?
    var fallbackRole: TypeRole = .wordmarkFallback
    var fallbackColor: Color = Palette.OnArtwork.title
    /// The ink size for a logo's aspect and bounds, placed in the slot by
    /// `alignment`. Nil fits every logo to the whole slot.
    var opticalSize: ((Double?, WordmarkBounds?) -> CGSize)?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(MetadataSettings.self) private var metadataSettings: MetadataSettings?
    @State private var loaded: Loaded?
    /// The plain logo light mode draws in place of a colored one.
    @State private var plain: Loaded?
    @State private var failed = false
    @State private var visible: Bool

    private struct Loaded {
        let url: URL
        let image: UIImage
        let analysis: WordmarkAnalysis?
    }

    init(
        url: URL?,
        title: String,
        plainTitle: PlainLogoTitle? = nil,
        waitsForPlainTitle: Bool = false,
        waitsForLogo: Bool = false,
        slot: CGSize,
        alignment: UnitPoint = .bottom,
        canvasWidth: CGFloat? = nil,
        fallbackRole: TypeRole = .wordmarkFallback,
        fallbackColor: Color = Palette.OnArtwork.title,
        opticalSize: ((Double?, WordmarkBounds?) -> CGSize)? = nil
    ) {
        self.url = url
        self.title = title
        self.plainTitle = plainTitle
        self.waitsForPlainTitle = waitsForPlainTitle
        self.waitsForLogo = waitsForLogo
        self.slot = slot
        self.alignment = alignment
        self.canvasWidth = canvasWidth
        self.fallbackRole = fallbackRole
        self.fallbackColor = fallbackColor
        self.opticalSize = opticalSize
        // A logo already decoded in memory draws on the first frame with no
        // fade, as when returning to a title.
        let seeded = url.flatMap(Self.cachedLogo)
        _loaded = State(initialValue: seeded)
        let seededPlain = plainTitle.flatMap { PlainLogos.shared.cached($0) }.flatMap(Self.cachedLogo)
        _plain = State(initialValue: seededPlain)
        let lookupPossible = waitsForPlainTitle || plainTitle.map { !PlainLogos.shared.isKnown($0) } ?? false
        _failed = State(initialValue: url == nil && !waitsForLogo && !lookupPossible && seededPlain == nil)
        // A colored logo in memory waits for the task while a plain logo may
        // still replace it: in dark mode the task shows it at once. With no
        // logo URL, the text waits the same way.
        let seededShows = seeded.map { !lookupPossible || !Self.wantsPlain($0) } ?? false
        _visible = State(initialValue: seededShows || seededPlain != nil || (url == nil && !waitsForLogo && !lookupPossible))
    }

    var body: some View {
        Color.clear
            .frame(width: max(0, slot.width), height: max(0, slot.height))
            .overlay(alignment: .topLeading) {
                if let shown {
                    // A plain logo that arrives late crossfades in.
                    logo(shown)
                        .id(shown.url)
                        .transition(.opacity)
                } else if failed {
                    fallback
                }
            }
            .opacity(visible ? 1 : 0)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(title)
            .accessibilityAddTraits(.isHeader)
            .task(id: LoadKey(url: url, light: colorScheme == .light, plainKey: plainTitle?.key, waitsForPlainTitle: waitsForPlainTitle)) {
                await load()
            }
            .onChange(of: waitsForLogo) {
                // The details came without a logo: show the title text.
                if !waitsForLogo, url == nil { reveal() }
            }
    }

    private struct LoadKey: Hashable {
        let url: URL?
        let light: Bool
        let plainKey: String?
        let waitsForPlainTitle: Bool
    }

    private static func cachedLogo(_ url: URL) -> Loaded? {
        ImagePipeline.shared.cached(url).map { Loaded(url: url, image: $0, analysis: ImagePipeline.shared.cachedWordmark(url)) }
    }

    /// The plain logo in light mode when there is one, else the primary logo.
    private var shown: Loaded? {
        if colorScheme == .light, let plain { return plain }
        return loaded
    }

    private func logo(_ loaded: Loaded) -> some View {
        let size = loaded.image.size
        let aspect = loaded.analysis?.aspect ?? (size.height > 0 ? size.width / size.height : 1)
        let bounds = loaded.analysis?.bounds ?? .full
        // An optical size sits inside the slot at the same alignment.
        let box = opticalSize.map { optical in
            let wanted = optical(aspect, bounds)
            return CGSize(width: min(slot.width, wanted.width), height: min(slot.height, wanted.height))
        } ?? slot
        let inset = CGPoint(x: (slot.width - box.width) * alignment.x, y: (slot.height - box.height) * alignment.y)
        let fitted = Wordmark.fit(
            slot: box,
            aspect: aspect,
            bounds: bounds,
            alignment: CGPoint(x: alignment.x, y: alignment.y),
            canvasWidth: canvasWidth.map(Double.init)
        )
        let frame = fitted.offsetBy(dx: inset.x, dy: inset.y)
        return Image(uiImage: loaded.image)
            .resizable()
            .interpolation(.high)
            .modifier(WordmarkTreatment(treatment: Wordmark.treatment(loaded.analysis, light: colorScheme == .light)))
            .frame(width: frame.width, height: frame.height)
            .offset(x: frame.minX, y: frame.minY)
    }

    private var fallback: some View {
        Text(title)
            .navigatorFont(fallbackRole)
            .foregroundStyle(fallbackColor)
            .multilineTextAlignment(alignment.x < 0.25 ? .leading : alignment.x > 0.75 ? .trailing : .center)
            .lineLimit(2)
            .minimumScaleFactor(0.6)
            .frame(width: max(0, slot.width), height: max(0, slot.height), alignment: Alignment(horizontal: alignment.x < 0.25 ? .leading : alignment.x > 0.75 ? .trailing : .center, vertical: alignment.y > 0.75 ? .bottom : alignment.y < 0.25 ? .top : .center))
    }

    /// The longest a logo stays hidden while its plain version is looked up.
    /// Past it, the colored logo shows and stays for this view.
    private static let plainWait = Duration.seconds(4)

    private func load() async {
        // In light mode, the plain logo is looked up at the same time as the
        // primary one, so waiting for it costs little.
        let lookup = plainLookup()
        guard let url else {
            if let lookup, let found = await Self.value(of: lookup, within: Self.plainWait) {
                plain = Self.cachedLogo(found)
            }
            guard !Task.isCancelled else { return }
            failed = plain == nil
            if plain != nil || !waitsForLogo { reveal() }
            return
        }
        // A new URL for the same title (a sharper size, a refreshed logo)
        // keeps the current mark until the replacement is ready.
        let inMemory = ImagePipeline.shared.cached(url) != nil
        var attempt = 0
        while !Task.isCancelled {
            if let image = await ImagePipeline.shared.image(for: url) {
                let analysis = await ImagePipeline.shared.wordmark(for: url)
                guard !Task.isCancelled else { return }
                let primary = Loaded(url: url, image: image, analysis: analysis)
                // Only a colored logo waits for its plain version, and it never
                // shows before it: the slot stays empty until the answer.
                if let lookup, plain == nil, Self.wantsPlain(primary),
                   let found = await Self.value(of: lookup, within: Self.plainWait) {
                    guard !Task.isCancelled else { return }
                    withAnimation(visible && !reduceMotion ? Motion.reveal : nil) { plain = Self.cachedLogo(found) }
                }
                guard !Task.isCancelled else { return }
                loaded = primary
                failed = false
                // The identity is still loading: stay hidden, and look up the
                // plain logo when it arrives.
                if colorScheme == .light, plain == nil, plainTitle == nil, waitsForPlainTitle,
                   Self.wantsPlain(primary) { return }
                reveal(animated: !inMemory)
                return
            }
            guard loaded == nil, plain == nil else { return }
            failed = true
            reveal()
            guard let delay = ArtworkRetry.delay(attempt: attempt, identity: url.absoluteString) else { return }
            attempt += 1
            try? await Task.sleep(for: delay)
        }
    }

    /// Starts the plain logo lookup in light mode, unless a logo already in
    /// memory shows it is not needed. The task downloads and measures the
    /// plain logo, so it is in memory when the task ends.
    private func plainLookup() -> Task<URL?, Never>? {
        guard colorScheme == .light, plain == nil, let plainTitle,
              let token = metadataSettings?.preferences.tmdbToken,
              loaded.map(Self.wantsPlain) ?? true else { return nil }
        return Task {
            guard let url = await PlainLogos.shared.url(for: plainTitle, token: token),
                  Wordmark.isPlain(await ImagePipeline.shared.wordmark(for: url)) else { return nil }
            return url
        }
    }

    /// True for a colored logo the light-mode wash would wash out.
    private static func wantsPlain(_ primary: Loaded) -> Bool {
        Wordmark.wantsPlainVariant(primary.analysis)
    }

    /// The task's value, or nil when `limit` passes first. The task keeps
    /// running after the limit, and its answer is still kept per title.
    private static func value(of task: Task<URL?, Never>, within limit: Duration) async -> URL? {
        // a task group race would still wait for the whole lookup.
        await TaskDeadline.value(of: task, within: limit) ?? nil
    }

    /// Shows the slot. A logo that was already in memory appears at once.
    private func reveal(animated: Bool = true) {
        guard !visible else { return }
        withAnimation(reduceMotion || !animated ? nil : Motion.reveal) { visible = true }
    }
}

/// Draws a logo the way `Wordmark.treatment(_:light:)` decides: inverted
/// to dark ink on the light wash, or to white on a dark surface.
struct WordmarkTreatment: ViewModifier {
    let treatment: Wordmark.Treatment

    func body(content: Content) -> some View {
        switch treatment {
        case .none:
            content
        case .ink:
            // Gray first so a cream tint does not invert to blue, then invert
            // the lightness: white ink becomes black and keeps its alpha.
            content
                .saturation(0)
                .colorInvert()
        }
    }
}
