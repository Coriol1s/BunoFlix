import CoreImage
import NavigatorKit
import UIKit

/// The frosted episode card background (`mobile/lib/episode-glass.ts`):
/// the still fitted to its 16:9 frame at the top of the card, its last row
/// extended down the card, then six masked Gaussian passes that each sample
/// the previous composite. The neutral veil is drawn over it as a gradient
/// so its stops stay exact at any size.
struct EpisodeGlassMaterial: @unchecked Sendable {
    let image: UIImage
    /// Veil color and peak opacity, from the still's brightest lower row.
    let veil: (red: Double, green: Double, blue: Double, alpha: Double)
}

@MainActor
final class EpisodeGlassCache {
    static let shared = EpisodeGlassCache()

    private let materials = NSCache<NSString, Box>()
    private var inFlight: [String: Task<EpisodeGlassMaterial?, Never>] = [:]

    private final class Box {
        let material: EpisodeGlassMaterial
        init(_ material: EpisodeGlassMaterial) { self.material = material }
    }

    init() {
        materials.countLimit = 120
    }

    static func key(_ url: URL, size: CGSize, imageHeight: CGFloat) -> String {
        "\(url.absoluteString)|\(Int(size.width))x\(Int(size.height))|\(Int(imageHeight))"
    }

    func cached(_ url: URL, size: CGSize, imageHeight: CGFloat) -> EpisodeGlassMaterial? {
        materials.object(forKey: Self.key(url, size: size, imageHeight: imageHeight) as NSString)?.material
    }

    /// The material for a still drawn on a card of `size` points whose sharp
    /// still is `imageHeight` points tall. Concurrent requests share work.
    func material(_ url: URL, size: CGSize, imageHeight: CGFloat, contentStart: Double, scale: CGFloat) async -> EpisodeGlassMaterial? {
        let key = Self.key(url, size: size, imageHeight: imageHeight)
        if let box = materials.object(forKey: key as NSString) { return box.material }
        if let task = inFlight[key] { return await task.value }
        guard let source = await ImagePipeline.shared.image(for: url) else { return nil }
        let task = Task {
            await Self.render(LoadedImage(image: source, fromCache: true), size: size, imageHeight: imageHeight,
                              contentStart: contentStart, scale: scale)
        }
        inFlight[key] = task
        let material = await task.value
        inFlight[key] = nil
        if let material { materials.setObject(Box(material), forKey: key as NSString) }
        return material
    }

    private nonisolated static let context = CIContext(options: [.cacheIntermediates: false])

    @concurrent
    private nonisolated static func render(_ source: LoadedImage, size: CGSize, imageHeight: CGFloat, contentStart: Double, scale: CGFloat) async -> EpisodeGlassMaterial? {
        return await HeavyWork.draw {
            guard let cgImage = source.image.cgImage, cgImage.width > 1, cgImage.height > 1, size.width > 0, size.height > imageHeight else { return nil }
            // At most 2x and 520 pixels wide: the still's sharp detail sits above
            // the blur, and the lower card only needs soft color.
            let pixelScale = min(scale, 2, 520 / size.width)
            let width = (size.width * pixelScale).rounded()
            let height = (size.height * pixelScale).rounded()
            let stillHeight = (imageHeight * pixelScale).rounded()
            let canvas = CGRect(x: 0, y: 0, width: width, height: height)

            // Fill the still's frame (aspect fill, centered), at the top.
            let input = CIImage(cgImage: cgImage)
            let fill = max(width / input.extent.width, stillHeight / input.extent.height)
            let scaled = input.transformed(by: CGAffineTransform(scaleX: fill, y: fill))
            let offsetX = (width - scaled.extent.width) / 2
            let offsetY = height - stillHeight - (scaled.extent.height - stillHeight) / 2
            let still = scaled.transformed(by: CGAffineTransform(translationX: offsetX, y: offsetY))
                .cropped(to: CGRect(x: 0, y: height - stillHeight, width: width, height: stillHeight))
            // Clamping repeats the still's last row down the card.
            var composite = still.clampedToExtent().cropped(to: canvas)

            let imageEnd = Double(stillHeight / height)
            for layer in EpisodeGlass.layers {
                let sigma = layer.sigma * Double(width) / EpisodeGlass.referenceWidth
                let blurred = composite.clampedToExtent()
                    .applyingGaussianBlur(sigma: sigma)
                    .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: layer.saturation])
                    .cropped(to: canvas)
                let start = EpisodeGlass.position(layer.start, imageEnd: imageEnd)
                let end = EpisodeGlass.position(layer.end, imageEnd: imageEnd)
                // Core Image's origin is the bottom left: clear above `start`,
                // opaque below `end`.
                let mask = CIFilter(name: "CILinearGradient", parameters: [
                    "inputPoint0": CIVector(x: 0, y: height * (1 - start)),
                    "inputPoint1": CIVector(x: 0, y: height * (1 - end)),
                    "inputColor0": CIColor(red: 0, green: 0, blue: 0),
                    "inputColor1": CIColor(red: 1, green: 1, blue: 1),
                ])?.outputImage?.cropped(to: canvas)
                guard let mask else { continue }
                composite = blurred.applyingFilter("CIBlendWithMask", parameters: [
                    kCIInputBackgroundImageKey: composite,
                    kCIInputMaskImageKey: mask,
                ]).cropped(to: canvas)
            }

