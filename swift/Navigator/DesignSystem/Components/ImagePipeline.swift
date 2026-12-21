import CoreImage
import NavigatorKit
import UIKit

/// One decoded image and whether it came from a cache. Only cold images
/// fade in; memory and disk hits appear at once (mobile DESIGN.md, Home).
struct LoadedImage: @unchecked Sendable {
    let image: UIImage
    let fromCache: Bool
}

/// Decoded artwork, blur derivatives and wordmark measurements kept in
/// memory, so a re-created view (a rail cell after a resize, a page after
/// Back) shows its artwork on the first frame. Network, decoding, blurring
/// and measuring run off the main actor.
@MainActor
final class ImagePipeline {
    static let shared = ImagePipeline()

    private let images = NSCache<NSURL, UIImage>()
    private let derived = NSCache<NSString, UIImage>()
    private var inFlight: [URL: Task<LoadedImage?, Never>] = [:]
    private var derivedInFlight: [String: Task<UIImage?, Never>] = [:]
    private var wordmarks: [URL: WordmarkAnalysis] = [:]
    /// Logos, apart from the large artwork, so a screen of backdrops never
    /// pushes them out. They are small.
    private let logos = NSCache<NSURL, UIImage>()
    private var wordmarksInFlight: [URL: Task<WordmarkAnalysis?, Never>] = [:]

    init() {
        images.totalCostLimit = 256 << 20
        // by decoded size, not count: card logos are small, title page logos are not.
        logos.totalCostLimit = 96 << 20
        derived.totalCostLimit = 64 << 20
    }

    // MARK: Images

    func cached(_ url: URL) -> UIImage? {
        images.object(forKey: url as NSURL) ?? logos.object(forKey: url as NSURL)
    }

    /// Downloads `url` to the disk cache without decoding it, so a later
    /// load is a fast disk hit and no memory is spent until then.
    @concurrent
    nonisolated func download(_ url: URL) async {
        guard !url.isFileURL else { return }
        let request = URLRequest(url: url)
        guard URLCache.shared.cachedResponse(for: request) == nil else { return }
        _ = try? await URLSession.shared.data(for: request)
    }

    /// Loads and decodes one image. Concurrent requests for the same URL
    /// share one download. Returns nil on any failure.
    func load(_ url: URL) async -> LoadedImage? {
        if let image = cached(url) { return LoadedImage(image: image, fromCache: true) }
        if let task = inFlight[url] { return await task.value }
        let task: Task<LoadedImage?, Never> = if let source = PosterCrop.source(of: url) {
            Task { await self.posterCrop(of: source) }
        } else {
            Task { await Self.fetch(url) }
        }
        inFlight[url] = task
        let loaded = await task.value
        inFlight[url] = nil
        if let loaded { images.setObject(loaded.image, forKey: url as NSURL, cost: loaded.image.memoryCost) }
        return loaded
    }

    /// Crops a backdrop to a poster (`PosterCrop`). Only the crop is kept in
    /// memory: the whole backdrop comes from memory when a page already
    /// shows it, else from the disk cache or the network.
    private func posterCrop(of source: URL) async -> LoadedImage? {
        let backdrop = if let image = cached(source) { LoadedImage(image: image, fromCache: true) } else { await Self.fetch(source) }
        guard let backdrop else { return nil }
        return await PosterCrop.crop(backdrop)
    }

    func image(for url: URL) async -> UIImage? {
        await load(url)?.image
    }

