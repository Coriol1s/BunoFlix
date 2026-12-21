import NavigatorKit
import SwiftUI
import UIKit

/// How much progressive blur a backdrop gets.
enum ArtworkQuality {
    /// Title page headers: three blur planes.
    case full
    /// Home hero slides: two planes, so paging stays light.
    case carousel
    /// Continue Watching cards: two planes in the lower third and a neutral
    /// charcoal tint under the progress row. Always dark.
    case resume
    /// Poster cards with a textless poster: two planes in the lower third
    /// and a dark shade under the logo. Always dark.
    case poster

    /// Blur planes from `mobile/lib/progressive-artwork.ts`. Each plane is the
    /// whole image blurred by `radius` and masked in from `start` (clear) to
    /// `end` (opaque), as fractions of the height.
    var layers: [BlurLayer] {
        switch self {
        case .full:
            [BlurLayer(radius: 4, start: 0.42, end: 0.68), BlurLayer(radius: 12, start: 0.58, end: 0.82), BlurLayer(radius: 24, start: 0.72, end: 0.96)]
        case .carousel:
            [BlurLayer(radius: 4, start: 0.42, end: 0.68), BlurLayer(radius: 24, start: 0.72, end: 0.96)]
        case .resume:
            [BlurLayer(radius: 6, start: 0.70, end: 0.86), BlurLayer(radius: 22, start: 0.78, end: 1)]
        case .poster:
            [BlurLayer(radius: 6, start: 0.62, end: 0.80), BlurLayer(radius: 20, start: 0.74, end: 0.98)]
        }
    }
}

struct BlurLayer: Hashable {
    /// The mobile `blurRadius`. iOS draws a Gaussian with sigma `radius / 2`
    /// points.
    let radius: CGFloat
    let start: CGFloat
    let end: CGFloat

    var sigma: CGFloat { radius / 2 }
}

/// A backdrop that sharpens toward the top: the image, progressively blurred
/// planes toward the bottom, and the theme scrim that keeps copy readable.
///
/// The blurred planes are precomputed Core Image derivatives masked by
/// gradients, not live blur filters. Resizing never re-blurs per frame:
/// derivatives are keyed to a coarse width bucket and the current one stays
/// until its replacement is ready.
struct ProgressiveArtwork: View {
    let sources: [URL]
    var quality: ArtworkQuality = .full
    var identity: String?
    var reveal = true
    var onReady: (() -> Void)?
    /// A downward offset for the picture, from the artwork's geometry. It
    /// moves the sharp and blurred images only. The scrim and the blur
    /// bands stay fixed to the frame, so the fade into the page never
    /// slides below the caller's clip and leaves a hard edge.
    var parallax: ArtworkParallax?
    /// The card's fixed size. A poster or Continue Watching card that gives
    /// it draws as one flattened bitmap (`FlatArtwork`) instead of live layers.
    var flatSize: CGSize?

    @Environment(\.colorScheme) private var colorScheme
    @State private var displayedURL: URL?

    init(url: URL?, quality: ArtworkQuality = .full, identity: String? = nil, parallax: ArtworkParallax? = nil) {
        self.init(sources: url.map { [$0] } ?? [], quality: quality, identity: identity, parallax: parallax)
    }

    init(sources: [URL], quality: ArtworkQuality = .full, identity: String? = nil, reveal: Bool = true,
         onReady: (() -> Void)? = nil, parallax: ArtworkParallax? = nil, flatSize: CGSize? = nil) {
        self.sources = sources
        self.quality = quality
        self.identity = identity
        self.reveal = reveal
        self.onReady = onReady
        self.parallax = parallax
        self.flatSize = flatSize
        _displayedURL = State(initialValue: sources.first { ImagePipeline.shared.cached($0) != nil })
    }

    private var placeholder: Color {
        switch quality {
        case .resume: Palette.Resume.surface
        case .poster: Palette.muted
        case .full, .carousel: Palette.background
        }
    }

    var body: some View {
        if let flatSize, quality.flatStyle != nil {
            FlatArtwork(sources: sources, quality: quality, size: flatSize, identity: identity, placeholder: placeholder, reveal: reveal)
        } else {
            layered
        }
    }

    @ViewBuilder private var layered: some View {
        let light = quality != .resume && quality != .poster && colorScheme == .light
        ArtworkImage(sources: sources, placeholder: placeholder,
                     reveal: reveal, identity: identity, symbol: false) { url in
            if let url {
                displayedURL = url
            } else {
                onReady?()
            }
        }
        .modifier(ParallaxOffset(parallax: parallax))
        .overlay {
            if let displayedURL {
                BlurPlanes(url: displayedURL, layers: quality.layers, parallax: parallax, onReady: onReady)
                    .id(displayedURL)
            }
        }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
            // Title pages prefetched later draw at this size.
            if quality == .full, size.width > 0, size.height > 0 { Self.lastFullSize = size }
        }
        .overlay { ArtworkScrim(quality: quality, light: light) }
        .accessibilityHidden(true)
    }
}

