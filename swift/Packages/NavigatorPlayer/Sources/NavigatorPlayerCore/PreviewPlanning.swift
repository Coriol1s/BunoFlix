import CoreGraphics
import Foundation

/// Seek-bar and chapter preview rules, ported from `mobile/lib/playback-preview.ts`,
/// `scrub-preview.ts` and `chapter-previews.ts`.
public enum PreviewPlanning {
    /// The seek bar sends at most one target in this many seconds.
    public static let coalesceSeconds = 0.06
    /// A finger resting this long away from the running read gets its own read.
    public static let rest: Duration = .milliseconds(120)
    /// Preview frames are decoded at most this wide.
    public static let maxFrameWidth = 320

    /// Wider buckets for long titles, so back-and-forth scrubbing hits the cache.
    public static func scrubStep(duration: Double) -> Int {
        guard duration.isFinite, duration > 0 else { return 1 }
        if duration >= 4 * 3600 { return 10 }
        if duration >= 2 * 3600 { return 5 }
        if duration >= 3600 { return 3 }
        if duration >= 1800 { return 2 }
        return 1
    }

    /// A scrub time quantized to its bucket, never the end frame. Exact
    /// requests (chapters) keep millisecond precision to avoid scene cuts.
    public static func previewTime(_ time: Double, duration: Double, exact: Bool = false, step: Int = 1) -> Double? {
        guard time.isFinite, time >= 0, duration.isFinite, duration > 0 else { return nil }
        if exact {
            let last = max(0, ((duration - 0.1) * 1000).rounded(.down))
            return min((time * 1000).rounded(), last) / 1000
        }
        let bucket = Double(max(1, step))
        let last = max(0, (duration - 0.1).rounded(.down))
        return min((time / bucket).rounded() * bucket, last)
    }

    /// How far from the finger a cached picture may be and still show while
    /// the exact one loads: 10 seconds or three buckets, whichever is larger.
    public static func nearbyDistance(step: Int) -> Double {
        max(10, Double(step) * 3)
    }

    /// Keep the closest eligible frame. A late result must not displace a
    /// closer frame or appear after the finger moved far away.
    public static func nearest<T>(current: (time: Double, frame: T)?, candidate: (time: Double, frame: T)?, target: Double, maxDistance: Double) -> (time: Double, frame: T)? {
        let currentDistance = current.map { abs($0.time - target) } ?? .infinity
        let candidateDistance = candidate.map { abs($0.time - target) } ?? .infinity
        if currentDistance <= maxDistance, currentDistance <= candidateDistance { return current }
        return candidateDistance <= maxDistance ? candidate : nil
    }

    /// A chapter's start and end. Each chapter ends where the next starts.
    public struct ChapterSpan: Equatable, Sendable {
        public var start: Double
        public var end: Double

        public init(start: Double, end: Double) {
            self.start = start
            self.end = end
        }
    }

    public static func chapterSpans(_ starts: [Double], duration: Double) -> [ChapterSpan] {
        starts.enumerated().map { index, start in
            let next = index + 1 < starts.count ? starts[index + 1] : nil
            let end = next.flatMap { $0 > start ? $0 : nil } ?? duration
            return ChapterSpan(start: start, end: max(start, end))
        }
    }

    /// The times web tries for a chapter image, in order: a little after the
    /// start, because the first frame is often black or a fade, then the start.
    public static func chapterSampleTimes(_ span: ChapterSpan) -> [Double] {
        let length = span.end - span.start
        return [
            span.start + min(2, length / 2),
            span.start + min(4, length * 0.75),
            span.start + min(7, length * 0.9),
            span.start,
        ]
    }

    /// True when at least 98% of a frame is black, so a chapter image skips it.
    public static func isMostlyBlack(_ image: CGImage) -> Bool {
        let width = 32, height = 18
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn: Bool = pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.interpolationQuality = .low
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return false }
        var dark = 0
        for index in stride(from: 0, to: pixels.count, by: 4) {
            let luma = 0.2126 * Double(pixels[index]) + 0.7152 * Double(pixels[index + 1]) + 0.0722 * Double(pixels[index + 2])
            if luma < 16 { dark += 1 }
        }
        return Double(dark) >= Double(width * height) * 0.98
    }
}
