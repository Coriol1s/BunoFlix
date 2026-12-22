import NavigatorKit
import UIKit
import Vision

/// A 2:3 poster cut from a landscape backdrop, for a card whose title has no
/// textless poster.
///
/// - The cut centers on the area Vision finds most likely to draw the eye,
///   usually faces, so a subject off to one side stays in frame. With no
///   salient area, the cut is centered.
/// - The crop has its own URL, so `ImagePipeline` caches it like any other
///   image and `ProgressiveArtwork` draws it and its blur planes unchanged.
enum PosterCrop {
    nonisolated static let scheme = "navigator-poster-crop"

    /// The URL that stands for the crop of `backdrop`.
    nonisolated static func url(backdrop: URL) -> URL? {
        var parts = URLComponents()
        parts.scheme = scheme
        parts.host = "crop"
        parts.queryItems = [URLQueryItem(name: "source", value: backdrop.absoluteString)]
        return parts.url
    }

    /// The backdrop a crop URL stands for, or nil for any other URL.
    nonisolated static func source(of url: URL) -> URL? {
        guard url.scheme == scheme else { return nil }
        return URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first { $0.name == "source" }?.value
            .flatMap(URL.init(string:))
    }

    /// Cuts the full-height 2:3 window around the salient area. An image
    /// that is already 2:3 or narrower comes back as it is.
    @concurrent
    nonisolated static func crop(_ loaded: LoadedImage) async -> LoadedImage? {
        guard let cgImage = loaded.image.cgImage, cgImage.width > 0, cgImage.height > 0 else { return nil }
        let width = CGFloat(cgImage.width)
        let cropWidth = (CGFloat(cgImage.height) * 2 / 3).rounded(.down)
        guard cropWidth < width else { return loaded }
        // a slow answer is not worth holding the card for: it cuts from the middle.
        let found = await TaskDeadline.value(of: Task { await HeavyWork.look { loaded.image.cgImage.flatMap { focus($0) } } }, within: .seconds(4))
        let center = ((found ?? nil) ?? 0.5) * width
        let minX = min(max(center - cropWidth / 2, 0), width - cropWidth).rounded()
        guard let cropped = cgImage.cropping(to: CGRect(x: minX, y: 0, width: cropWidth, height: CGFloat(cgImage.height))) else { return nil }
        let image = UIImage(cgImage: cropped, scale: loaded.image.scale, orientation: loaded.image.imageOrientation)
        return LoadedImage(image: await image.byPreparingForDisplay() ?? image, fromCache: loaded.fromCache)
    }

    /// The horizontal middle of the salient areas, from 0 (left) to 1.
    private nonisolated static func focus(_ image: CGImage) -> CGFloat? {
        let request = VNGenerateAttentionBasedSaliencyImageRequest()
        guard (try? VNImageRequestHandler(cgImage: image).perform([request])) != nil,
              let boxes = request.results?.first?.salientObjects?.map(\.boundingBox),
              let first = boxes.first else { return nil }
        return boxes.dropFirst().reduce(first) { $0.union($1) }.midX
    }
}