extension ArtworkQuality {
    /// The cache name of a quality that can be flattened. Always-dark cards
    /// only: the others change with the scroll or the appearance.
    fileprivate var flatStyle: String? {
        switch self {
        case .poster: "poster"
        case .resume: "resume"
        case .full, .carousel: nil
        }
    }

    /// The stops `ArtworkScrim` draws for the same quality.
    fileprivate var flatShade: [ImagePipeline.FlatStop] {
        let tint: CGFloat = self == .resume ? 48 / 255 : 0
        let blue: CGFloat = self == .resume ? 52 / 255 : 0
        let stops: [(CGFloat, CGFloat)] = self == .resume
            ? [(0, 0), (0, 0.66), (0.16, 0.77), (0.38, 0.89), (0.54, 0.99), (0.56, 1)]
            : [(0, 0), (0, 0.56), (0.18, 0.70), (0.44, 0.86), (0.62, 1)]
        return stops.map { .init(red: tint, green: tint, blue: blue, alpha: $0.0, location: $0.1) }
    }
}

/// A card's artwork as one bitmap, made off the main thread at the exact
/// size it draws (`ImagePipeline.flat`). It keeps `ArtworkImage`'s manners:
/// cached art shows on the first frame, cold art fades in, a displayed image
/// stays until its replacement is ready, and failures retry.
private struct FlatArtwork: View {
    let sources: [URL]
    let quality: ArtworkQuality
    let size: CGSize
    let identity: String?
    let placeholder: Color
    let reveal: Bool

    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var image: UIImage?

    private struct Key: Equatable {
        let sources: [URL]
        let size: CGSize
    }

    init(sources: [URL], quality: ArtworkQuality, size: CGSize, identity: String?, placeholder: Color, reveal: Bool) {
        self.sources = sources
        self.quality = quality
        self.size = size
        self.identity = identity
        self.placeholder = placeholder
        self.reveal = reveal
        let style = quality.flatStyle ?? ""
        _image = State(initialValue: sources.lazy.compactMap { ImagePipeline.shared.cachedFlat($0, size: size, style: style) }.first)
    }

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .transition(.opacity)
            } else {
                placeholder
            }
        }
        .frame(width: size.width, height: size.height)
        .contentShape(Rectangle())
        .task(id: Key(sources: sources, size: size)) { await load() }
        .accessibilityHidden(true)
    }

    private func load() async {
        var attempt = 0
        while !Task.isCancelled, !sources.isEmpty {
            for url in sources {
                let warm = ImagePipeline.shared.cached(url) != nil
                guard let made = await Self.image(url, quality: quality, size: size, scale: displayScale) else { continue }
                if Task.isCancelled || made === image { return }
                withAnimation(reveal && !reduceMotion && !warm && image == nil ? Motion.reveal : nil) { image = made }
                return
            }
            guard image == nil,
                  let delay = ArtworkRetry.delay(attempt: attempt, identity: identity ?? sources.first?.absoluteString ?? "") else { return }
            attempt += 1
            try? await Task.sleep(for: delay)
        }
    }

    static func image(_ url: URL, quality: ArtworkQuality, size: CGSize, scale: CGFloat) async -> UIImage? {
        guard let style = quality.flatStyle else { return nil }
        return await ImagePipeline.shared.flat(
            url, size: size, scale: max(1, scale), style: style,
            blurs: quality.layers.map { .init(sigma: $0.sigma, start: $0.start, end: $0.end) },
            shade: quality.flatShade, glow: quality == .resume ? 0.3 : 0,
            displayWidth: { max(size.width, size.height * $0.width / max(1, $0.height)) }
        )
    }
}

private struct BlurPlanes: View {
    let url: URL
    let layers: [BlurLayer]
    let parallax: ArtworkParallax?
    let onReady: (() -> Void)?
    @State private var prepared: Set<BlurLayer> = []

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                ForEach(layers, id: \.self) { layer in
                    BlurPlane(url: url, layer: layer, size: proxy.size, parallax: parallax) {
                        guard let onReady else { return }
                        prepared.insert(layer)
                        if prepared.count == layers.count { onReady() }
                    }
                }
            }
        }
        .allowsHitTesting(false)
    }
}

private struct BlurPlane: View {
    let url: URL
    let layer: BlurLayer
    let size: CGSize
    let parallax: ArtworkParallax?
    let onReady: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var image: UIImage?

    private struct Key: Equatable {
        let url: URL
        let bucket: CGFloat
    }

    var body: some View {
        let shown = image ?? cachedDerivative
        Color.clear
            .overlay {
                if let shown {
                    Image(uiImage: shown)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .transition(.opacity)
                }
            }
            // the blurred copy moves with the sharp image; its band mask below does not
            .modifier(ParallaxOffset(parallax: parallax))
            .clipped()
            .mask {
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0),
                        .init(color: .clear, location: layer.start),
                        .init(color: .black, location: layer.end),
                        .init(color: .black, location: 1),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
            .task(id: Key(url: url, bucket: Self.bucket(size.width))) { await load() }
    }

