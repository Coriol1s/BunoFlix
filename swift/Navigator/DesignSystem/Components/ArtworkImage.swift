import NavigatorKit
import SwiftUI
import UIKit

/// Server artwork that fills its frame on a muted surface.
///
/// - `sources` lists the preferred URL first, then fallbacks (a poster, then a
///   backdrop). The first source that loads wins.
/// - Cold images fade in over 300 ms with the shared ease-out curve. Memory
///   and disk hits appear at once. Reduce Motion skips the fade.
/// - When every source fails, it retries twice (after about 2 and 6 seconds,
///   spread by `identity`), as `mobile/lib/artwork-retry.ts` does, then shows
///   a Lucide film icon.
/// - A displayed image stays until its replacement has loaded.
struct ArtworkImage: View {
    let sources: [URL]
    var contentMode: ContentMode = .fill
    var placeholder: Color = Palette.muted
    var reveal = true
    /// Spreads retries so exhausted cards do not all retry at once.
    var identity: String?
    /// Shows a film icon when nothing loads. Off for full-bleed backdrops.
    var symbol = true

    private var onDisplay: ((URL?) -> Void)?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var image: UIImage?
    @State private var exhausted = false

    init(sources: [URL], contentMode: ContentMode = .fill, placeholder: Color = Palette.muted, reveal: Bool = true, identity: String? = nil, symbol: Bool = true, onDisplay: ((URL?) -> Void)? = nil) {
        self.sources = sources
        self.contentMode = contentMode
        self.placeholder = placeholder
        self.reveal = reveal
        self.identity = identity
        self.symbol = symbol
        self.onDisplay = onDisplay
        // Seed from memory so a re-created view draws its artwork on the
        // first frame. Later source changes load in `task(id:)`.
        _image = State(initialValue: sources.lazy.compactMap { ImagePipeline.shared.cached($0) }.first)
    }

    init(url: URL?, contentMode: ContentMode = .fill, placeholder: Color = Palette.muted, reveal: Bool = true, identity: String? = nil, symbol: Bool = true) {
        self.init(sources: url.map { [$0] } ?? [], contentMode: contentMode, placeholder: placeholder, reveal: reveal, identity: identity, symbol: symbol)
    }

    var body: some View {
        placeholder
            .overlay {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .aspectRatio(contentMode: contentMode)
                        .transition(.opacity)
                } else if symbol, exhausted || sources.isEmpty {
                    LucideIcon(.film, size: 24)
                        .foregroundStyle(Palette.mutedForeground)
                }
            }
            .clipped()
            // `clipped()` clips drawing only. A filled image still hit-tests
            // its whole overflowing frame, so a wide backdrop in a tall slot
            // would steal taps from the views beside it (the next hero slide
            // covered the current slide's buttons on iPhone).
            .contentShape(Rectangle())
            .task(id: sources) { await load() }
    }

    private func load() async {
        exhausted = false
        guard !sources.isEmpty else { onDisplay?(nil); return }
        var attempt = 0
        while !Task.isCancelled {
            for url in sources {
                guard let loaded = await ImagePipeline.shared.load(url) else { continue }
                if Task.isCancelled { return }
                if loaded.image === image {
                    onDisplay?(url)
                    return
                }
                let animate = reveal && !reduceMotion && !loaded.fromCache && image == nil
                withAnimation(animate ? Motion.reveal : nil) { image = loaded.image }
                onDisplay?(url)
                return
            }
            guard image == nil else { return }
            exhausted = true
            if attempt == 0 { onDisplay?(nil) }
            guard let delay = ArtworkRetry.delay(attempt: attempt, identity: identity ?? sources.first?.absoluteString ?? "") else { return }
            attempt += 1
            try? await Task.sleep(for: delay)
        }
    }
}

extension AppModel {
    /// A sized server image URL. Requests a width tier for the physical
    /// pixel width, so the same card asks for the same URL every time.
    func artworkURL(_ ref: ImageRef?, points: CGFloat, scale: CGFloat) -> URL? {
        guard let ref, let service else { return nil }
        return service.imageURL(ref, maxWidth: ArtworkSize.tier(forPixels: points * scale))
    }
}
