import CoreGraphics
import Foundation

/// A bundled network mark, parsed once and measured so every mark in a row
/// looks about equally heavy.
///
/// The `bounds` drop any empty canvas around the drawing. The `coverage`
/// says how much of those bounds the ink fills: a solid block such as the HBO
/// mark fills far more than a thin script such as Disney+. `size(fitting:)`
/// uses both to give each mark about the same visual weight.
public struct MeasuredNetworkMark: @unchecked Sendable {
    // `@unchecked`: the only non-Sendable parts are immutable `CGPath`s.

    public let drawing: SVGDrawing
    /// The drawn area in view box coordinates.
    public let bounds: CGRect
    /// The share of `bounds` that ink covers, from 0 to 1.
    public let coverage: Double

    public init?(drawing: SVGDrawing) {
        guard let bounds = Self.drawnBounds(of: drawing) else { return nil }
        self.drawing = drawing
        self.bounds = bounds
        coverage = Self.inkCoverage(of: drawing, in: bounds)
    }

    public var aspect: Double { bounds.width / bounds.height }

    // MARK: Sizing

    /// Tuning for `size(fitting:)`. The values come from comparing all
    /// bundled marks side by side.
    public enum Sizing {
        /// The bounding area of a mark with typical coverage, in square points.
        public static let targetArea: Double = 1650
        /// The median coverage of the bundled marks.
        public static let referenceCoverage: Double = 0.55
        /// How strongly coverage changes the area. 0 ignores it; 1 would
        /// equalize ink area exactly, which makes dense marks too small.
        public static let coverageWeight: Double = 0.6
        /// Limits for the coverage factor.
        public static let factorRange: ClosedRange<Double> = 0.7 ... 1.6
    }

    /// The drawing size for this mark inside `maximum`, with the aspect
    /// ratio kept.
    public func size(fitting maximum: CGSize) -> CGSize {
        let ratio = Sizing.referenceCoverage / max(coverage, 0.01)
        let factor = min(max(pow(ratio, Sizing.coverageWeight), Sizing.factorRange.lowerBound), Sizing.factorRange.upperBound)
        let area = Sizing.targetArea * factor
        var width = (area * aspect).squareRoot()
        var height = (area / aspect).squareRoot()
        let fit = min(1, maximum.width / width, maximum.height / height)
        width *= fit
        height *= fit
        return CGSize(width: width, height: height)
    }

    // MARK: Measuring

    /// The union of every painted shape, clipped to its clip and the view box.
    static func drawnBounds(of drawing: SVGDrawing) -> CGRect? {
        var union = CGRect.null
        for shape in drawing.shapes where shape.fill != nil || shape.stroke != nil {
            var box = shape.path.boundingBoxOfPath
            if shape.stroke != nil { box = box.insetBy(dx: -shape.strokeWidth / 2, dy: -shape.strokeWidth / 2) }
            if let clip = shape.clip { box = box.intersection(clip.boundingBoxOfPath) }
            if !box.isNull, !box.isEmpty { union = union.union(box) }
        }
        let clipped = drawing.viewBox.isEmpty ? union : union.intersection(drawing.viewBox)
        guard !clipped.isNull, clipped.width > 0, clipped.height > 0 else { return nil }
        return clipped
    }

    /// Draws the mark in black on white, at about 40,000 pixels, and returns
    /// the share of dark pixels. Surface shapes paint white, so knockouts
    /// count as empty.
    static func inkCoverage(of drawing: SVGDrawing, in bounds: CGRect) -> Double {
        let aspect = bounds.width / bounds.height
        let width = max(1, Int((40_000 * aspect).squareRoot().rounded()))
        let height = max(1, Int((40_000 / aspect).squareRoot().rounded()))
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else { return Sizing.referenceCoverage }

        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        // View box coordinates run down; the bitmap runs up.
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: CGFloat(width) / bounds.width, y: -CGFloat(height) / bounds.height)
        context.translateBy(x: -bounds.minX, y: -bounds.minY)

        for shape in drawing.shapes {
            context.saveGState()
            if let clip = shape.clip {
                context.addPath(clip)
                context.clip()
            }
            if let fill = shape.fill {
                context.setFillColor(gray: fill == .surface ? 1 : 0, alpha: shape.fillOpacity)
                context.addPath(shape.path)
                context.fillPath(using: shape.evenOdd ? .evenOdd : .winding)
            }
            if let stroke = shape.stroke {
                context.setStrokeColor(gray: stroke == .surface ? 1 : 0, alpha: 1)
                context.setLineWidth(shape.strokeWidth)
                context.addPath(shape.path)
                context.strokePath()
            }
            context.restoreGState()
        }

        guard let data = context.data else { return Sizing.referenceCoverage }
        let row = context.bytesPerRow
        let pixels = data.bindMemory(to: UInt8.self, capacity: row * height)
        var ink = 0
        for y in 0 ..< height {
            for x in 0 ..< width { ink += 255 - Int(pixels[y * row + x]) }
        }
        return Double(ink) / Double(255 * width * height)
    }
}

// MARK: Lookup

extension MeasuredNetworkMark {
    /// The measured mark for a credited network name, or `nil` when no
    /// bundled mark matches. Each mark is parsed and measured once.
    public static func matching(_ companyName: String) -> MeasuredNetworkMark? {
        guard let key = TitleCompany.logoMark(for: companyName) else { return nil }
        return named(key)
    }

    /// The measured mark for a bundled mark key.
    public static func named(_ key: String) -> MeasuredNetworkMark? {
        cache.value(for: key) {
            NetworkLogo.named(key)?.drawing.flatMap(MeasuredNetworkMark.init(drawing:))
        }
    }

    private static let cache = Cache()

    private final class Cache: @unchecked Sendable {
        // Guarded by `lock`.
        private let lock = NSLock()
        private var marks: [String: MeasuredNetworkMark?] = [:]

        func value(for key: String, make: () -> MeasuredNetworkMark?) -> MeasuredNetworkMark? {
            lock.lock()
            defer { lock.unlock() }
            if let cached = marks[key] { return cached }
            let mark = make()
            marks[key] = mark
            return mark
        }
    }
}

extension TitleCompany {
    /// The bundled mark for this network, parsed and measured.
    public var measuredNetworkMark: MeasuredNetworkMark? { MeasuredNetworkMark.matching(name) }
}
