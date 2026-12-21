import CoreGraphics

/// Places picture subtitles (PGS, DVB, DVD) where they were authored in the
/// video, not stretched over the letterboxed surface. Ported from
/// `renderSubtitles` in `mobile/native/aether/NavigatorAether.swift`.
public enum SubtitleBitmapLayout {
    /// The rectangle the picture fills inside `bounds`, for a display size
    /// already corrected for pixel aspect.
    public static func pictureRect(bounds: CGRect, displaySize: CGSize, fill: Bool) -> CGRect {
        guard displaySize.width > 0, displaySize.height > 0, bounds.width > 0, bounds.height > 0 else { return bounds }
        let sx = bounds.width / displaySize.width
        let sy = bounds.height / displaySize.height
        let scale = fill ? max(sx, sy) : min(sx, sy)
        let size = CGSize(width: displaySize.width * scale, height: displaySize.height * scale)
        return CGRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2, width: size.width, height: size.height)
    }

    /// The frame of one picture cue.
    /// - Parameters:
    ///   - position: the cue's rectangle, normalized to its canvas, top-left origin.
    ///   - canvasSize: the subtitle canvas, which may include bars a cropped encode removed.
    ///   - codedSize: the video's coded size in pixels.
    ///   - picture: where the picture sits on screen.
    public static func frame(position: CGRect, canvasSize: CGSize, codedSize: CGSize, picture: CGRect) -> CGRect {
        var canvas = picture
        if canvasSize.width > 0, canvasSize.height > 0, codedSize.width > 0, codedSize.height > 0 {
            // Align the canvas width with the coded width, then map its height
            // into the displayed picture, anamorphic video included.
            let codedHeight = canvasSize.height * codedSize.width / canvasSize.width
            canvas.size.height = codedHeight / codedSize.height * picture.height
            canvas.origin.y = picture.midY - canvas.height / 2
        }
        return CGRect(
            x: canvas.minX + position.minX * canvas.width,
            y: canvas.minY + position.minY * canvas.height,
            width: position.width * canvas.width,
            height: position.height * canvas.height
        )
    }
}
