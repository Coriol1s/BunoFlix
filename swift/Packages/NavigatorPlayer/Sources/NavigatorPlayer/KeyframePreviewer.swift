import CoreGraphics
import CoreImage
import CoreMedia
import CoreVideo
import Foundation
import ImageIO
import UniformTypeIdentifiers
import VideoToolbox

struct StillResult: Sendable {
    let position: Double
    let range: Range<Double>?
    let jpeg: Data

    /// Built when sent, so a cached still holds only its JPEG bytes.
    var dataURL: String { "data:image/jpeg;base64," + jpeg.base64EncodedString() }

    init(position: Double, range: Range<Double>?, jpeg: Data) {
        self.position = position
        self.range = range
        self.jpeg = jpeg
    }
}

/// Fast off-main-thread JPEG encoding via ImageIO.
enum StillImageEncoder {
    nonisolated static func jpeg(from image: CGImage, quality: Double = 0.72) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            data, UTType.jpeg.identifier as CFString, 1, nil
        ) else { return nil }
        let props: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality]
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }
}

/// Session-scoped LRU JPEG cache. Never cleared on idle so revisits, intra-GOP
/// hovers, and post-idle hovers answer in under a millisecond.
struct StillCache {
    private struct Entry {
        let key: Int64
        let still: StillResult
    }

    private let maxEntries: Int
    private let maxBytes: Int
    private var entries: [Entry] = []
    private var byKey: [Int64: Int] = [:]
    private var totalBytes = 0

    init(maxEntries: Int = 512, maxBytes: Int = 32 * 1024 * 1024) {
        self.maxEntries = maxEntries
        self.maxBytes = maxBytes
    }

    mutating func get(at seconds: Double) -> StillResult? {
        guard seconds.isFinite, seconds >= 0 else { return nil }
        // Exact keyframe/segment interval match takes priority.
        for idx in entries.indices.reversed() {
            if let range = entries[idx].still.range, range.contains(seconds) {
                let hit = entries[idx]
                promote(at: idx)
                return hit.still
            }
        }
        // Fallback stills without an interval key on whole-second buckets.
        let key = bucketKey(seconds)
        if let idx = byKey[key], entries[idx].still.range == nil {
            let hit = entries[idx]
            promote(at: idx)
            return hit.still
        }
        return nil
    }

    mutating func insert(_ still: StillResult, fallbackSeconds: Double? = nil) {
        guard still.jpeg.count <= maxBytes, maxEntries > 0 else { return }
        let key: Int64
        if let range = still.range {
            key = intervalKey(range.lowerBound)
        } else {
            key = bucketKey(fallbackSeconds ?? still.position)
        }
        if let existing = byKey[key] {
            totalBytes -= entries[existing].still.jpeg.count
            entries.remove(at: existing)
            rebuildIndex()
        }
        entries.append(Entry(key: key, still: still))
        byKey[key] = entries.count - 1
        totalBytes += still.jpeg.count
        while entries.count > maxEntries || totalBytes > maxBytes {
            let evicted = entries.removeFirst()
            totalBytes -= evicted.still.jpeg.count
            rebuildIndex()
        }
    }

    /// The still closest to `seconds` within `within` seconds, without
    /// changing the eviction order. An interval that holds `seconds` is at
    /// distance zero.
    func nearest(to seconds: Double, within: Double) -> StillResult? {
        guard seconds.isFinite, within.isFinite else { return nil }
        var best: StillResult?
        var bestDistance = Double.infinity
        for entry in entries {
            let still = entry.still
            let distance: Double
            if let range = still.range {
                distance = range.contains(seconds) ? 0 : min(abs(range.lowerBound - seconds), abs(range.upperBound - seconds))
            } else {
                distance = abs(still.position - seconds)
            }
            if distance <= within, distance < bestDistance {
                best = still
                bestDistance = distance
            }
        }
        return best
    }

    var count: Int { entries.count }

    mutating func clear() {
        entries.removeAll(keepingCapacity: false)
        byKey.removeAll(keepingCapacity: false)
        totalBytes = 0
    }

    private mutating func promote(at idx: Int) {
        guard idx + 1 < entries.count else { return }
        let item = entries.remove(at: idx)
        entries.append(item)
        rebuildIndex()
    }

    private mutating func rebuildIndex() {
        byKey.removeAll(keepingCapacity: true)
        for (i, entry) in entries.enumerated() {
            byKey[entry.key] = i
        }
    }

    private func intervalKey(_ startSeconds: Double) -> Int64 {
        Int64((max(0, startSeconds) * 1000.0).rounded())
    }

    private func bucketKey(_ seconds: Double) -> Int64 {
        // Negative keyspace keeps unindexed buckets distinct from ms interval keys.
        -1 - Int64(max(0, seconds).rounded(.down))
    }
}

// MARK: - Container Keyframe Indexer (Matroska & MP4/MOV)

private enum VideoCodec: Sendable {
    case h264
    case hevc

    var cmCodecType: CMVideoCodecType {
        switch self {
        case .h264: kCMVideoCodecType_H264
        case .hevc: kCMVideoCodecType_HEVC
        }
    }

    var configAtomName: String {
        switch self {
        case .h264: "avcC"
        case .hevc: "hvcC"
        }
    }
}

private struct VideoTrackInfo: Sendable {
    let number: UInt64
    let codec: VideoCodec
    let codecPrivate: Data
    let headerStrip: Data
    let pixelWidth: Int
    let pixelHeight: Int
    let displayWidth: Int
    let displayHeight: Int
    let matrix: Int
    let range: Int
    let transfer: Int
    let primaries: Int

    var isHDR: Bool { transfer == 16 || transfer == 18 }
}

private struct KeyframeEntry: Sendable {
    let timeMs: UInt64
    let offset: UInt64
    let relative: UInt64?
    let size: UInt64?
}

private enum ContainerKind: Sendable {
    case matroska
    case mp4
}

private struct KeyframeIndex: Sendable {
    let kind: ContainerKind
    let track: VideoTrackInfo
    let durationMs: UInt64
    let scaleNs: UInt64
    let entries: [KeyframeEntry]

    func index(at seconds: Double) -> Int {
        let targetMs = UInt64(max(0, seconds * 1000.0))
        var low = 0
        var high = entries.count
        while low < high {
            let mid = (low + high) / 2
            if entries[mid].timeMs <= targetMs {
                low = mid + 1
            } else {
                high = mid
            }
        }
        return max(0, low - 1)
    }

    func range(for idx: Int) -> Range<Double> {
        let start = Double(entries[idx].timeMs) / 1000.0
        let endMs: UInt64
        if idx + 1 < entries.count {
            endMs = entries[idx + 1].timeMs
        } else {
            endMs = max(durationMs, entries[idx].timeMs + 1000)
        }
        let end = max(start + 0.001, Double(endMs) / 1000.0)
        return start..<end
    }
}

/// Persistent HTTP/1.1 & HTTP/2 range fetcher with redirect pinning.
private actor RangeFetcher {
    private let originURL: URL
    private var activeURL: URL
    private let headers: [String: String]
    private let session: URLSession
    private(set) var fileSize: UInt64?
    private var closed = false

    init(url: URL, headers: [String: String]) {
        self.originURL = url
        self.activeURL = url
        self.headers = headers
        let config = URLSessionConfiguration.ephemeral
        // Three scrub slots, the express slot, and the lookahead or index read.
        // More parallel reads only split a slow link while a title plays.
        config.httpMaximumConnectionsPerHost = 5
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        config.urlCache = nil
        config.timeoutIntervalForRequest = 4
        config.timeoutIntervalForResource = 8
        self.session = URLSession(configuration: config)
    }

    func shutdown() {
        closed = true
        session.invalidateAndCancel()
    }

    func read(start: UInt64, length: UInt64) async throws -> Data {
        guard !closed else { throw CancellationError() }
        var len = length
        if let size = fileSize {
            guard start < size else { return Data() }
            len = min(len, size - start)
        }
        guard len > 0 else { return Data() }
        do {
            return try await fetch(url: activeURL, start: start, len: len)
        } catch {
            if activeURL != originURL, !closed {
                activeURL = originURL
                return try await fetch(url: originURL, start: start, len: len)
            }
            throw error
        }
    }

    private static let traceEnabled = ProcessInfo.processInfo.environment["NAVIGATOR_PREVIEW_TRACE"] == "1"

    private func fetch(url: URL, start: UInt64, len: UInt64) async throws -> Data {
        let started = ProcessInfo.processInfo.systemUptime
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue("bytes=\(start)-\(start + len - 1)", forHTTPHeaderField: "Range")
        req.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        for (k, v) in headers {
            let lower = k.lowercased()
            if lower != "range" && lower != "host" && lower != "accept-encoding" {
                req.setValue(v, forHTTPHeaderField: k)
            }
        }
        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse, http.statusCode == 206 else {
            throw IndexError.httpRangeUnsupported
        }
        if Self.traceEnabled {
            let ms = Int((ProcessInfo.processInfo.systemUptime - started) * 1000)
            let line = "PREVIEW_TRACE http range=\(start)..\(start + len - 1) got=\(data.count / 1024)KiB \(ms)ms\n"
            FileHandle.standardError.write(Data(line.utf8))
        }
        if let finalURL = http.url {
            activeURL = finalURL
        }
        if fileSize == nil, let cr = http.value(forHTTPHeaderField: "Content-Range"),
           let slash = cr.lastIndex(of: "/"),
           let total = UInt64(cr[cr.index(after: slash)...]) {
            fileSize = total
        }
        return data
    }
}

