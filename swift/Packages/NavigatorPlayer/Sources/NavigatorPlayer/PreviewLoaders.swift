import CoreGraphics
import Foundation
import ImageIO
import NavigatorKit
import Observation

// parity: player.scrub-fallback
/// Seek-bar previews, ported from `mobile/lib/scrub-preview.ts` and
/// `playback-preview.ts`.
///
/// When the server has trickplay, cached sheets answer directly. Otherwise,
/// after the first frame the loader opens an `OriginPreviewSession`, which
/// reads keyframes from the file's origin, so any position on the bar has a
/// picture. While it opens, the newest target waits for it. When the origin
/// cannot be read (HLS, an unknown container, a codec the device cannot
/// decode), the engine's own thumbnails answer instead: one decode at a time,
/// the newest finger position wins, and a nearby cached frame shows while the
/// exact one loads.
@MainActor
@Observable
public final class ScrubPreviewLoader {
    public private(set) var image: CGImage?
    public private(set) var imageTime: Double?

    @ObservationIgnored private weak var engine: (any PlayerEngine)?
    @ObservationIgnored private var path = Path.engine
    @ObservationIgnored private var active = false
    @ObservationIgnored private var duration = 0.0

    @ObservationIgnored private var source = ScrubPreviewSource()
    @ObservationIgnored private var trickplay: TrickplayPreviewLoader?
    @ObservationIgnored private var trickplayTime: Double?
    @ObservationIgnored private var deferredOrigin: (url: URL, headers: [String: String])?

    // The engine path.
    @ObservationIgnored private var cache: [Double: CGImage] = [:]
    @ObservationIgnored private var order: [Double] = []
    @ObservationIgnored private var target: Double?
    @ObservationIgnored private var step = 1
    @ObservationIgnored private var worker: Task<Void, Never>?

    // The origin path.
    @ObservationIgnored private var origin: OriginPreviewSession?
    @ObservationIgnored private var originURL: URL?
    @ObservationIgnored private var opening: Task<Void, Never>?
    @ObservationIgnored private var originTarget: Double?
    @ObservationIgnored private var queued: Double?
    @ObservationIgnored private var lastDispatch = 0.0
    @ObservationIgnored private var flush: Task<Void, Never>?
    @ObservationIgnored private var poll: Task<Void, Never>?
    @ObservationIgnored private var rest: Task<Void, Never>?
    @ObservationIgnored private var still: OriginStill?
    @ObservationIgnored private var exactFor: Double?
    /// The origin read in progress. Only the newest read may start the next.
    @ObservationIgnored private var reading: (id: Int, time: Double)?
    @ObservationIgnored private var readCount = 0
    @ObservationIgnored private var misses = 0

    private enum Path { case engine, opening, origin }

    /// Frames kept for back-and-forth scrubbing on the engine path.
    static let cacheLimit = 64
    /// While the finger rests without its own picture, look for a closer one this often.
    static let pollInterval: Duration = .milliseconds(150)
    /// Two failed reads with no picture at all mean the device cannot decode the title.
    static let originMisses = 2

    public init() {}

    public func attach(_ engine: any PlayerEngine) {
        if self.engine !== engine { reset() }
        self.engine = engine
    }

    public func setSource(_ source: ScrubPreviewSource) {
        self.source = source
    }

    public func begin(_ time: Double, duration: Double, trackWidth: Double, windowHeight: Double, displayScale: Double) {
        if let source = source.trickplay,
           let variant = source.closestVariant(toPixelWidth: {
               PlayerTimelineMath.scrubPreviewSize(trackWidth: trackWidth, windowHeight: windowHeight,
                                                  frameWidth: Double($0.width), frameHeight: Double($0.height)).width * displayScale
           }), trickplay?.variant != variant {
            trickplay?.close()
            trickplay = TrickplayPreviewLoader(source: source, variant: variant, show: { [weak self] image, time in
                self?.show(image, at: time)
            }, fail: { [weak self] in
                self?.fallBackFromTrickplay()
            })
        }
        request(time, duration: duration)
    }