    /// Downloads through `URLCache.shared` (512 MB on disk, set at launch) and
    /// decodes for display. A disk hit counts as cached.
    @concurrent
    private nonisolated static func fetch(_ url: URL) async -> LoadedImage? {
        let request = URLRequest(url: url)
        let data: Data
        let fromCache: Bool
        if url.isFileURL {
            guard let body = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
            data = body
            fromCache = true
        } else if let cachedResponse = URLCache.shared.cachedResponse(for: request),
           (cachedResponse.response as? HTTPURLResponse)?.statusCode == 200 {
            data = cachedResponse.data
            fromCache = true
        } else {
            guard let (body, response) = try? await URLSession.shared.data(for: request),
                  (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
            data = body
            fromCache = false
        }
        guard let image = UIImage(data: data) else { return nil }
        let prepared = await image.byPreparingForDisplay() ?? image
        return LoadedImage(image: prepared, fromCache: fromCache)
    }

    // MARK: Blur derivatives

    /// A key for a blurred copy of `url`, sized for a display width.
    static func blurKey(_ url: URL, sigma: CGFloat, displayWidth: CGFloat) -> String {
        "\(url.absoluteString)|blur:\(sigma)|w:\(Int(displayWidth))"
    }

    func cachedBlur(_ url: URL, sigma: CGFloat, displayWidth: CGFloat) -> UIImage? {
        derived.object(forKey: Self.blurKey(url, sigma: sigma, displayWidth: displayWidth) as NSString)
    }

    /// A blurred copy of the image at `url` for progressive blur. `sigma` is
    /// in display points at `displayWidth`, the width the whole image is drawn
    /// at. The derivative is at most 640 pixels wide, so it is cheap to keep.
    func blurred(_ url: URL, sigma: CGFloat, displayWidth: CGFloat) async -> UIImage? {
        let key = Self.blurKey(url, sigma: sigma, displayWidth: displayWidth)
        if let image = derived.object(forKey: key as NSString) { return image }
        if let task = derivedInFlight[key] { return await task.value }
        guard let source = await image(for: url) else { return nil }
        let task = Task { await Self.blur(LoadedImage(image: source, fromCache: true), sigma: sigma, displayWidth: displayWidth) }
        derivedInFlight[key] = task
        let image = await task.value
        derivedInFlight[key] = nil
        if let image { derived.setObject(image, forKey: key as NSString, cost: image.memoryCost) }
        return image
    }

    /// Core Image is thread safe; one context avoids re-creating GPU state.
    private nonisolated static let context = CIContext(options: [.cacheIntermediates: false])

    @concurrent
    private nonisolated static func blur(_ source: LoadedImage, sigma: CGFloat, displayWidth: CGFloat) async -> UIImage? {
        guard let cgImage = source.image.cgImage, cgImage.width > 0, displayWidth > 0 else { return nil }
        let scale = min(1, 640 / CGFloat(cgImage.width))
        let input = CIImage(cgImage: cgImage).transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let extent = input.extent.integral
        // Sigma in derivative pixels for the requested sigma in points.
        let pixelSigma = sigma * extent.width / displayWidth
        let output = input.clampedToExtent().applyingGaussianBlur(sigma: pixelSigma).cropped(to: extent)
        guard let blurred = context.createCGImage(output, from: extent) else { return nil }
        return UIImage(cgImage: blurred)
    }

    // MARK: Wordmarks

    func cachedWordmark(_ url: URL) -> WordmarkAnalysis? {
        wordmarks[url]
    }

    /// Measures a logo's visible ink and color once per URL.
    func wordmark(for url: URL) async -> WordmarkAnalysis? {
        if let analysis = wordmarks[url] { return analysis }
        if let task = wordmarksInFlight[url] { return await task.value }
        guard let image = await image(for: url) else { return nil }
        logos.setObject(image, forKey: url as NSURL, cost: image.memoryCost)
        let task = Task { await Self.analyze(LoadedImage(image: image, fromCache: true)) }
        wordmarksInFlight[url] = task
        let analysis = await task.value
        wordmarksInFlight[url] = nil
        // measurements are a few numbers each, so many rails' worth stay.
        if wordmarks.count > 2000 { wordmarks.removeAll() }
        wordmarks[url] = analysis
        return analysis
    }

    @concurrent
    private nonisolated static func analyze(_ loaded: LoadedImage) async -> WordmarkAnalysis? {
        guard let cgImage = loaded.image.cgImage, cgImage.width > 0, cgImage.height > 0 else { return nil }
        let pixels = Double(cgImage.width * cgImage.height)
        let scale = min(1, (Double(Wordmark.maxMeasuredPixels) / pixels).squareRoot())
        let width = max(1, Int((Double(cgImage.width) * scale).rounded()))
        let height = max(1, Int((Double(cgImage.height) * scale).rounded()))
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = rgba.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.interpolationQuality = .medium
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn, var analysis = Wordmark.analyze(rgba: rgba, width: width, height: height) else { return nil }
        // Keep the source aspect exactly; the measured copy is rounded.
        analysis.aspect = Double(cgImage.width) / Double(cgImage.height)
        return analysis
    }
}

private extension UIImage {
    var memoryCost: Int {
        Int(size.width * size.height * scale * scale * 4)
    }
}