private enum IndexError: Error {
    case httpRangeUnsupported
    case unsupported
    case malformed
}

// MARK: - EBML / Matroska

private enum EBML {
    static let unknownSize: UInt64 = .max

    static let ebml: UInt32 = 0x1A45DFA3
    static let segment: UInt32 = 0x18538067
    static let seekHead: UInt32 = 0x114D9B74
    static let seek: UInt32 = 0x4DBB
    static let seekID: UInt32 = 0x53AB
    static let seekPosition: UInt32 = 0x53AC
    static let info: UInt32 = 0x1549A966
    static let timestampScale: UInt32 = 0x2AD7B1
    static let duration: UInt32 = 0x4489
    static let tracks: UInt32 = 0x1654AE6B
    static let trackEntry: UInt32 = 0xAE
    static let trackNumber: UInt32 = 0xD7
    static let trackType: UInt32 = 0x83
    static let codecID: UInt32 = 0x86
    static let codecPrivate: UInt32 = 0x63A2
    static let video: UInt32 = 0xE0
    static let pixelWidth: UInt32 = 0xB0
    static let pixelHeight: UInt32 = 0xBA
    static let displayWidth: UInt32 = 0x54B0
    static let displayHeight: UInt32 = 0x54BA
    static let colour: UInt32 = 0x55B0
    static let matrixCoefficients: UInt32 = 0x55B1
    static let range: UInt32 = 0x55B9
    static let transferCharacteristics: UInt32 = 0x55BA
    static let primaries: UInt32 = 0x55BB
    static let contentEncodings: UInt32 = 0x6D80
    static let contentEncoding: UInt32 = 0x6240
    static let contentCompression: UInt32 = 0x5034
    static let contentCompAlgo: UInt32 = 0x4254
    static let contentCompSettings: UInt32 = 0x4255
    static let blockAdditionMapping: UInt32 = 0x41E4
    static let blockAddIDType: UInt32 = 0x41E7
    static let blockAddIDExtraData: UInt32 = 0x41ED
    static let cues: UInt32 = 0x1C53BB6B
    static let cuePoint: UInt32 = 0xBB
    static let cueTime: UInt32 = 0xB3
    static let cueTrackPositions: UInt32 = 0xB7
    static let cueTrack: UInt32 = 0xF7
    static let cueClusterPosition: UInt32 = 0xF1
    static let cueRelativePosition: UInt32 = 0xF0
    static let cluster: UInt32 = 0x1F43B675
    static let clusterTimestamp: UInt32 = 0xE7
    static let simpleBlock: UInt32 = 0xA3
    static let blockGroup: UInt32 = 0xA0
    static let block: UInt32 = 0xA1

    static func vint(_ bytes: UnsafeBufferPointer<UInt8>, at i: Int, marker: Bool) -> (UInt64, Int)? {
        guard i >= 0, i < bytes.count else { return nil }
        let first = bytes[i]
        guard first != 0 else { return nil }
        let len = first.leadingZeroBitCount + 1
        guard i + len <= bytes.count else { return nil }
        let mask: UInt8 = len >= 8 ? 0 : UInt8(0xFF >> len)
        var value = marker ? UInt64(first) : UInt64(first & mask)
        var allOnes = !marker && (first & mask) == mask
        for k in 1..<len {
            let b = bytes[i + k]
            value = (value << 8) | UInt64(b)
            if !marker && b != 0xFF { allOnes = false }
        }
        if !marker && allOnes { return (unknownSize, i + len) }
        return (value, i + len)
    }

    static func header(_ bytes: UnsafeBufferPointer<UInt8>, at i: Int) -> (id: UInt32, headerLen: Int, size: UInt64)? {
        guard let (id, j) = vint(bytes, at: i, marker: true),
              let (size, k) = vint(bytes, at: j, marker: false) else { return nil }
        return (UInt32(truncatingIfNeeded: id), k - i, size)
    }

    static func children(_ slice: ArraySlice<UInt8>) -> [(UInt32, ArraySlice<UInt8>)] {
        var result: [(UInt32, ArraySlice<UInt8>)] = []
        slice.withUnsafeBufferPointer { buf in
            var i = 0
            while let h = header(buf, at: i) {
                guard h.size != unknownSize, h.size <= UInt64(Int.max) else { break }
                let start = i + h.headerLen
                let end = start + Int(h.size)
                guard end <= buf.count else { break }
                let base = slice.startIndex
                result.append((h.id, slice[(base + start)..<(base + end)]))
                i = end
            }
        }
        return result
    }

    static func find(_ slice: ArraySlice<UInt8>, id target: UInt32) -> ArraySlice<UInt8>? {
        children(slice).first(where: { $0.0 == target })?.1
    }

    static func uint(_ slice: ArraySlice<UInt8>) -> UInt64 {
        var v: UInt64 = 0
        for b in slice { v = (v << 8) | UInt64(b) }
        return v
    }

    static func float(_ slice: ArraySlice<UInt8>) -> Double {
        if slice.count == 4 {
            return Double(Float32(bitPattern: UInt32(truncatingIfNeeded: uint(slice))))
        }
        if slice.count == 8 {
            return Double(bitPattern: uint(slice))
        }
        return 0
    }

    static func string(_ slice: ArraySlice<UInt8>) -> String {
        var trimmed = slice
        while trimmed.last == 0 { trimmed = trimmed.dropLast() }
        return String(decoding: trimmed, as: UTF8.self)
    }

    static func isDolbyVisionNoBaseLayer(_ record: ArraySlice<UInt8>) -> Bool {
        guard record.count >= 4 else { return false }
        let idx = record.startIndex
        let b2 = record[idx + 2]
        let b3 = record[idx + 3]
        let profile = Int((b2 >> 1) & 0x7F)
        let compat = Int((b3 >> 4) & 0x0F)
        if profile == 5 || profile == 20 { return true }
        if profile == 10 && compat == 0 { return true }
        return false
    }
}

private enum ContainerParser {
    private static let headReadSize: UInt64 = 256 * 1024

    static func parse(fetcher: RangeFetcher) async throws -> KeyframeIndex {
        let head = try await fetcher.read(start: 0, length: headReadSize)
        guard head.count >= 12 else { throw IndexError.malformed }
        let bytes = [UInt8](head)
        if bytes.count >= 4 && bytes[0] == 0x1A && bytes[1] == 0x45 && bytes[2] == 0xDF && bytes[3] == 0xA3 {
            return try await parseMatroska(head: bytes, fetcher: fetcher)
        }
        if bytes.count >= 8 && bytes[4] == 0x66 && bytes[5] == 0x74 && bytes[6] == 0x79 && bytes[7] == 0x70 {
            return try await parseMP4(head: bytes, fetcher: fetcher)
        }
        throw IndexError.unsupported
    }

    private static func readElement(fetcher: RangeFetcher, pos: UInt64) async throws -> (UInt32, [UInt8]) {
        let first = try await fetcher.read(start: pos, length: 128 * 1024)
        let buf = [UInt8](first)
        let parsed: (id: UInt32, headerLen: Int, size: UInt64)? = buf.withUnsafeBufferPointer {
            EBML.header($0, at: 0)
        }
        guard let h = parsed, h.size != EBML.unknownSize else { throw IndexError.unsupported }
        let total = UInt64(h.headerLen) + h.size
        if total <= UInt64(buf.count) {
            return (h.id, Array(buf[h.headerLen..<Int(total)]))
        }
        var body = Array(buf[h.headerLen...])
        let rest = try await fetcher.read(start: pos + UInt64(buf.count), length: total - UInt64(buf.count))
        body.append(contentsOf: rest)
        guard body.count >= Int(h.size) else { throw IndexError.malformed }
        return (h.id, body)
    }

