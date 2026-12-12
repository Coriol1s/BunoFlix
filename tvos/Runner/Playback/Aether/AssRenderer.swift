import Foundation
import CoreGraphics
#if canImport(Libass)
import Libass
#endif

enum AssRenderResult {
    case unchanged
    case cleared
    case image(CGImage)
}

final class AssRenderer {

#if canImport(Libass)
    private var library: OpaquePointer?
    private var renderer: OpaquePointer?
    private var track: UnsafeMutablePointer<ASS_Track>?
    private var frameWidth: Int32 = 0
    private var frameHeight: Int32 = 0

    /// The file's own fonts go in before the bundled ones, so a file font
    /// that shares a bundled font's name wins.
    func configure(header: Data?, attachments: [(filename: String, data: Data)] = []) -> Bool {
        close()
        guard let library = ass_library_init() else { return false }
        self.library = library
        guard let renderer = ass_renderer_init(library) else {
            close()
            return false
        }
        self.renderer = renderer
        for font in attachments + SubtitleFontLocator.bundledFonts() {
            font.data.withUnsafeBytes { raw in
                ass_add_font(
                    library, font.filename, raw.bindMemory(to: CChar.self).baseAddress,
                    Int32(raw.count))
            }
        }
        addUserFonts(to: library)
        ass_set_fonts(renderer, nil, SubtitleFontLocator.fallbackFamily, 1, nil, 1)
        guard let track = ass_new_track(library) else {
            close()
            return false
        }
        self.track = track
        applyUserStyleToRenderer()
        if let header, !header.isEmpty {
            header.withUnsafeBytes { raw in
                if let base = raw.bindMemory(to: CChar.self).baseAddress {
                    ass_process_codec_private(track, base, Int32(header.count))
                }
            }
        }
        return true
    }

    // MARK: - User style
    //
    // Styled (ASS/SSA) tracks are drawn by libass, which follows the script's
    // own sizes, colours and fonts and never sees the app's subtitle settings.
    // The size slider becomes a font scale on dialogue-like events (signs and
    // other positioned text keep their authored size). Colour, outline and
    // font only replace the script's when the user turns "use embedded styles"
    // off, so the authored look stays the default.

    private var fontScale: Double = 1.0
    private var overrideAuthoredStyle = false
    private var overrideTextColor: UInt32 = 0xFFFF_FF00
    private var overrideOutlineColor: UInt32 = 0x0000_0000
    private var overrideBackColor: UInt32 = 0x0000_0080
    private var overrideFontName = ""
    private var userFontPaths: [String] = []
    private var userFonts: [(filename: String, data: Data)] = []

    /// Flutter sends ARGB with 255 as opaque. libass wants RGBA where the last
    /// byte is transparency, so 0 is opaque.
    private static func assColour(_ argb: Int) -> UInt32 {
        let value = UInt32(truncatingIfNeeded: argb)
        let alpha = (value >> 24) & 0xFF
        let red = (value >> 16) & 0xFF
        let green = (value >> 8) & 0xFF
        let blue = value & 0xFF
        return (red << 24) | (green << 16) | (blue << 8) | (255 - alpha)
    }

    func setUserStyle(
        fontSize: Double?, textColor: Int?, strokeColor: Int?, shadowColor: Int?,
        fontFamily: String?, fontPath: String?, boldFontPath: String?,
        overrideAuthored: Bool
    ) {
        // The slider's 20 is the app default, so it leaves authored sizes as
        // they are and anything above or below scales them.
        if let fontSize, fontSize > 0 {
            fontScale = min(max(fontSize / 20.0, 0.5), 3.0)
        }
        overrideAuthoredStyle = overrideAuthored
        if let textColor { overrideTextColor = Self.assColour(textColor) }
        if let strokeColor { overrideOutlineColor = Self.assColour(strokeColor) }
        if let shadowColor { overrideBackColor = Self.assColour(shadowColor) }
        overrideFontName = fontFamily ?? ""

        let paths = [fontPath, boldFontPath].compactMap { $0 }.filter { !$0.isEmpty }
        if paths != userFontPaths {
            userFontPaths = paths
            userFonts = paths.compactMap { path in
                guard
                    let data = try? Data(
                        contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe)
                else { return nil }
                return (filename: (path as NSString).lastPathComponent, data: data)
            }
            // Fonts only join the lookup when the selector is built again.
            if let library, let renderer {
                addUserFonts(to: library)
                ass_set_fonts(renderer, nil, SubtitleFontLocator.fallbackFamily, 1, nil, 1)
            }
        }
        applyUserStyleToRenderer()
    }

    private func addUserFonts(to library: OpaquePointer) {
        for font in userFonts {
            font.data.withUnsafeBytes { raw in
                ass_add_font(
                    library, font.filename, raw.bindMemory(to: CChar.self).baseAddress,
                    Int32(raw.count))
            }
        }
    }

    private func applyUserStyleToRenderer() {
        guard let renderer else { return }
        // Raw values of ASS_OverrideBits in libass 0.17.
        let selectiveFontScale: Int32 = 1 << 1
        let style: Int32 = 1 << 0
        let fontName: Int32 = 1 << 3
        let colors: Int32 = 1 << 4

        ass_set_font_scale(renderer, fontScale)
        guard overrideAuthoredStyle else {
            ass_set_selective_style_override_enabled(renderer, selectiveFontScale)
            return
        }
        var bits = selectiveFontScale | style | colors
        if !overrideFontName.isEmpty { bits |= fontName }
        "UserOverride".withCString { name in
            overrideFontName.withCString { family in
                var userStyle = ASS_Style()
                userStyle.Name = UnsafeMutablePointer(mutating: name)
                userStyle.FontName = UnsafeMutablePointer(mutating: family)
                userStyle.FontSize = 20
                userStyle.PrimaryColour = overrideTextColor
                userStyle.SecondaryColour = overrideTextColor
                userStyle.OutlineColour = overrideOutlineColor
                userStyle.BackColour = overrideBackColor
                userStyle.ScaleX = 1
                userStyle.ScaleY = 1
                userStyle.Alignment = 2
                ass_set_selective_style_override(renderer, &userStyle)
            }
        }
        ass_set_selective_style_override_enabled(renderer, bits)
    }

