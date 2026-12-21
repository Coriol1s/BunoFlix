import CoreGraphics
import Foundation

/// The visible ink of a title logo, as fractions of its image canvas.
public struct WordmarkBounds: Equatable, Sendable {
    public var left: Double
    public var top: Double
    public var width: Double
    public var height: Double

    public init(left: Double, top: Double, width: Double, height: Double) {
        self.left = left
        self.top = top
        self.width = width
        self.height = height
    }

    public static let full = WordmarkBounds(left: 0, top: 0, width: 1, height: 1)

    /// Out-of-range or degenerate bounds fall back to the full canvas.
    var normalized: WordmarkBounds {
        let values = [left, top, width, height]
        guard values.allSatisfy(\.isFinite), left >= 0, top >= 0, width >= 0.01, height >= 0.01,
              left + width <= 1 + 1e-9, top + height <= 1 + 1e-9 else { return .full }
        return self
    }
}

/// What the app learns from one decoded logo: where its ink is and whether it
/// needs a soft outline on light artwork.
public struct WordmarkAnalysis: Equatable, Sendable {
    /// Pixel aspect ratio of the whole canvas, width over height.
    public var aspect: Double
    public var bounds: WordmarkBounds
    /// Average opacity over the whole canvas, 0...1.
    public var coverage: Double
    /// Relative luminance of the visible ink, 0...1.
    public var luminance: Double
    /// Share of the clearly visible ink that carries a real color (chroma
    /// above `Wordmark.colorfulChroma`), 0...1. A white, gray or cream logo
    /// is near 0; a gold or red one is near 1.
    public var colorfulShare: Double
    /// Relative luminance of the brightest tenth of the visible ink, 0...1:
    /// the highlights of a metallic logo, which vanish on white first.
    public var highlightLuminance: Double

    public init(aspect: Double, bounds: WordmarkBounds, coverage: Double, luminance: Double,
                colorfulShare: Double = 0, highlightLuminance: Double? = nil) {
        self.aspect = aspect
        self.bounds = bounds
        self.coverage = coverage
        self.luminance = luminance
        self.colorfulShare = colorfulShare
        self.highlightLuminance = highlightLuminance ?? luminance
    }

    /// Width over height of the visible ink, not the padded canvas.
    public var opticalAspect: Double {
        Wordmark.opticalAspect(aspect: aspect, bounds: bounds) ?? aspect
    }
}

/// Logo fitting from the mobile app (`lib/detail-presentation.ts` and
/// `lib/wordmark-alpha.ts`). The mobile app estimates the ink from a
/// ThumbHash; the native app measures the decoded logo itself.
public enum Wordmark {
    /// Mobile measures at most 400 by 400 pixels. Callers downsample first.
    public static let maxMeasuredPixels = 400 * 400

    /// Measures a premultiplied RGBA8 buffer. Returns nil for an empty or
    /// invalid buffer.
    public static func analyze(rgba: [UInt8], width: Int, height: Int, threshold: UInt8 = 32) -> WordmarkAnalysis? {
        guard width > 0, height > 0, rgba.count >= width * height * 4 else { return nil }
        var alpha = [UInt8](repeating: 0, count: width * height)
        var red = 0.0, green = 0.0, blue = 0.0, opacity = 0.0
        var visible = 0, colorful = 0
        // Luminance of visible ink in 100 bins, for the highlight percentile.
        var bins = [Int](repeating: 0, count: 100)
        for index in 0..<(width * height) {
            let a = rgba[index * 4 + 3]
            alpha[index] = a
            let r = rgba[index * 4], g = rgba[index * 4 + 1], b = rgba[index * 4 + 2]
            red += Double(r)
            green += Double(g)
            blue += Double(b)
            opacity += Double(a)
            // Chroma, not HSL saturation: saturation calls cream and pale
            // tints "saturated", and pixels blended toward transparent or
            // neutral always measure lower chroma than the color they came
            // from (the rule from Portalhop's logo pass).
            guard a >= 128 else { continue }
            visible += 1
            let chroma = Double(max(r, g, b) - min(r, g, b)) / Double(a)
            if chroma > colorfulChroma { colorful += 1 }
            let pixel = relativeLuminance(red: Double(r) / Double(a), green: Double(g) / Double(a), blue: Double(b) / Double(a))
            bins[min(99, Int(pixel * 100))] += 1
        }
        var highlight: Double?
        if visible > 0 {
            // The bin where the brightest 10% of the ink begins.
            var above = 0
            for bin in stride(from: 99, through: 0, by: -1) {
                above += bins[bin]
                if Double(above) >= Double(visible) * 0.1 {
                    highlight = (Double(bin) + 0.5) / 100
                    break
                }
            }
        }
        let coverage = opacity / Double(width * height) / 255
        // Premultiplied sums over total alpha give the average ink color, 0...1.
        let luminance: Double = if opacity > 0 {
            relativeLuminance(red: red / opacity, green: green / opacity, blue: blue / opacity)
        } else {
            0
        }
        return WordmarkAnalysis(
            aspect: Double(width) / Double(height),
            bounds: alphaBounds(alpha: alpha, width: width, height: height, threshold: threshold) ?? .full,
            coverage: coverage,
            luminance: luminance,
            colorfulShare: visible > 0 ? Double(colorful) / Double(visible) : 0,
            highlightLuminance: highlight
        )
    }