    private static func parseMatroska(head: [UInt8], fetcher: RangeFetcher) async throws -> KeyframeIndex {
        let (ebmlEnd, dataStart): (Int, UInt64) = try head.withUnsafeBufferPointer { buf in
            guard let ebml = EBML.header(buf, at: 0), ebml.id == EBML.ebml, ebml.size != EBML.unknownSize else {
                throw IndexError.unsupported
            }
            let segPos = ebml.headerLen + Int(ebml.size)
            guard let seg = EBML.header(buf, at: segPos), seg.id == EBML.segment else {
                throw IndexError.malformed
            }
            return (segPos + seg.headerLen, UInt64(segPos + seg.headerLen))
        }

        var seeks: [(UInt32, UInt64)] = []
        var infoBody: [UInt8]?
        var tracksBody: [UInt8]?
        var cuesBody: [UInt8]?

        func collectSeeks(_ body: ArraySlice<UInt8>) {
            for (eid, child) in EBML.children(body) where eid == EBML.seek {
                guard let idBytes = EBML.find(child, id: EBML.seekID),
                      let posBytes = EBML.find(child, id: EBML.seekPosition) else { continue }
                seeks.append((UInt32(truncatingIfNeeded: EBML.uint(idBytes)), dataStart + EBML.uint(posBytes)))
            }
        }

        var cursor = ebmlEnd
        while cursor < head.count {
            let hOpt: (id: UInt32, headerLen: Int, size: UInt64)? = head.withUnsafeBufferPointer {
                EBML.header($0, at: cursor)
            }
            guard let h = hOpt else { break }
            if h.id == EBML.cluster || h.size == EBML.unknownSize { break }
            let end = cursor + h.headerLen + Int(min(h.size, UInt64(Int.max / 2)))
            let body: [UInt8]
            if end <= head.count {
                body = Array(head[(cursor + h.headerLen)..<end])
            } else if h.id == EBML.info || h.id == EBML.tracks || h.id == EBML.seekHead || h.id == EBML.cues {
                body = try await readElement(fetcher: fetcher, pos: UInt64(cursor)).1
            } else {
                break
            }
            switch h.id {
            case EBML.seekHead: collectSeeks(body[...])
            case EBML.info: infoBody = body
            case EBML.tracks: tracksBody = body
            case EBML.cues: cuesBody = body
            default: break
            }
            cursor = end
        }

        let secondarySeeks = seeks.filter { $0.0 == EBML.seekHead }.map(\.1)
        for pos in secondarySeeks {
            if let (id, body) = try? await readElement(fetcher: fetcher, pos: pos), id == EBML.seekHead {
                collectSeeks(body[...])
            }
        }

        if infoBody == nil, let pos = seeks.first(where: { $0.0 == EBML.info })?.1 {
            infoBody = try await readElement(fetcher: fetcher, pos: pos).1
        }
        if tracksBody == nil, let pos = seeks.first(where: { $0.0 == EBML.tracks })?.1 {
            tracksBody = try await readElement(fetcher: fetcher, pos: pos).1
        }
        guard let infoBytes = infoBody, let tracksBytes = tracksBody else { throw IndexError.malformed }

        let scaleNs = EBML.find(infoBytes[...], id: EBML.timestampScale).map(EBML.uint) ?? 1_000_000
        let durationMs = UInt64(max(0, (EBML.find(infoBytes[...], id: EBML.duration).map(EBML.float) ?? 0) * Double(scaleNs) / 1_000_000.0))

        var videoTrack: VideoTrackInfo?
        for (eid, entry) in EBML.children(tracksBytes[...]) where eid == EBML.trackEntry {
            guard EBML.find(entry, id: EBML.trackType).map(EBML.uint) == 1,
                  let number = EBML.find(entry, id: EBML.trackNumber).map(EBML.uint),
                  let codecName = EBML.find(entry, id: EBML.codecID).map(EBML.string),
                  let priv = EBML.find(entry, id: EBML.codecPrivate), !priv.isEmpty,
                  let video = EBML.find(entry, id: EBML.video) else { continue }
            let codec: VideoCodec
            switch codecName {
            case "V_MPEG4/ISO/AVC": codec = .h264
            case "V_MPEGH/ISO/HEVC": codec = .hevc
            default: continue
            }
            // Reject Dolby Vision Profile 5 / 20 / 10.0 (no SDR/HDR10 base layer).
            var dvNoBase = false
            for (mid, map) in EBML.children(entry) where mid == EBML.blockAdditionMapping {
                let kind = EBML.find(map, id: EBML.blockAddIDType).map(EBML.uint)
                if (kind == 0x64766343 || kind == 0x64767643),
                   let rec = EBML.find(map, id: EBML.blockAddIDExtraData),
                   EBML.isDolbyVisionNoBaseLayer(rec) {
                    dvNoBase = true
                }
            }
            if dvNoBase { throw IndexError.unsupported }

            var headerStrip = Data()
            if let encs = EBML.find(entry, id: EBML.contentEncodings) {
                for (ceid, enc) in EBML.children(encs) where ceid == EBML.contentEncoding {
                    if let comp = EBML.find(enc, id: EBML.contentCompression),
                       EBML.find(comp, id: EBML.contentCompAlgo).map(EBML.uint) == 3,
                       let settings = EBML.find(comp, id: EBML.contentCompSettings) {
                        headerStrip = Data(settings)
                    }
                }
            }

            let pw = Int(EBML.find(video, id: EBML.pixelWidth).map(EBML.uint) ?? 0)
            let ph = Int(EBML.find(video, id: EBML.pixelHeight).map(EBML.uint) ?? 0)
            guard pw > 0, ph > 0 else { continue }
            let dw = Int(EBML.find(video, id: EBML.displayWidth).map(EBML.uint) ?? UInt64(pw))
            let dh = Int(EBML.find(video, id: EBML.displayHeight).map(EBML.uint) ?? UInt64(ph))
            let colour = EBML.find(video, id: EBML.colour)
            let matrix = Int(colour.flatMap { EBML.find($0, id: EBML.matrixCoefficients) }.map(EBML.uint) ?? 2)
            let range = Int(colour.flatMap { EBML.find($0, id: EBML.range) }.map(EBML.uint) ?? 0)
            let transfer = Int(colour.flatMap { EBML.find($0, id: EBML.transferCharacteristics) }.map(EBML.uint) ?? 2)
            let primaries = Int(colour.flatMap { EBML.find($0, id: EBML.primaries) }.map(EBML.uint) ?? 2)

            videoTrack = VideoTrackInfo(
                number: number, codec: codec, codecPrivate: Data(priv), headerStrip: headerStrip,
                pixelWidth: pw, pixelHeight: ph, displayWidth: max(1, dw), displayHeight: max(1, dh),
                matrix: matrix, range: range, transfer: transfer, primaries: primaries
            )
            break
        }
        guard let track = videoTrack else { throw IndexError.unsupported }

        if cuesBody == nil {
            guard let cuesPos = seeks.first(where: { $0.0 == EBML.cues })?.1 else {
                throw IndexError.unsupported
            }
            cuesBody = try await readElement(fetcher: fetcher, pos: cuesPos).1
        }
        guard let cuesBytes = cuesBody else { throw IndexError.unsupported }

        var rawEntries: [KeyframeEntry] = []
        for (cid, point) in EBML.children(cuesBytes[...]) where cid == EBML.cuePoint {
            let timeTicks = EBML.find(point, id: EBML.cueTime).map(EBML.uint) ?? 0
            let timeMs = UInt64((UInt128(timeTicks) * UInt128(scaleNs)) / 1_000_000)
            for (pid, pos) in EBML.children(point) where pid == EBML.cueTrackPositions {
                guard let cueTrack = EBML.find(pos, id: EBML.cueTrack).map(EBML.uint),
                      cueTrack == track.number,
                      let clusterRel = EBML.find(pos, id: EBML.cueClusterPosition).map(EBML.uint) else { continue }
                let rel = EBML.find(pos, id: EBML.cueRelativePosition).map(EBML.uint)
                rawEntries.append(KeyframeEntry(timeMs: timeMs, offset: dataStart + clusterRel, relative: rel, size: nil))
            }
        }
        rawEntries.sort { $0.timeMs < $1.timeMs }
        var deduped: [KeyframeEntry] = []
        deduped.reserveCapacity(rawEntries.count)
        for item in rawEntries where deduped.last?.timeMs != item.timeMs {
            deduped.append(item)
        }
        guard !deduped.isEmpty else { throw IndexError.unsupported }
        return KeyframeIndex(kind: .matroska, track: track, durationMs: durationMs, scaleNs: scaleNs, entries: deduped)
    }

    // MARK: - MP4 / MOV

    private static func u16be(_ b: ArraySlice<UInt8>, _ i: Int) -> UInt64? {
        let p = b.startIndex + i
        guard p + 2 <= b.endIndex else { return nil }
        return (UInt64(b[p]) << 8) | UInt64(b[p + 1])
    }

    private static func u32be(_ b: ArraySlice<UInt8>, _ i: Int) -> UInt64? {
        let p = b.startIndex + i
        guard p + 4 <= b.endIndex else { return nil }
        return (UInt64(b[p]) << 24) | (UInt64(b[p + 1]) << 16) | (UInt64(b[p + 2]) << 8) | UInt64(b[p + 3])
    }

    private static func u64be(_ b: ArraySlice<UInt8>, _ i: Int) -> UInt64? {
        guard let hi = u32be(b, i), let lo = u32be(b, i + 4) else { return nil }
        return (hi << 32) | lo
    }

    private static func boxes(_ b: ArraySlice<UInt8>) -> [(String, ArraySlice<UInt8>)] {
        var out: [(String, ArraySlice<UInt8>)] = []
        var i = 0
        let count = b.count
        while i + 8 <= count {
            guard let rawSize = u32be(b, i) else { break }
            let kindStart = b.startIndex + i + 4
            let kind = String(decoding: b[kindStart..<(kindStart + 4)], as: UTF8.self)
            let head: Int
            let size: UInt64
            if rawSize == 1 {
                guard let ext = u64be(b, i + 8) else { break }
                head = 16
                size = ext
            } else if rawSize == 0 {
                head = 8
                size = UInt64(count - i)
            } else {
                head = 8
                size = rawSize
            }
            guard size >= UInt64(head), size <= UInt64(count - i) else { break }
            let start = b.startIndex + i + head
            let end = b.startIndex + i + Int(size)
            out.append((kind, b[start..<end]))
            i += Int(size)
        }
        return out
    }

    private static func child(_ b: ArraySlice<UInt8>, _ kind: String) -> ArraySlice<UInt8>? {
        boxes(b).first(where: { $0.0 == kind })?.1
    }