    /// Opens the origin reader for this title. Call once playback shows its
    /// first frame, so the index read does not compete with the player's own.
    public func openOrigin(url: URL, headers: [String: String], playhead: Double) {
        if source.trickplay != nil {
            // keep the native reader idle until there is a tile failure.
            if deferredOrigin == nil { deferredOrigin = (url, headers) }
            return
        }
        guard originURL != url else { return }
        closeOrigin()
        originURL = url
        path = .opening
        opening = Task { [weak self] in
            let session = await OriginPreviewSession.open(url: url, headers: headers, playhead: playhead)
            guard let self, !Task.isCancelled, self.originURL == url else {
                await session?.close()
                return
            }
            self.opening = nil
            if let session {
                self.origin = session
                self.path = .origin
            } else {
                self.path = .engine
            }
            if self.active, let time = self.originTarget ?? self.queued { self.route(time) }
        }
    }

    /// The playhead, the seconds buffered ahead of it, and whether playback
    /// stalled. The origin reader fills a background grid while there is room.
    public func playback(position: Double, ahead: Double, stalled: Bool) {
        origin?.playback(position: position, ahead: ahead.isFinite ? ahead : 0, stalled: stalled)
    }

    /// Call as the finger moves. The first call starts a scrub.
    public func request(_ time: Double, duration: Double, updateNative: Bool = true) {
        guard time.isFinite, updateNative || trickplay != nil else { return }
        self.duration = duration
        if let trickplay {
            active = true
            trickplayTime = time
            trickplay.request(at: time)
            return
        }
        if !active {
            active = true
            lastDispatch = 0
            // Opens what the engine's first thumbnail reads from.
            if path == .engine { engine?.prewarmThumbnails() }
        }
        // The leading target goes at once; later ones keep the newest.
        queued = time
        let delay = PreviewPlanning.coalesceSeconds - (now - lastDispatch)
        if delay <= 0 {
            flushQueued()
        } else if flush == nil {
            flush = Task { [weak self] in
                try? await Task.sleep(for: .seconds(delay))
                guard !Task.isCancelled else { return }
                self?.flush = nil
                self?.flushQueued()
            }
        }
    }

    /// Call when the scrub ends. Cached frames stay for the next scrub.
    public func end() {
        active = false
        trickplay?.end()
        trickplayTime = nil
        target = nil
        originTarget = nil
        queued = nil
        flush?.cancel()
        flush = nil
        stopPoll()
        stopRest()
        reading = nil
        origin?.release()
        still = nil
        exactFor = nil
        image = nil
        imageTime = nil
    }

    public func reset() {
        end()
        trickplay?.close()
        trickplay = nil
        source = ScrubPreviewSource()
        deferredOrigin = nil
        worker?.cancel()
        worker = nil
        cache = [:]
        order = []
        closeOrigin()
    }

    private func fallBackFromTrickplay() {
        source.trickplayFailed()
        trickplay?.close()
        trickplay = nil
        image = nil
        imageTime = nil
        if let deferredOrigin {
            self.deferredOrigin = nil
            openOrigin(url: deferredOrigin.url, headers: deferredOrigin.headers, playhead: engine?.position ?? 0)
        }
        if active, let time = trickplayTime {
            if path == .engine { engine?.prewarmThumbnails() }
            route(time)
        }
        trickplayTime = nil
    }

    private func closeOrigin() {
        opening?.cancel()
        opening = nil
        if let origin { Task { await origin.close() } }
        origin = nil
        originURL = nil
        path = .engine
        misses = 0
    }

    private var now: Double { ProcessInfo.processInfo.systemUptime }

    private func flushQueued() {
        guard let time = queued else { return }
        queued = nil
        lastDispatch = now
        route(time)
    }

    private func route(_ time: Double) {
        guard active else { return }
        switch path {
        case .opening: originTarget = time
        case .origin: dispatchOrigin(time)
        case .engine: requestFromEngine(time)
        }
    }