    /// Bounds of the visible ink. A row or column counts when a few pixels
    /// are clearly visible, so faint glows and stray pixels do not.
    public static func alphaBounds(alpha: [UInt8], width: Int, height: Int, threshold: UInt8 = 32) -> WordmarkBounds? {
        guard width > 0, height > 0, alpha.count >= width * height else { return nil }
        var rows = [Int](repeating: 0, count: height)
        var columns = [Int](repeating: 0, count: width)
        for y in 0..<height {
            for x in 0..<width where alpha[y * width + x] >= threshold {
                rows[y] += 1
                columns[x] += 1
            }
        }
        func range(_ counts: [Int], minimum: Int) -> ClosedRange<Int>? {
            guard let start = counts.firstIndex(where: { $0 >= minimum }),
                  let end = counts.lastIndex(where: { $0 >= minimum }) else { return nil }
            return start...end
        }
        let rowMinimum = max(1, Int((Double(width) * 0.005).rounded()))
        let columnMinimum = max(1, Int((Double(height) * 0.01).rounded()))
        guard let vertical = range(rows, minimum: rowMinimum),
              let horizontal = range(columns, minimum: columnMinimum) else { return nil }
        return WordmarkBounds(
            left: Double(horizontal.lowerBound) / Double(width),
            top: Double(vertical.lowerBound) / Double(height),
            width: Double(horizontal.count) / Double(width),
            height: Double(vertical.count) / Double(height)
        )
    }

    /// Width over height of the visible ink.
    public static func opticalAspect(aspect: Double?, bounds: WordmarkBounds?) -> Double? {
        guard let aspect, aspect.isFinite, aspect > 0 else { return nil }
        let visible = (bounds ?? .full).normalized
        let optical = aspect * (visible.width / visible.height)
        return optical.isFinite && optical > 0 ? optical : aspect
    }

    /// Places the whole logo image so its visible ink fits the slot, aligned
    /// by `alignment` (0 is leading or top, 1 is trailing or bottom). The image
    /// never grows past `canvasWidth`, so thin edge details stay on screen.
    /// The returned frame is in the slot's coordinates and may extend past it
    /// where the canvas has transparent margins.
    public static func fit(slot: CGSize, aspect: Double, bounds: WordmarkBounds, alignment: CGPoint = CGPoint(x: 0.5, y: 0.5), canvasWidth: Double? = nil) -> CGRect {
        let widthLimit = slot.width.isFinite && slot.width > 0 ? Double(slot.width) : 1
        let heightLimit = slot.height.isFinite && slot.height > 0 ? Double(slot.height) : 1
        let original = aspect.isFinite && aspect > 0 ? aspect : 1
        let visible = bounds.normalized
        let horizontalLimit = canvasWidth.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? widthLimit
        let height = min(heightLimit / visible.height, widthLimit / (original * visible.width), horizontalLimit / original)
        let width = height * original
        let visibleWidth = width * visible.width
        let visibleHeight = height * visible.height
        func clamp(_ value: Double) -> Double { value.isFinite ? max(0, min(1, value)) : 0.5 }
        let x = clamp(Double(alignment.x))
        let minLeft = (widthLimit - horizontalLimit) * x
        let maxLeft = minLeft + horizontalLimit - width
        let opticalLeft = (widthLimit - visibleWidth) * x - width * visible.left
        return CGRect(
            x: max(minLeft, min(maxLeft, opticalLeft)),
            y: (heightLimit - visibleHeight) * clamp(Double(alignment.y)) - height * visible.top,
            width: width,
            height: height
        )
    }

    /// How strongly a logo's height follows its shape. At 0 every logo has
    /// the same height, so square marks look tiny beside long ones. At 0.5
    /// every logo covers the same area, so long marks look thin. In between,
    /// long and short logos read at about the same size.
    static let opticalSizeExponent = 0.4

    /// The visible ink height for a logo of `aspect` (visible width over
    /// height): `reference` at a 4:1 mark, taller for narrower marks and
    /// shorter for wider ones, within `minimum...maximum`. Callers still cap
    /// the width; `fit` then shrinks the logo to the slot.
    public static func opticalHeight(aspect: Double, reference: Double, minimum: Double, maximum: Double) -> Double {
        guard aspect.isFinite, aspect > 0 else { return reference }
        let height = reference * pow(aspect / 4, -opticalSizeExponent)
        return max(minimum, min(maximum, height))
    }