            guard let output = context.createCGImage(composite, from: canvas) else { return nil }
            let rows = brightnessRows(of: still, context: context)
            let start = max(0.12, min(0.70, contentStart))
            let stillStart = min(1, start / max(0.12, imageEnd))
            let veil = EpisodeGlass.veil(lowerPeak: EpisodeGlass.lowerPeak(rows: rows, contentStart: stillStart))
            return EpisodeGlassMaterial(image: UIImage(cgImage: output, scale: pixelScale, orientation: .up), veil: veil)
        }
    }

    /// Sixteen averaged RGB rows of the still, top to bottom, from 0 to 1.
    private nonisolated static func brightnessRows(of still: CIImage, context: CIContext) -> [[Double]] {
        let extent = still.extent
        guard extent.width > 0, extent.height > 0 else { return [] }
        let small = still.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
            .transformed(by: CGAffineTransform(scaleX: 8 / extent.width, y: 16 / extent.height))
        guard let image = context.createCGImage(small, from: CGRect(x: 0, y: 0, width: 8, height: 16)) else { return [] }
        var pixels = [UInt8](repeating: 0, count: 8 * 16 * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let bitmap = CGContext(data: buffer.baseAddress, width: 8, height: 16, bitsPerComponent: 8, bytesPerRow: 8 * 4,
                                         space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            bitmap.draw(image, in: CGRect(x: 0, y: 0, width: 8, height: 16))
            return true
        }
        guard drawn else { return [] }
        // The bitmap's first row is the image's top.
        return (0..<16).map { row in
            var sums = [0.0, 0.0, 0.0]
            for x in 0..<8 {
                for c in 0..<3 { sums[c] += Double(pixels[(row * 8 + x) * 4 + c]) }
            }
            return sums.map { $0 / 8 / 255 }
        }
    }
}

/// Renders a season's episode glass before the cards scroll in, so each
/// card shows its still and glass on its first frame. Web requests every
/// card's glass at once, nearest the focused card first
/// (`season-episodes.tsx`); this does the same in a small pool. Ported to
/// `EpisodeGlassWarmer` in `EpisodeGlassImage.kt`.
@MainActor
enum EpisodeGlassWarmer {
    /// Glass renders at once. Each is six blur passes, so two keep the
    /// cores free for scrolling.
    static let parallelRenders = 2

    /// The order to warm `count` cards in: `focus` first, then outward,
    /// right before left, since a swipe reveals the cards to the right.
    nonisolated static func order(count: Int, focus: Int) -> [Int] {
        guard count > 0 else { return [] }
        let start = min(max(focus, 0), count - 1)
        var order = [start]
        var step = 1
        while order.count < count {
            if start + step < count { order.append(start + step) }
            if start - step >= 0 { order.append(start - step) }
            step += 1
        }
        return order
    }

    /// Warms `stills` (one per card, in rail order; nil for a card with no
    /// still) for cards of `size` whose sharp still is `imageHeight` tall.
    /// Cancelling stops new work; a render already started finishes and is
    /// cached.
    static func warm(_ stills: [URL?], focus: Int, size: CGSize, imageHeight: CGFloat, contentStart: Double, scale: CGFloat) async {
        var seen = Set<URL>()
        let pending = order(count: stills.count, focus: focus).compactMap { stills[$0] }.filter {
            seen.insert($0).inserted && EpisodeGlassCache.shared.cached($0, size: size, imageHeight: imageHeight) == nil
        }
        guard !pending.isEmpty else { return }
        await withTaskGroup(of: Void.self) { group in
            var next = pending.makeIterator()
            for _ in 0..<parallelRenders {
                guard let url = next.next() else { break }
                group.addTask { await render(url, size: size, imageHeight: imageHeight, contentStart: contentStart, scale: scale) }
            }
            while await group.next() != nil {
                guard !Task.isCancelled, let url = next.next() else { continue }
                group.addTask { await render(url, size: size, imageHeight: imageHeight, contentStart: contentStart, scale: scale) }
            }
        }
    }

    private static func render(_ url: URL, size: CGSize, imageHeight: CGFloat, contentStart: Double, scale: CGFloat) async {
        _ = await EpisodeGlassCache.shared.material(url, size: size, imageHeight: imageHeight, contentStart: contentStart, scale: scale)
    }
}