    // MARK: Origin path

    /// How far from the finger a picture may be and still show while the
    /// exact one loads: 1% of the title, 20 to 90 seconds.
    private var within: Double { min(90, max(20, duration * 0.01)) }

    private func dispatchOrigin(_ time: Double) {
        guard let origin else { return }
        originTarget = time
        consider(origin.nearest(to: time, within: within))
        if let reading {
            if reading.time != time { scheduleRest() }
        } else {
            read(origin, at: time)
        }
        schedulePoll()
    }

    /// While the finger keeps moving, one read runs at a time and finishes
    /// before the next starts. A finger that rests away from the running
    /// read gets its own read.
    private func read(_ origin: OriginPreviewSession, at time: Double) {
        stopRest()
        readCount += 1
        let id = readCount
        reading = (id, time)
        Task { [weak self] in
            let found = await origin.frame(at: time)
            // A newer read or the finger leaving replaced this one.
            guard let self, self.reading?.id == id, self.origin === origin else { return }
            self.reading = nil
            if let found {
                self.misses = 0
                self.consider(found, passed: true)
            } else if self.active, self.originTarget == time {
                self.misses += 1
                if self.misses >= Self.originMisses {
                    if origin.count == 0 { self.fallBack() }
                    return
                }
            }
            // The finger moved on while this read ran: read its newest position.
            if self.active, let target = self.originTarget, target != time { self.read(origin, at: target) }
        }
    }

    /// Keeps the closest still to the finger. A read the finger has moved
    /// past (`passed`) still shows, because during a drag it is the newest
    /// picture there is. A picture far from the finger stays only while a
    /// read for a newer position runs.
    private func consider(_ candidate: OriginStill?, passed: Bool = false) {
        guard active, let time = originTarget else { return }
        let currentDistance = still.map { Self.distance($0, to: time) } ?? .infinity
        let candidateDistance = candidate.map { Self.distance($0, to: time) } ?? .infinity
        var next = still
        if let candidate, passed || candidateDistance <= within, candidateDistance < currentDistance {
            next = candidate
        } else if currentDistance > within, reading == nil {
            next = nil
        }
        let exact = next.map { Self.distance($0, to: time) == 0 } ?? false
        // A new picture, or the shown picture now answers a new target.
        if next?.image === still?.image, !(exact && exactFor != time) { return }
        still = next
        exactFor = exact ? time : nil
        if let next { show(next.image, at: next.start) } else { image = nil; imageTime = nil }
        if exact { stopPoll() }
    }

    /// Zero when the still shows `time`, else the seconds to its nearer edge.
    private static func distance(_ still: OriginStill, to time: Double) -> Double {
        still.contains(time) ? 0 : min(abs(still.start - time), abs(still.end - time))
    }

