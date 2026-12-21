#if os(iOS)
// the library tab is iphone and ipad only; apple tv browses from home and search.
import ImageIO
import NavigatorKit
import UIKit

/// Loads library grid art. It sits beside `ImagePipeline` instead of going
/// through it, because a grid of thousands of cells needs what the
/// pipeline does not do:
///
/// - A cell's load is cancelled when the cell scrolls away or shows
///   another title, unless another cell or a prefetch still wants it.
/// - Images decode off the main thread straight to the cell's pixel size
///   (an ImageIO thumbnail), so a fling never decodes a full image.
/// - Art about two screens ahead is prefetched at low priority, and the
///   prefetches that fall behind the scroll are dropped.
///
/// Downloads go through `URLCache.shared`, so art seen before is a disk hit.
@MainActor
final class LibraryImageLoader {
    static let shared = LibraryImageLoader()

    private struct Load {
        let id: Int
        let task: Task<UIImage?, Never>
        var waiters: Int
        var prefetched: Bool
    }

    private let cache = NSCache<NSURL, UIImage>()
    private var loads: [URL: Load] = [:]
    private var nextID = 0
    private var prefetchQueue: [(url: URL, maxPixel: CGFloat)] = []
    // a few at a time, so prefetches never crowd out the cells on screen.
    private let prefetchLimit = 6

    init() {
        // cell-sized images are small: this holds a few hundred posters.
        cache.totalCostLimit = 96 << 20
    }

    func cached(_ url: URL) -> UIImage? {
        cache.object(forKey: url as NSURL)
    }

    /// The image at `url`, decoded to at most `maxPixel` pixels on its long
    /// side. Cancelling the calling task (the cell's `.task`) gives up its
    /// claim on the load.
    func image(for url: URL, maxPixel: CGFloat) async -> UIImage? {
        if let image = cached(url) { return image }
        let task = start(url, maxPixel: maxPixel, priority: .userInitiated)
        loads[url]?.waiters += 1
        let image = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            Task { @MainActor in self.release(url) }
        }
        if !Task.isCancelled { release(url) }
        return image
    }

    /// Keeps the art for `urls` loading in the background, nearest first,
    /// and drops prefetches for art that is no longer near the screen.
    func prefetch(_ urls: [URL], maxPixel: CGFloat) {
        let wanted = Set(urls)
        for (url, load) in loads where load.prefetched && load.waiters == 0 && !wanted.contains(url) {
            load.task.cancel()
            loads[url] = nil
        }
        prefetchQueue = urls.filter { cached($0) == nil && loads[$0] == nil }.map { ($0, maxPixel) }
        pump()
    }

    private func pump() {
        var running = loads.values.count { $0.prefetched }
        while running < prefetchLimit, !prefetchQueue.isEmpty {
            let next = prefetchQueue.removeFirst()
            guard cached(next.url) == nil, loads[next.url] == nil else { continue }
            _ = start(next.url, maxPixel: next.maxPixel, priority: .utility)
            loads[next.url]?.prefetched = true
            running += 1
        }
    }

    private func start(_ url: URL, maxPixel: CGFloat, priority: TaskPriority) -> Task<UIImage?, Never> {
        if let load = loads[url] { return load.task }
        nextID += 1
        let id = nextID
        let task = Task(priority: priority) { () -> UIImage? in
            let image = await Self.fetch(url, maxPixel: maxPixel)
            if let image, !Task.isCancelled { self.cache.setObject(image, forKey: url as NSURL, cost: image.cost) }
            self.finish(url, id: id)
            return image
        }
        loads[url] = Load(id: id, task: task, waiters: 0, prefetched: false)
        return task
    }

    /// A load ended. Waiters already hold its task, so the entry goes; a
    /// later request finds the image in the cache, or starts again.
    private func finish(_ url: URL, id: Int) {
        guard let load = loads[url], load.id == id else { return }
        loads[url] = nil
        if load.prefetched { pump() }
    }

    /// One waiter is done. With nobody left waiting and no prefetch
    /// holding it, the download stops.
    private func release(_ url: URL) {
        guard var load = loads[url] else { return }
        load.waiters = max(0, load.waiters - 1)
        if load.waiters == 0, !load.prefetched {
            load.task.cancel()
            loads[url] = nil
        } else {
            loads[url] = load
        }
    }

    @concurrent
    private nonisolated static func fetch(_ url: URL, maxPixel: CGFloat) async -> UIImage? {
        #if DEBUG
        if url.scheme == LibraryFakeSource.scheme { return await LibraryFakeSource.art(for: url, maxPixel: maxPixel) }
        #endif
        let request = URLRequest(url: url)
        let data: Data
        if let cached = URLCache.shared.cachedResponse(for: request),
           (cached.response as? HTTPURLResponse)?.statusCode == 200 {
            data = cached.data
        } else {
            guard let (body, response) = try? await URLSession.shared.data(for: request),
                  (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
            data = body
        }
        guard !Task.isCancelled else { return nil }
        return decode(data, maxPixel: maxPixel)
    }

    /// Decodes straight to the display size, already rendered, so drawing
    /// the cell costs nothing on the main thread.
    private nonisolated static func decode(_ data: Data, maxPixel: CGFloat) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, Int(maxPixel.rounded(.up))),
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: image)
    }
}

private extension UIImage {
    var cost: Int {
        guard let cgImage else { return 1 }
        return cgImage.bytesPerRow * cgImage.height
    }
}
#endif