    private static func parseMP4(head: [UInt8], fetcher: RangeFetcher) async throws -> KeyframeIndex {
        var pos: UInt64 = 0
        var moovBody: [UInt8]?
        while true {
            let hdr: [UInt8]
            if pos + 16 <= UInt64(head.count) {
                hdr = Array(head[Int(pos)..<Int(pos + 16)])
            } else {
                hdr = [UInt8](try await fetcher.read(start: pos, length: 16))
            }
            guard hdr.count >= 8 else { throw IndexError.malformed }
            let slice = hdr[...]
            guard let rawSize = u32be(slice, 0) else { throw IndexError.malformed }
            let kind = String(decoding: hdr[4..<8], as: UTF8.self)
            let headLen: Int
            let size: UInt64
            if rawSize == 1 {
                guard let ext = u64be(slice, 8) else { throw IndexError.malformed }
                headLen = 16
                size = ext
            } else if rawSize == 0 {
                throw IndexError.malformed
            } else {
                headLen = 8
                size = rawSize
            }
            if kind == "moov" {
                let raw: [UInt8]
                if pos + size <= UInt64(head.count) {
                    raw = Array(head[Int(pos)..<Int(pos + size)])
                } else {
                    raw = [UInt8](try await fetcher.read(start: pos, length: size))
                }
                guard raw.count >= headLen else { throw IndexError.malformed }
                moovBody = Array(raw[headLen...])
                break
            }
            if kind == "moof" { throw IndexError.unsupported }
            pos += max(8, size)
        }
        guard let moov = moovBody else { throw IndexError.unsupported }
        if child(moov[...], "mvex") != nil { throw IndexError.unsupported }

        for (kind, trak) in boxes(moov[...]) where kind == "trak" {
            guard let mdia = child(trak, "mdia"),
                  let hdlr = child(mdia, "hdlr"), hdlr.count >= 12 else { continue }
            let hdlrType = String(decoding: hdlr[(hdlr.startIndex + 8)..<(hdlr.startIndex + 12)], as: UTF8.self)
            guard hdlrType == "vide" else { continue }
            return try parseMP4VideoTrack(mdia: mdia)
        }
        throw IndexError.unsupported
    }

    private static func parseMP4VideoTrack(mdia: ArraySlice<UInt8>) throws -> KeyframeIndex {
        guard let mdhd = child(mdia, "mdhd"), !mdhd.isEmpty,
              let minf = child(mdia, "minf"),
              let stbl = child(minf, "stbl"),
              let stsd = child(stbl, "stsd"), stsd.count > 8,
              let (entryKind, entry) = boxes(stsd[(stsd.startIndex + 8)...]).first else {
            throw IndexError.malformed
        }
        let ver = mdhd[mdhd.startIndex]
        let timescale = ver == 1 ? u32be(mdhd, 20) : u32be(mdhd, 12)
        let duration = ver == 1 ? u64be(mdhd, 24) : u32be(mdhd, 16)
        guard let ts = timescale, ts > 0 else { throw IndexError.malformed }

        let codec: VideoCodec
        switch entryKind {
        case "avc1", "avc3": codec = .h264
        case "hvc1", "hev1", "dvh1", "dvhe": codec = .hevc
        default: throw IndexError.unsupported
        }
        let pw = Int(u16be(entry, 24) ?? 0)
        let ph = Int(u16be(entry, 26) ?? 0)
        guard pw > 0, ph > 0 else { throw IndexError.malformed }
        var dw = pw
        let dh = ph
        var priv = Data()
        var primaries = 2, transfer = 2, matrix = 2, range = 0
        if entry.count > 78 {
            for (k, b) in boxes(entry[(entry.startIndex + 78)...]) {
                switch k {
                case "avcC", "hvcC": priv = Data(b)
                case "colr" where b.count >= 11:
                    let tag = String(decoding: b[b.startIndex..<(b.startIndex + 4)], as: UTF8.self)
                    if tag == "nclx" {
                        primaries = Int(u16be(b, 4) ?? 2)
                        transfer = Int(u16be(b, 6) ?? 2)
                        matrix = Int(u16be(b, 8) ?? 2)
                        range = (b[b.startIndex + 10] & 0x80) != 0 ? 2 : 1
                    }
                case "pasp":
                    let h = Int(u32be(b, 0) ?? 1)
                    let v = Int(u32be(b, 4) ?? 1)
                    if h > 0 && v > 0 { dw = max(1, pw * h / v) }
                case "dvcC", "dvvC":
                    if EBML.isDolbyVisionNoBaseLayer(b) { throw IndexError.unsupported }
                default: break
                }
            }
        }
        guard !priv.isEmpty else { throw IndexError.unsupported }
        let track = VideoTrackInfo(
            number: 1, codec: codec, codecPrivate: priv, headerStrip: Data(),
            pixelWidth: pw, pixelHeight: ph, displayWidth: dw, displayHeight: dh,
            matrix: matrix, range: range, transfer: transfer, primaries: primaries
        )

        guard let stsz = child(stbl, "stsz"),
              let fixed = u32be(stsz, 4),
              let sampleCount = u32be(stsz, 8).map(Int.init),
              let stsc = child(stbl, "stsc"),
              let stscCount = u32be(stsc, 4).map(Int.init),
              let stts = child(stbl, "stts") else { throw IndexError.malformed }

        var chunkOffsets: [UInt64] = []
        if let stco = child(stbl, "stco"), let n = u32be(stco, 4).map(Int.init) {
            chunkOffsets.reserveCapacity(n)
            for i in 0..<n {
                guard let v = u32be(stco, 8 + 4 * i) else { throw IndexError.malformed }
                chunkOffsets.append(v)
            }
        } else if let co64 = child(stbl, "co64"), let n = u32be(co64, 4).map(Int.init) {
            chunkOffsets.reserveCapacity(n)
            for i in 0..<n {
                guard let v = u64be(co64, 8 + 8 * i) else { throw IndexError.malformed }
                chunkOffsets.append(v)
            }
        } else {
            throw IndexError.malformed
        }

        var runs: [(UInt64, UInt64)] = []
        runs.reserveCapacity(stscCount)
        for i in 0..<stscCount {
            guard let firstChunk = u32be(stsc, 8 + 12 * i),
                  let samplesPerChunk = u32be(stsc, 12 + 12 * i) else { throw IndexError.malformed }
            runs.append((firstChunk, samplesPerChunk))
        }
        guard !runs.isEmpty else { throw IndexError.malformed }

        let ctts = child(stbl, "ctts")
        let syncList: [UInt64]? = child(stbl, "stss").flatMap { s in
            guard let n = u32be(s, 4).map(Int.init) else { return nil }
            var list: [UInt64] = []
            list.reserveCapacity(n)
            for i in 0..<n {
                if let idx = u32be(s, 8 + 4 * i), idx > 0 { list.append(idx - 1) }
            }
            return list
        }

        var entries: [KeyframeEntry] = []
        var sample = 0
        var runIdx = 0
        var dts: UInt64 = 0
        var sttsIdx = 0, sttsLeft: UInt64 = 0, sttsDelta: UInt64 = 0
        var cttsIdx = 0, cttsLeft: UInt64 = 0, cttsOffset: Int64 = 0
        var nextSync = 0

        for (chunkIdx, chunkOffset) in chunkOffsets.enumerated() {
            while runIdx + 1 < runs.count && runs[runIdx + 1].0 <= UInt64(chunkIdx + 1) {
                runIdx += 1
            }
            var at = chunkOffset
            for _ in 0..<runs[runIdx].1 {
                if sample >= sampleCount { break }
                while sttsLeft == 0 {
                    guard let c = u32be(stts, 8 + 8 * sttsIdx),
                          let d = u32be(stts, 12 + 8 * sttsIdx) else { throw IndexError.malformed }
                    sttsLeft = c
                    sttsDelta = d
                    sttsIdx += 1
                }
                if let ctts {
                    while cttsLeft == 0 {
                        guard let c = u32be(ctts, 8 + 8 * cttsIdx),
                              let o = u32be(ctts, 12 + 8 * cttsIdx) else { throw IndexError.malformed }
                        cttsLeft = c
                        cttsOffset = Int64(Int32(bitPattern: UInt32(truncatingIfNeeded: o)))
                        cttsIdx += 1
                    }
                    cttsLeft -= 1
                }
                let sampleSize: UInt64
                if fixed != 0 {
                    sampleSize = fixed
                } else {
                    guard let s = u32be(stsz, 12 + 4 * sample) else { throw IndexError.malformed }
                    sampleSize = s
                }
                let isSync: Bool
                if let syncList {
                    if nextSync < syncList.count && syncList[nextSync] == UInt64(sample) {
                        nextSync += 1
                        isSync = true
                    } else {
                        isSync = false
                    }
                } else {
                    isSync = true
                }
                if isSync {
                    let pts = UInt64(max(0, Int64(dts) + cttsOffset))
                    entries.append(KeyframeEntry(
                        timeMs: pts * 1000 / ts,
                        offset: at,
                        relative: nil,
                        size: sampleSize
                    ))
                }
                at += sampleSize
                dts += sttsDelta
                sttsLeft -= 1
                sample += 1
            }
        }
        entries.sort { $0.timeMs < $1.timeMs }
        var deduped: [KeyframeEntry] = []
        deduped.reserveCapacity(entries.count)
        for item in entries where deduped.last?.timeMs != item.timeMs {
            deduped.append(item)
        }
        guard !deduped.isEmpty else { throw IndexError.unsupported }
        let durMs = (duration ?? dts) * 1000 / ts
        return KeyframeIndex(kind: .mp4, track: track, durationMs: durMs, scaleNs: 1_000_000, entries: deduped)
    }

