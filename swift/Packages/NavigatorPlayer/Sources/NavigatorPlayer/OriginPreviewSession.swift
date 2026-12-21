import CoreGraphics
import Foundation
import ImageIO

/// One decoded keyframe and the span of the title it stands for, up to the
/// next keyframe.
public struct OriginStill {
    public let image: CGImage
    public let start: Double
    public let end: Double

    public func contains(_ seconds: Double) -> Bool {
        seconds >= start && seconds < max(end, start + 0.001)
    }
}

// parity: player.scrub-keyframes
/// Seek bar and chapter stills read straight from the file's origin with HTTP
/// range requests, as the mobile and desktop apps do. It reads the container
/// index once (Matroska cues or MP4 sample tables) and decodes single
/// keyframes in hardware, so any position on the timeline has a picture
/// without touching the player's connection or buffer. While nobody scrubs
/// and playback has room, a background grid fills in stills across the title.
///
/// `KeyframePreviewer.swift` is a verbatim copy of
/// `mobile/native/preview/KeyframePreviewer.swift`, itself a copy of the
/// desktop file. This class ports the session around it from
/// `mobile/native/preview/NavigatorPreview.swift`, and answers each `frame`
/// call exactly once.
@MainActor
public final class OriginPreviewSession {
    private var previewer: KeyframePreviewer!
    private var cache = StillCache(maxEntries: 512, maxBytes: 32 * 1024 * 1024)
    private var pending: [Int: (seconds: Double, answer: CheckedContinuation<StillResult?, Never>)] = [:]
    private var nextRequest = 1
    private var closed = false
    /// Decoded pictures for the stills shown most recently.
    private var decoded: [Double: CGImage] = [:]
    private var decodedOrder: [Double] = []

    /// Opens the title's index, or nil when the source is not HTTP(S) or its
    /// container or codec has no index path. A media server that redirects
    /// to the file's host keeps its credentials: the reader follows the
    /// redirect without them.
    public static func open(url: URL, headers: [String: String], playhead: Double) async -> OriginPreviewSession? {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return nil }
        let origin = await OriginRedirect.resolve(url, headers: headers)
        let session = OriginPreviewSession(url: origin.url, headers: origin.headers, playhead: playhead)
        guard await session.previewer.prepare(decodeWarmFrame: false) else {
            await session.close()
            return nil
        }
        // Decode one keyframe at the playhead, so the first scrub finds an
        // open connection and a running decoder.
        let previewer = session.previewer!
        Task { _ = await previewer.prepare(decodeWarmFrame: true) }
        return session
    }

    private init(url: URL, headers: [String: String], playhead: Double) {
        previewer = KeyframePreviewer(
            url: url,
            headers: headers,
            maxWidth: 448,
            playhead: playhead,
            onResult: { [weak self] still, request, _ in
                Task { @MainActor [weak self] in self?.received(still, request: request) }
            },
            onMiss: { [weak self] request, _ in
                Task { @MainActor [weak self] in self?.answer(request, with: nil) }
            }
        )
    }

    /// The still for the keyframe at `seconds`, or nil when a newer `frame`
    /// call or `release` replaced this one, or the read failed.
    public func frame(at seconds: Double) async -> OriginStill? {
        guard !closed, seconds.isFinite, seconds >= 0 else { return nil }
        if let hit = cache.get(at: seconds) {
            answerAll(with: nil)
            let previewer = previewer!
            Task { await previewer.noteCachedHit(at: seconds) }
            return still(hit)
        }
        // Only the newest target waits for its own picture.
        answerAll(with: nil)
        let request = nextRequest
        nextRequest += 1
        let previewer = previewer!
        let result = await withCheckedContinuation { continuation in
            pending[request] = (seconds, continuation)
            Task { @MainActor [weak self] in
                let handled = await previewer.request(id: request, seconds: seconds)
                if !handled { self?.answer(request, with: nil) }
            }
        }
        return result.flatMap(still)
    }

    /// Stills cached for this title.
    public var count: Int { cache.count }

    /// The cached still closest to `seconds`, within `within` seconds.
    public func nearest(to seconds: Double, within: Double) -> OriginStill? {
        guard !closed, let hit = cache.nearest(to: seconds, within: within) else { return nil }
        return still(hit)
    }

    /// The finger left the bar.
    public func release() {
        answerAll(with: nil)
        let previewer = previewer!
        Task { await previewer.cancelWanted() }
    }

    /// The playhead, the seconds buffered ahead of it, and whether playback
    /// stalled. The background grid runs only while playback has room.
    public func playback(position: Double, ahead: Double, stalled: Bool) {
        guard !closed else { return }
        let previewer = previewer!
        Task { await previewer.playback(position: position, ahead: ahead, stalled: stalled) }
    }

    public func close() async {
        closed = true
        answerAll(with: nil)
        cache.clear()
        decoded = [:]
        decodedOrder = []
        await previewer.shutdown()
    }

    private func received(_ still: StillResult, request: Int?) {
        guard !closed else { return }
        cache.insert(still)
        if let request, pending[request] != nil {
            answer(request, with: still)
            return
        }
        // A read that finished for a keyframe the finger now rests on.
        if let range = still.range {
            for (id, entry) in pending where range.contains(entry.seconds) {
                answer(id, with: still)
            }
        }
    }

    private func answer(_ request: Int, with still: StillResult?) {
        pending.removeValue(forKey: request)?.answer.resume(returning: still)
    }

    private func answerAll(with still: StillResult?) {
        let waiting = pending
        pending.removeAll()
        for entry in waiting.values { entry.answer.resume(returning: still) }
    }

    private func still(_ result: StillResult) -> OriginStill? {
        let start = result.range?.lowerBound ?? result.position
        let end = result.range?.upperBound ?? result.position
        if let image = decoded[start] { return OriginStill(image: image, start: start, end: end) }
        guard let source = CGImageSourceCreateWithData(result.jpeg as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { return nil }
        decoded[start] = image
        decodedOrder.append(start)
        if decodedOrder.count > 24 { decoded[decodedOrder.removeFirst()] = nil }
        return OriginStill(image: image, start: start, end: end)
    }
}

/// Media servers often answer a stream request with a redirect to the file's
/// host. Following it here, once and without letting URLSession follow it,
/// keeps the server's `Authorization` header off another host.
enum OriginRedirect {
    static func resolve(_ url: URL, headers: [String: String]) async -> (url: URL, headers: [String: String]) {
        var request = URLRequest(url: url, timeoutInterval: 20)
        for (field, value) in headers { request.setValue(value, forHTTPHeaderField: field) }
        request.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        let configuration = URLSessionConfiguration.ephemeral
        let session = URLSession(configuration: configuration, delegate: RefuseRedirects(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        guard let (_, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse, (300..<400).contains(http.statusCode),
              let location = http.value(forHTTPHeaderField: "Location"),
              let target = URL(string: location, relativeTo: url)?.absoluteURL
        else { return (url, headers) }
        return (target, sameOrigin(target, url) ? headers : [:])
    }

    static func sameOrigin(_ a: URL, _ b: URL) -> Bool {
        func port(_ url: URL) -> Int? { url.port ?? (url.scheme?.lowercased() == "https" ? 443 : 80) }
        return a.scheme?.lowercased() == b.scheme?.lowercased() && a.host()?.lowercased() == b.host()?.lowercased() && port(a) == port(b)
    }
}

private final class RefuseRedirects: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest) async -> URLRequest? {
        nil
    }
}