    private func schedulePoll() {
        stopPoll()
        poll = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.pollInterval)
                guard let self, !Task.isCancelled, self.active, let origin = self.origin,
                      let time = self.originTarget, self.exactFor != time
                else { return }
                self.consider(origin.nearest(to: time, within: self.within))
            }
        }
    }

    private func stopPoll() {
        poll?.cancel()
        poll = nil
    }

    private func scheduleRest() {
        stopRest()
        rest = Task { [weak self] in
            try? await Task.sleep(for: PreviewPlanning.rest)
            guard let self, !Task.isCancelled, self.active, let origin = self.origin,
                  let target = self.originTarget, let reading = self.reading, reading.time != target
            else { return }
            self.read(origin, at: target)
        }
    }

    private func stopRest() {
        rest?.cancel()
        rest = nil
    }

    /// The origin opened but cannot decode this title: use the engine.
    private func fallBack() {
        let target = originTarget
        if let origin { Task { await origin.close() } }
        origin = nil
        path = .engine
        stopPoll()
        stopRest()
        reading = nil
        still = nil
        exactFor = nil
        image = nil
        imageTime = nil
        engine?.prewarmThumbnails()
        if active, let target { requestFromEngine(target) }
    }

    // MARK: Engine path

    private func requestFromEngine(_ time: Double) {
        step = PreviewPlanning.scrubStep(duration: duration)
        guard let time = PreviewPlanning.previewTime(time, duration: duration, step: step) else { return }
        target = time
        if let cached = cache[time] {
            show(cached, at: time)
            return
        }
        // Keep the closest frame on screen while the exact one loads.
        let nearest = cache.min { abs($0.key - time) < abs($1.key - time) }
        let kept = PreviewPlanning.nearest(
            current: pair(imageTime, image),
            candidate: nearest.map { ($0.key, $0.value) },
            target: time,
            maxDistance: PreviewPlanning.nearbyDistance(step: step)
        )
        if let kept { show(kept.frame, at: kept.time) } else { image = nil; imageTime = nil }
        startWorker()
    }

    private func startWorker() {
        guard worker == nil else { return }
        worker = Task { [weak self] in
            while let self, !Task.isCancelled {
                guard let time = self.target, self.cache[time] == nil, let engine = self.engine else { break }
                let frame = await engine.thumbnail(at: time, maxWidth: PreviewPlanning.maxFrameWidth)
                guard !Task.isCancelled else { break }
                if let frame { self.store(frame, at: time) }
                if let target = self.target {
                    let best = PreviewPlanning.nearest(
                        current: pair(self.imageTime, self.image),
                        candidate: frame.map { (time, $0) },
                        target: target,
                        maxDistance: PreviewPlanning.nearbyDistance(step: self.step)
                    )
                    if let best { self.show(best.frame, at: best.time) }
                }
                if self.target == time || self.target == nil { break }
            }
            self?.worker = nil
        }
    }

    private func store(_ frame: CGImage, at time: Double) {
        cache[time] = frame
        order.removeAll { $0 == time }
        order.append(time)
        while order.count > Self.cacheLimit {
            cache[order.removeFirst()] = nil
        }
    }

    private func show(_ frame: CGImage, at time: Double) {
        if imageTime != time { imageTime = time }
        if image !== frame { image = frame }
    }
}

/// Chapter thumbnails for the drawer: the server's chapter image when it has
/// one, otherwise a frame a little into the chapter that is not black.
/// One read at a time. Ported from `mobile/lib/chapter-previews.ts`.
///
/// Frames come from an `OriginPreviewSession` of its own, so a chapter far
/// from the playhead still gets a picture. When the origin cannot be read,
/// the engine's thumbnails answer instead.
@MainActor
@Observable
public final class ChapterPreviewLoader {
    public private(set) var images: [Double: CGImage] = [:]

    @ObservationIgnored private weak var engine: (any PlayerEngine)?
    @ObservationIgnored private var source: (url: URL, headers: [String: String])?
    @ObservationIgnored private var chapters: [PlayerChapter] = []
    @ObservationIgnored private var duration = 0.0
    @ObservationIgnored private var playhead = 0.0
    @ObservationIgnored private var failed: Set<Double> = []
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private var origin: OriginPreviewSession?
    @ObservationIgnored private var originState = OriginState.idle
    @ObservationIgnored private var misses = 0

    private enum OriginState { case idle, open, unavailable }

    /// A keyframe this far before a chapter start still counts as inside it.
    static let keyframeSlack = 0.1

    public init() {}

    /// Start loading images for these chapters, nearest to `playhead` first,
    /// because the drawer opens on the current chapter. Safe to call
    /// repeatedly. `source` is the title's HTTP(S) stream for the origin reader.
    public func load(_ chapters: [PlayerChapter], duration: Double, playhead: Double, engine: any PlayerEngine, source: (url: URL, headers: [String: String])?) {
        if self.engine !== engine || self.chapters != chapters || self.source?.url != source?.url {
            worker?.cancel()
            worker = nil
            images = [:]
            failed = []
        }
        if self.source?.url != source?.url { closeOrigin() }
        self.engine = engine
        self.source = source
        self.chapters = chapters
        self.duration = duration
        self.playhead = playhead
        guard worker == nil, !chapters.isEmpty else { return }
        worker = Task { [weak self] in
            await self?.run()
            self?.worker = nil
        }
    }