    static func extractFrame(
        index: KeyframeIndex,
        entry: KeyframeEntry,
        guess: UInt64,
        fetcher: RangeFetcher
    ) async throws -> Data {
        if let size = entry.size {
            return try await fetcher.read(start: entry.offset, length: size)
        }
        // Matroska keyframe extraction
        if let rel = entry.relative {
            let near = rel < 256 * 1024
            let buf = [UInt8](try await fetcher.read(start: entry.offset, length: near ? 12 + rel + guess : 12))
            let clusterHdr: (id: UInt32, headerLen: Int, size: UInt64)? = buf.withUnsafeBufferPointer {
                EBML.header($0, at: 0)
            }
            guard let ch = clusterHdr, ch.id == EBML.cluster else { throw IndexError.malformed }
            if near {
                return try await extractMKVBlock(
                    index: index, base: entry.offset, buf: buf, at: ch.headerLen + Int(rel), fetcher: fetcher
                )
            }
            let base = entry.offset + UInt64(ch.headerLen) + rel
            let blockBuf = [UInt8](try await fetcher.read(start: base, length: guess))
            return try await extractMKVBlock(index: index, base: base, buf: blockBuf, at: 0, fetcher: fetcher)
        }
        // Fallback: no CueRelativePosition, scan cluster start (512 KiB).
        let buf = [UInt8](try await fetcher.read(start: entry.offset, length: 512 * 1024))
        let clusterHdr: (id: UInt32, headerLen: Int, size: UInt64)? = buf.withUnsafeBufferPointer {
            EBML.header($0, at: 0)
        }
        guard let ch = clusterHdr, ch.id == EBML.cluster else { throw IndexError.malformed }
        var i = ch.headerLen
        var clusterTs: UInt64 = 0
        while i < buf.count {
            let ehOpt: (id: UInt32, headerLen: Int, size: UInt64)? = buf.withUnsafeBufferPointer {
                EBML.header($0, at: i)
            }
            guard let eh = ehOpt, eh.size != EBML.unknownSize else { break }
            let start = i + eh.headerLen
            let end = start + Int(min(eh.size, UInt64(Int.max / 2)))
            if eh.id == EBML.clusterTimestamp, end <= buf.count {
                clusterTs = EBML.uint(buf[start..<end])
            } else if eh.id == EBML.simpleBlock || eh.id == EBML.blockGroup {
                let first: Int
                if eh.id == EBML.simpleBlock {
                    first = start
                } else {
                    let inner: Int = buf.withUnsafeBufferPointer { EBML.header($0, at: start)?.headerLen ?? 0 }
                    first = start + inner
                }
                let trackVint: (UInt64, Int)? = buf.withUnsafeBufferPointer { EBML.vint($0, at: first, marker: false) }
                if let (trackNum, j) = trackVint, trackNum == index.track.number, j + 2 <= buf.count {
                    let relTs = Int64(Int16(bitPattern: (UInt16(buf[j]) << 8) | UInt16(buf[j + 1])))
                    let ticks = UInt64(max(0, Int64(clusterTs) + relTs))
                    let tMs = UInt64((UInt128(ticks) * UInt128(index.scaleNs)) / 1_000_000)
                    if tMs + 1 >= entry.timeMs {
                        return try await extractMKVBlock(
                            index: index, base: entry.offset, buf: buf, at: i, fetcher: fetcher
                        )
                    }
                }
            }
            i = end
        }
        throw IndexError.unsupported
    }

    private static func extractMKVBlock(
        index: KeyframeIndex,
        base: UInt64,
        buf initial: [UInt8],
        at: Int,
        fetcher: RangeFetcher
    ) async throws -> Data {
        var buf = initial
        let hdrOpt: (id: UInt32, headerLen: Int, size: UInt64)? = buf.withUnsafeBufferPointer {
            EBML.header($0, at: at)
        }
        guard let hdr = hdrOpt, hdr.size != EBML.unknownSize else { throw IndexError.malformed }
        let end = at + hdr.headerLen + Int(hdr.size)
        if end > buf.count {
            let have = UInt64(buf.count)
            let more = try await fetcher.read(start: base + have, length: UInt64(end) - have)
            buf.append(contentsOf: more)
            guard buf.count >= end else { throw IndexError.malformed }
        }
        let body = buf[(at + hdr.headerLen)..<end]
        let blockSlice: ArraySlice<UInt8>
        if hdr.id == EBML.simpleBlock {
            blockSlice = body
        } else if hdr.id == EBML.blockGroup, let inner = EBML.find(body, id: EBML.block) {
            blockSlice = inner
        } else {
            throw IndexError.malformed
        }
        let parsedTrack: (UInt64, Int)? = blockSlice.withUnsafeBufferPointer {
            EBML.vint($0, at: 0, marker: false)
        }
        guard let (trackNum, afterTrack) = parsedTrack,
              trackNum == index.track.number,
              afterTrack + 3 <= blockSlice.count else { throw IndexError.malformed }
        let flags = blockSlice[blockSlice.startIndex + afterTrack + 2]
        guard (flags & 0x06) == 0 else { throw IndexError.unsupported }
        let payloadStart = blockSlice.startIndex + afterTrack + 3
        var frame = index.track.headerStrip
        frame.append(contentsOf: blockSlice[payloadStart..<blockSlice.endIndex])
        return frame
    }
}

// MARK: - Bare-Metal VideoToolbox Hardware Keyframe Decoder

private final class HardwareKeyframeDecoder: @unchecked Sendable {
    private let track: VideoTrackInfo
    private let dstWidth: Int
    private let dstHeight: Int
    private let queue = DispatchQueue(label: "navigator.preview.videotoolbox", qos: .userInitiated)
    private var formatDescription: CMVideoFormatDescription?
    private var session: VTDecompressionSession?
    private var transferSession: VTPixelTransferSession?
    private var scaledBuffer: CVPixelBuffer?
    private var ciContext: CIContext?
    private let srgb = CGColorSpace(name: CGColorSpace.sRGB)!

    init(track: VideoTrackInfo, maxWidth: Int = 448) {
        self.track = track
        let w = min(maxWidth, track.displayWidth)
        let rawH = Double(w) * Double(track.displayHeight) / Double(max(1, track.displayWidth))
        let h = max(2, ((Int(rawH.rounded()) + 1) / 2) * 2)
        self.dstWidth = max(2, (w / 2) * 2)
        self.dstHeight = h
    }

    deinit {
        closeInternal()
    }

    func decodeJPEG(frameData: Data) async -> Data? {
        await withCheckedContinuation { cont in
            queue.async { [self] in
                cont.resume(returning: decodeOnQueue(frameData))
            }
        }
    }