    func setFrameSize(width: Int32, height: Int32) {
        guard let renderer, width > 0, height > 0 else { return }
        if width == frameWidth && height == frameHeight { return }
        frameWidth = width
        frameHeight = height
        ass_set_storage_size(renderer, width, height)
        ass_set_frame_size(renderer, width, height)
    }

    func processEvent(_ assLine: String, startMs: Int64, durationMs: Int64) {
        guard let track else { return }
        assLine.withCString { ptr in
            ass_process_chunk(track, ptr, Int32(strlen(ptr)), startMs, max(0, durationMs))
        }
    }

    func render(atTimeMs ms: Int64) -> AssRenderResult {
        guard let renderer, let track, frameWidth > 0, frameHeight > 0 else {
            return .unchanged
        }
        var changed: Int32 = 0
        let first = ass_render_frame(renderer, track, ms, &changed)
        if changed == 0 {
            return .unchanged
        }
        guard let first else {
            return .cleared
        }
        if let image = composite(first) {
            return .image(image)
        }
        return .cleared
    }

    func reset() {
        if let track {
            ass_flush_events(track)
        }
        frameWidth = 0
        frameHeight = 0
    }

    func close() {
        if let track {
            ass_free_track(track)
            self.track = nil
        }
        if let renderer {
            ass_renderer_done(renderer)
            self.renderer = nil
        }
        if let library {
            ass_library_done(library)
            self.library = nil
        }
        frameWidth = 0
        frameHeight = 0
    }

    deinit {
        close()
    }

    private func composite(_ first: UnsafeMutablePointer<ASS_Image>) -> CGImage? {
        let width = Int(frameWidth)
        let height = Int(frameHeight)
        let bytesPerRow = width * 4
        let dest = UnsafeMutablePointer<UInt8>.allocate(capacity: bytesPerRow * height)
        dest.initialize(repeating: 0, count: bytesPerRow * height)
        defer { dest.deallocate() }

        let canvas = CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height))
        var hasVisibleImage = false
        var node: UnsafeMutablePointer<ASS_Image>? = first
        while let current = node {
            let image = current.pointee
            blend(image, into: dest, width: width, height: height, bytesPerRow: bytesPerRow)
            if image.bitmap != nil, image.w > 0, image.h > 0, (image.color & 0xFF) < 255 {
                let rect = CGRect(
                    x: CGFloat(image.dst_x), y: CGFloat(image.dst_y),
                    width: CGFloat(image.w), height: CGFloat(image.h)).intersection(canvas)
                if !rect.isNull, !rect.isEmpty { hasVisibleImage = true }
            }
            node = image.next
        }
        guard hasVisibleImage else { return nil }

        guard let provider = CGDataProvider(
            data: Data(bytes: dest, count: bytesPerRow * height) as CFData
        ) else { return nil }

        guard let result = CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        ) else { return nil }
        return result
    }

    private func blend(
        _ image: ASS_Image,
        into dest: UnsafeMutablePointer<UInt8>,
        width: Int,
        height: Int,
        bytesPerRow: Int
    ) {
        guard let bitmap = image.bitmap, image.w > 0, image.h > 0 else { return }
        let r = Int((image.color >> 24) & 0xFF)
        let g = Int((image.color >> 16) & 0xFF)
        let b = Int((image.color >> 8) & 0xFF)
        let opacity = 255 - Int(image.color & 0xFF)
        guard opacity > 0 else { return }

        let stride = Int(image.stride)
        let imgW = Int(image.w)
        let imgH = Int(image.h)
        let originX = Int(image.dst_x)
        let originY = Int(image.dst_y)

        for y in 0..<imgH {
            let destY = originY + y
            if destY < 0 || destY >= height { continue }
            let rowBase = y * stride
            let destRow = destY * bytesPerRow
            for x in 0..<imgW {
                let coverage = Int(bitmap[rowBase + x])
                if coverage == 0 { continue }
                let destX = originX + x
                if destX < 0 || destX >= width { continue }
                let alpha = coverage * opacity / 255
                if alpha == 0 { continue }
                let inverse = 255 - alpha
                let offset = destRow + destX * 4
                dest[offset] = UInt8((r * alpha + Int(dest[offset]) * inverse) / 255)
                dest[offset + 1] = UInt8((g * alpha + Int(dest[offset + 1]) * inverse) / 255)
                dest[offset + 2] = UInt8((b * alpha + Int(dest[offset + 2]) * inverse) / 255)
                dest[offset + 3] = UInt8(alpha + Int(dest[offset + 3]) * inverse / 255)
            }
        }
    }
#else
    func configure(header: Data?, attachments: [(filename: String, data: Data)] = []) -> Bool {
        false
    }
    func setFrameSize(width: Int32, height: Int32) {}
    func processEvent(_ assLine: String, startMs: Int64, durationMs: Int64) {}
    func render(atTimeMs ms: Int64) -> AssRenderResult { .unchanged }
    func reset() {}
    func close() {}
    func setUserStyle(
        fontSize: Double?, textColor: Int?, strokeColor: Int?, shadowColor: Int?,
        fontFamily: String?, fontPath: String?, boldFontPath: String?,
        overrideAuthored: Bool
    ) {}
#endif
}
