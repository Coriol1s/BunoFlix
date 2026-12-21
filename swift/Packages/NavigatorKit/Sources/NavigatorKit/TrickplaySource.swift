import CoreGraphics
import Foundation
import JellyfinAPI

public struct TrickplaySource: Sendable {
    public struct Variant: Equatable, Sendable {
        public let width: Int
        public let height: Int
        private let columns: Int
        private let cellsPerSheet: Int
        private let thumbnailCount: Int
        private let intervalMilliseconds: Double

        init?(widthKey: String, info: TrickplayInfoDto) {
            guard let width = info.width, width > 0, Int(widthKey) == width,
                  let height = info.height, height > 0,
                  let columns = info.tileWidth, columns > 0,
                  let rows = info.tileHeight, rows > 0,
                  let count = info.thumbnailCount, count > 0,
                  let milliseconds = info.interval, milliseconds > 0,
                  rows <= Int.max / columns, columns <= Int.max / width, rows <= Int.max / height
            else { return nil }
            self.width = width
            self.height = height
            self.columns = columns
            cellsPerSheet = columns * rows
            thumbnailCount = count
            intervalMilliseconds = Double(milliseconds)
        }

        public var lastSheet: Int { (thumbnailCount - 1) / cellsPerSheet }

        public func cell(at seconds: Double) -> Cell {
            let last = thumbnailCount - 1
            let position = (seconds.isNaN ? 0 : max(0, seconds)) * 1000 / intervalMilliseconds
            let index = position >= Double(last) ? last : Int(position)
            let offset = index % cellsPerSheet
            return Cell(
                sheet: index / cellsPerSheet,
                startSeconds: Double(index) * intervalMilliseconds / 1000,
                rect: CGRect(x: (offset % columns) * width, y: (offset / columns) * height, width: width, height: height)
            )
        }
    }

    public struct Cell: Equatable, Sendable {
        public let sheet: Int
        public let startSeconds: Double
        public let rect: CGRect
    }

    private let server: URL
    private let itemID: String
    private let mediaSourceID: String
    private let authorization: String
    private let variants: [Variant]

    init?(item: BaseItemDto?, server: URL, itemID: String, mediaSourceID: String, authorization: String) {
        guard let manifest = item?.trickplay?[mediaSourceID] else { return nil }
        let variants = manifest.compactMap { Variant(widthKey: $0.key, info: $0.value) }
            .sorted { $0.width > $1.width }
        guard !variants.isEmpty else { return nil }
        self.server = server
        self.itemID = itemID
        self.mediaSourceID = mediaSourceID
        self.authorization = authorization
        self.variants = variants
    }

    public func closestVariant(toPixelWidth pixelWidth: (Variant) -> Double) -> Variant? {
        variants.min {
            abs(Double($0.width) - pixelWidth($0)) < abs(Double($1.width) - pixelWidth($1))
        }
    }

    public func request(for variant: Variant, sheet: Int) -> URLRequest? {
        guard (0...variant.lastSheet).contains(sheet) else { return nil }
        let endpoint = Paths.getTrickplayTileImage(itemID: itemID, width: variant.width, index: sheet, mediaSourceID: mediaSourceID)
        guard let path = endpoint.url?.path else { return nil }
        var components = URLComponents(url: server.appending(path: path), resolvingAgainstBaseURL: false)
        components?.queryItems = endpoint.query?.map { URLQueryItem(name: $0.0, value: $0.1) }
        // keep literal plus signs in source ids when the server decodes the query.
        let encodedQuery = components?.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        components?.percentEncodedQuery = encodedQuery
        guard let url = components?.url else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue(authorization, forHTTPHeaderField: "Authorization")
        return request
    }
}

public struct ScrubPreviewSource: Sendable {
    public private(set) var trickplay: TrickplaySource?

    public init(trickplay: TrickplaySource? = nil, preferTrickplay: Bool = true, isDownloaded: Bool = false) {
        self.trickplay = preferTrickplay && !isDownloaded ? trickplay : nil
    }

    public mutating func trickplayFailed() {
        trickplay = nil
    }
}