    func releaseDecoder() async {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            queue.async { [self] in
                closeInternal()
                cont.resume()
            }
        }
    }

    private func closeInternal() {
        if let session {
            VTDecompressionSessionInvalidate(session)
            self.session = nil
        }
        if let transferSession {
            VTPixelTransferSessionInvalidate(transferSession)
            self.transferSession = nil
        }
        scaledBuffer = nil
        formatDescription = nil
    }

    private func ensureSession() -> Bool {
        if session != nil && formatDescription != nil { return true }
        closeInternal()

        var extensions: [CFString: Any] = [
            kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms: [
                track.codec.configAtomName: track.codecPrivate
            ]
        ]
        if let primaries = cmPrimaries(track.primaries) {
            extensions[kCMFormatDescriptionExtension_ColorPrimaries] = primaries
        }
        if let transfer = cmTransfer(track.transfer) {
            extensions[kCMFormatDescriptionExtension_TransferFunction] = transfer
        }
        if let matrix = cmMatrix(track.matrix) {
            extensions[kCMFormatDescriptionExtension_YCbCrMatrix] = matrix
        }
        if track.range == 2 {
            extensions[kCMFormatDescriptionExtension_FullRangeVideo] = true
        }

        var desc: CMVideoFormatDescription?
        let descStatus = CMVideoFormatDescriptionCreate(
            allocator: kCFAllocatorDefault,
            codecType: track.codec.cmCodecType,
            width: Int32(track.pixelWidth),
            height: Int32(track.pixelHeight),
            extensions: extensions as CFDictionary,
            formatDescriptionOut: &desc
        )
        guard descStatus == noErr, let desc else { return false }

        let decoderSpec: [CFString: Any] = [
            kVTVideoDecoderSpecification_EnableHardwareAcceleratedVideoDecoder: true
        ]
        var vt: VTDecompressionSession?
        let vtStatus = VTDecompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            formatDescription: desc,
            decoderSpecification: decoderSpec as CFDictionary,
            imageBufferAttributes: nil,
            outputCallback: nil,
            decompressionSessionOut: &vt
        )
        guard vtStatus == noErr, let vt else { return false }

        self.formatDescription = desc
        self.session = vt
        return true
    }

    private func decodeOnQueue(_ frameData: Data) -> Data? {
        guard !frameData.isEmpty, ensureSession(), let session, let desc = formatDescription else {
            return nil
        }
        let count = frameData.count
        var blockBuffer: CMBlockBuffer?
        let allocStatus = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: nil,
            blockLength: count,
            blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: count,
            flags: 0,
            blockBufferOut: &blockBuffer
        )
        guard allocStatus == noErr, let blockBuffer else { return nil }
        let replaceStatus = frameData.withUnsafeBytes { raw -> OSStatus in
            guard let base = raw.baseAddress else { return -1 }
            return CMBlockBufferReplaceDataBytes(
                with: base, blockBuffer: blockBuffer, offsetIntoDestination: 0, dataLength: count
            )
        }
        guard replaceStatus == noErr else { return nil }

        var sampleSize = count
        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: 24),
            presentationTimeStamp: .zero,
            decodeTimeStamp: .invalid
        )
        var sampleBuffer: CMSampleBuffer?
        let sampleStatus = CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault,
            dataBuffer: blockBuffer,
            formatDescription: desc,
            sampleCount: 1,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleSizeEntryCount: 1,
            sampleSizeArray: &sampleSize,
            sampleBufferOut: &sampleBuffer
        )
        guard sampleStatus == noErr, let sampleBuffer else { return nil }

        // Synchronous single-keyframe decode: zero frame-reorder or thread-pool delay.
        final class DecodedBox: @unchecked Sendable {
            var buffer: CVPixelBuffer?
        }
        let box = DecodedBox()
        let decodeStatus = VTDecompressionSessionDecodeFrame(
            session,
            sampleBuffer: sampleBuffer,
            flags: [],
            infoFlagsOut: nil
        ) { status, _, imageBuffer, _, _ in
            if status == noErr, let imageBuffer {
                box.buffer = imageBuffer
            }
        }
        guard decodeStatus == noErr, let pixelBuffer = box.buffer else { return nil }

        // Ensure container color tags are attached when the bitstream omits VUI.
        attachMissingColorTags(to: pixelBuffer)

        if !track.isHDR, let jpeg = encodeSDRWithPixelTransfer(pixelBuffer) {
            return jpeg
        }
        return encodeWithCoreImage(pixelBuffer, toneMapHDR: track.isHDR)
    }

    private func encodeSDRWithPixelTransfer(_ source: CVPixelBuffer) -> Data? {
        if transferSession == nil {
            var created: VTPixelTransferSession?
            if VTPixelTransferSessionCreate(allocator: kCFAllocatorDefault, pixelTransferSessionOut: &created) == noErr,
               let created {
                VTSessionSetProperty(created, key: kVTPixelTransferPropertyKey_ScalingMode, value: kVTScalingMode_Normal)
                VTSessionSetProperty(created, key: kVTPixelTransferPropertyKey_DestinationColorPrimaries, value: kCVImageBufferColorPrimaries_ITU_R_709_2)
                VTSessionSetProperty(created, key: kVTPixelTransferPropertyKey_DestinationTransferFunction, value: kCVImageBufferTransferFunction_sRGB)
                transferSession = created
            }
        }
        if scaledBuffer == nil {
            var buf: CVPixelBuffer?
            let attrs: [CFString: Any] = [
                kCVPixelBufferCGImageCompatibilityKey: true,
                kCVPixelBufferCGBitmapContextCompatibilityKey: true,
                kCVPixelBufferIOSurfacePropertiesKey: [:] as [CFString: Any],
            ]
            if CVPixelBufferCreate(
                kCFAllocatorDefault, dstWidth, dstHeight, kCVPixelFormatType_32BGRA,
                attrs as CFDictionary, &buf
            ) == kCVReturnSuccess {
                scaledBuffer = buf
            }
        }
        guard let transferSession, let scaledBuffer else { return nil }
        guard VTPixelTransferSessionTransferImage(transferSession, from: source, to: scaledBuffer) == noErr else {
            return nil
        }
        var cgImage: CGImage?
        guard VTCreateCGImageFromCVPixelBuffer(scaledBuffer, options: nil, imageOut: &cgImage) == noErr,
              let cgImage else { return nil }
        return StillImageEncoder.jpeg(from: cgImage, quality: 0.72)
    }

    private func encodeWithCoreImage(_ source: CVPixelBuffer, toneMapHDR: Bool) -> Data? {
        let ctx: CIContext
        if let existing = ciContext {
            ctx = existing
        } else {
            ctx = CIContext(options: [.cacheIntermediates: false])
            ciContext = ctx
        }
        let options: [CIImageOption: Any] = toneMapHDR ? [.toneMapHDRtoSDR: true] : [:]
        let raw = CIImage(cvPixelBuffer: source, options: options)
        let extent = raw.extent
        guard extent.width > 0, extent.height > 0 else { return nil }
        let scaled = raw.transformed(by: CGAffineTransform(
            scaleX: CGFloat(dstWidth) / extent.width,
            y: CGFloat(dstHeight) / extent.height
        ))
        let jpegOpts: [CIImageRepresentationOption: Any] = [
            CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String): 0.72
        ]
        return ctx.jpegRepresentation(of: scaled, colorSpace: srgb, options: jpegOpts)
    }

    private func attachMissingColorTags(to buffer: CVPixelBuffer) {
        if CVBufferCopyAttachment(buffer, kCVImageBufferColorPrimariesKey, nil) == nil,
           let p = cmPrimaries(track.primaries) {
            CVBufferSetAttachment(buffer, kCVImageBufferColorPrimariesKey, p, .shouldPropagate)
        }
        if CVBufferCopyAttachment(buffer, kCVImageBufferTransferFunctionKey, nil) == nil,
           let t = cmTransfer(track.transfer) {
            CVBufferSetAttachment(buffer, kCVImageBufferTransferFunctionKey, t, .shouldPropagate)
        }
        if CVBufferCopyAttachment(buffer, kCVImageBufferYCbCrMatrixKey, nil) == nil,
           let m = cmMatrix(track.matrix) {
            CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey, m, .shouldPropagate)
        }
    }

    private func cmPrimaries(_ code: Int) -> CFString? {
        switch code {
        case 1: kCVImageBufferColorPrimaries_ITU_R_709_2
        case 5: kCVImageBufferColorPrimaries_EBU_3213
        case 6: kCVImageBufferColorPrimaries_SMPTE_C
        case 9: kCVImageBufferColorPrimaries_ITU_R_2020
        case 12: kCVImageBufferColorPrimaries_P3_D65
        default: nil
        }
    }

    private func cmTransfer(_ code: Int) -> CFString? {
        switch code {
        case 1, 6, 14, 15: kCVImageBufferTransferFunction_ITU_R_709_2
        case 13: kCVImageBufferTransferFunction_sRGB
        case 16: kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ
        case 18: kCVImageBufferTransferFunction_ITU_R_2100_HLG
        default: nil
        }
    }

    private func cmMatrix(_ code: Int) -> CFString? {
        switch code {
        case 1: kCVImageBufferYCbCrMatrix_ITU_R_709_2
        case 5, 6: kCVImageBufferYCbCrMatrix_ITU_R_601_4
        case 9: kCVImageBufferYCbCrMatrix_ITU_R_2020
        default: nil
        }
    }
}

// MARK: - Parallel Keyframe Previewer