    /// The derivative for the current size, when it is already in memory.
    private var cachedDerivative: UIImage? {
        guard let source = ImagePipeline.shared.cached(url) else { return nil }
        return ImagePipeline.shared.cachedBlur(url, sigma: layer.sigma, displayWidth: Self.drawnWidth(size: size, source: source.size))
    }

    private func load() async {
        defer { if !Task.isCancelled { onReady() } }
        guard let source = await ImagePipeline.shared.image(for: url), !Task.isCancelled else { return }
        let width = Self.drawnWidth(size: size, source: source.size)
        guard let blurred = await ImagePipeline.shared.blurred(url, sigma: layer.sigma, displayWidth: width), !Task.isCancelled else { return }
        // Late planes dissolve in over 180 ms; replacements swap at once.
        withAnimation(image == nil && cachedDerivative == nil && !reduceMotion ? Motion.layerDissolve : nil) {
            image = blurred
        }
    }

    /// The width a fill-mode image draws at, rounded to a 160-point bucket so
    /// live resizing reuses one derivative per size class.
    static func drawnWidth(size: CGSize, source: CGSize) -> CGFloat {
        guard source.height > 0 else { return bucket(size.width) }
        return bucket(max(size.width, size.height * source.width / source.height))
    }

    static func bucket(_ width: CGFloat) -> CGFloat {
        max(160, (width / 160).rounded() * 160)
    }
}

extension ProgressiveArtwork {
    /// The screen's scale, for art made outside a view.
    private static var screenScale: CGFloat {
        UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.screen.scale }.first ?? 2
    }

    /// The size of the last title page backdrop drawn.
    static var lastFullSize: CGSize?

    /// Downloads `url` and makes its blur planes for a backdrop of `size`,
    /// so a page that draws it later shows it whole on its first frame.
    static func prewarm(_ url: URL, quality: ArtworkQuality, size: CGSize) async {
        if quality.flatStyle != nil {
            _ = await FlatArtwork.image(url, quality: quality, size: size, scale: screenScale)
            return
        }
        guard let source = await ImagePipeline.shared.image(for: url) else { return }
        let width = BlurPlane.drawnWidth(size: size, source: source.size)
        for layer in quality.layers {
            _ = await ImagePipeline.shared.blurred(url, sigma: layer.sigma, displayWidth: width)
        }
    }
}

/// The picture's downward offset for a parallax scroll, read from the
/// artwork's frame during layout so scrolling does not redraw the view.
struct ArtworkParallax: Sendable {
    let offset: @Sendable (GeometryProxy) -> CGFloat

    /// A fixed offset, for a page that already tracks its scroll position.
    static func fixed(_ value: CGFloat) -> ArtworkParallax {
        ArtworkParallax { _ in value }
    }
}

private struct ParallaxOffset: ViewModifier {
    let parallax: ArtworkParallax?

    func body(content: Content) -> some View {
        if let parallax {
            content.visualEffect { content, proxy in content.offset(y: parallax.offset(proxy)) }
        } else {
            content
        }
    }
}

/// The gradient that keeps text readable over artwork. Dark mode uses the
/// rgb(6, 10, 12) scrim; light mode washes toward white behind the black
/// wordmark. Continue Watching tints the lower edge with charcoal glass.
struct ArtworkScrim: View {
    var quality: ArtworkQuality = .full
    var light = false

    var body: some View {
        LinearGradient(stops: stops, startPoint: .top, endPoint: .bottom)
            .allowsHitTesting(false)
    }

    private var stops: [Gradient.Stop] {
        if quality == .resume {
            let tint = Color(red: 48 / 255, green: 48 / 255, blue: 52 / 255)
            return [
                .init(color: tint.opacity(0), location: 0),
                .init(color: tint.opacity(0), location: 0.66),
                .init(color: tint.opacity(0.16), location: 0.77),
                .init(color: tint.opacity(0.38), location: 0.89),
                .init(color: tint.opacity(0.54), location: 0.99),
                .init(color: tint.opacity(0.56), location: 1),
            ]
        }
        if quality == .poster {
            // Keeps a white logo readable on a light poster.
            return [
                .init(color: .black.opacity(0), location: 0),
                .init(color: .black.opacity(0), location: 0.56),
                .init(color: .black.opacity(0.16), location: 0.70),
                .init(color: .black.opacity(0.40), location: 0.86),
                .init(color: .black.opacity(0.58), location: 1),
            ]
        }
        if light {
            let locations: [CGFloat] = quality == .carousel ? [0, 0.30, 0.44, 0.59, 0.84, 0.98, 1] : [0, 0.34, 0.49, 0.67, 0.90, 0.98, 1]
            let alphas: [Double] = [0.12, 0.12, 0.29, 0.62, 0.86, 1, 1]
            return zip(alphas, locations).map { .init(color: Color.white.opacity($0), location: $1) }
        }
        return [
            .init(color: Palette.scrim.opacity(0.5), location: 0),
            .init(color: Palette.scrim.opacity(0), location: 0.26),
            .init(color: Palette.scrim.opacity(0.65), location: 0.60),
            .init(color: Palette.scrim.opacity(0.85), location: 0.89),
        ]
    }
}