    /// Stops loading and closes the origin reader.
    public func close() {
        worker?.cancel()
        worker = nil
        closeOrigin()
    }

    private func closeOrigin() {
        if let origin { Task { await origin.close() } }
        origin = nil
        originState = .idle
        misses = 0
    }

    private func run() async {
        let spans = PreviewPlanning.chapterSpans(chapters.map(\.time), duration: duration)
        let current = chapters.lastIndex { $0.time <= playhead } ?? 0
        let order = chapters.indices.sorted { abs($0 - current) < abs($1 - current) || (abs($0 - current) == abs($1 - current) && $0 > $1) }
        for index in order {
            let chapter = chapters[index]
            let span = spans[index]
            guard !Task.isCancelled else { return }
            guard images[chapter.time] == nil, !failed.contains(chapter.time) else { continue }
            if let image = await image(for: chapter, span: span) {
                images[chapter.time] = image
            } else if !Task.isCancelled {
                failed.insert(chapter.time)
            }
        }
    }

    private func image(for chapter: PlayerChapter, span: PreviewPlanning.ChapterSpan) async -> CGImage? {
        if let url = chapter.imageURL, let image = await Self.download(url) { return image }
        var fallback: CGImage?
        for time in PreviewPlanning.chapterSampleTimes(span) {
            guard !Task.isCancelled, let exact = PreviewPlanning.previewTime(time, duration: duration, exact: true) else { return fallback }
            guard let frame = await frame(at: exact, span: span) else { continue }
            if !PreviewPlanning.isMostlyBlack(frame) { return frame }
            fallback = fallback ?? frame
        }
        return fallback
    }

    private func frame(at time: Double, span: PreviewPlanning.ChapterSpan) async -> CGImage? {
        if let origin = await openOrigin() {
            let still = await originFrame(origin, at: time, span: span)
            if still != nil {
                misses = 0
            } else if !Task.isCancelled {
                misses += 1
                if misses >= ScrubPreviewLoader.originMisses, origin.count == 0, self.origin === origin {
                    // The origin cannot decode this title: the engine gets its own tries.
                    Task { await origin.close() }
                    self.origin = nil
                    originState = .unavailable
                    failed = []
                }
            }
            return still?.image
        }
        guard let engine else { return nil }
        return await engine.thumbnail(at: time, maxWidth: PreviewPlanning.maxFrameWidth)
    }

    /// The origin reader answers with the keyframe at or before `time`, which
    /// can belong to the chapter before. The next keyframe is inside this one.
    private func originFrame(_ origin: OriginPreviewSession, at time: Double, span: PreviewPlanning.ChapterSpan) async -> OriginStill? {
        guard var still = await origin.frame(at: time) else { return nil }
        if still.start < span.start - Self.keyframeSlack {
            guard still.end > still.start, still.end < span.end, let next = await origin.frame(at: still.end) else { return nil }
            still = next
            if still.start < span.start - Self.keyframeSlack { return nil }
        }
        return still
    }

    private func openOrigin() async -> OriginPreviewSession? {
        switch originState {
        case .open: return origin
        case .unavailable: return nil
        case .idle:
            guard let source else {
                originState = .unavailable
                return nil
            }
            let session = await OriginPreviewSession.open(url: source.url, headers: source.headers, playhead: 0)
            guard !Task.isCancelled, self.source?.url == source.url else {
                await session?.close()
                return nil
            }
            origin = session
            originState = session == nil ? .unavailable : .open
            return session
        }
    }

    private static func download(_ url: URL) async -> CGImage? {
        guard let data = await PlayerResourceData.load(url),
              let source = CGImageSourceCreateWithData(data as CFData, nil)
        else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }
}

private func pair<A, B>(_ a: A?, _ b: B?) -> (time: A, frame: B)? {
    guard let a, let b else { return nil }
    return (a, b)
}