/// Parallel HTTP keep-alive keyframe fetcher + VideoToolbox hardware decoder.
/// Runs up to 3 normal concurrent keyframe fetches plus 1 preemptable express
/// slot reserved exclusively for the newest hovered target so stopping at any
/// position starts fetching immediately with zero queue wait.
///
/// When the pointer moves to another keyframe without a picture, fetches less
/// than half done are cancelled, so the target gets the link. While a
/// high-bitrate title plays on a slow connection, parallel fetches would split
/// what is left and each would take several times longer. Fetches more than
/// half done finish, and their frames show along the way.
///
/// A 4K keyframe is about 1 MB, so on such a link a frame nobody fetched
/// before takes about half a second at best. Only frames fetched before the
/// hover can appear at once. While nobody hovers and playback has at least
/// 10 seconds buffered, a
/// background grid fetches one keyframe at a time: dense near the playhead,
/// then across the title, coarse first.
actor KeyframePreviewer {
    private let fetcher: RangeFetcher
    private let maxWidth: Int
    private let maxConcurrentFetches = 3
    /// 45 seconds. Task.sleep(nanoseconds:) also runs on iOS before 16.
    private let idleReleaseNanoseconds: UInt64 = 45_000_000_000
    /// After the pointer leaves the seek bar, the grid waits this long,
    /// because people often come back to the bar at once.
    private let hoverGrace = 1.5
    /// Background frames per title: about 320 MB of a 4K remux.
    private let gridLimit = 320
    /// The grid as (radius around the playhead, spacing) in milliseconds, in
    /// the order to fetch. People most often look a little behind or ahead of
    /// the playhead, so it is dense there first.
    static let gridTiers: [(radius: UInt64?, step: UInt64)] = [
        (120_000, 10_000), (nil, 300_000), (600_000, 30_000),
        (nil, 120_000), (nil, 60_000), (nil, 30_000),
    ]

    private var index: KeyframeIndex?
    private var decoder: HardwareKeyframeDecoder?
    private var openTask: Task<Bool, Never>?
    private var unavailable = false
    private var shutDown = false

    private var guessBytes: UInt64 = 160 * 1024
    private var observedSizes: [UInt64] = []
    private static let traceEnabled = ProcessInfo.processInfo.environment["NAVIGATOR_PREVIEW_TRACE"] == "1"

    private var wanted: (request: Int, keyframeIndex: Int)?
    private var inFlight: [Int: UInt64] = [:]
    private var nextTaskID: UInt64 = 1
    private var express: (id: UInt64, keyframeIndex: Int, task: Task<Void, Never>)?
    private var prefetch: (id: UInt64, keyframeIndex: Int, task: Task<Void, Never>)?
    private var lastRequestedIndex: Int?
    private var scrubDirection = 0
    private var recent: [Int: StillResult] = [:]
    private var recentOrder: [Int] = []
    private var normal: [UInt64: (keyframeIndex: Int, task: Task<Void, Never>)] = [:]
    private var activeFetches: Int { normal.count }
    private var idleTask: Task<Void, Never>?
    /// When each fetch started, and how long recent fetches took.
    private var started: [UInt64: Double] = [:]
    private var fetchSeconds: [Double] = []
    private var grid: (id: UInt64, keyframeIndex: Int, task: Task<Void, Never>)?
    private var gridTried: Set<Int> = []
    private var playheadMs: UInt64 = 0
    /// Playback has enough buffered for the grid to fetch.
    private var room = false
    private var hovering = false
    private var lastHover: Double = 0

    /// `(still, matchedRequestID, cacheOnly)`. When `cacheOnly` is true, the
    /// caller caches the still without emitting an unsolicited preview frame.
    private let onResult: @Sendable (StillResult, Int?, Bool) -> Void
    private let onMiss: @Sendable (Int, Double) -> Void
    private var wantedSeconds: Double = 0

    init(
        url: URL,
        headers: [String: String],
        maxWidth: Int = 448,
        playhead: Double = 0,
        onResult: @escaping @Sendable (StillResult, Int?, Bool) -> Void,
        onMiss: @escaping @Sendable (Int, Double) -> Void
    ) {
        self.fetcher = RangeFetcher(url: url, headers: headers)
        self.maxWidth = maxWidth
        // The grid starts at the playhead, before the first state tick.
        self.playheadMs = playhead.isFinite && playhead > 0 ? UInt64(playhead * 1000) : 0
        self.onResult = onResult
        self.onMiss = onMiss
    }

    func shutdown() async {
        shutDown = true
        idleTask?.cancel()
        idleTask = nil
        openTask?.cancel()
        openTask = nil
        express?.task.cancel()
        express = nil
        prefetch?.task.cancel()
        prefetch = nil
        grid?.task.cancel()
        grid = nil
        for entry in normal.values { entry.task.cancel() }
        normal.removeAll()
        wanted = nil
        inFlight.removeAll()
        await fetcher.shutdown()
        if let decoder {
            self.decoder = nil
            await decoder.releaseDecoder()
        }
    }

    /// Opens the container index once (idempotent) and optionally decodes one
    /// keyframe to warm the HTTP keep-alive connection and VideoToolbox pipeline.
    func prepare(decodeWarmFrame: Bool) async -> Bool {
        guard !shutDown, !unavailable else { return false }
        let ok = await ensureOpen()
        guard ok, !shutDown, let index, let decoder else { return false }
        scheduleIdleRelease()
        if decodeWarmFrame, wanted == nil, activeFetches == 0, express == nil, grid == nil,
           let idx = nextGridIndex(index: index) {
            // The first grid frame, so the first hover finds an open
            // connection and decoder even before playback has room.
            gridTried.insert(idx)
            if let still = await fetchAndDecode(keyframeIndex: idx, index: index, decoder: decoder) {
                if !shutDown {
                    rememberRecent(idx, still)
                    onResult(still, nil, false)
                }
            }
            scheduleIdleRelease()
        }
        return true
    }

    func cancelWanted() {
        wanted = nil
        hovering = false
        lastHover = ProcessInfo.processInfo.systemUptime
    }

    /// The playhead, the seconds buffered ahead of it, and whether playback
    /// stalled. The grid fetches only while playback has room.
    func playback(position: Double, ahead: Double, stalled: Bool) {
        if position.isFinite, position >= 0 { playheadMs = UInt64(position * 1000) }
        let now = !stalled && ahead.isFinite && ahead >= 10
        if now != room, Self.traceEnabled {
            FileHandle.standardError.write(Data("PREVIEW_TRACE grid room=\(now) ahead=\(ahead) stalled=\(stalled)\n".utf8))
        }
        room = now
        gridPump()
    }

    /// The pointer is on the seek bar. The grid waits until it leaves.
    func noteHover() {
        hovering = true
        lastHover = ProcessInfo.processInfo.systemUptime
    }

    /// Updates directional lookahead when the main-actor StillCache answered a
    /// hover immediately, so scrubbing along cached frames pre-warms the next
    /// uncached keyframe ahead of the pointer.
    func noteCachedHit(at seconds: Double) {
        wanted = nil
        noteHover()
        guard !shutDown, let index else { return }
        let idx = index.index(at: seconds)
        recordDirection(idx)
        scheduleIdleRelease()
        maybePrefetchAdjacent(from: idx, index: index)
    }

    /// Requests the keyframe covering `seconds`. Returns false when this source
    /// is not supported by the indexed path (caller falls back to FrameExtractor).
    func request(id: Int, seconds: Double) async -> Bool {
        guard !shutDown, !unavailable else { return false }
        wantedSeconds = seconds
        guard await ensureOpen(), !shutDown, let index else { return false }
        noteHover()
        let idx = index.index(at: seconds)
        let moved = lastRequestedIndex != idx
        recordDirection(idx)
        if let hit = recent[idx] {
            wanted = nil
            scheduleIdleRelease()
            onResult(hit, id, false)
            maybePrefetchAdjacent(from: idx, index: index)
            return true
        }
        // Let any in-flight speculative prefetch finish into cache rather than
        // cancelling its HTTP/1.1 task, which would tear down the keep-alive socket.
        wanted = (id, idx)
        scheduleIdleRelease()
        if moved { supersede(target: idx) }
        pump()
        return true
    }

    /// The pointer moved to another keyframe: cancel fetches less than half
    /// done, so the target does not share the link with them. A fetch more
    /// than half done finishes soon and shows its frame on the way. Fetches
    /// within a few keyframes of the target keep going: a person scrubbing
    /// slowly through one scene looks at each of those frames.
    private func supersede(target: Int) {
        let now = ProcessInfo.processInfo.systemUptime
        let sorted = fetchSeconds.sorted()
        let typical = sorted.isEmpty ? 0.6 : sorted[sorted.count / 2]
        func far(_ keyframeIndex: Int) -> Bool { abs(keyframeIndex - target) > 3 }
        func unfinished(_ tid: UInt64) -> Bool { now - (started[tid] ?? now) < typical / 2 }
        for (tid, entry) in normal where far(entry.keyframeIndex) && unfinished(tid) {
            normal.removeValue(forKey: tid)
            cancelFetch(tid, keyframeIndex: entry.keyframeIndex, task: entry.task)
        }
        if let old = express, far(old.keyframeIndex), unfinished(old.id) {
            express = nil
            cancelFetch(old.id, keyframeIndex: old.keyframeIndex, task: old.task)
        }
        if let old = prefetch, far(old.keyframeIndex), unfinished(old.id) {
            prefetch = nil
            cancelFetch(old.id, keyframeIndex: old.keyframeIndex, task: old.task)
        }
        if let old = grid, far(old.keyframeIndex), unfinished(old.id) {
            grid = nil
            cancelFetch(old.id, keyframeIndex: old.keyframeIndex, task: old.task)
            // Try it again after the hover.
            gridTried.remove(old.keyframeIndex)
        }
    }

    private func cancelFetch(_ tid: UInt64, keyframeIndex: Int, task: Task<Void, Never>) {
        task.cancel()
        started.removeValue(forKey: tid)
        if inFlight[keyframeIndex] == tid {
            inFlight.removeValue(forKey: keyframeIndex)
        }
    }

    /// Keyframe indices of the background grid, in the order to fetch them.
    static func gridOrder(durationMs: UInt64, playheadMs: UInt64, at: (UInt64) -> Int) -> [Int] {
        let last = durationMs > 0 ? durationMs - 1 : 0
        let playhead = min(playheadMs, last)
        var seen: Set<Int> = []
        var order: [Int] = []
        for tier in gridTiers {
            let low = tier.radius.map { playhead > $0 ? playhead - $0 : 0 } ?? 0
            let high = tier.radius.map { min(playhead + $0, last) } ?? last
            let first = (low + tier.step - 1) / tier.step
            guard first <= high / tier.step else { continue }
            let times = (first...(high / tier.step)).map { $0 * tier.step }.sorted {
                let (a, b) = (abs(Int64($0) - Int64(playhead)), abs(Int64($1) - Int64(playhead)))
                // Nearest first; ahead of the playhead before behind it.
                return a != b ? a < b : $0 > $1
            }
            for time in times {
                let idx = at(time)
                if seen.insert(idx).inserted { order.append(idx) }
            }
        }
        return order
    }

    private func nextGridIndex(index: KeyframeIndex) -> Int? {
        guard gridTried.count < gridLimit, !index.entries.isEmpty else { return nil }
        return Self.gridOrder(durationMs: index.durationMs, playheadMs: playheadMs) {
            index.index(at: Double($0) / 1000)
        }.first { gridTried.contains($0) == false && recent[$0] == nil && inFlight[$0] == nil }
    }

    /// Starts the next grid fetch when nobody hovers, playback has room, and
    /// no other fetch shares the link.
    private func gridPump() {
        guard !shutDown, room, !hovering, grid == nil, wanted == nil, activeFetches == 0,
              express == nil, prefetch == nil,
              ProcessInfo.processInfo.systemUptime - lastHover >= hoverGrace,
              let index, let decoder, let idx = nextGridIndex(index: index) else { return }
        gridTried.insert(idx)
        if Self.traceEnabled {
            FileHandle.standardError.write(Data("PREVIEW_TRACE grid fetch key=\(index.entries[idx].timeMs)ms frames=\(gridTried.count)\n".utf8))
        }
        let tid = allocTaskID()
        inFlight[idx] = tid
        started[tid] = ProcessInfo.processInfo.systemUptime
        let task = Task {
            let still = await self.fetchAndDecode(keyframeIndex: idx, index: index, decoder: decoder)
            self.finishFetch(
                taskID: tid, keyframeIndex: idx, requestID: -1,
                requestSeconds: 0, slot: .grid, still: still
            )
        }
        grid = (tid, idx, task)
    }

    private func recordDirection(_ idx: Int) {
        if let prev = lastRequestedIndex, idx != prev {
            let delta = idx - prev
            // Only engage directional lookahead during contiguous scrubbing
            // (1 to 3 keyframes apart). Random jumps across the timeline do not
            // speculate, avoiding wasted work on warm keep-alive connections.
            if abs(delta) <= 3 {
                scrubDirection = delta > 0 ? 1 : -1
            } else {
                scrubDirection = 0
            }
        }
        lastRequestedIndex = idx
    }

    private func ensureOpen() async -> Bool {
        if index != nil { return true }
        if unavailable || shutDown { return false }
        if let openTask { return await openTask.value }
        let task = Task<Bool, Never> {
            do {
                let parsed = try await ContainerParser.parse(fetcher: fetcher)
                let dec = HardwareKeyframeDecoder(track: parsed.track, maxWidth: maxWidth)
                return self.finishOpen(index: parsed, decoder: dec)
            } catch {
                self.markUnavailable()
                return false
            }
        }
        openTask = task
        return await task.value
    }

    private func finishOpen(index: KeyframeIndex, decoder: HardwareKeyframeDecoder) -> Bool {
        openTask = nil
        guard !shutDown else { return false }
        self.index = index
        self.decoder = decoder
        return true
    }

    private func markUnavailable() {
        openTask = nil
        unavailable = true
    }

    private func allocTaskID() -> UInt64 {
        let id = nextTaskID
        nextTaskID &+= 1
        return id
    }

    private func pump() {
        guard !shutDown, let index, let decoder else { return }
        guard let current = wanted else { return }
        let targetIdx = current.keyframeIndex
        guard inFlight[targetIdx] == nil else { return }

        let reqID = current.request
        let reqSeconds = wantedSeconds
        let tid = allocTaskID()

        started[tid] = ProcessInfo.processInfo.systemUptime
        if activeFetches < maxConcurrentFetches {
            inFlight[targetIdx] = tid
            // Actor isolation runs the task body after this method returns.
            let task = Task {
                let still = await self.fetchAndDecode(keyframeIndex: targetIdx, index: index, decoder: decoder)
                self.finishFetch(
                    taskID: tid, keyframeIndex: targetIdx, requestID: reqID,
                    requestSeconds: reqSeconds, slot: .normal, still: still
                )
            }
            normal[tid] = (targetIdx, task)
            return
        }

        // All 3 normal slots are busy with earlier keyframes along the scrub path.
        // Take over the dedicated 4th express slot for the newest hovered target
        // so stopping on any position starts fetching immediately with zero wait.
        // The previous express fetch is cancelled, so it stops using the link.
        if let old = express {
            express = nil
            cancelFetch(old.id, keyframeIndex: old.keyframeIndex, task: old.task)
        }
        inFlight[targetIdx] = tid
        let task = Task {
            let still = await self.fetchAndDecode(keyframeIndex: targetIdx, index: index, decoder: decoder)
            self.finishFetch(
                taskID: tid, keyframeIndex: targetIdx, requestID: reqID,
                requestSeconds: reqSeconds, slot: .express, still: still
            )
        }
        express = (tid, targetIdx, task)
    }

    private enum FetchSlot {
        case normal
        case express
        case prefetch
        case grid
    }

    private func maybePrefetchAdjacent(from keyframeIndex: Int, index: KeyframeIndex) {
        guard !shutDown, wanted == nil, activeFetches == 0, express == nil, prefetch == nil,
              grid == nil, scrubDirection != 0, let decoder else { return }
        let nextIdx = keyframeIndex + scrubDirection
        guard nextIdx >= 0, nextIdx < index.entries.count,
              recent[nextIdx] == nil, inFlight[nextIdx] == nil else { return }
        let tid = allocTaskID()
        inFlight[nextIdx] = tid
        started[tid] = ProcessInfo.processInfo.systemUptime
        let task = Task {
            let still = await self.fetchAndDecode(keyframeIndex: nextIdx, index: index, decoder: decoder)
            self.finishFetch(
                taskID: tid, keyframeIndex: nextIdx, requestID: -1,
                requestSeconds: 0, slot: .prefetch, still: still
            )
        }
        prefetch = (tid, nextIdx, task)
    }

    private func finishFetch(
        taskID: UInt64,
        keyframeIndex: Int,
        requestID: Int,
        requestSeconds: Double,
        slot: FetchSlot,
        still: StillResult?
    ) {
        let wasCancelled: Bool
        switch slot {
        case .normal:
            wasCancelled = normal.removeValue(forKey: taskID) == nil
        case .express:
            wasCancelled = express?.id != taskID
            if express?.id == taskID { express = nil }
        case .prefetch:
            wasCancelled = prefetch?.id != taskID
            if prefetch?.id == taskID { prefetch = nil }
        case .grid:
            wasCancelled = grid?.id != taskID
            if grid?.id == taskID { grid = nil }
        }
        started.removeValue(forKey: taskID)
        if inFlight[keyframeIndex] == taskID {
            inFlight.removeValue(forKey: keyframeIndex)
        }
        guard !shutDown else { return }
        scheduleIdleRelease()

        if let still {
            rememberRecent(keyframeIndex, still)
            if let current = wanted, current.keyframeIndex == keyframeIndex {
                let matchedID = current.request
                wanted = nil
                onResult(still, matchedID, false)
            } else {
                // Show a fetch the pointer has passed. During a scrub, these are
                // the only frames that finish before the pointer stops. The seek bar keeps the frame on screen when
                // this one is farther from the pointer.
                onResult(still, nil, slot == .prefetch)
            }
            if wanted == nil, hovering, let index {
                maybePrefetchAdjacent(from: keyframeIndex, index: index)
            }
        } else if !wasCancelled, slot != .prefetch, slot != .grid, let current = wanted, current.request == requestID {
            wanted = nil
            onMiss(requestID, requestSeconds)
        }
        pump()
        gridPump()
    }

    private func rememberRecent(_ keyframeIndex: Int, _ still: StillResult) {
        if recent[keyframeIndex] == nil {
            recentOrder.append(keyframeIndex)
            if recentOrder.count > 24 {
                let old = recentOrder.removeFirst()
                recent.removeValue(forKey: old)
            }
        }
        recent[keyframeIndex] = still
    }

    private func fetchAndDecode(
        keyframeIndex: Int,
        index: KeyframeIndex,
        decoder: HardwareKeyframeDecoder
    ) async -> StillResult? {
        let entry = index.entries[keyframeIndex]
        let guess = guessBytes
        let t0 = ProcessInfo.processInfo.systemUptime
        guard let frameData = try? await ContainerParser.extractFrame(
            index: index, entry: entry, guess: guess, fetcher: fetcher
        ) else { return nil }
        let t1 = ProcessInfo.processInfo.systemUptime
        recordFrameSize(UInt64(frameData.count))
        if fetchSeconds.count >= 16 { fetchSeconds.removeFirst() }
        fetchSeconds.append(t1 - t0)
        guard !shutDown else { return nil }
        guard let jpeg = await decoder.decodeJPEG(frameData: frameData) else { return nil }
        let t2 = ProcessInfo.processInfo.systemUptime
        if Self.traceEnabled {
            let fetchMs = Int((t1 - t0) * 1000)
            let decMs = Int((t2 - t1) * 1000)
            let line = "PREVIEW_TRACE vt key=\(entry.timeMs)ms rel=\(entry.relative.map(String.init) ?? "nil") guess=\(guess / 1024)KiB frame=\(frameData.count / 1024)KiB jpeg=\(jpeg.count / 1024)KiB fetch=\(fetchMs)ms decode=\(decMs)ms\n"
            FileHandle.standardError.write(Data(line.utf8))
        }
        let range = index.range(for: keyframeIndex)
        return StillResult(position: range.lowerBound, range: range, jpeg: jpeg)
    }

    /// Sizes the first read of a Matroska keyframe whose size the index does
    /// not give. A short read costs one more request for the rest of the
    /// block. A long read costs bytes on every keyframe, and on a slow link
    /// those bytes take longer than the extra request. Most keyframes of a
    /// title are close in size, so the read covers about three in four.
    private func recordFrameSize(_ size: UInt64) {
        if observedSizes.count >= 32 { observedSizes.removeFirst() }
        observedSizes.append(size)
        let sorted = observedSizes.sorted()
        let p75 = sorted[min(sorted.count - 1, sorted.count * 3 / 4)]
        guessBytes = max(128 * 1024, min(2 * 1024 * 1024, p75 + p75 / 16))
    }

    private func scheduleIdleRelease() {
        idleTask?.cancel()
        idleTask = Task { [idleReleaseNanoseconds] in
            do {
                try await Task.sleep(nanoseconds: idleReleaseNanoseconds)
                await self.releaseIdleDecoder()
            } catch {}
        }
    }

    private func releaseIdleDecoder() async {
        guard !shutDown, activeFetches == 0, express == nil, prefetch == nil, grid == nil, wanted == nil, let decoder else { return }
        await decoder.releaseDecoder()
    }
}