    /// The title page wordmark slot, sized by `opticalHeight` so long and
    /// short logos look alike, and capped by the column width.
    public static func detailSize(availableWidth: Double, roomy: Bool, aspect: Double?, bounds: WordmarkBounds?) -> CGSize {
        let safeWidth = availableWidth.isFinite ? max(1, availableWidth) : 1
        let maxWidth = min(safeWidth * 0.92, roomy ? 480 : 400)
        let maxHeight: Double = roomy ? 120 : 100
        guard let optical = opticalAspect(aspect: aspect, bounds: bounds) else {
            return CGSize(width: maxWidth, height: maxHeight)
        }
        let height = min(opticalHeight(aspect: optical, reference: roomy ? 104 : 76, minimum: 1, maximum: maxHeight), maxWidth / optical)
        return CGSize(width: height * optical, height: height)
    }

    /// The logo size on a 2:3 poster card `cardWidth` wide, sized by
    /// `opticalHeight` so a long mark and a stacked one look alike. Long
    /// marks stop at 80% of the card width; stacked marks stop at 34% of
    /// the width in height.
    public static func posterCardSize(cardWidth: Double, aspect: Double?, bounds: WordmarkBounds?) -> CGSize {
        let width = cardWidth.isFinite ? max(1, cardWidth) : 1
        let maxWidth = width * 0.8, maxHeight = width * 0.34
        guard let optical = opticalAspect(aspect: aspect, bounds: bounds) else {
            return CGSize(width: maxWidth, height: maxHeight)
        }
        let height = min(opticalHeight(aspect: optical, reference: width * 0.21, minimum: 1, maximum: maxHeight), maxWidth / optical)
        return CGSize(width: height * optical, height: height)
    }

    /// The logo's ink size on the player's loading screen, sized by
    /// `opticalHeight` like the title page and capped by `slot`.
    // reference is 18% of the short side (72 pt on a landscape phone, at
    // most 112): big enough to read as the title, not as a loader.
    public static func playerLoadingSize(slot: CGSize, shortSide: Double, aspect: Double?, bounds: WordmarkBounds?) -> CGSize {
        let maxWidth = max(1, Double(slot.width)), maxHeight = max(1, Double(slot.height))
        let reference = min(max(1, shortSide) * 0.18, 112)
        guard let optical = opticalAspect(aspect: aspect, bounds: bounds) else {
            return CGSize(width: maxWidth, height: min(maxHeight, reference))
        }
        let height = min(opticalHeight(aspect: optical, reference: reference, minimum: 1, maximum: maxHeight), maxWidth / optical)
        return CGSize(width: height * optical, height: height)
    }

    /// The chroma (0...1) above which a pixel counts as colored.
    public static let colorfulChroma = 0.15

    /// How a logo draws over the surface behind it: the white wash in
    /// light mode, or dark artwork, a dark card or the dark page.
    public enum Treatment: Equatable, Sendable {
        /// As it is: marks that already contrast, colored marks, opaque tiles.
        case none
        /// A colorless logo with its lightness inverted. In light mode a
        /// pale one (white, gray, cream) draws in near-black ink like the
        /// text around it, and its dark drop shadow turns into a pale glow
        /// that disappears on white. On a dark surface a near-black one
        /// draws in white.
        case ink
    }

    /// Below this share of colored ink a pale logo counts as colorless.
    static let inkColorfulShare = 0.05
    /// Ink at least this bright (white is 1) is inverted.
    static let inkLuminance = 0.45
    /// On a dark surface, ink at most this bright is inverted, if its
    /// brightest tenth stays below `darkInkHighlight` too. A mid-gray or
    /// two-tone logo keeps its look.
    static let darkInkLuminance = 0.08
    static let darkInkHighlight = 0.2

    public static func treatment(_ analysis: WordmarkAnalysis?, light: Bool) -> Treatment {
        guard let analysis, analysis.coverage > 0, analysis.coverage < 0.95,
              analysis.colorfulShare < inkColorfulShare else { return .none }
        if light { return analysis.luminance >= inkLuminance ? .ink : .none }
        return analysis.luminance <= darkInkLuminance && analysis.highlightLuminance <= darkInkHighlight ? .ink : .none
    }

    /// True for a logo light mode replaces with the title's plain logo when
    /// it has one: any logo that is not already one color. A colored logo
    /// with no plain version draws as it is.
    public static func wantsPlainVariant(_ analysis: WordmarkAnalysis?) -> Bool {
        guard let analysis, analysis.coverage > 0, analysis.coverage < 0.95 else { return false }
        return treatment(analysis, light: true) == .none && !isPlain(analysis)
    }

    /// True for a one-color logo the light-mode wash can show cleanly: all
    /// white (drawn as near-black ink) or already near-black. TMDB often
    /// lists one beside a title's colored logos.
    public static func isPlain(_ analysis: WordmarkAnalysis?) -> Bool {
        guard let analysis, analysis.coverage > 0, analysis.coverage < 0.95,
              analysis.colorfulShare < inkColorfulShare else { return false }
        return analysis.luminance >= inkLuminance || analysis.highlightLuminance <= 0.08
    }

    /// WCAG relative luminance of an sRGB color given in 0...1.
    static func relativeLuminance(red: Double, green: Double, blue: Double) -> Double {
        func linear(_ channel: Double) -> Double {
            let value = min(1, max(0, channel))
            return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }
}
